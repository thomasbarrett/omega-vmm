// Generated from chips/virtio_blk0/virtio_blk0.rdl by tools/rdlgen.py. Do not edit; run `make regs`.
package virtio_blk0_id_pkg;
  localparam pcie_ep_pkg::ep_cfg_t PCIE_CFG = '{
      vendor_id:        16'h1af4,
      device_id:        16'h1042,
      revision:         8'h01,
      class_code:       24'h018000,
      subsys_vendor_id: 16'h1234,
      subsys_id:        16'h1042,
      bar0_size_log2:   6'd13,
      bar2_size_log2:   6'd0,
      msix_vectors:     6'd2,
      msix_offset:      32'h00001000,
      window_dw:        6'h35,
      total_vfs:        3'd0,
      vf_device_id:     16'h1042,
      ats:              1'b0,
      caps:             '{
        0: 32'h0110a009,
        1: 32'h00000000,
        2: 32'h00000000,
        3: 32'h00000038,
        4: 32'h0214b409,
        5: 32'h00000000,
        6: 32'h00000040,
        7: 32'h00000004,
        8: 32'h00000000,
        9: 32'h0310c409,
        10: 32'h00000000,
        11: 32'h00000044,
        12: 32'h00000004,
        13: 32'h0410d409,
        14: 32'h00000000,
        15: 32'h00000048,
        16: 32'h00000010,
        17: 32'h05140009,
        18: 32'h00000000,
        19: 32'h00000000,
        20: 32'h00000000,
        21: 32'h00000000,
        default: '0
      }
  };
endpackage
