// MSI-X table and PBA in the BAR0 page at CFG.msix_offset. req sets the
// vector's pending bit; the lowest unmasked pending vector goes out on msg_*
// and clears when taken. While MSI-X is disabled, requests are dropped.
module pcie_msix
  import pcie_ep_pkg::*;
#(
    parameter ep_cfg_t CFG
) (
    input  logic        clk,
    input  logic        rst_n,

    input  logic        en,
    input  logic        fn_mask,

    input  logic        acc_we,
    input  logic [9:0]  acc_dw,
    input  logic [3:0]  acc_be,
    input  logic [31:0] acc_wdata,
    output logic [31:0] acc_rdata,

    input  logic        req,
    input  logic [4:0]  vector,

    output logic        msg_valid,
    input  logic        msg_ready,
    output logic [63:2] msg_addr,
    output logic [31:0] msg_data
);

  localparam int N = CFG.msix_vectors == 6'd0 ? 1 : int'(CFG.msix_vectors);

  logic [63:2]  addr_q[N];
  logic [31:0]  data_q[N];
  logic [N-1:0] mask_q, pending_q, ready, sel;

  logic         pba;
  logic [6:0]   entry;
  logic [1:0]   word;

  assign pba   = acc_dw[9];
  assign entry = acc_dw[8:2];
  assign word  = acc_dw[1:0];

  always_comb begin
    acc_rdata = '0;
    if (pba && acc_dw[8:0] == '0) acc_rdata = 32'(pending_q);
    for (int i = 0; i < N; i++) begin
      if (!pba && int'(entry) == i) begin
        case (word)
          2'd0: acc_rdata = {addr_q[i][31:2], 2'b00};
          2'd1: acc_rdata = addr_q[i][63:32];
          2'd2: acc_rdata = data_q[i];
          2'd3: acc_rdata = {31'h0, mask_q[i]};
        endcase
      end
    end
  end

  assign ready = pending_q & ~mask_q;
  assign sel   = ready & -ready;  // lowest set bit

  always_comb begin
    msg_addr = '0;
    msg_data = '0;
    for (int i = 0; i < N; i++) begin
      if (sel[i]) begin
        msg_addr = addr_q[i];
        msg_data = data_q[i];
      end
    end
  end

  assign msg_valid = en && !fn_mask && |ready;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      for (int i = 0; i < N; i++) begin
        addr_q[i] <= '0;
        data_q[i] <= '0;
      end
      mask_q    <= '1;
      pending_q <= '0;
    end else begin
      for (int i = 0; i < N; i++) begin
        if (acc_we && !pba && int'(entry) == i) begin
          case (word)
            2'd0: addr_q[i][31:2]  <= 30'(wr_merge({addr_q[i][31:2], 2'b00}, acc_wdata, acc_be, '1) >> 2);
            2'd1: addr_q[i][63:32] <= wr_merge(addr_q[i][63:32], acc_wdata, acc_be, '1);
            2'd2: data_q[i]        <= wr_merge(data_q[i], acc_wdata, acc_be, '1);
            2'd3: if (acc_be[0]) mask_q[i] <= acc_wdata[0];
          endcase
        end
        if (!en) pending_q[i] <= 1'b0;
        else if (req && int'(vector) == i) pending_q[i] <= 1'b1;
        else if (msg_valid && msg_ready && sel[i]) pending_q[i] <= 1'b0;
      end
    end
  end

endmodule
