module virtio_blk0_top
  import virtio_blk0_pkg::*;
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

  localparam int REGS_W = virtio_blk0_regs_pkg::VIRTIO_BLK0_REGS_MIN_ADDR_WIDTH;

  logic              app_req, app_req_is_wr, app_rd_ack, app_rd_err, app_wr_ack, app_wr_err;
  logic [REGS_W-1:0] app_addr;
  logic [31:0]       app_wr_data, app_wr_biten, app_rd_data;

  virtio_blk0_regs_pkg::virtio_blk0_regs__in_t  hwif_in;
  virtio_blk0_regs_pkg::virtio_blk0_regs__out_t hwif_out;

  virtio_blk0_regs u_regs (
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

  assign hwif_in.DEVICE.CAPACITY_LO.CAPACITY.next = 32'(SECTORS);
  assign hwif_in.DEVICE.CAPACITY_HI.CAPACITY.next = '0;
  assign hwif_in.DEVICE.SEG_MAX.SEG_MAX.next      = 32'(SEG_MAX);

  logic        dev_reset, chain, op_ready, op_valid, op_write, fin, op_done, op_err;
  logic        rs_valid, ws_valid, ws_ready;
  logic [31:0] chain_rlen, chain_wlen, op_off, op_len, rs_data, ws_data;

  assign hwif_in.ISR.QUEUE.hwclr  = dev_reset;
  assign hwif_in.ISR.CONFIG.hwclr = dev_reset;

  virtio_pci #(
      .CFG     (virtio_blk0_id_pkg::PCIE_CFG),
      .APP_W   (REGS_W),
      .NQ      (1),
      .QSIZE   (QSIZE),
      .FEATURES(FEATURES)
  ) u_virtio (
      .clk             (clk),
      .rst_n           (rst_n),
      .rx_valid        (rx_valid),
      .rx_sop          (rx_sop),
      .rx_eop          (rx_eop),
      .rx_data         (rx_data),
      .rx_ready        (rx_ready),
      .tx_valid        (tx_valid),
      .tx_sop          (tx_sop),
      .tx_eop          (tx_eop),
      .tx_data         (tx_data),
      .tx_ready        (tx_ready),
      .clkreq          (clkreq),
      .app_req         (app_req),
      .app_req_is_wr   (app_req_is_wr),
      .app_addr        (app_addr),
      .app_wr_data     (app_wr_data),
      .app_wr_biten    (app_wr_biten),
      .app_rd_ack      (app_rd_ack),
      .app_rd_err      (app_rd_err),
      .app_rd_data     (app_rd_data),
      .app_wr_ack      (app_wr_ack),
      .app_wr_err      (app_wr_err),
      .common_req      (hwif_out.COMMON.req),
      .common_dw       (hwif_out.COMMON.addr[5:2]),
      .common_req_is_wr(hwif_out.COMMON.req_is_wr),
      .common_wr_data  (hwif_out.COMMON.wr_data),
      .common_wr_biten (hwif_out.COMMON.wr_biten),
      .common_rd_ack   (hwif_in.COMMON.rd_ack),
      .common_rd_data  (hwif_in.COMMON.rd_data),
      .common_wr_ack   (hwif_in.COMMON.wr_ack),
      .notify          (hwif_out.NOTIFY.QUEUE.swmod),
      .notify_queue    (hwif_out.NOTIFY.QUEUE.value),
      .isr_queue       (hwif_in.ISR.QUEUE.hwset),
      .isr_config      (hwif_in.ISR.CONFIG.hwset),
      .dev_reset       (dev_reset),
      .fn_busy         (1'b0),
      .want            (1'b1),
      .chain           (chain),
      /* verilator lint_off PINCONNECTEMPTY */
      .chain_queue     (),
      /* verilator lint_on PINCONNECTEMPTY */
      .chain_rlen      (chain_rlen),
      .chain_wlen      (chain_wlen),
      .op_ready        (op_ready),
      .op_valid        (op_valid),
      .op_write        (op_write),
      .op_off          (op_off),
      .op_len          (op_len),
      .fin             (fin),
      .op_done         (op_done),
      .op_err          (op_err),
      .rs_valid        (rs_valid),
      .rs_data         (rs_data),
      .ws_valid        (ws_valid),
      .ws_ready        (ws_ready),
      .ws_data         (ws_data)
  );

  logic             ram_we, ram_re;
  logic [RAM_W-1:0] ram_addr;
  logic [31:0]      ram_wdata, ram_rdata;

  virtio_blk0_req u_req (
      .clk       (clk),
      .rst_n     (rst_n),
      .chain     (chain),
      .chain_rlen(chain_rlen),
      .chain_wlen(chain_wlen),
      .op_ready  (op_ready),
      .op_valid  (op_valid),
      .op_write  (op_write),
      .op_off    (op_off),
      .op_len    (op_len),
      .fin       (fin),
      .op_done   (op_done),
      .op_err    (op_err),
      .rs_valid  (rs_valid),
      .rs_data   (rs_data),
      .ws_valid  (ws_valid),
      .ws_ready  (ws_ready),
      .ws_data   (ws_data),
      .ram_we    (ram_we),
      .ram_re    (ram_re),
      .ram_addr  (ram_addr),
      .ram_wdata (ram_wdata),
      .ram_rdata (ram_rdata)
  );

  spram #(
      .WORDS(DISK_DWS)
  ) u_ram (
      .clk  (clk),
      .we   (ram_we),
      .re   (ram_re),
      .addr (ram_addr),
      .wdata(ram_wdata),
      .rdata(ram_rdata)
  );

endmodule
