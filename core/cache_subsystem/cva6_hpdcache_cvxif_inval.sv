// Copyright 2026 OpenHW Group
//
// Licensed under the Solderpad Hardware Licence, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
// You may obtain a copy of the License at https://solderpad.org/licenses/
//
// Description: CV-X-IF extension (CvxifExtEn). HPDcache requester that
//              invalidates the data cache lines written by a coprocessor
//              that accesses memory directly.
//
// The coprocessor holds inval_valid_i and inval_addr_i until inval_ready_o.
// The line holding inval_addr_i is invalidated with a CMO_INVAL_NLINE
// request, and inval_ready_o is only raised once the data cache has
// responded: a load that reaches the cache after the handshake does not
// hit the stale line.

module cva6_hpdcache_cvxif_inval
  import hpdcache_pkg::*;
#(
    parameter config_pkg::cva6_cfg_t CVA6Cfg = config_pkg::cva6_cfg_empty,
    parameter type hpdcache_req_t = logic,
    parameter type hpdcache_rsp_t = logic,
    parameter type hpdcache_tag_t = logic,
    parameter type hpdcache_req_sid_t = logic
) (
    input logic clk_i,
    input logic rst_ni,

    // Coprocessor invalidation request - COPROCESSOR
    input  logic                    inval_valid_i,
    input  logic [CVA6Cfg.PLEN-1:0] inval_addr_i,
    output logic                    inval_ready_o,

    // HPDcache requester port - DCACHE
    input  hpdcache_req_sid_t       hpdcache_req_sid_i,
    output logic                    hpdcache_req_valid_o,
    input  logic                    hpdcache_req_ready_i,
    output hpdcache_req_t           hpdcache_req_o,
    output logic                    hpdcache_req_abort_o,
    output hpdcache_tag_t           hpdcache_req_tag_o,
    output hpdcache_pkg::hpdcache_pma_t hpdcache_req_pma_o,
    input  logic                    hpdcache_rsp_valid_i,
    input  hpdcache_rsp_t           hpdcache_rsp_i
);

  typedef enum logic [1:0] {
    IDLE,
    REQ,
    WAIT_RSP
  } state_e;
  state_e state_d, state_q;

  always_comb begin
    state_d = state_q;
    inval_ready_o = 1'b0;
    hpdcache_req_valid_o = 1'b0;
    unique case (state_q)
      IDLE: if (inval_valid_i) state_d = REQ;
      REQ: begin
        hpdcache_req_valid_o = 1'b1;
        if (hpdcache_req_ready_i) state_d = WAIT_RSP;
      end
      WAIT_RSP: begin
        if (hpdcache_rsp_valid_i) begin
          inval_ready_o = 1'b1;
          state_d = IDLE;
        end
      end
      default: state_d = IDLE;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) state_q <= IDLE;
    else state_q <= state_d;
  end

  assign hpdcache_req_o = '{
          addr_offset: inval_addr_i[CVA6Cfg.DCACHE_INDEX_WIDTH-1:0],
          wdata: '0,
          op: hpdcache_pkg::HPDCACHE_REQ_CMO_INVAL_NLINE,
          be: '0,
          size: '0,
          sid: hpdcache_req_sid_i,
          tid: '0,
          need_rsp: 1'b1,
          phys_indexed: 1'b1,
          addr_tag: inval_addr_i[CVA6Cfg.DCACHE_TAG_WIDTH+CVA6Cfg.DCACHE_INDEX_WIDTH-1 :
                                 CVA6Cfg.DCACHE_INDEX_WIDTH],
          pma: '{
              bufferable: 1'b0,
              uncacheable: 1'b0,
              io: 1'b0,
              wr_policy_hint: hpdcache_pkg::HPDCACHE_WR_POLICY_AUTO
          }
      };
  assign hpdcache_req_abort_o = 1'b0;
  assign hpdcache_req_tag_o = '0;
  assign hpdcache_req_pma_o = '0;

  //pragma translate_off
  stable_request :
  assert property (@(posedge clk_i) disable iff (!rst_ni)
      (state_q != IDLE) |-> inval_valid_i && $stable(inval_addr_i))
  else $error("[cvxif_inval] the invalidation request changed before inval_ready");
  //pragma translate_on

endmodule
