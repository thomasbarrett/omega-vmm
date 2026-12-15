// Every DW on the TLP stream is laid out as the spec draws it, byte 0 (first
// on the wire) in bits [31:24], payload included: a payload DW is byte-swapped
// into the little-endian value software sees.
package pcie_ep_pkg;

  // The chip's own read-only capabilities, from CAPS_DW to config offset 0x100.
  localparam int CAPS_DW  = 'h24;
  localparam int CAPS_DWS = 'h40 - CAPS_DW;

  // With VFs, every function has an ARI capability at 0x100, and the PF an
  // SR-IOV capability at 0x110. VF n is function n. With ATS, every function
  // has an ATS capability, at 0x150 with VFs and at 0x100 without.
  localparam int  MAX_FNS  = 8;
  localparam logic [9:0] ARI_DW   = 10'h40;
  localparam logic [9:0] SRIOV_DW = 10'h44;
  localparam logic [9:0] ATS_SRIOV_DW = 10'h54;
  typedef logic [2:0] fn_t;

  typedef struct packed {
    logic [15:0] vendor_id;
    logic [15:0] device_id;
    logic [7:0]  revision;
    logic [23:0] class_code;
    logic [15:0] subsys_vendor_id;
    logic [15:0] subsys_id;
    logic [5:0]  bar0_size_log2;
    logic [5:0]  bar2_size_log2;  // 0: none; a 64-bit prefetchable BAR of the PF
    logic [5:0]  msix_vectors;   // 0: no MSI-X capability
    logic [31:0] msix_offset;    // BAR0 offset of the 4 KiB MSI-X page
    logic [5:0]  window_dw;      // config DW of a virtio_pci_cfg_cap among caps; 0: none
    logic [2:0]  total_vfs;      // 0: no SR-IOV capability
    logic [15:0] vf_device_id;
    logic        ats;            // Address Translation Services
    logic [CAPS_DWS-1:0][31:0] caps;  // caps[0] == 0: none
  } ep_cfg_t;

  localparam logic [11:0] MSIX_PBA = 12'h800;

  // Max_Payload_Size, 128 bytes: the longest MWr the endpoint takes, and the
  // most data in one of its completions.
  localparam int MPS_DW = 32;

  localparam logic [2:0] FMT_3DW_NODATA = 3'b000;
  localparam logic [2:0] FMT_3DW_DATA   = 3'b010;
  localparam logic [2:0] FMT_4DW_NODATA = 3'b001;
  localparam logic [2:0] FMT_4DW_DATA   = 3'b011;

  localparam logic [4:0] TYPE_MEM    = 5'b00000;
  localparam logic [4:0] TYPE_CFG0   = 5'b00100;
  localparam logic [4:0] TYPE_CPL    = 5'b01010;
  localparam logic [4:0] TYPE_MSG_ID = 5'b10010;  // routed by ID

  // Address Type, DW0 [11:10] of a memory request.
  localparam logic [1:0] AT_TRANSLATION_REQUEST = 2'b01;
  localparam logic [1:0] AT_TRANSLATED          = 2'b10;

  localparam logic [7:0] MSG_INVALIDATE_REQUEST    = 8'h01;
  localparam logic [7:0] MSG_INVALIDATE_COMPLETION = 8'h02;

  // Translation Requests take tag 1; the app's reads, tag 0.
  localparam logic [7:0] TAG_TRANSLATION = 8'h01;

  localparam logic [2:0] CPL_SC = 3'b000;
  localparam logic [2:0] CPL_UR = 3'b001;
  localparam logic [2:0] CPL_CA = 3'b100;

  function automatic logic [31:0] bswap32(input logic [31:0] d);
    return {d[7:0], d[15:8], d[23:16], d[31:24]};
  endfunction

  function automatic logic [31:0] be_to_mask(input logic [3:0] be);
    return {{8{be[3]}}, {8{be[2]}}, {8{be[1]}}, {8{be[0]}}};
  endfunction

  // Spec Table 2-38 "Calculating Byte Count from Length and Byte Enables"
  function automatic logic [11:0] be_byte_count(input logic [3:0] be);
    casez (be)
      4'b1??1:                   return 12'd4;
      4'b01?1, 4'b1?10:          return 12'd3;
      4'b0011, 4'b0110, 4'b1100: return 12'd2;
      default:                   return 12'd1;
    endcase
  endfunction

  function automatic logic [1:0] be_last_byte(input logic [3:0] be);
    casez (be)
      4'b1???: return 2'd3;
      4'b01??: return 2'd2;
      4'b001?: return 2'd1;
      default: return 2'd0;
    endcase
  endfunction

  function automatic logic [1:0] be_first_byte(input logic [3:0] be);
    casez (be)
      4'b???1: return 2'd0;
      4'b??10: return 2'd1;
      4'b?100: return 2'd2;
      4'b1000: return 2'd3;
      default: return 2'd0;
    endcase
  endfunction

  function automatic logic [31:0] wr_merge(input logic [31:0] old,
                                           input logic [31:0] wdata,
                                           input logic [3:0]  be,
                                           input logic [31:0] rw_mask);
    logic [31:0] m;
    m = rw_mask & be_to_mask(be);
    return (old & ~m) | (wdata & m);
  endfunction

endpackage
