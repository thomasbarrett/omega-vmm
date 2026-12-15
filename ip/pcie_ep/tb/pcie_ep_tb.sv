// CFG matches IDENTITY in src/lib.rs.
module pcie_ep_tb
  import pcie_ep_pkg::*;
#(
    parameter ep_cfg_t CFG = '{
        vendor_id:        16'h1234,
        device_id:        16'h0e90,
        revision:         8'h02,
        class_code:       24'hff0000,
        subsys_vendor_id: 16'h1234,
        subsys_id:        16'h0001,
        bar0_size_log2:   6'd16,
        bar2_size_log2:   6'd16,
        msix_vectors:     6'd4,
        msix_offset:      32'h0000_e000,
        window_dw:        '0,
        total_vfs:        3'd2,
        vf_device_id:     16'h0e91,
        ats:              1'b1,
        caps:             '{0: 32'h0008_9809, 1: 32'h0001_e000, 2: 32'h0008_0009,
                            3: 32'hdead_beef, default: '0}
    }
) (
    input  logic        clk,
    input  logic        rst_n,

    input  logic        rx_valid,
    input  logic        rx_sop,
    input  logic        rx_eop,
    input  logic [31:0] rx_data,
    output logic        rx_ready,

    output logic        tx_valid,
    output logic        tx_sop,
    output logic        tx_eop,
    output logic [31:0] tx_data,
    input  logic        tx_ready,

    output logic                          app_req,
    output fn_t                           app_fn,
    output logic                          app_req_is_wr,
    output logic [CFG.bar0_size_log2-1:0] app_addr,
    output logic [31:0]                   app_wr_data,
    output logic [31:0]                   app_wr_biten,
    input  logic                          app_rd_ack,
    input  logic                          app_rd_err,
    input  logic [31:0]                   app_rd_data,
    input  logic                          app_wr_ack,
    input  logic                          app_wr_err,

    output logic        mem_req,
    output logic        mem_we,
    output logic [31:0] mem_addr,
    output logic [31:0] mem_wr_data,
    output logic [31:0] mem_wr_biten,
    input  logic        mem_ack,
    input  logic [31:0] mem_rd_data,

    input  logic        rq_valid,
    output logic        rq_ready,
    input  fn_t         rq_fn,
    input  logic        rq_we,
    input  logic [63:2] rq_addr,
    input  logic [5:0]  rq_len,
    input  logic [3:0]  rq_first_be,
    input  logic [3:0]  rq_last_be,
    input  logic        wd_valid,
    output logic        wd_ready,
    input  logic [31:0] wd_data,
    output logic        rd_valid,
    output logic        rd_last,
    output logic        rd_err,
    output logic [31:0] rd_data,

    input  logic        msix_req,
    input  fn_t         msix_fn,
    input  logic [4:0]  msix_vector,

    output logic [MAX_FNS-1:0] fn_active,
    input  logic [MAX_FNS-1:0][5:0] msix_vectors,

    input  logic        app_clkreq,
    output logic        clkreq
);

  pcie_ep #(.CFG(CFG)) u_pcie_ep (.*);

endmodule
