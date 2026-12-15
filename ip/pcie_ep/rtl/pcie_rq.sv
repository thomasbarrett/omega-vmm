// The functions' own requests: MSI-X messages first, then header-only TLPs
// that pcie_atc builds, then MRd and MWr for the app. MSI-X messages and the
// app's requests carry the Requester ID of the function that makes them,
// msg_fn or rq_fn on bus.
//
// An app request is 1 to 32 DWs from DW address rq_addr, within one 4 KiB
// page, at a translated address if rq_translated; write data follows on
// wd_* once rq_* is taken. A write's rq_first_be and rq_last_be enable
// bytes of its first and last DW (the latter unused for one DW); reads are
// of whole DWs. One read is outstanding at a time, with tag 0, from
// function rd_fn. Without the function's Bus Master Enable nothing is sent:
// writes and messages are dropped, and a read ends at once in rd_abort.
// hd_* go out whatever the Bus Master Enables, hd_last the index of their
// last DW.
module pcie_rq
  import pcie_ep_pkg::*;
(
    input  logic        clk,
    input  logic        rst_n,
    input  logic [7:0]         bus,
    input  logic [MAX_FNS-1:0] bus_master,

    input  logic        rq_valid,
    output logic        rq_ready,
    input  fn_t         rq_fn,
    input  logic        rq_we,
    input  logic [63:2] rq_addr,
    input  logic [5:0]  rq_len,
    input  logic [3:0]  rq_first_be,
    input  logic [3:0]  rq_last_be,
    input  logic        rq_translated,

    input  logic             hd_valid,
    output logic             hd_ready,
    input  logic [3:0][31:0] hd,
    input  logic [1:0]       hd_last,

    input  logic        wd_valid,
    output logic        wd_ready,
    input  logic [31:0] wd_data,

    input  logic        msg_valid,
    output logic        msg_ready,
    input  fn_t         msg_fn,
    input  logic [63:2] msg_addr,
    input  logic [31:0] msg_data,

    output logic        rd_pending,
    output fn_t         rd_fn,
    input  logic        rd_done,
    output logic        rd_abort,

    output logic        tx_valid,
    output logic        tx_sop,
    output logic        tx_eop,
    output logic [31:0] tx_data,
    input  logic        tx_ready,

    output logic        busy
);

  typedef enum logic [1:0] {Q_IDLE, Q_HDR, Q_DATA, Q_DROP} state_t;
  state_t state_q;

  logic [31:0] hdr_q[4];
  logic [1:0]  idx_q, hdr_last_q;
  logic [5:0]  left_q;
  logic        msg_q;
  logic [31:0] msg_data_q;
  logic        rd_pending_q, rd_abort_q;

  fn_t         fn_q;
  logic        take_msg, take_hd, take_rq, we, is64;
  fn_t         fn;
  logic [63:2] addr;
  logic [5:0]  len;
  logic [3:0]  first_be, last_be;

  assign msg_ready = state_q == Q_IDLE && msg_valid;
  assign hd_ready  = state_q == Q_IDLE && !msg_valid;
  assign rq_ready  = state_q == Q_IDLE && !msg_valid && !hd_valid && (rq_we || !rd_pending_q);
  assign take_msg  = msg_valid && msg_ready;
  assign take_hd   = hd_valid && hd_ready;
  assign take_rq   = rq_valid && rq_ready;
  assign we        = take_msg || rq_we;
  assign fn        = take_msg ? msg_fn : rq_fn;
  assign addr      = take_msg ? msg_addr : rq_addr;
  assign len       = take_msg ? 6'd1 : rq_len;
  assign is64      = addr[63:32] != '0;
  assign first_be  = take_rq && rq_we ? rq_first_be : 4'hf;
  assign last_be   = len == 6'd1 ? 4'h0 : take_rq && rq_we ? rq_last_be : 4'hf;

  logic data_beat;

  assign data_beat = state_q == Q_DATA && tx_valid && tx_ready;
  assign wd_ready  = (state_q == Q_DATA && !msg_q && tx_ready) || state_q == Q_DROP;

  always_comb begin
    tx_valid = 1'b0;
    tx_sop   = 1'b0;
    tx_eop   = 1'b0;
    tx_data  = '0;
    case (state_q)
      Q_HDR: begin
        tx_valid = 1'b1;
        tx_sop   = idx_q == 2'd0;
        tx_eop   = idx_q == hdr_last_q && left_q == '0;
        tx_data  = hdr_q[idx_q];
      end
      Q_DATA: begin
        tx_valid = msg_q || wd_valid;
        tx_eop   = left_q == 6'd1;
        tx_data  = bswap32(msg_q ? msg_data_q : wd_data);
      end
      default: ;
    endcase
  end

  assign rd_pending = rd_pending_q;
  assign rd_fn      = fn_q;
  assign rd_abort   = rd_abort_q;
  assign busy       = state_q != Q_IDLE || rd_pending_q || rd_abort_q;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      state_q      <= Q_IDLE;
      rd_pending_q <= 1'b0;
      rd_abort_q   <= 1'b0;
    end else begin
      rd_abort_q <= 1'b0;
      if (rd_done) rd_pending_q <= 1'b0;

      case (state_q)
        Q_IDLE: begin
          if (take_hd) begin
            hdr_q      <= '{hd[0], hd[1], hd[2], hd[3]};
            hdr_last_q <= hd_last;
            left_q     <= '0;
            idx_q      <= '0;
            state_q    <= Q_HDR;
          end else if ((take_msg || take_rq) && bus_master[fn]) begin
            hdr_q[0]   <= {1'b0, we, is64, TYPE_MEM, 12'h0,
                           take_rq && rq_translated ? AT_TRANSLATED : 2'b00, 4'h0, len};
            hdr_q[1]   <= {bus, 5'h0, fn, 8'h00, last_be, first_be};
            hdr_q[2]   <= is64 ? addr[63:32] : {addr[31:2], 2'b00};
            hdr_q[3]   <= {addr[31:2], 2'b00};
            hdr_last_q <= is64 ? 2'd3 : 2'd2;
            left_q     <= we ? len : '0;
            idx_q      <= '0;
            msg_q      <= take_msg;
            msg_data_q <= msg_data;
            if (!we) begin
              rd_pending_q <= 1'b1;
              fn_q         <= fn;
            end
            state_q    <= Q_HDR;
          end else if (take_rq) begin
            if (rq_we) begin
              left_q  <= rq_len;
              state_q <= Q_DROP;
            end else begin
              rd_abort_q <= 1'b1;
            end
          end
        end

        Q_HDR: begin
          if (tx_ready) begin
            idx_q <= idx_q + 2'd1;
            if (idx_q == hdr_last_q) state_q <= left_q == '0 ? Q_IDLE : Q_DATA;
          end
        end

        Q_DATA: begin
          if (data_beat) begin
            left_q <= left_q - 6'd1;
            if (left_q == 6'd1) state_q <= Q_IDLE;
          end
        end

        Q_DROP: begin
          if (wd_valid) begin
            left_q <= left_q - 6'd1;
            if (left_q == 6'd1) state_q <= Q_IDLE;
          end
        end
      endcase
    end
  end

endmodule
