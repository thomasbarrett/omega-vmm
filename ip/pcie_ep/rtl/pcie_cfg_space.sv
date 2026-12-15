// Type 0 configuration space of the PF and its VFs; fn selects the function
// addr and we reach, one that fn_present says is there.
//
// A VF has the PF's identity and capabilities, but its own Bus Master
// Enable, MSI-X control, ATS Enable and FLR; its memory decoding is the PF's
// VF MSE, and its Smallest Translation Unit the PF's.
// fn_active drops for a VF that is not enabled, and for the cycle after an
// FLR, which resets it.
//
// A virtio_pci_cfg_cap at CFG.window_dw, in the PF only, is a window into
// BAR0 (virtio 1.4, 4.1.4.9): win_be holds the lanes of the DW at win_addr
// its bar, offset and length select, none unless they make a 1, 2 or 4-byte
// access to BAR0 within one DW; pcie_ep makes the access when pci_cfg_data is
// read or written, and win_load stores what it read.
module pcie_cfg_space
  import pcie_ep_pkg::*;
#(
    parameter ep_cfg_t CFG
) (
    input  logic        clk,
    input  logic        rst_n,
    input  fn_t         fn,
    input  logic [9:0]  addr,
    input  logic        we,
    input  logic [3:0]  be,
    input  logic [31:0] wdata,
    output logic [31:0] rdata,

    output logic               mem_en,
    output logic [31:0]        bar0,
    output logic [63:0]        bar2,
    output logic [MAX_FNS-1:0] fn_present,
    output logic [MAX_FNS-1:0] fn_active,
    output logic [MAX_FNS-1:0] bus_master,
    output logic [MAX_FNS-1:0] msix_en,
    output logic [MAX_FNS-1:0] msix_mask,
    output logic [MAX_FNS-1:0] ats_en,
    input  logic [MAX_FNS-1:0][5:0] msix_vectors,
    output logic               vf_mse,
    output logic [31:0]        vf_bar0,
    output fn_t                num_vfs,

    output logic [31:0] win_addr,
    output logic [3:0]  win_be,
    output logic [31:0] win_data,
    input  logic        win_load,
    input  logic [31:0] win_ldata
);

  localparam logic [31:0] COMMAND_RW    = 32'h0000_0546;  // mem, bus master, parity, SERR#, INTx disable
  localparam logic [31:0] BAR0_RW       = ~((32'd1 << CFG.bar0_size_log2) - 32'd1);
  localparam bit          HAS_BAR2      = CFG.bar2_size_log2 != '0;
  localparam logic [63:0] BAR2_RW       = HAS_BAR2 ? ~((64'd1 << CFG.bar2_size_log2) - 64'd1) : '0;
  localparam logic [31:0] DEVCTL_RW     = 32'h0000_79ff;  // not phantom functions, aux power, FLR
  localparam logic [31:0] LINKCTL_RW    = 32'h0000_00cb;  // ASPM, RCB, common clock, ext sync
  localparam logic [31:0] SRIOV_CTL_RW  = 32'h0000_0019;  // VF Enable, VF MSE, ARI Capable Hierarchy

  localparam bit HAS_MSIX  = CFG.msix_vectors != 6'd0;
  localparam bit HAS_CAPS  = CFG.caps[0] != '0;
  localparam bit HAS_SRIOV = CFG.total_vfs != '0;
  localparam bit HAS_ATS   = CFG.ats;
  localparam logic [9:0] ATS_DW = HAS_SRIOV ? ATS_SRIOV_DW : ARI_DW;
  localparam logic [11:0] ATS_NEXT = HAS_ATS ? {ATS_DW, 2'b00} : 12'h000;
  localparam int NF        = 1 + int'(CFG.total_vfs);
  localparam logic [7:0] CAPS_NEXT = HAS_CAPS ? 8'(CAPS_DW * 4) : 8'h00;
  localparam bit HAS_WIN = CFG.window_dw != '0;
  localparam logic [9:0] R_WIN_BAR  = 10'(CFG.window_dw) + 10'd1;
  localparam logic [9:0] R_WIN_OFF  = 10'(CFG.window_dw) + 10'd2;
  localparam logic [9:0] R_WIN_LEN  = 10'(CFG.window_dw) + 10'd3;
  localparam logic [9:0] R_WIN_DATA = 10'(CFG.window_dw) + 10'd4;

  localparam logic [9:0] R_ID = 10'd0, R_CMD = 10'd1, R_CLASS = 10'd2, R_HDR = 10'd3,
                         R_BAR0 = 10'd4, R_BAR2 = 10'd6, R_BAR3 = 10'd7, R_SUBSYS = 10'd11,
                         R_CAPPTR = 10'd13, R_INT = 10'd15;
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
  localparam logic [9:0] R_ARI_CAP  = ARI_DW + 10'd1;
  localparam logic [9:0] R_SRIOV_CTL   = SRIOV_DW + 10'd2;
  localparam logic [9:0] R_SRIOV_VFS   = SRIOV_DW + 10'd3;
  localparam logic [9:0] R_SRIOV_NUM   = SRIOV_DW + 10'd4;
  localparam logic [9:0] R_SRIOV_ROUTE = SRIOV_DW + 10'd5;
  localparam logic [9:0] R_SRIOV_DEV   = SRIOV_DW + 10'd6;
  localparam logic [9:0] R_SRIOV_PAGES = SRIOV_DW + 10'd7;
  localparam logic [9:0] R_SRIOV_PAGE  = SRIOV_DW + 10'd8;
  localparam logic [9:0] R_SRIOV_BAR0  = SRIOV_DW + 10'd9;
  localparam logic [9:0] R_ATS_CAP     = ATS_DW + 10'd1;

  logic [9:0] caps_dw;
  assign caps_dw = addr - 10'(CAPS_DW);

  logic        pf, pf_we;
  logic [31:0] command_q, bar0_q;
  logic [63:0] bar2_q;
  logic [31:0] devctl_q, linkctl_q;
  logic [7:0]  cacheline_q, intline_q;
  logic [7:0]  win_bar_q;
  logic [31:0] win_off_q, win_len_q, win_data_q;
  logic [31:0] sriov_ctl_q, num_vfs_q, page_q, vf_bar0_q;
  logic [4:0]  stu_q;
  logic [MAX_FNS-1:0] bme_q, msix_en_q, msix_mask_q, ats_en_q, flr_q;

  assign pf    = fn == '0;
  assign pf_we = we && pf;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      command_q   <= '0;
      cacheline_q <= '0;
      bar0_q      <= '0;
      bar2_q      <= '0;
      intline_q   <= '0;
      devctl_q    <= 32'h0000_2810;  // MRRS 512B, no snoop, relaxed ordering
      linkctl_q   <= '0;
      sriov_ctl_q <= '0;
      num_vfs_q   <= '0;
      page_q      <= 32'd1;
      vf_bar0_q   <= '0;
      stu_q       <= '0;
    end else if (pf_we) begin
      case (addr)
        R_CMD:      command_q   <= wr_merge(command_q, wdata, be, COMMAND_RW);
        R_HDR:      if (be[0]) cacheline_q <= wdata[7:0];
        R_BAR0:     bar0_q      <= wr_merge(bar0_q, wdata, be, BAR0_RW);
        R_BAR2:     bar2_q[31:0]  <= wr_merge(bar2_q[31:0], wdata, be, BAR2_RW[31:0]);
        R_BAR3:     bar2_q[63:32] <= wr_merge(bar2_q[63:32], wdata, be, BAR2_RW[63:32]);
        R_INT:      if (be[0]) intline_q   <= wdata[7:0];
        R_DEVCTL:   devctl_q    <= wr_merge(devctl_q, wdata, be, DEVCTL_RW);
        R_LINKCTL:  linkctl_q   <= wr_merge(linkctl_q, wdata, be, LINKCTL_RW);
        default: begin
          if (HAS_ATS && addr == R_ATS_CAP && be[2]) stu_q <= wdata[20:16];
          if (HAS_SRIOV) begin
            case (addr)
              R_SRIOV_CTL:  sriov_ctl_q <= wr_merge(sriov_ctl_q, wdata, be, SRIOV_CTL_RW);
              R_SRIOV_NUM:  num_vfs_q   <= wr_merge(num_vfs_q, wdata, be, 32'hffff);
              R_SRIOV_PAGE: page_q      <= wr_merge(page_q, wdata, be, 32'h1);
              R_SRIOV_BAR0: vf_bar0_q   <= wr_merge(vf_bar0_q, wdata, be, BAR0_RW);
              default: ;
            endcase
          end
        end
      endcase
    end
  end

  logic vf_en;
  assign vf_en   = HAS_SRIOV && sriov_ctl_q[0];
  assign num_vfs = !vf_en ? '0 : num_vfs_q > 32'(CFG.total_vfs) ? CFG.total_vfs : fn_t'(num_vfs_q);

  for (genvar i = 0; i < MAX_FNS; i++) begin : g_fn
    assign fn_present[i] = i == 0 || (i < NF && fn_t'(i) <= num_vfs);
    assign fn_active[i]  = fn_present[i] && !flr_q[i];

    logic fn_we;
    assign fn_we = we && fn == fn_t'(i) && i < NF;

    always_ff @(posedge clk) begin
      if (!rst_n || !fn_active[i]) begin
        bme_q[i]       <= 1'b0;
        msix_en_q[i]   <= 1'b0;
        msix_mask_q[i] <= 1'b0;
        ats_en_q[i]    <= 1'b0;
        flr_q[i]       <= 1'b0;
      end else if (fn_we) begin
        if (addr == R_CMD && be[0] && i != 0) bme_q[i] <= wdata[2];
        if (addr == R_MSIX && be[3] && HAS_MSIX) {msix_en_q[i], msix_mask_q[i]} <= wdata[31:30];
        if (addr == R_ATS_CAP && be[3] && HAS_ATS) ats_en_q[i] <= wdata[31];
        if (addr == R_DEVCTL && be[1] && i != 0) flr_q[i] <= wdata[15];
      end
    end

    assign bus_master[i] = i == 0 ? command_q[2] : bme_q[i];
  end

  always_ff @(posedge clk) begin
    if (!rst_n || !HAS_WIN) begin
      win_bar_q  <= '0;
      win_off_q  <= '0;
      win_len_q  <= '0;
      win_data_q <= '0;
    end else if (win_load) begin
      win_data_q <= win_ldata;
    end else if (pf_we) begin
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
    if (win_bar_q != 8'd0 || !pf) win_be = 4'b0000;
  end

  assign win_addr = win_off_q;
  assign win_data = win_data_q;

  logic [31:0] msixctl;
  assign msixctl = {msix_en_q[fn], msix_mask_q[fn], 30'h0};

  always_comb begin
    case (addr)
      R_ID:       rdata = {CFG.device_id, CFG.vendor_id};
      R_CMD:      rdata = 32'h0010_0000 | command_q;   // status: Capabilities List
      R_CLASS:    rdata = {CFG.class_code, CFG.revision};
      R_HDR:      rdata = {24'h0, cacheline_q};        // header type 0, single function
      R_BAR0:     rdata = bar0_q;                      // [3:0] = 0: 32-bit memory BAR
      R_BAR2:     rdata = HAS_BAR2 ? bar2_q[31:0] | 32'hc : '0;  // 64-bit, prefetchable
      R_BAR3:     rdata = bar2_q[63:32];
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
      R_MSIX:     rdata = HAS_MSIX ? {5'h0, 11'(msix_vectors[fn] - 6'd1), CAPS_NEXT, 8'h11} | msixctl : '0;
      R_MSIX_TBL: rdata = HAS_MSIX ? CFG.msix_offset : '0;                       // BIR 0
      R_MSIX_PBA: rdata = HAS_MSIX ? CFG.msix_offset + 32'(MSIX_PBA) : '0;
      default:    rdata = caps_dw < 10'(CAPS_DWS) ? CFG.caps[caps_dw[$clog2(CAPS_DWS)-1:0]] : '0;
    endcase
    if (HAS_WIN && pf) begin
      case (addr)
        R_WIN_BAR:  rdata = rdata | {24'h0, win_bar_q};
        R_WIN_OFF:  rdata = win_off_q;
        R_WIN_LEN:  rdata = win_len_q;
        R_WIN_DATA: rdata = win_data_q;
        default: ;
      endcase
    end
    if (HAS_SRIOV) begin
      case (addr)
        ARI_DW:        rdata = {pf ? {SRIOV_DW, 2'b00} : ATS_NEXT, 4'h1, 16'h000e};
        R_ARI_CAP:     rdata = '0;  // no next function
        SRIOV_DW:      rdata = pf ? {ATS_NEXT, 4'h1, 16'h0010} : '0;
        R_SRIOV_CTL:   rdata = pf ? sriov_ctl_q : '0;
        R_SRIOV_VFS:   rdata = pf ? {2{16'(CFG.total_vfs)}} : '0;  // Total and Initial VFs
        R_SRIOV_NUM:   rdata = pf ? num_vfs_q : '0;
        R_SRIOV_ROUTE: rdata = pf ? 32'h0001_0001 : '0;            // VF Stride and First VF Offset
        R_SRIOV_DEV:   rdata = pf ? {CFG.vf_device_id, 16'h0} : '0;
        R_SRIOV_PAGES: rdata = pf ? 32'd1 : '0;                    // 4 KiB
        R_SRIOV_PAGE:  rdata = pf ? page_q : '0;
        R_SRIOV_BAR0:  rdata = pf ? vf_bar0_q : '0;
        default: ;
      endcase
    end
    if (HAS_ATS) begin
      case (addr)
        ATS_DW:    rdata = {12'h000, 4'h1, 16'h000f};
        // Page Aligned Request; no invalidate flow control
        R_ATS_CAP: rdata = {ats_en_q[fn], 10'h0, pf ? stu_q : 5'h0, 16'h0020};
        default: ;
      endcase
    end
    if (!pf) begin
      case (addr)
        R_ID:     rdata = '1;
        R_CMD:    rdata = {16'h0010, 13'h0, bme_q[fn], 2'b00};
        R_HDR, R_BAR0, R_BAR2, R_BAR3, R_INT, R_DEVCTL: rdata = '0;
        R_DEVCAP: rdata = 32'h1000_8000;  // and FLR
        default: ;
      endcase
    end
  end

  assign mem_en  = command_q[1];
  assign bar0    = bar0_q;
  assign bar2    = bar2_q;
  assign vf_mse  = vf_en && sriov_ctl_q[3];
  assign vf_bar0 = vf_bar0_q;
  assign msix_en   = msix_en_q;
  assign msix_mask = msix_mask_q;
  assign ats_en    = ats_en_q;

endmodule
