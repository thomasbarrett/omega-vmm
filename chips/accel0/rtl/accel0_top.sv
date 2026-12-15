module accel0_top (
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

  localparam int REGS_W = accel0_regs_pkg::ACCEL0_REGS_MIN_ADDR_WIDTH;

  logic              app_req, app_req_is_wr, app_rd_ack, app_rd_err, app_wr_ack, app_wr_err;
  logic [REGS_W-1:0] app_addr;
  logic [31:0]       app_wr_data, app_wr_biten, app_rd_data;

  pcie_ep #(
      .CFG  (accel0_id_pkg::PCIE_CFG),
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
      /* verilator lint_off PINCONNECTEMPTY */
      .mem_req      (),
      .mem_we       (),
      .mem_addr     (),
      .mem_wr_data  (),
      .mem_wr_biten (),
      .mem_ack      (1'b0),
      .mem_rd_data  ('0),
      .rq_valid     (1'b0),
      .rq_ready     (),
      .rq_fn        ('0),
      .rq_we        (1'b0),
      .rq_addr      ('0),
      .rq_len       ('0),
      .rq_first_be  (4'hf),
      .rq_last_be   (4'hf),
      .wd_valid     (1'b0),
      .wd_ready     (),
      .wd_data      ('0),
      .rd_valid     (),
      .rd_last      (),
      .rd_err       (),
      .rd_data      (),
      /* verilator lint_on PINCONNECTEMPTY */
      .msix_req     (1'b0),
      .msix_fn      ('0),
      .msix_vector  ('0),
      /* verilator lint_off PINCONNECTEMPTY */
      .fn_active    (),
      /* verilator lint_on PINCONNECTEMPTY */
      .msix_vectors ({pcie_ep_pkg::MAX_FNS{accel0_id_pkg::PCIE_CFG.msix_vectors}}),
      .app_clkreq   (1'b0),
      .clkreq       (clkreq)
  );

  accel0_regs_pkg::accel0_regs__in_t  hwif_in;
  accel0_regs_pkg::accel0_regs__out_t hwif_out;

  accel0_regs u_regs (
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

  logic [31:0] cycles_q;

  always_ff @(posedge clk) begin
    if (!rst_n) cycles_q <= '0;
    else cycles_q <= cycles_q + 32'd1;
  end

  assign hwif_in.CYCLES.value.next = cycles_q;
  assign hwif_in.SUM.value.next    = hwif_out.OP_A.value.value + hwif_out.OP_B.value.value;

endmodule
