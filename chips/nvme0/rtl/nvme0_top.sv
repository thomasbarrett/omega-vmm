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

  logic              app_req, app_req_is_wr, app_rd_ack, app_rd_err, app_wr_ack, app_wr_err;
  logic [REGS_W-1:0] app_addr;
  logic [31:0]       app_wr_data, app_wr_biten, app_rd_data;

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
      /* verilator lint_off PINCONNECTEMPTY */
      .app_fn       (),
      /* verilator lint_on PINCONNECTEMPTY */
      .app_req_is_wr(app_req_is_wr),
      .app_addr     (app_addr),
      .app_wr_data  (app_wr_data),
      .app_wr_biten (app_wr_biten),
      .app_rd_ack   (app_rd_ack),
      .app_rd_err   (app_rd_err),
      .app_rd_data  (app_rd_data),
      .app_wr_ack   (app_wr_ack),
      .app_wr_err   (app_wr_err),
      .rq_valid     (rq_valid),
      .rq_ready     (rq_ready),
      .rq_fn        ('0),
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
      .msix_fn      ('0),
      .msix_vector  (msix_vector),
      /* verilator lint_off PINCONNECTEMPTY */
      .fn_active    (),
      /* verilator lint_on PINCONNECTEMPTY */
      .app_clkreq   (busy),
      .clkreq       (clkreq)
  );

  nvme0_regs_pkg::nvme0_regs__in_t  hwif_in;
  nvme0_regs_pkg::nvme0_regs__out_t hwif_out;

  if ($size(hwif_out.DB) != NQ) begin : g_check_nq
    $error("nvme0.rdl has %0d doorbell pairs, NQ is %0d", $size(hwif_out.DB), NQ);
  end

  nvme0_regs u_regs (
      .clk                 (clk),
      .rst                 (!rst_n),
      .s_cpuif_req         (app_req),
      .s_cpuif_req_is_wr   (app_req_is_wr),
      .s_cpuif_addr        (app_addr),
      .s_cpuif_wr_data     (app_wr_data),
      .s_cpuif_wr_biten    (app_wr_biten),
      /* verilator lint_off PINCONNECTEMPTY */
      .s_cpuif_req_stall_wr(),
      .s_cpuif_req_stall_rd(),
      /* verilator lint_on PINCONNECTEMPTY */
      .s_cpuif_rd_ack      (app_rd_ack),
      .s_cpuif_rd_err      (app_rd_err),
      .s_cpuif_rd_data     (app_rd_data),
      .s_cpuif_wr_ack      (app_wr_ack),
      .s_cpuif_wr_err      (app_wr_err),
      .hwif_in             (hwif_in),
      .hwif_out            (hwif_out)
  );

  logic [15:0]      sq_tail[NQ], cq_head[NQ];
  logic [NQ-1:0]    sq_db_clr, cq_db_clr;
  logic             rdy, cfs;
  logic             ram_we, ram_re;
  logic [RAM_W-1:0] ram_addr;
  logic [31:0]      ram_wdata, ram_rdata;

  for (genvar i = 0; i < NQ; i++) begin : g_db
    assign sq_tail[i] = hwif_out.DB[i].SQTDBL.SQT.value;
    assign cq_head[i] = hwif_out.DB[i].CQHDBL.CQH.value;
    assign hwif_in.DB[i].SQTDBL.SQT.hwclr = sq_db_clr[i];
    assign hwif_in.DB[i].CQHDBL.CQH.hwclr = cq_db_clr[i];
  end

  assign hwif_in.CSTS.RDY.next  = rdy;
  assign hwif_in.CSTS.CFS.next  = cfs;
  assign hwif_in.CSTS.SHST.next = hwif_out.CC.SHN.value != '0 ? 2'b10 : 2'b00;

  nvme0_ctrl #(
      .VID    (CFG.vendor_id),
      .SSVID  (CFG.subsys_vendor_id),
      .VECTORS(int'(CFG.msix_vectors))
  ) u_ctrl (
      .clk        (clk),
      .rst_n      (rst_n),
      .cc_en      (hwif_out.CC.EN.value),
      .mqes       (hwif_out.CAP_LO.MQES.value),
      .asqs       (hwif_out.AQA.ASQS.value),
      .acqs       (hwif_out.AQA.ACQS.value),
      .asq        ({hwif_out.ASQ_HI.ASQB.value, hwif_out.ASQ_LO.ASQB.value}),
      .acq        ({hwif_out.ACQ_HI.ACQB.value, hwif_out.ACQ_LO.ACQB.value}),
      .sq_tail    (sq_tail),
      .cq_head    (cq_head),
      .sq_db_clr  (sq_db_clr),
      .cq_db_clr  (cq_db_clr),
      .rdy        (rdy),
      .cfs        (cfs),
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

  spram #(
      .WORDS(NS_BLOCKS * 128)
  ) u_ram (
      .clk  (clk),
      .we   (ram_we),
      .re   (ram_re),
      .addr (ram_addr),
      .wdata(ram_wdata),
      .rdata(ram_rdata)
  );

endmodule
