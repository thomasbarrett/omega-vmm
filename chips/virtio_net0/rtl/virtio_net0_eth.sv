// Frames between the virtqueues and the Ethernet port, one buffered each way.
// A transmit chain's frame, after its virtio_net_hdr, goes out on eth_tx_*; a
// frame from eth_rx_* goes to the next receive chain behind a virtio_net_hdr
// with only num_buffers set. No transmit chain is taken while a frame goes
// out, and no frame is accepted while one waits for a receive chain. Frames
// shorter than an Ethernet header, longer than FRAME_MAX, or too long for
// their receive chain are dropped.
//
// Each buffer is a beat to a word, a bank for each DW lane: a frame goes out
// a DW at a time from the start of its buffer, and comes in a DW at a time
// after the place of its header, which the stream fills.
module virtio_net0_eth
  import virtio_net0_pkg::*;
#(
    parameter int DATA_W,
    parameter int RAM_W
) (
    input  logic                 clk,
    input  logic                 rst_n,
    input  logic                 dev_reset,

    output logic [1:0]           want,
    input  logic                 chain,
    input  logic [15:0]          chain_queue,
    input  logic [31:0]          chain_rlen,
    input  logic [31:0]          chain_wlen,
    input  logic                 op_ready,
    output logic                 op_valid,
    output logic                 op_write,
    output logic [31:0]          op_off,
    output logic [31:0]          op_len,
    output logic                 fin,
    input  logic                 op_done,
    input  logic                 op_err,
    input  logic                 rs_valid,
    input  logic [DATA_W-1:0]    rs_data,
    output logic                 ws_valid,
    input  logic                 ws_ready,
    output logic [DATA_W-1:0]    ws_data,

    input  logic                 eth_rx_valid,
    input  logic                 eth_rx_last,
    input  logic [2:0]           eth_rx_bytes,
    input  logic [31:0]          eth_rx_data,
    output logic                 eth_rx_ready,
    output logic                 eth_tx_valid,
    output logic                 eth_tx_last,
    output logic [2:0]           eth_tx_bytes,
    output logic [31:0]          eth_tx_data,

    output logic                 txb_we,
    output logic                 txb_re,
    output logic [RAM_W-1:0]     txb_addr,
    output logic [DATA_W-1:0]    txb_wdata,
    input  logic [DATA_W-1:0]    txb_rdata,
    output logic [DATA_W/32-1:0] rxb_we,
    output logic                 rxb_re,
    output logic [RAM_W-1:0]     rxb_addr,
    output logic [31:0]          rxb_wdata,
    input  logic [DATA_W-1:0]    rxb_rdata,

    output logic                 busy
);

  localparam int ETH_HLEN = 14;
  localparam int HDR_DWS  = HDR_LEN / 4;
  localparam int LD       = $clog2(DATA_W / 32);

  typedef enum logic [1:0] {N_IDLE, N_TX, N_RX, N_FIN} state_t;

  state_t state_q;
  logic   issued_q;

  logic             tx_full_q, tx_v_q;
  logic [10:0]      tx_len_q;
  logic [RAM_W-1:0] tx_ptr_q;
  logic [DW_W-1:0]  tx_i_q, tx_sel_q, tx_dws;

  logic             rx_full_q, rx_long_q;
  logic [10:0]      rx_len_q;
  logic [11:0]      rx_n_q;
  logic [DW_W-1:0]  rx_ptr_q;

  assign want[RXQ] = rx_full_q;
  assign want[TXQ] = !tx_full_q;

  logic [31:0] tx_len;
  logic        tx_ok, rx_fits;

  assign tx_len  = chain_rlen - 32'(HDR_LEN);
  assign tx_ok   = chain_rlen >= 32'(HDR_LEN + ETH_HLEN) && tx_len <= 32'(FRAME_MAX);
  assign rx_fits = chain_wlen >= 32'(rx_len_q) + 32'(HDR_LEN);

  assign op_valid = !issued_q && state_q inside {N_TX, N_RX};
  assign op_write = state_q == N_RX;
  assign op_off   = state_q == N_RX ? '0 : 32'(HDR_LEN);
  assign op_len   = state_q == N_RX ? 32'(rx_len_q) + 32'(HDR_LEN) : 32'(tx_len_q);
  assign fin      = state_q == N_FIN;

  // The receive chain's stream, a beat ahead of the virtqueue, its header
  // with num_buffers 1.
  logic [RAM_W-1:0] src_q;
  logic [RAM_W:0]   src_left_q;
  logic             out_v_q, first_q, fetch;

  assign fetch    = state_q == N_RX && issued_q && src_left_q != '0 && (!out_v_q || ws_ready);
  assign ws_valid = out_v_q;
  assign ws_data  = first_q ? {rxb_rdata[DATA_W-1:HDR_LEN*8], 32'h0001_0000, 64'd0} : rxb_rdata;

  logic tx_send;

  assign tx_dws       = DW_W'((tx_len_q + 11'd3) >> 2);
  assign tx_send      = tx_full_q && tx_i_q != tx_dws;
  assign eth_tx_valid = tx_v_q;
  assign eth_tx_last  = tx_sel_q == tx_dws - 1'b1;
  assign eth_tx_bytes = eth_tx_last && tx_len_q[1:0] != '0 ? {1'b0, tx_len_q[1:0]} : 3'd4;
  assign eth_tx_data  = txb_rdata[32*tx_sel_q[LD-1:0]+:32];

  assign txb_we    = state_q == N_TX && rs_valid;
  assign txb_re    = tx_send;
  assign txb_addr  = tx_full_q ? RAM_W'(tx_i_q >> LD) : tx_ptr_q;
  assign txb_wdata = rs_data;

  logic        rx_beat;
  logic [11:0] rx_n;

  assign eth_rx_ready = !rx_full_q;
  assign rx_beat      = eth_rx_valid && eth_rx_ready;
  assign rx_n         = rx_n_q + 12'(eth_rx_bytes);
  assign busy         = tx_full_q || rx_beat;

  assign rxb_we    = (DATA_W/32)'(rx_beat && !rx_long_q && rx_n <= 12'(FRAME_MAX)) <<
                     rx_ptr_q[LD-1:0];
  assign rxb_re    = fetch;
  assign rxb_addr  = rx_full_q ? src_q : RAM_W'(rx_ptr_q >> LD);
  assign rxb_wdata = eth_rx_data;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      state_q   <= N_IDLE;
      issued_q  <= 1'b0;
      out_v_q   <= 1'b0;
      tx_full_q <= 1'b0;
      tx_v_q    <= 1'b0;
      rx_full_q <= 1'b0;
      rx_long_q <= 1'b0;
      rx_n_q    <= '0;
      rx_ptr_q  <= DW_W'(HDR_DWS);
    end else begin
      if (op_valid && op_ready) begin
        issued_q   <= 1'b1;
        tx_ptr_q   <= '0;
        src_q      <= '0;
        src_left_q <= (RAM_W+1)'((op_len + 32'(DATA_W / 8 - 1)) >> $clog2(DATA_W / 8));
      end
      if (op_done) issued_q <= 1'b0;
      if (txb_we) tx_ptr_q <= tx_ptr_q + 1'b1;
      if (fetch) begin
        first_q    <= src_q == '0;
        src_q      <= src_q + 1'b1;
        src_left_q <= src_left_q - 1'b1;
        out_v_q    <= 1'b1;
      end else if (ws_ready) begin
        out_v_q <= 1'b0;
      end

      tx_v_q <= tx_send;
      if (tx_send) begin
        tx_sel_q <= tx_i_q;
        tx_i_q   <= tx_i_q + 1'b1;
      end
      if (eth_tx_valid && eth_tx_last) tx_full_q <= 1'b0;

      if (rx_beat) begin
        if (rxb_we != '0) rx_ptr_q <= rx_ptr_q + 1'b1;
        if (rx_n > 12'(FRAME_MAX)) rx_long_q <= 1'b1;
        rx_n_q <= rx_n;
        if (eth_rx_last) begin
          rx_full_q <= !rx_long_q && rx_n >= 12'(ETH_HLEN) && rx_n <= 12'(FRAME_MAX);
          rx_len_q  <= rx_n[10:0];
          rx_long_q <= 1'b0;
          rx_n_q    <= '0;
          rx_ptr_q  <= DW_W'(HDR_DWS);
        end
      end

      case (state_q)
        N_IDLE: begin
          out_v_q <= 1'b0;
          if (chain) begin
            if (chain_queue == 16'(TXQ)) begin
              tx_len_q <= tx_len[10:0];
              state_q  <= tx_ok ? N_TX : N_FIN;
            end else if (!rx_fits) begin
              rx_full_q <= 1'b0;
              state_q   <= N_FIN;
            end else begin
              state_q <= N_RX;
            end
          end
        end

        N_TX: begin
          if (op_done) begin
            if (!op_err) begin
              tx_full_q <= 1'b1;
              tx_i_q    <= '0;
            end
            state_q <= N_FIN;
          end
        end

        N_RX: begin
          if (op_done) begin
            rx_full_q <= 1'b0;
            state_q   <= N_FIN;
          end
        end

        N_FIN: if (op_ready) state_q <= N_IDLE;
      endcase

      if (!chain && state_q != N_IDLE) begin
        state_q  <= N_IDLE;
        issued_q <= 1'b0;
      end
      if (dev_reset) rx_full_q <= 1'b0;
    end
  end

endmodule
