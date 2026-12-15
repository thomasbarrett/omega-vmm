// Generated from chips/accel0/accel0.rdl by tools/rdlgen.py. Do not edit; run `make regs`.
package accel0_id_pkg;
  localparam pcie_ep_pkg::ep_cfg_t PCIE_CFG = '{
      vendor_id:        16'h1234,
      device_id:        16'hbeef,
      revision:         8'h01,
      class_code:       24'h120000,
      subsys_vendor_id: 16'h1234,
      subsys_id:        16'hbeef,
      bar0_size_log2:   6'd12,
      bar2_size_log2:   6'd0,
      msix_vectors:     6'd0,
      msix_offset:      32'h00000000,
      window_dw:        6'h00,
      total_vfs:        3'd0,
      vf_device_id:     16'hbeef,
      ats:              1'b0,
      caps:             '0
  };
endpackage
