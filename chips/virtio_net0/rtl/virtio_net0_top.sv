module virtio_net0_top
  import virtio_net0_pkg::*;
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

    input  logic        eth_rx_valid,
    input  logic        eth_rx_last,
    input  logic [2:0]  eth_rx_bytes,
    input  logic [31:0] eth_rx_data,
    output logic        eth_rx_ready,
    output logic        eth_tx_valid,
    output logic        eth_tx_last,
    output logic [2:0]  eth_tx_bytes,
    output logic [31:0] eth_tx_data,

    output logic        clkreq
);

  localparam int REGS_W = virtio_net0_regs_pkg::VIRTIO_NET0_REGS_MIN_ADDR_WIDTH;

  logic              app_req, app_req_is_wr, app_rd_ack, app_rd_err, app_wr_ack, app_wr_err;
  logic [REGS_W-1:0] app_addr;
  logic [31:0]       app_wr_data, app_wr_biten, app_rd_data;

  virtio_net0_regs_pkg::virtio_net0_regs__in_t  hwif_in;
  virtio_net0_regs_pkg::virtio_net0_regs__out_t hwif_out;

  virtio_net0_regs u_regs (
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

  logic        dev_reset, eth_busy, chain, op_ready, op_valid, op_write, fin, op_done, op_err;
  logic        rs_valid, ws_valid, ws_ready;
  logic [1:0]  want;
  logic [15:0] chain_queue;
  logic [31:0] chain_rlen, chain_wlen, op_off, op_len, rs_data, ws_data;

  assign hwif_in.ISR.QUEUE.hwclr  = dev_reset;
  assign hwif_in.ISR.CONFIG.hwclr = dev_reset;

  virtio_pci #(
      .CFG     (virtio_net0_id_pkg::PCIE_CFG),
      .APP_W   (REGS_W),
      .NQ      (2),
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
      .fn_busy         (eth_busy),
      .want            (want),
      .chain           (chain),
      .chain_queue     (chain_queue),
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

  logic             txb_we, txb_re, rxb_we, rxb_re;
  logic [RAM_W-1:0] txb_addr, rxb_addr;
  logic [31:0]      txb_wdata, txb_rdata, rxb_wdata, rxb_rdata;

  virtio_net0_eth u_eth (
      .clk         (clk),
      .rst_n       (rst_n),
      .dev_reset   (dev_reset),
      .want        (want),
      .chain       (chain),
      .chain_queue (chain_queue),
      .chain_rlen  (chain_rlen),
      .chain_wlen  (chain_wlen),
      .op_ready    (op_ready),
      .op_valid    (op_valid),
      .op_write    (op_write),
      .op_off      (op_off),
      .op_len      (op_len),
      .fin         (fin),
      .op_done     (op_done),
      .op_err      (op_err),
      .rs_valid    (rs_valid),
      .rs_data     (rs_data),
      .ws_valid    (ws_valid),
      .ws_ready    (ws_ready),
      .ws_data     (ws_data),
      .eth_rx_valid(eth_rx_valid),
      .eth_rx_last (eth_rx_last),
      .eth_rx_bytes(eth_rx_bytes),
      .eth_rx_data (eth_rx_data),
      .eth_rx_ready(eth_rx_ready),
      .eth_tx_valid(eth_tx_valid),
      .eth_tx_last (eth_tx_last),
      .eth_tx_bytes(eth_tx_bytes),
      .eth_tx_data (eth_tx_data),
      .txb_we      (txb_we),
      .txb_re      (txb_re),
      .txb_addr    (txb_addr),
      .txb_wdata   (txb_wdata),
      .txb_rdata   (txb_rdata),
      .rxb_we      (rxb_we),
      .rxb_re      (rxb_re),
      .rxb_addr    (rxb_addr),
      .rxb_wdata   (rxb_wdata),
      .rxb_rdata   (rxb_rdata),
      .busy        (eth_busy)
  );

  spram #(
      .WORDS(FRAME_DWS)
  ) u_txb (
      .clk  (clk),
      .we   (txb_we),
      .re   (txb_re),
      .addr (txb_addr),
      .wdata(txb_wdata),
      .rdata(txb_rdata)
  );

  spram #(
      .WORDS(FRAME_DWS)
  ) u_rxb (
      .clk  (clk),
      .we   (rxb_we),
      .re   (rxb_re),
      .addr (rxb_addr),
      .wdata(rxb_wdata),
      .rdata(rxb_rdata)
  );

endmodule
