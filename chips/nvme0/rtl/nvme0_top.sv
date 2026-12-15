module nvme0_top
  import nvme0_pkg::*;
(
    input  logic        clk,
    input  logic        rst_n,

    input  logic        rx_valid,
    input  logic        rx_sop,
    input  logic        rx_eop,
    input  logic [31:0] rx_data,
    output logic        rx_ready,

    output logic        tx_valid,
    output logic        tx_sop,
    output logic        tx_eop,
    output logic [31:0] tx_data,
    input  logic        tx_ready,

    output logic        clkreq
);

  localparam pcie_ep_pkg::ep_cfg_t CFG = nvme0_id_pkg::PCIE_CFG;
  localparam int REGS_W = nvme0_regs_pkg::NVME0_REGS_MIN_ADDR_WIDTH;
  // A controller for each function: the PF's is primary, each VF's secondary.
  localparam int NC     = 1 + int'(CFG.total_vfs);
  // The PF's Controller Memory Buffer is all of BAR2, in 1 MiB units.
  localparam int CMB_W  = int'(CFG.bar2_size_log2);

  logic              app_req, app_req_is_wr, app_rd_ack, app_rd_err, app_wr_ack, app_wr_err;
  pcie_ep_pkg::fn_t  app_fn, fn;
  /* verilator lint_off UNUSEDSIGNAL */
  logic [pcie_ep_pkg::MAX_FNS-1:0] fn_active;  // of functions past NC
  /* verilator lint_on UNUSEDSIGNAL */
  logic [pcie_ep_pkg::MAX_FNS-1:0][5:0] msix_vectors;
  logic [REGS_W-1:0] app_addr;
  logic [31:0]       app_wr_data, app_wr_biten, app_rd_data;
  logic              cmb_req, cmb_we, cmb_ack;
  /* verilator lint_off UNUSEDSIGNAL */
  logic [31:0]       cmb_addr;  // past BAR2's size, and the byte lanes
  /* verilator lint_on UNUSEDSIGNAL */
  logic [31:0]       cmb_wdata, cmb_biten, cmb_rdata;

  logic        rq_valid, rq_ready, rq_we, wd_valid, wd_ready;
  logic [63:2] rq_addr;
  logic [5:0]  rq_len;
  logic [31:0] wd_data, rd_data;
  logic        rd_valid, rd_last, rd_err, msix_req, busy;
  logic [4:0]  msix_vector;

  pcie_ep #(
      .CFG  (CFG),
      .APP_W(REGS_W)
  ) u_pcie_ep (
      .clk          (clk),
      .rst_n        (rst_n),
      .rx_valid     (rx_valid),
      .rx_sop       (rx_sop),
      .rx_eop       (rx_eop),
      .rx_data      (rx_data),
      .rx_ready     (rx_ready),
      .tx_valid     (tx_valid),
      .tx_sop       (tx_sop),
      .tx_eop       (tx_eop),
      .tx_data      (tx_data),
      .tx_ready     (tx_ready),
      .app_req      (app_req),
      .app_fn       (app_fn),
      .app_req_is_wr(app_req_is_wr),
      .app_addr     (app_addr),
      .app_wr_data  (app_wr_data),
      .app_wr_biten (app_wr_biten),
      .app_rd_ack   (app_rd_ack),
      .app_rd_err   (app_rd_err),
      .app_rd_data  (app_rd_data),
      .app_wr_ack   (app_wr_ack),
      .app_wr_err   (app_wr_err),
      .mem_req      (cmb_req),
      .mem_we       (cmb_we),
      .mem_addr     (cmb_addr),
      .mem_wr_data  (cmb_wdata),
      .mem_wr_biten (cmb_biten),
      .mem_ack      (cmb_ack),
      .mem_rd_data  (cmb_rdata),
      .rq_valid     (rq_valid),
      .rq_ready     (rq_ready),
      .rq_fn        (fn),
      .rq_we        (rq_we),
      .rq_addr      (rq_addr),
      .rq_len       (rq_len),
      .rq_first_be  (4'hf),
      .rq_last_be   (4'hf),
      .wd_valid     (wd_valid),
      .wd_ready     (wd_ready),
      .wd_data      (wd_data),
      .rd_valid     (rd_valid),
      .rd_last      (rd_last),
      .rd_err       (rd_err),
      .rd_data      (rd_data),
      .msix_req     (msix_req),
      .msix_fn      (fn),
      .msix_vector  (msix_vector),
      .fn_active    (fn_active),
      .msix_vectors (msix_vectors),
      .app_clkreq   (busy),
      .clkreq       (clkreq)
  );

  nvme0_regs_pkg::nvme0_regs__in_t  hwif_in[NC];
  nvme0_regs_pkg::nvme0_regs__out_t hwif_out[NC];

  if ($size(hwif_out[0].DB) != NQ) begin : g_check_nq
    $error("nvme0.rdl has %0d doorbell pairs, NQ is %0d", $size(hwif_out[0].DB), NQ);
  end

  logic [15:0]         sq_tail[NC*NQ], cq_head[NC*NQ];
  logic [NC*NQ-1:0]    sq_db_clr, cq_db_clr;
  logic [NC-1:0]       cc_en, rdy, cfs, ctl_rst, reg_rd_ack, reg_rd_err, reg_wr_ack, reg_wr_err;
  logic [31:0]         reg_rd_data[NC];
  logic [11:0]         asqs[NC], acqs[NC];
  logic [63:12]        asq[NC], acq[NC];
  logic [15:0]         vectors[NC];
  logic                ram_we, ram_re;
  logic [$clog2(NC*NS_WORDS)-1:0] ram_addr;
  logic [31:0]         ram_wdata, ram_rdata;

  // Each controller's registers, held in reset while its function is.
  for (genvar c = 0; c < NC; c++) begin : g_ctl
    nvme0_regs u_regs (
        .clk                 (clk),
        .rst                 (!rst_n || !fn_active[c] || ctl_rst[c]),
        .s_cpuif_req         (app_req && app_fn == pcie_ep_pkg::fn_t'(c)),
        .s_cpuif_req_is_wr   (app_req_is_wr),
        .s_cpuif_addr        (app_addr),
        .s_cpuif_wr_data     (app_wr_data),
        .s_cpuif_wr_biten    (app_wr_biten),
        /* verilator lint_off PINCONNECTEMPTY */
        .s_cpuif_req_stall_wr(),
        .s_cpuif_req_stall_rd(),
        /* verilator lint_on PINCONNECTEMPTY */
        .s_cpuif_rd_ack      (reg_rd_ack[c]),
        .s_cpuif_rd_err      (reg_rd_err[c]),
        .s_cpuif_rd_data     (reg_rd_data[c]),
        .s_cpuif_wr_ack      (reg_wr_ack[c]),
        .s_cpuif_wr_err      (reg_wr_err[c]),
        .hwif_in             (hwif_in[c]),
        .hwif_out            (hwif_out[c])
    );

    for (genvar i = 0; i < NQ; i++) begin : g_db
      assign sq_tail[c*NQ+i] = hwif_out[c].DB[i].SQTDBL.SQT.value;
      assign cq_head[c*NQ+i] = hwif_out[c].DB[i].CQHDBL.CQH.value;
      assign hwif_in[c].DB[i].SQTDBL.SQT.hwclr = sq_db_clr[c*NQ+i];
      assign hwif_in[c].DB[i].CQHDBL.CQH.hwclr = cq_db_clr[c*NQ+i];
    end

    assign cc_en[c] = hwif_out[c].CC.EN.value;
    assign asqs[c]  = hwif_out[c].AQA.ASQS.value;
    assign acqs[c]  = hwif_out[c].AQA.ACQS.value;
    assign asq[c]   = {hwif_out[c].ASQ_HI.ASQB.value, hwif_out[c].ASQ_LO.ASQB.value};
    assign acq[c]   = {hwif_out[c].ACQ_HI.ACQB.value, hwif_out[c].ACQ_LO.ACQB.value};

    assign hwif_in[c].CMBLOC.BIR.next   = c == 0 ? 3'd2 : 3'd0;
    assign hwif_in[c].CMBLOC.OFST.next  = '0;
    assign hwif_in[c].CMBSZ.SQS.next    = 1'b0;
    assign hwif_in[c].CMBSZ.CQS.next    = 1'b0;
    assign hwif_in[c].CMBSZ.LISTS.next  = 1'b0;
    assign hwif_in[c].CMBSZ.RDS.next    = c == 0;
    assign hwif_in[c].CMBSZ.WDS.next    = c == 0;
    assign hwif_in[c].CMBSZ.SZU.next    = c == 0 ? 4'd2 : 4'd0;
    assign hwif_in[c].CMBSZ.SZ.next     = c == 0 ? 20'(1 << (CMB_W - 20)) : '0;
    assign hwif_in[c].CSTS.RDY.next  = rdy[c];
    assign hwif_in[c].CSTS.CFS.next  = cfs[c];
    assign hwif_in[c].CSTS.SHST.next = hwif_out[c].CC.SHN.value != '0 ? 2'b10 : 2'b00;
  end

  // A controller's MSI-X Table Size is its vectors, or 1 if it has none.
  always_comb begin
    msix_vectors = {pcie_ep_pkg::MAX_FNS{CFG.msix_vectors}};
    for (int c = 1; c < NC; c++) msix_vectors[c] = vectors[c] == '0 ? 6'd1 : 6'(vectors[c]);
  end

  always_comb begin
    app_rd_data = '0;
    for (int c = 0; c < NC; c++) if (reg_rd_ack[c]) app_rd_data |= reg_rd_data[c];
  end

  assign app_rd_ack = |reg_rd_ack;
  assign app_rd_err = |reg_rd_err;
  assign app_wr_ack = |reg_wr_ack;
  assign app_wr_err = |reg_wr_err;

  nvme0_ctrl #(
      .VID    (CFG.vendor_id),
      .SSVID  (CFG.subsys_vendor_id),
      .VECTORS(int'(CFG.msix_vectors)),
      .NC     (NC)
  ) u_ctrl (
      .clk        (clk),
      .rst_n      (rst_n),
      .cc_en      (cc_en),
      .mqes       (hwif_out[0].CAP_LO.MQES.value),
      .asqs       (asqs),
      .acqs       (acqs),
      .asq        (asq),
      .acq        (acq),
      .sq_tail    (sq_tail),
      .cq_head    (cq_head),
      .sq_db_clr  (sq_db_clr),
      .cq_db_clr  (cq_db_clr),
      .rdy        (rdy),
      .cfs        (cfs),
      .ctl_rst    (ctl_rst),
      .vectors    (vectors),
      .fn         (fn),
      .rq_valid   (rq_valid),
      .rq_ready   (rq_ready),
      .rq_we      (rq_we),
      .rq_addr    (rq_addr),
      .rq_len     (rq_len),
      .wd_valid   (wd_valid),
      .wd_ready   (wd_ready),
      .wd_data    (wd_data),
      .rd_valid   (rd_valid),
      .rd_last    (rd_last),
      .rd_err     (rd_err),
      .rd_data    (rd_data),
      .msix_req   (msix_req),
      .msix_vector(msix_vector),
      .ram_we     (ram_we),
      .ram_re     (ram_re),
      .ram_addr   (ram_addr),
      .ram_wdata  (ram_wdata),
      .ram_rdata  (ram_rdata),
      .busy       (busy)
  );

  nvme0_cmb #(
      .WORDS(1 << (CMB_W - 2))
  ) u_cmb (
      .clk  (clk),
      .rst_n(rst_n),
      .req  (cmb_req),
      .we   (cmb_we),
      .addr (cmb_addr[CMB_W-1:2]),
      .wdata(cmb_wdata),
      .biten(cmb_biten),
      .ack  (cmb_ack),
      .rdata(cmb_rdata)
  );

  spram #(
      .WORDS(NC * NS_WORDS)
  ) u_ram (
      .clk  (clk),
      .we   (ram_we),
      .re   (ram_re),
      .addr (ram_addr),
      .wdata(ram_wdata),
      .rdata(ram_rdata)
  );

endmodule
