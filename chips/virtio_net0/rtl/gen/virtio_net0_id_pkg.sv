// Generated from chips/virtio_net0/virtio_net0.rdl by tools/rdlgen.py. Do not edit; run `make regs`.
package virtio_net0_id_pkg;
  localparam logic [15:0] VENDOR_ID        = 16'h1af4;
  localparam logic [15:0] SUBSYS_VENDOR_ID = 16'h1234;
  localparam int          BAR0_W           = 13;
  localparam int          BAR2_W           = 0;  // 0: none
  localparam int          MSIX_VECTORS     = 3;
  localparam int          TOTAL_VFS        = 0;
  localparam bit          ATS              = 1'b0;

  // The chip's capabilities, from config DW CAPS_DW, which it serves on
  // cfg_ext; a virtio_pci_cfg_cap at WINDOW_DW.
  localparam int CAPS_DW   = 'h24;
  localparam int CAPS_DWS  = 22;
  localparam int WINDOW_DW = 'h35;
  localparam logic [31:0] CAPS[CAPS_DWS] = '{
      32'h0110a009,
      32'h00000000,
      32'h00000000,
      32'h00000038,
      32'h0214b409,
      32'h00000000,
      32'h00000040,
      32'h00000004,
      32'h00000000,
      32'h0310c409,
      32'h00000000,
      32'h00000044,
      32'h00000004,
      32'h0410d409,
      32'h00000000,
      32'h00000048,
      32'h00000008,
      32'h05140009,
      32'h00000000,
      32'h00000000,
      32'h00000000,
      32'h00000000
  };
endpackage
