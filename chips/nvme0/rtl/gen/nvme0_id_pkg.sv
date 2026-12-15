// Generated from chips/nvme0/nvme0.rdl by tools/rdlgen.py. Do not edit; run `make regs`.
package nvme0_id_pkg;
  localparam logic [15:0] VENDOR_ID        = 16'h1234;
  localparam logic [15:0] SUBSYS_VENDOR_ID = 16'h1234;
  localparam int          BAR0_W           = 14;
  localparam int          BAR2_W           = 21;  // 0: none
  localparam int          MSIX_VECTORS     = 4;
  localparam int          TOTAL_VFS        = 2;
  localparam bit          ATS              = 1'b1;
endpackage
