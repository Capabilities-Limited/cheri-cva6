// Copyright 2023 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Authors:
// - Wolfgang Roenninger <wroennin@iis.ee.ethz.ch>
// - Andreas Kurth <akurth@iis.ee.ethz.ch>
// - Thomas Benz <tbenz@iis.ee.ethz.ch>

`include "axi/typedef.svh"
`include "common_cells/registers.svh"

/// Split AXI4 bursts into single-beat transactions.
///
/// ## Limitations
///
/// - This module does not support wrapping ([`axi_pkg::BURST_WRAP`](package.axi_pkg)) bursts and
///   responds to such bursts with slave error(s).
/// - This module does not support atomic operations (ATOPs) and responds to ATOPs with a slave
///   error.  Place an [`axi_atop_filter`](module.axi_atop_filter) before this module if upstream
///   modules can generate ATOPs.
module axi_burst_splitter_gran #(
  /// Maximum number of AXI read bursts outstanding at the same time
  parameter int unsigned MaxReadTxns   = 32'd0,
  /// Maximum number of AXI write bursts outstanding at the same time
  parameter int unsigned MaxWriteTxns  = 32'd0,
  /// Maximum number of bursts that can require splitting, independently in each direction.
  /// Unsplit bursts use the same ordering queue without occupying a split slot.
  parameter int unsigned MaxSplitReadTxns  = MaxReadTxns,
  parameter int unsigned MaxSplitWriteTxns = MaxWriteTxns,
  /// Internal ID queue can work in two bandwidth modes: see id_queue.sv for details
  parameter bit          FullBW        = 1'b0,
  /// Cut paths through the IP
  parameter bit          CutPath       = 1'b0,
  /// Register read counter allocations without cutting the AXI channels
  parameter bit          CutReadAlloc  = 1'b0,
  /// Disable checks, handle unsupported transfers as bypass instead of reporting an error
  parameter bit          DisableChecks = 1'b0,
  // AXI Bus Types
  parameter int unsigned AddrWidth     = 32'd0,
  parameter int unsigned DataWidth     = 32'd0,
  parameter int unsigned IdWidth       = 32'd0,
  /// Retained for compatibility with existing instantiations.
  parameter int unsigned AxiLookBits   = IdWidth,
  parameter int unsigned UserWidth     = 32'd0,
  parameter type         axi_req_t     = logic,
  parameter type         axi_resp_t    = logic,
  parameter type         axi_aw_chan_t = logic,
  parameter type         axi_w_chan_t  = logic,
  parameter type         axi_b_chan_t  = logic,
  parameter type         axi_ar_chan_t = logic,
  parameter type         axi_r_chan_t  = logic
) (
  input  logic  clk_i,
  input  logic  rst_ni,

  // length
  input  axi_pkg::len_t len_limit_i,

  // Input / Slave Port
  input  axi_req_t  slv_req_i,
  output axi_resp_t slv_resp_o,

  // Output / Master Port
  output axi_req_t  mst_req_o,
  input  axi_resp_t mst_resp_i
);
  // The paired implementation has one completion slot in each direction
  // and shares the address generator. Keep the general implementation for
  // other slot counts and for full-bandwidth allocation.
  if (MaxSplitReadTxns == 1 && MaxSplitWriteTxns == 1 && !FullBW) begin : gen_paired
    axi_burst_splitter_gran_paired #(
      .MaxReadTxns        (MaxReadTxns),
      .MaxWriteTxns       (MaxWriteTxns),
      .CutPath            (CutPath),
      .DisableChecks      (DisableChecks),
      .AddrWidth          (AddrWidth),
      .DataWidth          (DataWidth),
      .IdWidth            (IdWidth),
      .UserWidth          (UserWidth),
      .axi_req_t          (axi_req_t),
      .axi_resp_t         (axi_resp_t),
      .axi_aw_chan_t      (axi_aw_chan_t),
      .axi_w_chan_t       (axi_w_chan_t),
      .axi_b_chan_t       (axi_b_chan_t),
      .axi_ar_chan_t      (axi_ar_chan_t),
      .axi_r_chan_t       (axi_r_chan_t)
    ) i_splitter (.*);
  end else begin : gen_generic
    axi_burst_splitter_gran_generic #(
      .MaxReadTxns        (MaxReadTxns),
      .MaxWriteTxns       (MaxWriteTxns),
      .MaxSplitReadTxns   (MaxSplitReadTxns),
      .MaxSplitWriteTxns  (MaxSplitWriteTxns),
      .FullBW             (FullBW),
      .CutPath            (CutPath),
      .CutReadAlloc       (CutReadAlloc),
      .DisableChecks      (DisableChecks),
      .AddrWidth          (AddrWidth),
      .DataWidth          (DataWidth),
      .IdWidth            (IdWidth),
      .AxiLookBits        (AxiLookBits),
      .UserWidth          (UserWidth),
      .axi_req_t          (axi_req_t),
      .axi_resp_t         (axi_resp_t),
      .axi_aw_chan_t      (axi_aw_chan_t),
      .axi_w_chan_t       (axi_w_chan_t),
      .axi_b_chan_t       (axi_b_chan_t),
      .axi_ar_chan_t      (axi_ar_chan_t),
      .axi_r_chan_t       (axi_r_chan_t)
    ) i_splitter (.*);
  end
endmodule

