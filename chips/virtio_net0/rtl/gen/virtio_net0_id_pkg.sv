// Generated from chips/virtio_net0/virtio_net0.rdl by tools/rdlgen.py. Do not edit; run `make regs`.
package virtio_net0_id_pkg;
  localparam pcie_ep_pkg::ep_cfg_t PCIE_CFG = '{
      vendor_id:        16'h1af4,
      device_id:        16'h1041,
      revision:         8'h01,
      class_code:       24'h020000,
      subsys_vendor_id: 16'h1234,
      subsys_id:        16'h1041,
      bar0_size_log2:   6'd13,
      msix_vectors:     6'd3,
      msix_offset:      32'h00001000,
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
        13: 32'h04100009,
        14: 32'h00000000,
        15: 32'h00000048,
        16: 32'h00000008,
        default: '0
      }
  };
endpackage
