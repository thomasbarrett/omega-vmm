// PCIe transaction layer for 1-DW CfgRd0/CfgWr0, and MRd/MWr of up to
// MEM_MAX_DW DWs within BAR0, one TLP at a time; each DW of a memory request
// is an access of its own, a read's gathered into one completion, which is a
// Completer Abort if any fails. Other non-posted requests get UR; other
// posted TLPs, and any with a prefix, are dropped.
//
// With CFG.total_vfs, the PF has SR-IOV: VF n is function n, with its BAR0
// at VF BAR0 + n - 1 times BAR0's size. app_fn says whose BAR0 an app access
// is to, rq_fn and msix_fn whose request or vector, and fn_active which
// functions the app should hold out of reset.
//
// A config access to the pci_cfg_data of a virtio_pci_cfg_cap (CFG.window_dw)
// is also one to BAR0, where the capability points, memory enabled or not.
//
// BAR0 accesses below 2**APP_W, outside the MSI-X page, go to the app on
// app_*, a PeakRDL regblock passthrough interface: app_req pulses once and the
// request holds until app_rd_ack or app_wr_ack, in that cycle or later; no
// timeout. The rest of BAR0 reads zero and drops writes.
//
// The app's own memory requests go on rq_* and wd_* (see pcie_rq). Read data
// returns on rd_*, byte-swapped like app_wr_data, rd_last on the final DW;
// rd_err ends a failed read, with rd_last and no data.
//
// With CFG.ats, every function has an ATS capability, and the app's requests
// pass through its Address Translation Cache (see pcie_atc), which takes the
// Translation Completions and Invalidate Requests to the functions.
//
// clkreq holds while app_clkreq is set, the app makes a request, or a TLP,
// read or message is in progress.
module pcie_ep
  import pcie_ep_pkg::*;