module axi_burst_splitter_gran_generic #(
  /// Maximum number of AXI read bursts outstanding at the same time
  parameter int unsigned MaxReadTxns   = 32'd0,
  /// Maximum number of AXI write bursts outstanding at the same time
  parameter int unsigned MaxWriteTxns  = 32'd0,
  /// Maximum number of bursts that can require splitting, independently in each direction.
  /// Unsplit bursts use the same ordering queue without occupying a split slot.
  parameter int unsigned MaxSplitReadTxns  = MaxReadTxns,
  parameter int unsigned MaxSplitWriteTxns = MaxWriteTxns,
  /// Internal ID queue can work in two bandwidth modes: see id_queue.sv for details
  parameter bit          FullBW        = 1'b0,
  /// Cut paths through the IP
  parameter bit          CutPath       = 1'b0,
  /// Register read counter allocations without cutting the AXI channels
  parameter bit          CutReadAlloc  = 1'b0,
  /// Disable checks, handle unsupported transfers as bypass instead of reporting an error
  parameter bit          DisableChecks = 1'b0,
  // AXI Bus Types
  parameter int unsigned AddrWidth     = 32'd0,
  parameter int unsigned DataWidth     = 32'd0,
  parameter int unsigned IdWidth       = 32'd0,
  /// Retained for compatibility with existing instantiations.
  parameter int unsigned AxiLookBits   = IdWidth,
  parameter int unsigned UserWidth     = 32'd0,
  parameter type         axi_req_t     = logic,
  parameter type         axi_resp_t    = logic,
  parameter type         axi_aw_chan_t = logic,
  parameter type         axi_w_chan_t  = logic,
  parameter type         axi_b_chan_t  = logic,
  parameter type         axi_ar_chan_t = logic,
  parameter type         axi_r_chan_t  = logic
) (
  input  logic  clk_i,
  input  logic  rst_ni,

  // length
  input  axi_pkg::len_t len_limit_i,

  // Input / Slave Port
  input  axi_req_t  slv_req_i,
  output axi_resp_t slv_resp_o,

  // Output / Master Port
  output axi_req_t  mst_req_o,
  input  axi_resp_t mst_resp_i
);

  // Route supported bursts to the fragmenter and rejected bursts to the local responder.
  axi_req_t   slv_req,  act_req,  unsupported_req;
  axi_resp_t  slv_resp, act_resp, unsupported_resp;

  axi_multicut #(
    .NoCuts    ( CutPath  ),
    .aw_chan_t ( axi_aw_chan_t ),
    .w_chan_t  ( axi_w_chan_t  ),
    .b_chan_t  ( axi_b_chan_t  ),
    .ar_chan_t ( axi_ar_chan_t ),
    .r_chan_t  ( axi_r_chan_t  ),
    .req_t     ( axi_req_t     ),
    .resp_t    ( axi_resp_t    )
  ) i_axi_multicut (
    .clk_i,
    .rst_ni,
    .slv_req_i ,
    .slv_resp_o,
    .mst_req_o   ( slv_req  ),
    .mst_resp_i  ( slv_resp )
  );

  logic sel_aw_unsupported, sel_ar_unsupported;
  // Ordinary traffic has a single destination. Drain its direction before
  // accepting a rejected Ax, then give the local responder exclusive use of
  // that direction until its final response is accepted.
  typedef logic [$clog2(MaxReadTxns + 1)-1:0] read_count_t;
  typedef logic [$clog2(MaxWriteTxns + 1)-1:0] write_count_t;
  read_count_t reads_q;
  write_count_t writes_q, write_data_q;
  logic error_read_q, error_write_q;
  logic normal_ar, normal_aw, normal_rlast, normal_b, normal_wlast;
  logic reserve_write_data, aw_offered_q;
  logic accept_error_read, accept_error_write;

  assign normal_ar = act_req.ar_valid && act_resp.ar_ready;
  assign normal_aw = act_req.aw_valid && act_resp.aw_ready;
  assign normal_rlast = act_resp.r_valid && act_resp.r.last && act_req.r_ready;
  assign normal_b = act_resp.b_valid && act_req.b_ready;
  assign normal_wlast = act_req.w_valid && act_req.w.last && act_resp.w_ready;
  assign accept_error_read = unsupported_req.ar_valid && unsupported_resp.ar_ready;
  assign accept_error_write = unsupported_req.aw_valid && unsupported_resp.aw_ready;

  // Reserve the W route when AW is first offered. A destination may wait
  // for W before accepting AW, and W may reach us before any AW is offered.
  assign reserve_write_data = act_req.aw_valid && !aw_offered_q;
  `FF(aw_offered_q, act_req.aw_valid && !normal_aw, 1'b0, clk_i, rst_ni)

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      reads_q <= '0;
      writes_q <= '0;
      write_data_q <= '0;
      error_read_q <= 1'b0;
      error_write_q <= 1'b0;
    end else begin
      if (normal_ar != normal_rlast)
        reads_q <= normal_ar ? reads_q + 1'b1 : reads_q - 1'b1;
      if (normal_aw != normal_b)
        writes_q <= normal_aw ? writes_q + 1'b1 : writes_q - 1'b1;
      if (reserve_write_data != normal_wlast)
        write_data_q <= reserve_write_data ? write_data_q + 1'b1 : write_data_q - 1'b1;
      if (accept_error_read)
        error_read_q <= 1'b1;
      else if (unsupported_resp.r_valid && unsupported_resp.r.last && unsupported_req.r_ready)
        error_read_q <= 1'b0;
      if (accept_error_write)
        error_write_q <= 1'b1;
      else if (unsupported_resp.b_valid && unsupported_req.b_ready)
        error_write_q <= 1'b0;
    end
  end

  always_comb begin
    act_req = slv_req;
    unsupported_req = '0;
    slv_resp = act_resp;

    act_req.ar_valid = slv_req.ar_valid && !sel_ar_unsupported && !error_read_q &&
                       (reads_q < read_count_t'(MaxReadTxns));
    slv_resp.ar_ready = act_resp.ar_ready && !sel_ar_unsupported && !error_read_q &&
                       (reads_q < read_count_t'(MaxReadTxns));
    if (sel_ar_unsupported && !error_read_q && reads_q == '0) begin
      unsupported_req.ar = slv_req.ar;
      unsupported_req.ar_valid = slv_req.ar_valid;
      slv_resp.ar_ready = unsupported_resp.ar_ready;
    end
    if (error_read_q) begin
      act_req.r_ready = 1'b0;
      unsupported_req.r_ready = slv_req.r_ready;
      slv_resp.r = unsupported_resp.r;
      slv_resp.r_valid = unsupported_resp.r_valid;
    end

    act_req.aw_valid = slv_req.aw_valid && !sel_aw_unsupported && !error_write_q &&
                       (writes_q < write_count_t'(MaxWriteTxns));
    slv_resp.aw_ready = act_resp.aw_ready && !sel_aw_unsupported && !error_write_q &&
                       (writes_q < write_count_t'(MaxWriteTxns));
    if (sel_aw_unsupported && !error_write_q && writes_q == '0) begin
      unsupported_req.aw = slv_req.aw;
      unsupported_req.aw_valid = slv_req.aw_valid;
      slv_resp.aw_ready = unsupported_resp.aw_ready;
    end
    act_req.w_valid = slv_req.w_valid && write_data_q != '0 && !error_write_q;
    slv_resp.w_ready = act_resp.w_ready && write_data_q != '0 && !error_write_q;
    if (error_write_q) begin
      act_req.b_ready = 1'b0;
      unsupported_req.w = slv_req.w;
      unsupported_req.w_valid = slv_req.w_valid;
      unsupported_req.b_ready = slv_req.b_ready;
      slv_resp.w_ready = unsupported_resp.w_ready;
      slv_resp.b = unsupported_resp.b;
      slv_resp.b_valid = unsupported_resp.b_valid;
    end
  end

  // Define supported transactions.
  function bit txn_supported(axi_pkg::atop_t atop, axi_pkg::burst_t burst, axi_pkg::cache_t cache,
      axi_pkg::len_t len, axi_pkg::len_t len_limit);

    
    // if the splitter does not touch the transaction: allow it
    if (len <= len_limit) begin
      return 1'b1;

    //
    end else begin

      // Wrapping bursts are currently not supported to be split
      if (burst == axi_pkg::BURST_WRAP) return 1'b0;

      // ATOP bursts are not supported.
      if (atop != '0 & len > 0) return 1'b0;

      // The AXI Spec (A3.4.1) only allows splitting non-modifiable transactions ..
      if (!axi_pkg::modifiable(cache)) begin
        // .. if they are INCR bursts and longer than 16 beats.
        return (burst == axi_pkg::BURST_INCR) & (len > 16);
      end

      // All other transactions are supported for splitting.
      return 1'b1;
    end
  endfunction


  assign sel_aw_unsupported = DisableChecks ? 1'b0 : ~txn_supported(slv_req.aw.atop,
                                              slv_req.aw.burst, slv_req.aw.cache, slv_req.aw.len,
                                              len_limit_i);

  assign sel_ar_unsupported = DisableChecks ? 1'b0 : ~txn_supported('0, slv_req.ar.burst,
                                              slv_req.ar.cache, slv_req.ar.len, len_limit_i);

  // Respond to unsupported transactions with slave errors.
  axi_err_slv #(
    .AxiIdWidth ( IdWidth               ),
    .req_t      ( axi_req_t             ),
    .resp_t     ( axi_resp_t            ),
    .Resp       ( axi_pkg::RESP_SLVERR  ),
    .ATOPs      ( 1'b0                  ),  // The burst splitter does not support ATOPs.
    .MaxTrans   ( 1                     )   // Splitting bursts implies a low-performance bus.
  ) i_err_slv (
    .clk_i,
    .rst_ni,
    .test_i     ( 1'b0              ),
    .slv_req_i  ( unsupported_req   ),
    .slv_resp_o ( unsupported_resp  )
  );

  // --------------------------------------------------
  // AW Channel
  // --------------------------------------------------
  logic           w_cnt_dec, w_cnt_req, w_cnt_gnt, w_cnt_err;
  axi_pkg::len_t  w_cnt_len;
  axi_burst_splitter_gran_ax_chan #(
    .chan_t   ( axi_aw_chan_t ),
    .IdWidth  ( IdWidth       ),
    .MaxTxns  ( MaxWriteTxns  ),
    .MaxSplitTxns ( MaxSplitWriteTxns ),
    .CutPath  ( CutPath       ),
    .FullBW   ( FullBW        )
  ) i_axi_burst_splitter_gran_aw_chan (
    .clk_i,
    .rst_ni,
    .len_limit_i,
    .ax_i           ( act_req.aw           ),
    .ax_valid_i     ( act_req.aw_valid     ),
    .ax_ready_o     ( act_resp.aw_ready    ),
    .ax_o           ( mst_req_o.aw         ),
    .ax_valid_o     ( mst_req_o.aw_valid   ),
    .ax_ready_i     ( mst_resp_i.aw_ready  ),
    .cnt_id_i       ( mst_resp_i.b.id      ),
    .cnt_len_o      ( w_cnt_len            ),
    .cnt_set_err_i  ( mst_resp_i.b.resp[1] ),
    .cnt_err_o      ( w_cnt_err            ),
    .cnt_dec_i      ( w_cnt_dec            ),
    .cnt_req_i      ( w_cnt_req            ),
    .cnt_gnt_o      ( w_cnt_gnt            )
  );

  // --------------------------------------------------
  // W Channel
  // --------------------------------------------------
  // keep a state where we are in the fragmentation of the w
  axi_pkg::len_t w_len_d, w_len_q;
  logic          w_len_vld_q, w_len_vld_d;


  // Feed through, except `last`, which needs to be modified
  always_comb begin : proc_w_frag
    mst_req_o.w        = act_req.w;
    w_len_d            = w_len_q;
    w_len_vld_d        = w_len_vld_q;
    // the entire detection machine is only required if len_limit > 0
    if (len_limit_i != 8'h00) begin
      // In the case we are in the granular mode: last is from req or when w_len valid and '0.
      mst_req_o.w.last = (w_len_vld_q & (w_len_q == 8'h00)) | act_req.w.last;
      // only advance the machine if w ready and valid
      if (act_resp.w_ready & act_req.w_valid)  begin
        // the counter is not yet valid, set it to valid and initialize
        if (!w_len_vld_q) begin
          w_len_vld_d = 1'b1;
          w_len_d     = len_limit_i - 8'h01;
        end else begin
          w_len_d = w_len_q - 8'h01;
          // in the last case, reinitialize the counter
          if (w_len_q == 8'h00) begin
            w_len_d          = len_limit_i;
          end
        end
        // final overwrite. if a downstream last comes, the counter is invalid and set to 0
        if (act_req.w.last) begin
          w_len_vld_d  = 1'b0;
          w_len_d      = 8'h00;
        end
      end
    end else begin
      // we operate in the legacy mode -> every w is last
      mst_req_o.w.last = 1'b1;
    end
  end

  assign mst_req_o.w_valid  = act_req.w_valid;
  assign act_resp.w_ready   = mst_resp_i.w_ready;

  // --------------------------------------------------
  // B Channel
  // --------------------------------------------------
  // Filter B response, except for the last one
  enum logic {BReady, BWait} b_state_d, b_state_q;
  logic b_err_d, b_err_q;
  always_comb begin
    mst_req_o.b_ready = 1'b0;
    act_resp.b        = '0;
    act_resp.b_valid  = 1'b0;
    w_cnt_dec         = 1'b0;
    w_cnt_req         = 1'b0;
    b_err_d           = b_err_q;
    b_state_d         = b_state_q;

    unique case (b_state_q)
      BReady: begin
        if (mst_resp_i.b_valid) begin
          w_cnt_req = 1'b1;
          if (w_cnt_gnt) begin
            if (w_cnt_len < ({1'b0, len_limit_i} + 9'h001)) begin
              act_resp.b = mst_resp_i.b;
              // Keep this B's own error response (e.g. DECERR); an earlier fragment's error
              // turns an OKAY into SLVERR.
              if (w_cnt_err && !mst_resp_i.b.resp[1]) begin
                act_resp.b.resp = axi_pkg::RESP_SLVERR;
              end
              act_resp.b_valid  = 1'b1;
              w_cnt_dec         = 1'b1;
              if (act_req.b_ready) begin
                mst_req_o.b_ready = 1'b1;
              end else begin
                b_state_d = BWait;
                b_err_d   = w_cnt_err;
              end
            end else begin
              mst_req_o.b_ready = 1'b1;
              w_cnt_dec         = 1'b1;
            end
          end
        end
      end
      BWait: begin
        act_resp.b = mst_resp_i.b;
        if (b_err_q && !mst_resp_i.b.resp[1]) begin
          act_resp.b.resp = axi_pkg::RESP_SLVERR;
        end
        act_resp.b_valid  = 1'b1;
        if (mst_resp_i.b_valid && act_req.b_ready) begin
          mst_req_o.b_ready = 1'b1;
          b_state_d         = BReady;
        end
      end
      default: /*do nothing*/;
    endcase
  end

  // --------------------------------------------------
  // AR Channel
  // --------------------------------------------------
  // See description of `ax_chan` module.
  logic           r_cnt_dec, r_cnt_req, r_cnt_gnt;
  axi_pkg::len_t  r_cnt_len;
  axi_burst_splitter_gran_ax_chan #(
    .chan_t   ( axi_ar_chan_t ),
    .IdWidth  ( IdWidth       ),
    .MaxTxns  ( MaxReadTxns   ),
    .MaxSplitTxns ( MaxSplitReadTxns ),
    .CutPath  ( CutPath || CutReadAlloc ),
    .FullBW   ( FullBW        )
  ) i_axi_burst_splitter_gran_ar_chan (
    .clk_i,
    .rst_ni,
    .len_limit_i,
    .ax_i           ( act_req.ar          ),
    .ax_valid_i     ( act_req.ar_valid    ),
    .ax_ready_o     ( act_resp.ar_ready   ),
    .ax_o           ( mst_req_o.ar        ),
    .ax_valid_o     ( mst_req_o.ar_valid  ),
    .ax_ready_i     ( mst_resp_i.ar_ready ),
    .cnt_id_i       ( mst_resp_i.r.id     ),
    .cnt_len_o      ( r_cnt_len           ),
    .cnt_set_err_i  ( 1'b0                ),
    .cnt_err_o      (                     ),
    .cnt_dec_i      ( r_cnt_dec           ),
    .cnt_req_i      ( r_cnt_req           ),
    .cnt_gnt_o      ( r_cnt_gnt           )
  );

  // --------------------------------------------------
  // R Channel
  // --------------------------------------------------
  // Reconstruct `last`, feed rest through.
  logic r_last_d, r_last_q;
  enum logic {RFeedthrough, RWait} r_state_d, r_state_q;
  always_comb begin
    r_cnt_dec         = 1'b0;
    r_cnt_req         = 1'b0;
    r_last_d          = r_last_q;
    r_state_d         = r_state_q;
    mst_req_o.r_ready = 1'b0;
    act_resp.r        = mst_resp_i.r;
    act_resp.r.last   = 1'b0;
    act_resp.r_valid  = 1'b0;

    unique case (r_state_q)
      RFeedthrough: begin
        // If downstream has an R beat and the R counters can give us the remaining length of
        // that burst, ...
        if (mst_resp_i.r_valid) begin
          // if downstream is last
          if (mst_resp_i.r.last) begin
            r_cnt_req = 1'b1;
            if (r_cnt_gnt) begin
              r_last_d = (r_cnt_len < ({1'b0, len_limit_i} + 9'h001));
              act_resp.r.last   = r_last_d;
              // Decrement the counter.
              r_cnt_dec         = 1'b1;
              // Try to forward the beat upstream.
              act_resp.r_valid  = 1'b1;
              if (act_req.r_ready) begin
                // Acknowledge downstream.
                mst_req_o.r_ready = 1'b1;
              end else begin
                // Wait for upstream to become ready.
                r_state_d = RWait;
              end
            end
          end else begin
            // downstream was not last, just a normal read to pass through
            r_last_d = 1'b0;
            act_resp.r.last   = r_last_d;
            // Try to forward the beat upstream.
            act_resp.r_valid  = 1'b1;
            if (act_req.r_ready) begin
              // Acknowledge downstream.
              mst_req_o.r_ready = 1'b1;
            end else begin
              // Wait for upstream to become ready.
              r_state_d = RWait;
            end
          end
        end
      end
      RWait: begin
        act_resp.r.last   = r_last_q;
        act_resp.r_valid  = mst_resp_i.r_valid;
        if (mst_resp_i.r_valid && act_req.r_ready) begin
          mst_req_o.r_ready = 1'b1;
          r_state_d         = RFeedthrough;
        end
      end
      default: /*do nothing*/;
    endcase
  end

  // --------------------------------------------------
  // Flip-Flops
  // --------------------------------------------------
  `FF(b_err_q, b_err_d, 1'b0, clk_i, rst_ni)
  `FF(b_state_q, b_state_d, BReady, clk_i, rst_ni)
  `FF(r_last_q, r_last_d, 1'b0, clk_i, rst_ni)
  `FF(r_state_q, r_state_d, RFeedthrough, clk_i, rst_ni)
  `FF(w_len_q, w_len_d, 8'h00, clk_i, rst_ni)
  `FF(w_len_vld_q, w_len_vld_d, 1'b0, clk_i, rst_ni)

  // --------------------------------------------------
  // Assumptions and assertions
  // --------------------------------------------------
  `ifndef VERILATOR
  `ifndef XILINX_SIMULATOR
  // pragma translate_off
  default disable iff (!rst_ni);
  // Inputs
  assume property (@(posedge clk_i) slv_req_i.aw_valid |->
      txn_supported(slv_req_i.aw.atop, slv_req_i.aw.burst, slv_req_i.aw.cache, slv_req_i.aw.len,
                    len_limit_i)
    ) else $warning("Unsupported AW transaction received, returning slave error!");
  assume property (@(posedge clk_i) slv_req_i.ar_valid |->
      txn_supported('0, slv_req_i.ar.burst, slv_req_i.ar.cache, slv_req_i.ar.len, len_limit_i)
    ) else $warning("Unsupported AR transaction received, returning slave error!");
  // Outputs
  assert property (@(posedge clk_i) mst_req_o.aw_valid |-> mst_req_o.aw.len <= len_limit_i)
    else $fatal(1, "AW burst longer than a single beat emitted!");
  assert property (@(posedge clk_i) mst_req_o.ar_valid |-> mst_req_o.ar.len <= len_limit_i)
    else $fatal(1, "AR burst longer than a single beat emitted!");
  // pragma translate_on
  `endif
  `endif

endmodule



/// Internal module of [`axi_burst_splitter_gran`](module.axi_burst_splitter_gran) to control
/// Ax channels.
///
/// Store burst lengths in counters, which are associated to AXI IDs through ID queues (to allow
/// reordering of responses w.r.t. requests).
module axi_burst_splitter_gran_ax_chan #(
  parameter type         chan_t  = logic,
  parameter int unsigned IdWidth = 32'd0,
  parameter int unsigned MaxTxns = 32'd0,
  parameter int unsigned MaxSplitTxns = MaxTxns,
  parameter bit          CutPath =  1'b0,
  parameter bit          FullBW  =  1'b0,
  parameter type         id_t    = logic[IdWidth-1:0]
) (
  input  logic          clk_i,
  input  logic          rst_ni,

  // length
  input  axi_pkg::len_t len_limit_i,

  input  chan_t         ax_i,
  input  logic          ax_valid_i,
  output logic          ax_ready_o,
  output chan_t         ax_o,
  output logic          ax_valid_o,
  input  logic          ax_ready_i,

  input  id_t           cnt_id_i,
  output axi_pkg::len_t cnt_len_o,
  input  logic          cnt_set_err_i,
  output logic          cnt_err_o,
  input  logic          cnt_dec_i,
  input  logic          cnt_req_i,
  output logic          cnt_gnt_o
);

  typedef logic[IdWidth-1:0]           cnt_id_t;
  typedef logic[$bits(axi_pkg::len_t):0] num_beats_t;

  chan_t      ax_d, ax_q;
  // keep the number of remaining beats. != len
  num_beats_t num_beats_d, num_beats_q;
  // maximum number of beats to subtract in one go
  num_beats_t max_beats;


  logic cnt_alloc_req, cnt_alloc_gnt;
  axi_burst_splitter_gran_counters #(
    .MaxTxns ( MaxTxns  ),
    .MaxSplitTxns ( MaxSplitTxns ),
    .IdWidth ( IdWidth  ),
    .CutPath ( CutPath  ),
    .FullBW  ( FullBW   )
  ) i_axi_burst_splitter_gran_counters (
    .clk_i,
    .rst_ni,
    .alloc_id_i     ( ax_i.id       ),
    .alloc_len_i    ( ax_i.len      ),
    .alloc_split_i  ( ax_i.len > len_limit_i ),
    .alloc_req_i    ( cnt_alloc_req ),
    .alloc_gnt_o    ( cnt_alloc_gnt ),
    .cnt_id_i       ( cnt_id_i      ),
    .cnt_len_o      ( cnt_len_o     ),
    .cnt_set_err_i  ( cnt_set_err_i ),
    .cnt_err_o      ( cnt_err_o     ),
    .cnt_dec_i      ( cnt_dec_i     ),
    .cnt_delta_i    ( max_beats     ),
    .cnt_req_i      ( cnt_req_i     ),
    .cnt_gnt_o      ( cnt_gnt_o     )
  );

  // assign the max_beats depending on the limit value. Limit value is given as an AXI len.
  // limit = 0 means one beat each AX
  assign max_beats = {1'b0, len_limit_i} + 9'h001;

  enum logic {Idle, Busy} state_d, state_q;
  always_comb begin
    cnt_alloc_req = 1'b0;
    ax_d          = ax_q;
    state_d       = state_q;
    num_beats_d   = num_beats_q;
    ax_o          = '0;
    ax_valid_o    = 1'b0;
    ax_ready_o    = 1'b0;
    unique case (state_q)
      Idle: begin
        if (ax_valid_i && cnt_alloc_gnt) begin

          // No splitting required -> feed through.
          if (ax_i.len <= len_limit_i) begin
            ax_o          = ax_i;
            ax_valid_o    = 1'b1;
            // As soon as downstream is ready, allocate a counter and acknowledge upstream.
            if (ax_ready_i) begin
              cnt_alloc_req = 1'b1;
              ax_ready_o    = 1'b1;
            end

          // Splitting required.
          end else begin
            // Store Ax, allocate a counter, and acknowledge upstream.
            ax_d          = ax_i;
            cnt_alloc_req = 1'b1;
            ax_ready_o    = 1'b1;
            // As burst is too long, we will need to send multiple
            state_d = Busy;
            num_beats_d = ({1'b0, ax_i.len} + 9'h001);
            // Try to feed first burst through.
            ax_o          = ax_d;
            // if we are here we can send the length limit once for sure
            ax_o.len      = len_limit_i;
            ax_valid_o    = 1'b1;
            if (ax_ready_i) begin
              // Reduce number of bursts still to be sent by one and increment address.
              num_beats_d = ({1'b0, ax_i.len} + 9'h001) - max_beats;
              if (ax_d.burst == axi_pkg::BURST_INCR) begin
                // Align
                ax_d.addr = axi_pkg::aligned_addr(axi_pkg::largest_addr_t'(ax_d.addr), ax_d.size);
                // modify the address
                ax_d.addr += (1 << ax_d.size) * max_beats;
              end
            end
          end
        end
      end
      Busy: begin
        // Sent next burst from split.
        ax_o       = ax_q;
        ax_valid_o = 1'b1;
        // emit the proper length
        if (num_beats_q <= max_beats) begin
          // this is the remainder
          ax_o.len = axi_pkg::len_t'(num_beats_q - 9'h001);
        end else begin
          ax_o.len = len_limit_i;
        end
        // next state
        if (ax_ready_i) begin
          if (num_beats_q <= max_beats) begin
            // If this was the last burst, go back to idle.
            state_d = Idle;
          end else begin
            // Otherwise, continue with the next burst.
            num_beats_d = num_beats_q - max_beats;
            if (ax_q.burst == axi_pkg::BURST_INCR) begin
              ax_d.addr = axi_pkg::aligned_addr(axi_pkg::largest_addr_t'(ax_q.addr), ax_q.size);
              ax_d.addr += (1 << ax_q.size) * max_beats;
            end
          end
        end
      end
      default: /*do nothing*/;
    endcase
  end

  // registers
  `FF(ax_q, ax_d, '0, clk_i, rst_ni)
  `FF(state_q, state_d, Idle, clk_i, rst_ni)
  `FF(num_beats_q, num_beats_d, 9'h000, clk_i, rst_ni)
endmodule



/// Internal module of [`axi_burst_splitter_gran`](module.axi_burst_splitter_gran) to order
/// transactions.
module axi_burst_splitter_gran_counters #(
  parameter int unsigned MaxTxns = 32'd0,
  parameter int unsigned MaxSplitTxns = MaxTxns,
  parameter int unsigned IdWidth = 32'd0,
  parameter bit          CutPath =  1'b0,
  parameter bit          FullBW  =  1'b0,
  parameter type         id_t    = logic [IdWidth-1:0],
  parameter type         cnt_t   = logic [$bits(axi_pkg::len_t):0]
) (
  input  logic          clk_i,
  input  logic          rst_ni,

  input  id_t           alloc_id_i,
  input  axi_pkg::len_t alloc_len_i,
  input  logic          alloc_split_i,
  input  logic          alloc_req_i,
  output logic          alloc_gnt_o,

  input  id_t           cnt_id_i,
  output axi_pkg::len_t cnt_len_o,
  input  logic          cnt_set_err_i,
  output logic          cnt_err_o,
  input  logic          cnt_dec_i,
  input  cnt_t          cnt_delta_i,
  input  logic          cnt_req_i,
  output logic          cnt_gnt_o
);

  localparam int unsigned SlotWidth = MaxSplitTxns > 1 ? $clog2(MaxSplitTxns) : 1;
  typedef logic [SlotWidth-1:0] slot_t;
  typedef struct packed {
    logic split;
    slot_t slot;
  } order_t;
  typedef struct packed {
    id_t id;
    axi_pkg::len_t len;
    order_t order;
  } alloc_pld_t;

  alloc_pld_t alloc_pld_in, alloc_pld_out;
  order_t response_order;
  slot_t free_slot;
  logic [MaxSplitTxns-1:0] split_valid_d, split_valid_q;
  logic [MaxSplitTxns-1:0] cnt_dec, cnt_set, err_d, err_q;
  cnt_t [MaxSplitTxns-1:0] cnt_oup;
  logic alloc_req, alloc_gnt, ingress_ready, can_admit, retire;

  if (MaxSplitTxns == 1) begin : gen_single_slot
    assign free_slot = '0;
  end else begin : gen_find_free_slot
    lzc #(
      .WIDTH ( MaxSplitTxns ),
      .MODE  ( 1'b0         )
    ) i_lzc (
      .in_i    ( ~split_valid_q ),
      .cnt_o   ( free_slot      ),
      .empty_o (                )
    );
  end

  assign alloc_pld_in = '{
    id: alloc_id_i, len: alloc_len_i,
    order: '{split: alloc_split_i, slot: alloc_split_i ? free_slot : '0}
  };

  // Reserve a slot at the upstream Ax handshake, before any fragment can reach
  // the downstream bus. The optional allocation cut carries the reserved index.
  if (CutPath) begin : gen_spill
    localparam int unsigned CountWidth = $clog2(MaxTxns + 1);
    logic [CountWidth-1:0] order_count_q;
    assign can_admit = (!alloc_split_i || !(&split_valid_q)) &&
                       (order_count_q < CountWidth'(MaxTxns));
    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) order_count_q <= '0;
      else if ((alloc_req_i && alloc_gnt_o) != retire)
        order_count_q <= retire ? order_count_q - 1'b1 : order_count_q + 1'b1;
    end
    spill_register #(
      .T      ( alloc_pld_t ),
      .Bypass ( 1'b0        )
    ) i_spill_register_alloc (
      .clk_i,
      .rst_ni,
      .valid_i ( alloc_req_i && can_admit ),
      .ready_o ( ingress_ready           ),
      .data_i  ( alloc_pld_in             ),
      .valid_o ( alloc_req                ),
      .ready_i ( alloc_gnt                ),
      .data_o  ( alloc_pld_out            )
    );
  end else begin : gen_no_spill
    assign can_admit = !alloc_split_i || !(&split_valid_q);
    assign alloc_req = alloc_req_i && can_admit;
    assign ingress_ready = alloc_gnt;
    assign alloc_pld_out = alloc_pld_in;
  end
  assign alloc_gnt_o = ingress_ready && can_admit;

  for (genvar i = 0; i < MaxSplitTxns; i++) begin : gen_cnt
    delta_counter #(
      .WIDTH ( $bits(cnt_t) )
    ) i_cnt (
      .clk_i,
      .rst_ni,
      .clear_i    ( 1'b0                               ),
      .en_i       ( cnt_dec[i]                         ),
      .load_i     ( cnt_set[i]                         ),
      .down_i     ( 1'b1                               ),
      .delta_i    ( cnt_delta_i                        ),
      .d_i        ( cnt_t'(alloc_pld_out.len) + 1'b1   ),
      .q_o        ( cnt_oup[i]                         ),
      .overflow_o (                                    )
    );
  end

  logic idq_inp_req, idq_inp_gnt,
        idq_oup_gnt, idq_oup_valid, idq_oup_pop;
  axi_id_queue #(
    .ID_WIDTH ( $bits(id_t) ),
    .CAPACITY ( MaxTxns     ),
    .FULL_BW  ( FullBW      ),
    .data_t   ( order_t     )
  ) i_idq (
    .clk_i,
    .rst_ni,
    .inp_id_i         ( alloc_pld_out.id ),
    .inp_data_i       ( alloc_pld_out.order ),
    .inp_req_i        ( idq_inp_req   ),
    .inp_gnt_o        ( idq_inp_gnt   ),
    .exists_data_i    ( '0            ),
    .exists_mask_i    ( '0            ),
    .exists_req_i     ( 1'b0          ),
    .exists_o         (/* keep open */),
    .exists_gnt_o     (/* keep open */),
    .oup_id_i         ( cnt_id_i      ),
    .oup_pop_i        ( idq_oup_pop   ),
    .oup_req_i        ( cnt_req_i     ),
    .oup_data_o       ( response_order ),
    .oup_data_valid_o ( idq_oup_valid ),
    .oup_gnt_o        ( idq_oup_gnt   ),
    .full_o           (/* keep open */),
    .empty_o          (/* keep open */)
  );
  assign idq_inp_req = alloc_req & alloc_gnt;
  assign alloc_gnt = idq_inp_gnt;
  assign cnt_gnt_o = idq_oup_gnt & idq_oup_valid;
  // An unsplit record has exactly one completion and no saved fragment error.
  assign cnt_len_o = response_order.split ?
                     axi_pkg::len_t'(cnt_oup[response_order.slot] - 1'b1) : '0;
  assign retire = cnt_req_i && cnt_gnt_o && cnt_dec_i &&
                  (!response_order.split || cnt_len_o < cnt_delta_i);
  assign idq_oup_pop = retire;

  always_comb begin
    split_valid_d = split_valid_q;
    cnt_set = '0;
    cnt_dec = '0;
    err_d = err_q;
    cnt_err_o = 1'b0;
    if (alloc_req_i && alloc_gnt_o && alloc_split_i)
      split_valid_d[free_slot] = 1'b1;
    if (idq_inp_req && alloc_pld_out.order.split) begin
      cnt_set[alloc_pld_out.order.slot] = 1'b1;
      err_d[alloc_pld_out.order.slot] = 1'b0;
    end
    if (cnt_req_i && cnt_gnt_o && response_order.split) begin
      cnt_err_o = err_q[response_order.slot] || cnt_set_err_i;
      if (cnt_set_err_i) err_d[response_order.slot] = 1'b1;
      if (retire) split_valid_d[response_order.slot] = 1'b0;
      else if (cnt_dec_i) cnt_dec[response_order.slot] = 1'b1;
    end
  end

  `FF(split_valid_q, split_valid_d, '0, clk_i, rst_ni)
  `FF(err_q, err_d, '0, clk_i, rst_ni)

  `ifndef VERILATOR
  // pragma translate_off
  assume property (@(posedge clk_i) idq_oup_gnt |-> idq_oup_valid)
    else $warning("Invalid output at ID queue, read not granted!");
  // pragma translate_on
  `endif

endmodule

// One completion slot per direction with a shared fragment generator.
module axi_burst_splitter_gran_paired #(
  /// Maximum number of AXI read bursts outstanding at the same time
  parameter int unsigned MaxReadTxns   = 32'd0,
  /// Maximum number of AXI write bursts outstanding at the same time
  parameter int unsigned MaxWriteTxns  = 32'd0,
  /// Cut paths through the IP
  parameter bit          CutPath       = 1'b0,
  /// Disable checks, handle unsupported transfers as bypass instead of reporting an error
  parameter bit          DisableChecks = 1'b0,
  // AXI Bus Types
  parameter int unsigned AddrWidth     = 32'd0,
  parameter int unsigned DataWidth     = 32'd0,
  parameter int unsigned IdWidth       = 32'd0,
  parameter int unsigned UserWidth     = 32'd0,
  parameter type         axi_req_t     = logic,
  parameter type         axi_resp_t    = logic,
  parameter type         axi_aw_chan_t = logic,
  parameter type         axi_w_chan_t  = logic,
  parameter type         axi_b_chan_t  = logic,
  parameter type         axi_ar_chan_t = logic,
  parameter type         axi_r_chan_t  = logic
) (
  input  logic  clk_i,
  input  logic  rst_ni,

  // length
  input  axi_pkg::len_t len_limit_i,

  // Input / Slave Port
  input  axi_req_t  slv_req_i,
  output axi_resp_t slv_resp_o,

  // Output / Master Port
  output axi_req_t  mst_req_o,
  input  axi_resp_t mst_resp_i
);

  axi_req_t slv_req;
  axi_resp_t slv_resp;

  axi_multicut #(
    .NoCuts    ( CutPath  ),
    .aw_chan_t ( axi_aw_chan_t ),
    .w_chan_t  ( axi_w_chan_t  ),
    .b_chan_t  ( axi_b_chan_t  ),
    .ar_chan_t ( axi_ar_chan_t ),
    .r_chan_t  ( axi_r_chan_t  ),
    .req_t     ( axi_req_t     ),
    .resp_t    ( axi_resp_t    )
  ) i_axi_multicut (
    .clk_i,
    .rst_ni,
    .slv_req_i ,
    .slv_resp_o,
    .mst_req_o   ( slv_req  ),
    .mst_resp_i  ( slv_resp )
  );

  typedef logic [IdWidth-1:0] id_t;
  typedef logic [8:0] beats_t;
  typedef logic [$clog2(MaxWriteTxns+1)-1:0] credits_t;
  localparam int AxWidth = $bits(axi_aw_chan_t) > $bits(axi_ar_chan_t) ?
                           $bits(axi_aw_chan_t) : $bits(axi_ar_chan_t);

  function automatic logic supported(axi_pkg::atop_t atop, axi_pkg::burst_t burst,
                                     axi_pkg::cache_t cache, axi_pkg::len_t len);
    return DisableChecks || len <= len_limit_i ||
        (burst != axi_pkg::BURST_WRAP && atop == '0 &&
         (axi_pkg::modifiable(cache) || (burst == axi_pkg::BURST_INCR && len > 16)));
  endfunction

  beats_t limit;
  assign limit = beats_t'(len_limit_i) + 1'b1;

  // Track one ID per accepted original request, including splits and local errors.
  // Completions with the same ID are interchangeable in these tables.
  logic ar_room, ar_id_busy, aw_room, aw_id_busy;
  logic push_ar, push_aw, accept_aw, pop_r, pop_b;
  axi_burst_splitter_gran_ids #(.Depth(MaxReadTxns), .id_t(id_t)) i_read_ids (
    .clk_i, .rst_ni, .request_id_i(slv_req.ar.id), .busy_o(ar_id_busy), .room_o(ar_room),
    .push_i(push_ar), .response_id_i(slv_resp.r.id), .pop_i(pop_r)
  );
  axi_burst_splitter_gran_ids #(.Depth(MaxWriteTxns), .id_t(id_t)) i_write_ids (
    .clk_i, .rst_ni, .request_id_i(slv_req.aw.id), .busy_o(aw_id_busy), .room_o(aw_room),
    .push_i(accept_aw), .response_id_i(slv_resp.b.id), .pop_i(pop_b)
  );

  logic rd_busy_q, wr_busy_q, split_write_q, issuing;
  id_t rd_id_q, wr_id_q;
  logic [AxWidth-1:0] ax_q;
  logic [AddrWidth-1:0] addr_q;
  logic [AddrWidth-1:0] next_addr;
  axi_pkg::size_t size_q;
  axi_pkg::burst_t burst_q;
  beats_t issue_left_q, rd_left_q, wr_left_q, write_left_q, fragment;
  logic aw_sent_q, w_sent_q, error_seen_q;
  logic issue_fragment, split_aw_hs, split_w_hs, split_w_last, split_b_hs, split_r_hs;
  logic read_candidate, write_candidate, last_split_write_q;
  logic start_ar, start_aw, split_response_r, split_response_b, final_r, final_b;
  axi_ar_chan_t fragment_ar;
  axi_aw_chan_t fragment_aw;

  assign issuing = issue_left_q != '0;
  assign fragment = issue_left_q > limit ? limit : issue_left_q;
  // INCR fragments of a legal request remain on the original 4 KiB page.
  localparam int PageBits = AddrWidth < 12 ? AddrWidth : 12;
  always_comb begin
    next_addr = addr_q;
    if (burst_q == axi_pkg::BURST_INCR)
      next_addr[PageBits-1:0] =
          PageBits'(axi_pkg::aligned_addr(axi_pkg::largest_addr_t'(addr_q[PageBits-1:0]), size_q))
          + ((PageBits'(limit)) << size_q);
  end
  assign fragment_ar = make_ar();
  function automatic axi_ar_chan_t make_ar();
    axi_ar_chan_t a;
    a = axi_ar_chan_t'(ax_q);
    a.addr = addr_q;
    a.len = axi_pkg::len_t'(fragment - 1'b1);
    return a;
  endfunction
  assign fragment_aw = make_aw();
  function automatic axi_aw_chan_t make_aw();
    axi_aw_chan_t a;
    a = axi_aw_chan_t'(ax_q);
    a.addr = addr_q;
    a.len = axi_pkg::len_t'(fragment - 1'b1);
    return a;
  endfunction

  logic error_read_q, error_write_q, error_w_done_q;
  id_t error_r_id_q, error_b_id_q;
  beats_t error_r_left_q;
  logic take_error_ar, take_error_aw, error_r_hs, error_b_hs, error_w_last;
  logic select_error_r, select_error_b, r_locked_q, b_locked_q, r_error_sel_q, b_error_sel_q;
  logic downstream_r_valid, downstream_b_valid;
  logic reject_ar, reject_aw, want_split_ar, want_split_aw, ar_blocked, aw_blocked;
  logic normal_aw_offer, normal_w_last, aw_offered_q, reserve_w;
  credits_t write_credits_q;

  assign reject_ar = !supported('0, slv_req.ar.burst, slv_req.ar.cache, slv_req.ar.len);
  assign reject_aw = !supported(slv_req.aw.atop, slv_req.aw.burst, slv_req.aw.cache, slv_req.aw.len);
  assign want_split_ar = slv_req.ar.len > len_limit_i;
  assign want_split_aw = slv_req.aw.len > len_limit_i;
  assign ar_blocked = (rd_busy_q && rd_id_q == slv_req.ar.id) ||
                      (error_read_q && error_r_id_q == slv_req.ar.id);
  assign aw_blocked = (wr_busy_q && wr_id_q == slv_req.aw.id) ||
                      (error_write_q && error_b_id_q == slv_req.aw.id);

  assign read_candidate = slv_req.ar_valid && want_split_ar && !reject_ar && !ar_id_busy &&
                    !ar_blocked && ar_room && !rd_busy_q && !issuing;
  assign write_candidate = slv_req.aw_valid && want_split_aw && !reject_aw && !aw_id_busy &&
                    !aw_blocked && aw_room && !wr_busy_q && !issuing && write_credits_q == '0 &&
                    !(error_write_q && !error_w_done_q);
  assign start_ar = read_candidate && (!write_candidate || last_split_write_q);
  assign start_aw = write_candidate && (!read_candidate || !last_split_write_q);
  assign take_error_ar = slv_req.ar_valid && reject_ar && !ar_id_busy &&
                         !ar_blocked && ar_room && !error_read_q;
  assign take_error_aw = slv_req.aw_valid && reject_aw && !aw_id_busy &&
                         !aw_blocked && aw_room && !error_write_q && write_credits_q == '0 &&
                         !(issuing && split_write_q);

  assign split_response_r = rd_busy_q && mst_resp_i.r.id == rd_id_q;
  assign split_response_b = wr_busy_q && mst_resp_i.b.id == wr_id_q;
  assign final_r = rd_left_q <= limit && mst_resp_i.r.last;
  assign final_b = wr_left_q <= limit;
  assign downstream_r_valid = mst_resp_i.r_valid;
  assign downstream_b_valid = mst_resp_i.b_valid && (!split_response_b || final_b);
  assign select_error_r = r_locked_q ? r_error_sel_q : error_read_q;
  assign select_error_b = b_locked_q ? b_error_sel_q : error_write_q && error_w_done_q;
  assign split_r_hs = mst_resp_i.r_valid && mst_req_o.r_ready && split_response_r &&
                      mst_resp_i.r.last;
  assign split_b_hs = mst_resp_i.b_valid && mst_req_o.b_ready && split_response_b;
  assign pop_r = slv_resp.r_valid && slv_req.r_ready && slv_resp.r.last;
  assign pop_b = slv_resp.b_valid && slv_req.b_ready;
  assign error_r_hs = select_error_r && slv_req.r_ready;
  assign error_b_hs = select_error_b && slv_req.b_ready;

  assign split_aw_hs = issuing && split_write_q && !aw_sent_q &&
                       mst_req_o.aw_valid && mst_resp_i.aw_ready;
  assign split_w_hs = issuing && split_write_q && !w_sent_q &&
                      mst_req_o.w_valid && mst_resp_i.w_ready;
  assign split_w_last = split_w_hs && write_left_q == 1;
  assign issue_fragment = issuing &&
      (split_write_q ? (aw_sent_q || split_aw_hs) && (w_sent_q || split_w_last) :
                       mst_req_o.ar_valid && mst_resp_i.ar_ready);

  assign normal_aw_offer = slv_req.aw_valid && !reject_aw && !want_split_aw &&
                           !aw_blocked && aw_room &&
                           !(issuing && split_write_q) &&
                           !(error_write_q && !error_w_done_q);
  assign reserve_w = normal_aw_offer && mst_req_o.aw_valid && !aw_offered_q;
  assign push_aw = normal_aw_offer && slv_resp.aw_ready;
  assign push_ar = slv_req.ar_valid && slv_resp.ar_ready;
  assign accept_aw = slv_req.aw_valid && slv_resp.aw_ready;
  assign normal_w_last = write_credits_q != '0 && slv_req.w_valid && slv_req.w.last &&
                         slv_resp.w_ready;
  assign error_w_last = error_write_q && !error_w_done_q && slv_req.w_valid &&
                        slv_req.w.last && slv_resp.w_ready;

  always_comb begin
    mst_req_o = '0;
    slv_resp = '0;
    mst_req_o.ar = slv_req.ar;
    mst_req_o.aw = slv_req.aw;
    mst_req_o.w = slv_req.w;

    // Only one source drives each downstream address channel at any time.
    if (issuing && !split_write_q) begin
      mst_req_o.ar = fragment_ar;
      mst_req_o.ar_valid = 1'b1;
    end else if (!reject_ar && !want_split_ar && !ar_blocked && ar_room) begin
      mst_req_o.ar_valid = slv_req.ar_valid;
      slv_resp.ar_ready = mst_resp_i.ar_ready;
    end
    slv_resp.ar_ready |= start_ar || take_error_ar;

    if (issuing && split_write_q) begin
      mst_req_o.aw = fragment_aw;
      mst_req_o.aw_valid = !aw_sent_q;
      mst_req_o.w_valid = slv_req.w_valid && !w_sent_q;
      mst_req_o.w.last = write_left_q == 1;
      slv_resp.w_ready = !w_sent_q && mst_resp_i.w_ready;
    end else if (error_write_q && !error_w_done_q) begin
      slv_resp.w_ready = 1'b1;
    end else begin
      mst_req_o.aw_valid = normal_aw_offer;
      slv_resp.aw_ready = normal_aw_offer && mst_resp_i.aw_ready;
      if (write_credits_q != '0) begin
        mst_req_o.w_valid = slv_req.w_valid;
        slv_resp.w_ready = mst_resp_i.w_ready;
      end
    end
    slv_resp.aw_ready |= start_aw || take_error_aw;

    if (select_error_r) begin
      slv_resp.r.id = error_r_id_q;
      slv_resp.r.resp = axi_pkg::RESP_SLVERR;
      slv_resp.r.last = error_r_left_q == 1;
      slv_resp.r_valid = 1'b1;
    end else begin
      slv_resp.r = mst_resp_i.r;
      slv_resp.r_valid = downstream_r_valid;
      if (split_response_r) slv_resp.r.last = final_r;
      mst_req_o.r_ready = slv_req.r_ready;
    end

    if (select_error_b) begin
      slv_resp.b.id = error_b_id_q;
      slv_resp.b.resp = axi_pkg::RESP_SLVERR;
      slv_resp.b_valid = 1'b1;
    end else begin
      slv_resp.b = mst_resp_i.b;
      slv_resp.b_valid = downstream_b_valid;
      if (split_response_b && error_seen_q && !mst_resp_i.b.resp[1])
        slv_resp.b.resp = axi_pkg::RESP_SLVERR;
      mst_req_o.b_ready = slv_req.b_ready;
    end
    // Intermediate Bs never appear on the upstream interface.
    if (split_response_b && !final_b) mst_req_o.b_ready = 1'b1;
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rd_busy_q <= 0;
      wr_busy_q <= 0;
      last_split_write_q <= 0;
      split_write_q <= 0;
      rd_id_q <= '0;
      wr_id_q <= '0;
      ax_q <= '0;
      addr_q <= '0;
      size_q <= '0;
      burst_q <= '0;
      issue_left_q <= '0;
      rd_left_q <= '0;
      wr_left_q <= '0;
      write_left_q <= '0;
      aw_sent_q <= 0;
      w_sent_q <= 0;
      error_seen_q <= 0;
      error_read_q <= 0;
      error_write_q <= 0;
      error_w_done_q <= 0;
      error_r_id_q <= '0;
      error_b_id_q <= '0;
      error_r_left_q <= '0;
      write_credits_q <= '0;
      aw_offered_q <= 0;
      r_locked_q <= 0;
      b_locked_q <= 0;
      r_error_sel_q <= 0;
      b_error_sel_q <= 0;
    end else begin
      if (start_ar || start_aw) begin
        last_split_write_q <= start_aw;
        split_write_q <= start_aw;
        ax_q <= start_aw ? AxWidth'(slv_req.aw) : AxWidth'(slv_req.ar);
        addr_q <= start_aw ? slv_req.aw.addr : slv_req.ar.addr;
        size_q <= start_aw ? slv_req.aw.size : slv_req.ar.size;
        burst_q <= start_aw ? slv_req.aw.burst : slv_req.ar.burst;
        issue_left_q <= beats_t'(start_aw ? slv_req.aw.len : slv_req.ar.len) + 1'b1;
        write_left_q <= limit;
        aw_sent_q <= 0;
        w_sent_q <= 0;
      end else if (issuing) begin
        if (issue_fragment) begin
          issue_left_q <= issue_left_q > limit ? issue_left_q - limit : '0;
          addr_q <= next_addr;
          write_left_q <= issue_left_q > (limit << 1) ? limit : issue_left_q - limit;
          aw_sent_q <= 0;
          w_sent_q <= 0;
        end else begin
          if (split_aw_hs) aw_sent_q <= 1;
          if (split_w_hs) write_left_q <= write_left_q - 1'b1;
          if (split_w_last) w_sent_q <= 1;
        end
      end

      if (start_ar) begin
        rd_busy_q <= 1;
        rd_id_q <= slv_req.ar.id;
        rd_left_q <= beats_t'(slv_req.ar.len) + 1'b1;
      end else if (split_r_hs) begin
        if (final_r) rd_busy_q <= 0;
        else rd_left_q <= rd_left_q - limit;
      end
      if (start_aw) begin
        wr_busy_q <= 1;
        wr_id_q <= slv_req.aw.id;
        wr_left_q <= beats_t'(slv_req.aw.len) + 1'b1;
        error_seen_q <= 0;
      end else if (split_b_hs) begin
        if (final_b) wr_busy_q <= 0;
        else wr_left_q <= wr_left_q - limit;
        if (mst_resp_i.b.resp[1]) error_seen_q <= 1;
      end

      if (take_error_ar) begin
        error_read_q <= 1;
        error_r_id_q <= slv_req.ar.id;
        error_r_left_q <= beats_t'(slv_req.ar.len) + 1'b1;
      end else if (error_r_hs) begin
        error_r_left_q <= error_r_left_q - 1'b1;
        if (error_r_left_q == 1) error_read_q <= 0;
      end
      if (take_error_aw) begin
        error_write_q <= 1;
        error_w_done_q <= 0;
        error_b_id_q <= slv_req.aw.id;
      end else if (error_b_hs) begin
        error_write_q <= 0;
      end else if (error_w_last) begin
        error_w_done_q <= 1;
      end

      if (reserve_w != normal_w_last)
        write_credits_q <= reserve_w ? write_credits_q + 1'b1 : write_credits_q - 1'b1;
      if (reserve_w || push_aw) aw_offered_q <= !push_aw;
      r_locked_q <= slv_resp.r_valid && !slv_req.r_ready;
      b_locked_q <= slv_resp.b_valid && !slv_req.b_ready;
      r_error_sel_q <= select_error_r;
      b_error_sel_q <= select_error_b;
    end
  end
endmodule

// The entries are unordered. Retiring any matching request has the
// same effect on admission as decrementing a counter for that ID.
module axi_burst_splitter_gran_ids #(
  parameter int unsigned Depth = 1,
  parameter type id_t = logic
) (
  input logic clk_i, rst_ni,
  input id_t request_id_i,
  output logic busy_o, room_o,
  input logic push_i,
  input id_t response_id_i,
  input logic pop_i
);
  id_t [Depth-1:0] id_q;
  logic [Depth-1:0] valid_q, free_slot, retire;
  logic [Depth:0] free_seen, response_seen;
  logic [Depth-1:0] busy;
  assign free_seen[0] = 0;
  assign response_seen[0] = 0;
  assign room_o = free_seen[Depth];
  assign busy_o = |busy;
  for (genvar i = 0; i < Depth; i++) begin : gen_slot
    logic match_response;
    assign busy[i] = valid_q[i] && id_q[i] == request_id_i;
    assign match_response = valid_q[i] && id_q[i] == response_id_i;
    assign free_slot[i] = !valid_q[i] && !free_seen[i];
    assign retire[i] = match_response && !response_seen[i];
    assign free_seen[i+1] = free_seen[i] || !valid_q[i];
    assign response_seen[i+1] = response_seen[i] || match_response;
    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) valid_q[i] <= 0;
      else if (push_i && free_slot[i]) valid_q[i] <= 1;
      else if (pop_i && retire[i]) valid_q[i] <= 0;
    end
    always_ff @(posedge clk_i)
      if (push_i && free_slot[i]) id_q[i] <= request_id_i;
  end
endmodule
