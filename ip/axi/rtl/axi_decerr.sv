// An AXI4 slave with nothing behind it: every burst gets DECERR, a write
// once its last beat is taken, a read on each of its beats, with its ID.
module axi_decerr #(
    parameter int ADDR_W = 12,
    parameter int DATA_W = 512
) (
    input  logic                clk,
    input  logic                rst_n,

    input  logic                s_axi_awvalid,
    output logic                s_axi_awready,
    input  logic [15:0]         s_axi_awid,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [ADDR_W-1:0]   s_axi_awaddr,
    input  logic [7:0]          s_axi_awlen,
    input  logic [2:0]          s_axi_awsize,
    input  logic [1:0]          s_axi_awburst,
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic                s_axi_wvalid,
    output logic                s_axi_wready,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [DATA_W-1:0]   s_axi_wdata,
    input  logic [DATA_W/8-1:0] s_axi_wstrb,
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic                s_axi_wlast,
    output logic                s_axi_bvalid,
    input  logic                s_axi_bready,
    output logic [15:0]         s_axi_bid,
    output logic [1:0]          s_axi_bresp,
    input  logic                s_axi_arvalid,
    output logic                s_axi_arready,
    input  logic [15:0]         s_axi_arid,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [ADDR_W-1:0]   s_axi_araddr,
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic [7:0]          s_axi_arlen,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [2:0]          s_axi_arsize,
    input  logic [1:0]          s_axi_arburst,
    /* verilator lint_on UNUSEDSIGNAL */
    output logic                s_axi_rvalid,
    input  logic                s_axi_rready,
    output logic [15:0]         s_axi_rid,
    output logic [DATA_W-1:0]   s_axi_rdata,
    output logic [1:0]          s_axi_rresp,
    output logic                s_axi_rlast
);

  localparam logic [1:0] DECERR = 2'b11;

  typedef enum logic [1:0] {E_IDLE, E_W, E_B, E_R} state_t;
  state_t      state_q;
  logic [7:0]  left_q;
  logic [15:0] id_q;

  assign s_axi_awready = state_q == E_IDLE;
  assign s_axi_arready = state_q == E_IDLE && !s_axi_awvalid;
  assign s_axi_wready  = state_q == E_W;
  assign s_axi_bvalid  = state_q == E_B;
  assign s_axi_bid     = id_q;
  assign s_axi_bresp   = DECERR;
  assign s_axi_rvalid  = state_q == E_R;
  assign s_axi_rid     = id_q;
  assign s_axi_rdata   = '0;
  assign s_axi_rresp   = DECERR;
  assign s_axi_rlast   = left_q == 8'd0;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      state_q <= E_IDLE;
    end else begin
      case (state_q)
        E_IDLE: begin
          if (s_axi_awvalid) begin
            id_q    <= s_axi_awid;
            state_q <= E_W;
          end else if (s_axi_arvalid) begin
            id_q    <= s_axi_arid;
            left_q  <= s_axi_arlen;
            state_q <= E_R;
          end
        end
        E_W: if (s_axi_wvalid && s_axi_wlast) state_q <= E_B;
        E_B: if (s_axi_bready) state_q <= E_IDLE;
        E_R: begin
          if (s_axi_rready) begin
            left_q <= left_q - 8'd1;
            if (s_axi_rlast) state_q <= E_IDLE;
          end
        end
        default: state_q <= E_IDLE;
      endcase
    end
  end

endmodule