#(
    parameter ep_cfg_t CFG,
    parameter int      APP_W = int'(CFG.bar0_size_log2)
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

    output logic             app_req,
    output fn_t              app_fn,
    output logic             app_req_is_wr,
    output logic [APP_W-1:0] app_addr,
    output logic [31:0]      app_wr_data,
    output logic [31:0]      app_wr_biten,
    input  logic             app_rd_ack,
    input  logic             app_rd_err,
    input  logic [31:0]      app_rd_data,
    input  logic             app_wr_ack,
    input  logic             app_wr_err,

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
    // The vectors each function's MSI-X capability offers, from 1 to
    // CFG.msix_vectors: an app with VFs may give each only some.
    input  logic [MAX_FNS-1:0][5:0] msix_vectors,

    input  logic        app_clkreq,
    output logic        clkreq
);

  localparam int BAR0_W = int'(CFG.bar0_size_log2);
  localparam logic [31:0] MSIX_PAGE = ((32'd1 << BAR0_W) - 32'd1) & ~32'hfff;

  typedef enum logic [1:0] {S_RX, S_EXEC, S_APP, S_TX} state_t;
  state_t state_q;

  localparam int RX_DWS = 4 + MEM_MAX_DW;
  localparam int TX_DWS = 3 + MEM_MAX_DW;

  logic [31:0] rx_buf_q[RX_DWS];
  logic [3:0]  rx_beats_q;
  logic        rx_overflow_q;
  logic [3:0]  rx_idx;

  assign rx_ready = (state_q == S_RX);
  assign rx_idx   = rx_sop ? 4'd0 : rx_beats_q;

  logic [2:0]  fmt;
  logic [4:0]  tlp_type;
  logic [9:0]  length;
  logic        has_prefix, hdr_4dw, has_data;
  logic [15:0] requester_id;
  logic [7:0]  tag;
  logic [3:0]  first_be, last_be;
  logic [3:0]  hdr_dws;
  /* verilator lint_off UNUSEDSIGNAL */
  logic [31:0] addr_lo, addr_hi, payload;
  /* verilator lint_on UNUSEDSIGNAL */
  // The DW of a memory request being served, its address and byte enables.
  logic [2:0]  dw_q;
  logic        last_dw;
  logic [31:0] dw_addr;
  logic [3:0]  dw_be;
  logic [7:0]  cfg_bus;
  logic [7:0]  cfg_fn;  // ARI: the device number is part of it
  logic [9:0]  cfg_dw;

  assign fmt          = rx_buf_q[0][31:29];
  assign tlp_type     = rx_buf_q[0][28:24];
  assign length       = rx_buf_q[0][9:0];
  assign has_prefix   = fmt[2];
  assign hdr_4dw      = fmt[0];
  assign has_data     = fmt[1];
  assign requester_id = rx_buf_q[1][31:16];
  assign tag          = rx_buf_q[1][15:8];
  assign first_be     = rx_buf_q[1][3:0];
  assign last_be      = rx_buf_q[1][7:4];
  assign hdr_dws      = hdr_4dw ? 4'd4 : 4'd3;
  assign addr_hi      = hdr_4dw ? rx_buf_q[2] : 32'h0;
  assign addr_lo      = hdr_4dw ? rx_buf_q[3] : rx_buf_q[2];
  assign payload      = bswap32(rx_buf_q[hdr_dws + 4'(dw_q)]);
  assign last_dw      = 10'(dw_q) == length - 10'd1;
  assign dw_addr      = addr_lo + {27'h0, dw_q, 2'b00};
  assign dw_be        = dw_q == '0 ? first_be : last_dw ? last_be : 4'hf;
  assign cfg_bus      = rx_buf_q[2][31:24];
  assign cfg_fn       = rx_buf_q[2][23:16];
  assign cfg_dw       = rx_buf_q[2][11:2];

  logic               mem_en, vf_mse;
  logic [MAX_FNS-1:0] fn_present, bus_master;
  /* verilator lint_off UNUSEDSIGNAL */
  logic [MAX_FNS-1:0] ats_en;  // without CFG.ats
  logic [MAX_FNS-1:0] msix_en, msix_mask;  // of functions past NF
  logic [31:0]        bar0, vf_bar0;
  logic [32:0]        vf_off;
  /* verilator lint_on UNUSEDSIGNAL */
  fn_t                num_vfs, vf, fn;
  logic               cfg_fn_ok, vf_hit;
  logic        is_mem, is_cfg0, is_msg, is_cpl, posted, well_formed, bar0_hit, do_cfg, do_mem;
  logic        mem_len_ok, in_bar;
  logic [BAR0_W-2:0] last_off;
  logic        msix_hit, app_hit, do_app, win, do_bar;
  logic [31:0] win_addr, win_data, win_ldata, win_mask;
  logic [3:0]  win_be;
  logic [4:0]  win_shift;
  logic [31:0] bar_addr, bar_wdata, bar_rdata;
  logic [3:0]  bar_be;

  assign is_mem      = (tlp_type == TYPE_MEM);
  assign is_cfg0     = (tlp_type == TYPE_CFG0) && !hdr_4dw;
  assign is_msg      = (tlp_type[4:3] == 2'b10);
  assign is_cpl      = (tlp_type == TYPE_CPL);
  assign posted      = has_prefix || is_msg || is_cpl || (is_mem && has_data);
  // Byte enables of more than one DW are the first's and the last's, and
  // neither is empty; a request stays within a 4 KiB page.
  assign mem_len_ok  = length != '0 && length <= 10'(MEM_MAX_DW) &&
                       (length == 10'd1) == (last_be == 4'b0) &&
                       (length == 10'd1 || first_be != 4'b0) &&
                       {1'b0, addr_lo[11:2]} + {1'b0, length} <= 11'd1024;
  assign well_formed = !has_prefix && !rx_overflow_q &&
                       (is_mem ? mem_len_ok : length == 10'd1 && last_be == 4'b0) &&
                       10'(rx_beats_q) == 10'(hdr_dws) + (has_data ? length : 10'd0);
  assign last_off    = {1'b0, addr_lo[BAR0_W-1:2]} + (BAR0_W-1)'(length - 10'd1);
  assign in_bar      = !last_off[BAR0_W-2];
  assign bar0_hit    = mem_en && addr_hi == 32'h0 &&
                       addr_lo[31:BAR0_W] == bar0[31:BAR0_W];
  // VF BARs are aligned to their size, so a VF's index is the offset's top.
  assign vf_off      = {1'b0, addr_lo} - {1'b0, vf_bar0};
  assign vf          = fn_t'(vf_off[31:BAR0_W]);
  assign vf_hit      = vf_mse && addr_hi == 32'h0 && !vf_off[32] &&
                       vf_off[31:BAR0_W] < (32 - BAR0_W)'(num_vfs);
  assign cfg_fn_ok   = cfg_fn < 8'(MAX_FNS) && fn_present[cfg_fn[2:0]];
  assign do_cfg      = well_formed && is_cfg0 && cfg_fn_ok;
  assign do_mem      = well_formed && is_mem && (bar0_hit || vf_hit) && in_bar;
  assign fn          = is_cfg0 ? cfg_fn[2:0] : bar0_hit ? '0 : vf + fn_t'(1);
  assign win         = do_cfg && CFG.window_dw != '0 &&
                       cfg_dw == 10'(CFG.window_dw) + 10'd4 && win_be != 4'b0 &&
                       win_addr[31:BAR0_W] == '0;
  assign do_bar      = do_mem || win;
  assign win_shift   = {win_addr[1:0], 3'b000};
  assign bar_addr    = win ? win_addr : dw_addr;
  assign bar_be      = win ? win_be : dw_be;
  assign bar_wdata   = win ? wr_merge(win_data, payload, first_be, '1) << win_shift : payload;
  assign msix_hit    = CFG.msix_vectors != 6'd0 &&
                       ((bar_addr ^ CFG.msix_offset) & MSIX_PAGE) == '0;
  assign do_app      = do_bar && !msix_hit && app_hit;

  if (APP_W < BAR0_W) begin : g_app_decode
    assign app_hit = bar_addr[BAR0_W-1:APP_W] == '0;
  end else begin : g_app_all
    assign app_hit = 1'b1;
  end

  logic        exec, done;
  logic [31:0] cfg_rdata;

  assign exec = (state_q == S_EXEC);

  pcie_cfg_space #(
      .CFG(CFG)
  ) u_cfg (
      .clk       (clk),
      .rst_n     (rst_n),
      .fn        (fn),
      .addr      (cfg_dw),
      .we        (exec && do_cfg && has_data),
      .be        (first_be),
      .wdata     (payload),
      .rdata     (cfg_rdata),
      .mem_en    (mem_en),
      .bar0      (bar0),
      .fn_present(fn_present),
      .fn_active (fn_active),
      .bus_master(bus_master),
      .msix_en   (msix_en),
      .msix_mask (msix_mask),
      .ats_en    (ats_en),
      .msix_vectors(msix_vectors),
      .vf_mse    (vf_mse),
      .vf_bar0   (vf_bar0),
      .num_vfs   (num_vfs),
      .win_addr  (win_addr),
      .win_be    (win_be),
      .win_data  (win_data),
      .win_load  (win && !has_data && done),
      .win_ldata (win_ldata)
  );

  // Each function's MSI-X table; the lowest function with a message sends.
  localparam int NF = 1 + int'(CFG.total_vfs);

  logic [31:0] msix_rdata;
  logic [31:0] fn_msix_rdata[NF];
  logic [NF-1:0] fn_msg_valid;
  logic [63:2] fn_msg_addr[NF];
  logic [31:0] fn_msg_data[NF];
  logic        msg_valid, msg_ready;
  fn_t         msg_fn;
  logic [63:2] msg_addr;
  logic [31:0] msg_data;

  for (genvar i = 0; i < NF; i++) begin : g_msix
    pcie_msix #(
        .CFG(CFG)
    ) u_msix (
        .clk      (clk),
        .rst_n    (rst_n && fn_active[i]),
        .en       (msix_en[i]),
        .fn_mask  (msix_mask[i]),
        .acc_we   (exec && do_bar && msix_hit && has_data && fn == fn_t'(i)),
        .acc_dw   (bar_addr[11:2]),
        .acc_be   (bar_be),
        .acc_wdata(bar_wdata),
        .acc_rdata(fn_msix_rdata[i]),
        .req      (msix_req && msix_fn == fn_t'(i)),
        .vector   (msix_vector),
        .msg_valid(fn_msg_valid[i]),
        .msg_ready(msg_ready && msg_fn == fn_t'(i)),
        .msg_addr (fn_msg_addr[i]),
        .msg_data (fn_msg_data[i])
    );
  end

  always_comb begin
    msix_rdata = '0;
    msg_fn     = '0;
    msg_addr   = '0;
    msg_data   = '0;
    for (int i = NF - 1; i >= 0; i--) begin
      if (fn == fn_t'(i)) msix_rdata = fn_msix_rdata[i];
      if (fn_msg_valid[i]) begin
        msg_fn   = fn_t'(i);
        msg_addr = fn_msg_addr[i];
        msg_data = fn_msg_data[i];
      end
    end
  end

  assign msg_valid = |fn_msg_valid;

  logic app_ack, app_err;

  assign app_req       = exec && do_app;
  assign app_fn        = fn;
  assign app_req_is_wr = has_data;
  assign app_addr      = {bar_addr[APP_W-1:2], 2'b00};
  assign app_wr_data   = bar_wdata;
  assign app_wr_biten  = be_to_mask(bar_be);
  assign app_ack       = app_rd_ack || app_wr_ack;
  assign app_err       = app_rd_err || app_wr_err;

  assign done = (exec && !do_app) || ((exec || state_q == S_APP) && do_app && app_ack);

  logic [7:0]  my_bus_q;
  logic        err_q;  // an earlier DW of the request failed
  logic [2:0]  cpl_status;
  logic        cpl_with_data;
  logic [11:0] cpl_byte_count;
  logic [6:0]  cpl_lower_addr;
  logic [31:0] cpl_data;

  assign cpl_status     = !(do_cfg || do_mem) ? CPL_UR :
                          (err_q || (do_app && app_err)) ? CPL_CA : CPL_SC;
  assign cpl_with_data  = cpl_status == CPL_SC && !has_data;
  // Spec Table 2-38 "Calculating Byte Count from Length and Byte Enables"
  assign cpl_byte_count = !is_mem ? 12'd4 :
                          length == 10'd1 ? be_byte_count(first_be) :
                          {length, 2'b00} - 12'(be_first_byte(first_be)) -
                          12'(2'd3 - be_last_byte(last_be));
  assign cpl_lower_addr = is_mem ? {addr_lo[6:2], be_first_byte(first_be)} : 7'd0;
  assign bar_rdata      = do_app ? app_rd_data : msix_hit ? msix_rdata : '0;
  assign win_mask       = be_to_mask(win_be) >> win_shift;
  assign win_ldata      = (win_data & ~win_mask) | (bar_rdata >> win_shift & win_mask);
  assign cpl_data       = win && !has_data ? win_ldata :
                          do_cfg ? cfg_rdata : bar_rdata;

  // App read completions: tag 0, to the function that asked. The last one's
  // Byte Count equals its length.
  logic        rd_pending, rd_abort, rd_done;
  logic        cpl_for_us, cpl_ok;
  fn_t         rd_fn;
  logic [11:0] cpl_bytes;

  assign cpl_bytes  = rx_buf_q[1][11:0];
  assign cpl_for_us = is_cpl && !has_prefix && !hdr_4dw && rd_pending &&
                      rx_buf_q[2][31:16] == {my_bus_q, 5'h0, rd_fn} &&
                      rx_buf_q[2][15:8] == 8'h00;
  assign cpl_ok     = rx_buf_q[1][15:13] == CPL_SC;

  always_comb begin
    rd_valid = 1'b0;
    rd_last  = 1'b0;
    rd_err   = 1'b0;
    rd_data  = bswap32(rx_data);
    if (state_q == S_RX && rx_valid && !rx_sop && rx_beats_q >= 4'd3 && cpl_for_us &&
        has_data && cpl_ok) begin
      rd_valid = 1'b1;
      rd_last  = rx_eop && cpl_bytes == {length, 2'b00};
    end else if (rd_abort || (exec && cpl_for_us && !(has_data && cpl_ok))) begin
      rd_valid = 1'b1;
      rd_last  = 1'b1;
      rd_err   = 1'b1;
    end
  end

  assign rd_done = rd_valid && rd_last;

  logic        dn_valid, dn_ready, dn_translated;
  logic [63:2] dn_addr;
  logic             hd_valid;
  /* verilator lint_off UNUSEDSIGNAL */
  logic             hd_ready;  // without CFG.ats
  /* verilator lint_on UNUSEDSIGNAL */
  logic [3:0][31:0] hd;
  logic [1:0]       hd_last;
  logic             atc_busy;

  if (CFG.ats) begin : g_atc
    // The Translation Completion of the ATC's Translation Request, a CA
    // unless it is a Cpl or a CplD of one entry; and Invalidate Requests to
    // any of the functions.
    logic        tr_pending, tc_for_us, tc_entry_ok, inv_for_us;
    fn_t         tr_fn, inv_fn;
    logic [2:0]  tc_status;

    assign tc_for_us   = is_cpl && !has_prefix && !hdr_4dw && tr_pending &&
                         rx_buf_q[2][31:16] == {my_bus_q, 5'h0, tr_fn} &&
                         rx_buf_q[2][15:8] == TAG_TRANSLATION;
    assign tc_entry_ok = has_data && length == 10'd2 && rx_beats_q == 4'd5;
    assign tc_status   = cpl_ok && !tc_entry_ok ? CPL_CA : rx_buf_q[1][15:13];
    assign inv_fn      = rx_buf_q[2][18:16];
    assign inv_for_us  = fmt == FMT_4DW_DATA && tlp_type == TYPE_MSG_ID &&
                         rx_buf_q[1][7:0] == MSG_INVALIDATE_REQUEST && length == 10'd2 &&
                         rx_beats_q == 4'd6 && !rx_overflow_q &&
                         rx_buf_q[2][31:19] == {my_bus_q, 5'h0} && fn_present[inv_fn];

    pcie_atc u_atc (
        .clk          (clk),
        .rst_n        (rst_n),
        .bus          (my_bus_q),
        .ats_en       (ats_en),
        .bus_master   (bus_master),
        .up_valid     (rq_valid),
        .up_ready     (rq_ready),
        .up_fn        (rq_fn),
        .up_we        (rq_we),
        .up_addr      (rq_addr),
        .dn_valid     (dn_valid),
        .dn_ready     (dn_ready),
        .dn_addr      (dn_addr),
        .dn_translated(dn_translated),
        .hd_valid     (hd_valid),
        .hd_ready     (hd_ready),
        .hd           (hd),
        .hd_last      (hd_last),
        .tr_pending   (tr_pending),
        .tr_fn        (tr_fn),
        .tc_valid     (exec && tc_for_us),
        .tc_status    (tc_status),
        .tc_entry     ({rx_buf_q[3], rx_buf_q[4]}),
        .inv_valid    (exec && inv_for_us),
        .inv_fn       (inv_fn),
        .inv_ta       (requester_id),
        .inv_itag     (rx_buf_q[1][12:8]),
        .inv_range    ({rx_buf_q[4], rx_buf_q[5]}),
        .rd_pending   (rd_pending),
        .busy         (atc_busy)
    );
  end else begin : g_no_atc
    assign dn_valid      = rq_valid;
    assign rq_ready      = dn_ready;
    assign dn_addr       = rq_addr;
    assign dn_translated = 1'b0;
    assign hd_valid      = 1'b0;
    assign hd            = '0;
    assign hd_last       = '0;
    assign atc_busy      = 1'b0;
  end

  // Requests take tx between completions; a started TLP keeps tx until its
  // last DW.
  logic        rq_tx_valid, rq_tx_sop, rq_tx_eop, rq_tx_ready, rq_busy;
  logic [31:0] rq_tx_data;
  logic        tx_held_q, tx_rq_q, tx_rq;

  pcie_rq u_rq (
      .clk         (clk),
      .rst_n       (rst_n),
      .bus         (my_bus_q),
      .bus_master  (bus_master),
      .rq_valid    (dn_valid),
      .rq_ready    (dn_ready),
      .rq_fn       (rq_fn),
      .rq_we       (rq_we),
      .rq_addr     (dn_addr),
      .rq_len      (rq_len),
      .rq_first_be (rq_first_be),
      .rq_last_be  (rq_last_be),
      .rq_translated(dn_translated),
      .hd_valid    (hd_valid),
      .hd_ready    (hd_ready),
      .hd          (hd),
      .hd_last     (hd_last),
      .wd_valid    (wd_valid),
      .wd_ready    (wd_ready),
      .wd_data     (wd_data),
      .msg_valid   (msg_valid),
      .msg_ready   (msg_ready),
      .msg_fn      (msg_fn),
      .msg_addr    (msg_addr),
      .msg_data    (msg_data),
      .rd_pending  (rd_pending),
      .rd_fn       (rd_fn),
      .rd_done     (rd_done),
      .rd_abort    (rd_abort),
      .tx_valid    (rq_tx_valid),
      .tx_sop      (rq_tx_sop),
      .tx_eop      (rq_tx_eop),
      .tx_data     (rq_tx_data),
      .tx_ready    (rq_tx_ready),
      .busy        (rq_busy)
  );

  logic [31:0] tx_buf_q[TX_DWS];
  logic [3:0]  tx_idx_q, tx_last_q;
  logic        cpl_tx;

  assign cpl_tx      = (state_q == S_TX);
  assign tx_rq       = tx_held_q ? tx_rq_q : !cpl_tx;
  assign tx_valid    = tx_rq ? rq_tx_valid : cpl_tx;
  assign tx_data     = tx_rq ? rq_tx_data : tx_buf_q[tx_idx_q];
  assign tx_sop      = tx_rq ? rq_tx_sop : (tx_idx_q == 4'd0);
  assign tx_eop      = tx_rq ? rq_tx_eop : (tx_idx_q == tx_last_q);
  assign rq_tx_ready = tx_rq && tx_ready;

  assign clkreq = app_clkreq || rx_valid || rq_valid || msix_req ||
                  state_q != S_RX || rq_busy || atc_busy || msg_valid || tx_held_q;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      state_q       <= S_RX;
      rx_beats_q    <= '0;
      rx_overflow_q <= 1'b0;
      tx_idx_q      <= '0;
      tx_last_q     <= '0;
      tx_held_q     <= 1'b0;
      tx_rq_q       <= 1'b0;
      my_bus_q      <= '0;
      dw_q          <= '0;
      err_q         <= 1'b0;
    end else begin
      if (tx_valid && tx_ready && tx_eop) begin
        tx_held_q <= 1'b0;
      end else if (tx_valid) begin
        tx_held_q <= 1'b1;
        tx_rq_q   <= tx_rq;
      end

      case (state_q)
        S_RX: begin
          if (rx_valid) begin
            if (rx_idx < 4'(RX_DWS)) rx_buf_q[rx_idx] <= rx_data;
            rx_overflow_q <= (rx_sop ? 1'b0 : rx_overflow_q) || rx_idx == 4'(RX_DWS);
            rx_beats_q    <= (rx_idx == 4'(RX_DWS)) ? 4'(RX_DWS) : rx_idx + 4'd1;
            dw_q          <= '0;
            err_q         <= 1'b0;
            if (rx_eop) state_q <= S_EXEC;
          end
        end

        S_EXEC, S_APP: begin
          if (exec && do_cfg && has_data) my_bus_q <= cfg_bus;
          if (done && !has_data) tx_buf_q[4'd3 + 4'(dw_q)] <= bswap32(cpl_data);
          if (!done) begin
            state_q <= S_APP;
          end else if (do_mem && !last_dw) begin
            dw_q    <= dw_q + 3'd1;
            err_q   <= err_q || (do_app && app_err);
            state_q <= S_EXEC;
          end else if (posted) begin
            state_q <= S_RX;
          end else begin
            tx_buf_q[0] <= {cpl_with_data ? FMT_3DW_DATA : FMT_3DW_NODATA, TYPE_CPL,
                            1'b0, rx_buf_q[0][22:20],  // TC
                            2'b0, 4'b0,
                            rx_buf_q[0][13:12],        // Attr
                            2'b0, cpl_with_data ? (is_mem ? length : 10'd1) : 10'd0};
            tx_buf_q[1] <= {my_bus_q, 5'h0, fn,        // Completer ID
                            cpl_status, 1'b0, cpl_byte_count};
            tx_buf_q[2] <= {requester_id, tag, 1'b0, cpl_lower_addr};
            tx_last_q   <= cpl_with_data ? 4'd2 + 4'(dw_q) + 4'd1 : 4'd2;
            tx_idx_q    <= '0;
            state_q     <= S_TX;
          end
        end

        S_TX: begin
          if (tx_ready && !tx_rq) begin
            tx_idx_q <= tx_idx_q + 4'd1;
            if (tx_eop) state_q <= S_RX;
          end
        end

        default: state_q <= S_RX;
      endcase
    end
  end

endmodule
