// Generated from chips/nvme0/nvme0.rdl by tools/rdlgen.py. Do not edit; run `make regs`.
package nvme0_id_pkg;
  localparam pcie_ep_pkg::ep_cfg_t PCIE_CFG = '{
      vendor_id:        16'h1234,
      device_id:        16'h0e01,
      revision:         8'h01,
      class_code:       24'h010802,
      subsys_vendor_id: 16'h1234,
      subsys_id:        16'h0e01,
      bar0_size_log2:   6'd14,
      bar2_size_log2:   6'd21,
      msix_vectors:     6'd4,
      msix_offset:      32'h00002000,
      window_dw:        6'h00,
      total_vfs:        3'd2,
      vf_device_id:     16'h0e11,
      ats:              1'b1,
      caps:             '0
  };
endpackage
