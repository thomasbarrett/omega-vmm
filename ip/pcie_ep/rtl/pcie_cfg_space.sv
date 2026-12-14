// Type 0 configuration space. A virtio_pci_cfg_cap at CFG.window_dw is a
// window into BAR0 (virtio 1.4, 4.1.4.9): win_be holds the lanes of the DW at
// win_addr its bar, offset and length select, none unless they make a 1, 2 or
// 4-byte access to BAR0 within one DW; pcie_ep makes the access when
// pci_cfg_data is read or written, and win_load stores what it read.
module pcie_cfg_space
  import pcie_ep_pkg::*;
#(
    parameter ep_cfg_t CFG
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic [9:0]  addr,
    input  logic        we,
    input  logic [3:0]  be,
    input  logic [31:0] wdata,
    output logic [31:0] rdata,

    output logic        mem_en,
    output logic        bus_master,
    output logic [31:0] bar0,
    output logic        msix_en,
    output logic        msix_mask,

    output logic [31:0] win_addr,
    output logic [3:0]  win_be,
    output logic [31:0] win_data,
    input  logic        win_load,
    input  logic [31:0] win_ldata
);

  localparam logic [31:0] COMMAND_RW   = 32'h0000_0546;  // mem, bus master, parity, SERR#, INTx disable
  localparam logic [31:0] BAR0_RW      = ~((32'd1 << CFG.bar0_size_log2) - 32'd1);
  localparam logic [31:0] DEVCTL_RW    = 32'h0000_79ff;  // not phantom functions, aux power, FLR
  localparam logic [31:0] LINKCTL_RW   = 32'h0000_00cb;  // ASPM, RCB, common clock, ext sync
  localparam logic [31:0] MSIXCTL_RW   = 32'hc000_0000;  // MSI-X Enable, Function Mask

  localparam bit HAS_MSIX = CFG.msix_vectors != 6'd0;
  localparam bit HAS_CAPS = CFG.caps[0] != '0;
  localparam logic [7:0] CAPS_NEXT = HAS_CAPS ? 8'(CAPS_DW * 4) : 8'h00;
  localparam bit HAS_WIN = CFG.window_dw != '0;
  localparam logic [9:0] R_WIN_BAR  = 10'(CFG.window_dw) + 10'd1;
  localparam logic [9:0] R_WIN_OFF  = 10'(CFG.window_dw) + 10'd2;
  localparam logic [9:0] R_WIN_LEN  = 10'(CFG.window_dw) + 10'd3;
  localparam logic [9:0] R_WIN_DATA = 10'(CFG.window_dw) + 10'd4;

  localparam logic [9:0] R_ID = 10'd0, R_CMD = 10'd1, R_CLASS = 10'd2, R_HDR = 10'd3,
                         R_BAR0 = 10'd4, R_SUBSYS = 10'd11, R_CAPPTR = 10'd13, R_INT = 10'd15;
  localparam logic [9:0] R_PCIE     = 10'h10;
  localparam logic [9:0] R_DEVCAP   = 10'h11;
  localparam logic [9:0] R_DEVCTL   = 10'h12;
  localparam logic [9:0] R_LINKCAP  = 10'h13;
  localparam logic [9:0] R_LINKCTL  = 10'h14;
  localparam logic [9:0] R_LINKCAP2 = 10'h1b;
  localparam logic [9:0] R_LINKCTL2 = 10'h1c;
  localparam logic [9:0] R_MSIX     = 10'h20;
  localparam logic [9:0] R_MSIX_TBL = 10'h21;
  localparam logic [9:0] R_MSIX_PBA = 10'h22;

  logic [9:0] caps_dw;
  assign caps_dw = addr - 10'(CAPS_DW);

  logic [31:0] command_q, bar0_q;
  logic [31:0] devctl_q, linkctl_q, msixctl_q;
  logic [7:0]  cacheline_q, intline_q;
  logic [7:0]  win_bar_q;
  logic [31:0] win_off_q, win_len_q, win_data_q;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      command_q   <= '0;
      cacheline_q <= '0;
      bar0_q      <= '0;
      intline_q   <= '0;
      devctl_q    <= 32'h0000_2810;  // MRRS 512B, no snoop, relaxed ordering
      linkctl_q   <= '0;
      msixctl_q   <= '0;
    end else if (we) begin
      case (addr)
        R_CMD:      command_q   <= wr_merge(command_q, wdata, be, COMMAND_RW);
        R_HDR:      if (be[0]) cacheline_q <= wdata[7:0];
        R_BAR0:     bar0_q      <= wr_merge(bar0_q, wdata, be, BAR0_RW);
        R_INT:      if (be[0]) intline_q   <= wdata[7:0];
        R_DEVCTL:   devctl_q    <= wr_merge(devctl_q, wdata, be, DEVCTL_RW);
        R_LINKCTL:  linkctl_q   <= wr_merge(linkctl_q, wdata, be, LINKCTL_RW);
        R_MSIX:     if (HAS_MSIX) msixctl_q <= wr_merge(msixctl_q, wdata, be, MSIXCTL_RW);
        default: ;
      endcase
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n || !HAS_WIN) begin
      win_bar_q  <= '0;
      win_off_q  <= '0;
      win_len_q  <= '0;
      win_data_q <= '0;
    end else if (win_load) begin
      win_data_q <= win_ldata;
    end else if (we) begin
      if (addr == R_WIN_BAR && be[0]) win_bar_q <= wdata[7:0];
      if (addr == R_WIN_OFF)  win_off_q  <= wr_merge(win_off_q, wdata, be, '1);
      if (addr == R_WIN_LEN)  win_len_q  <= wr_merge(win_len_q, wdata, be, '1);
      if (addr == R_WIN_DATA) win_data_q <= wr_merge(win_data_q, wdata, be, '1);
    end
  end

  always_comb begin
    case (win_len_q)
      32'd1:   win_be = 4'b0001 << win_off_q[1:0];
      32'd2:   win_be = win_off_q[0] ? 4'b0000 : 4'b0011 << win_off_q[1:0];
      32'd4:   win_be = win_off_q[1:0] != 2'd0 ? 4'b0000 : 4'b1111;
      default: win_be = 4'b0000;
    endcase
    if (win_bar_q != 8'd0) win_be = 4'b0000;
  end

  assign win_addr = win_off_q;
  assign win_data = win_data_q;

  always_comb begin
    case (addr)
      R_ID:       rdata = {CFG.device_id, CFG.vendor_id};
      R_CMD:      rdata = 32'h0010_0000 | command_q;   // status: Capabilities List
      R_CLASS:    rdata = {CFG.class_code, CFG.revision};
      R_HDR:      rdata = {24'h0, cacheline_q};        // header type 0, single function
      R_BAR0:     rdata = bar0_q;                      // [3:0] = 0: 32-bit memory BAR
      R_SUBSYS:   rdata = {CFG.subsys_id, CFG.subsys_vendor_id};
      R_CAPPTR:   rdata = 32'h0000_0040;
      R_INT:      rdata = {24'h0, intline_q};          // interrupt pin 0: none
      R_PCIE:     rdata = {16'h0002, HAS_MSIX ? 8'h80 : CAPS_NEXT, 8'h10};  // v2 Endpoint
      R_DEVCAP:   rdata = 32'h0000_8000;               // role-based error reporting, MPS 128B
      R_DEVCTL:   rdata = devctl_q;                    // device status: all clear
      R_LINKCAP:  rdata = 32'h0000_0011;               // x1, 2.5 GT/s
      R_LINKCTL:  rdata = 32'h0011_0000 | linkctl_q;   // link status: x1 at 2.5 GT/s
      R_LINKCAP2: rdata = 32'h0000_0002;               // supported speeds: 2.5 GT/s
      R_LINKCTL2: rdata = 32'h0000_0001;               // target link speed: 2.5 GT/s
      R_MSIX:     rdata = HAS_MSIX ? {5'h0, 11'(CFG.msix_vectors - 6'd1), CAPS_NEXT, 8'h11} | msixctl_q : '0;
      R_MSIX_TBL: rdata = HAS_MSIX ? CFG.msix_offset : '0;                       // BIR 0
      R_MSIX_PBA: rdata = HAS_MSIX ? CFG.msix_offset + 32'(MSIX_PBA) : '0;
      default:    rdata = caps_dw < 10'(CAPS_DWS) ? CFG.caps[caps_dw[$clog2(CAPS_DWS)-1:0]] : '0;
    endcase
    if (HAS_WIN) begin
      case (addr)
        R_WIN_BAR:  rdata = rdata | {24'h0, win_bar_q};
        R_WIN_OFF:  rdata = win_off_q;
        R_WIN_LEN:  rdata = win_len_q;
        R_WIN_DATA: rdata = win_data_q;
        default: ;
      endcase
    end
  end

  assign mem_en     = command_q[1];
  assign bus_master = command_q[2];
  assign bar0       = bar0_q;
  assign msix_en    = msixctl_q[31];
  assign msix_mask  = msixctl_q[30];

endmodule
