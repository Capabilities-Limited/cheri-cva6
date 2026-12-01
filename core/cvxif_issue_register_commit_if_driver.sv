// Copyright 2024 Thales DIS France SAS
//
// Licensed under the Solderpad Hardware Licence, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
// You may obtain a copy of the License at https://solderpad.org/licenses/
//
// Original Author: Guillaume Chauvon

// Drives the CV-X-IF issue, register and commit interfaces.
//
// Without CvxifExtEn, the commit transaction is performed together with the
// issue transaction: an offloaded instruction is committed as soon as it is
// issued.
//
// With CvxifExtEn, an accepted instruction is committed only once it is no
// longer speculative, that is when it reaches the head of the scoreboard and
// no flush is being taken. An instruction that is flushed before that point
// is killed (commit_kill = 1). This lets coprocessors with architectural side
// effects (e.g. memory writes) rely on commit_kill = 0 meaning "will retire".
// The driver also orders scalar loads and stores after offloaded instructions
// that access memory (issue_resp.loadstore) and are not committed yet.

module cvxif_issue_register_commit_if_driver #(
    parameter config_pkg::cva6_cfg_t CVA6Cfg = config_pkg::cva6_cfg_empty,
    parameter type x_issue_req_t = logic,
    parameter type x_issue_resp_t = logic,
    parameter type x_register_t = logic,
    parameter type x_commit_t = logic
) (
    // CVA6 inputs
    input logic clk_i,
    input logic rst_ni,
    input logic flush_i,
    input logic [CVA6Cfg.XLEN-1:0] hart_id_i,
    // CVXIF Issue interface
    input logic issue_ready_i,
    input x_issue_resp_t issue_resp_i,
    output logic issue_valid_o,
    output x_issue_req_t issue_req_o,
    // CVXIF Register interface
    input logic register_ready_i,
    output logic register_valid_o,
    output x_register_t register_o,
    // CVXIF Commit interface
    output logic commit_valid_o,
    output x_commit_t commit_o,
    // IRO in/out
    input logic valid_i,
    input logic [31:0] x_off_instr_i,
    input logic [CVA6Cfg.TRANS_ID_BITS-1:0] x_trans_id_i,
    input [(CVA6Cfg.NrRgprPorts/CVA6Cfg.NrIssuePorts)-1:0][CVA6Cfg.XLEN-1:0] register_i,
    input logic [(CVA6Cfg.NrRgprPorts/CVA6Cfg.NrIssuePorts)-1:0] rs_valid_i,
    // CV-X-IF extension (CvxifExtEn)
    // Flush of the issued instructions (scoreboard flush) - CONTROLLER
    input logic flush_sb_i,
    // Instruction at the head of the scoreboard - SCOREBOARD
    input logic [CVA6Cfg.TRANS_ID_BITS-1:0] commit_head_trans_id_i,
    input logic commit_head_is_cvxif_i,
    // Committed offloaded instructions still access memory - COPROCESSOR
    input logic x_ld_pending_i,
    input logic x_st_pending_i,
    // Scalar loads (stores) must wait - ISSUE_STAGE
    output logic stall_load_o,
    output logic stall_store_o
);
  // X_ISSUE_REGISTER_SPLIT = 0 : Issue and register transactions are synchronous
  // Mandatory assignment
  assign register_valid_o  = issue_valid_o;
  assign register_o.hartid = issue_req_o.hartid;
  assign register_o.id     = issue_req_o.id;

  always_comb begin
    issue_valid_o       = valid_i && ~flush_i;
    issue_req_o.instr   = x_off_instr_i;
    issue_req_o.hartid  = hart_id_i;
    issue_req_o.id      = x_trans_id_i;
    register_o.rs       = register_i;
    register_o.rs_valid = rs_valid_i;
  end

  if (!CVA6Cfg.CvxifExtEn) begin : gen_commit_on_issue
    // Always commit since speculation in execute in not possible
    // Always do commit transaction with issue
    // If instruction goes to execute then it is not speculative
    assign commit_valid_o       = issue_valid_o && issue_ready_i;
    assign commit_o.hartid      = issue_req_o.hartid;
    assign commit_o.id          = issue_req_o.id;
    assign commit_o.commit_kill = 1'b0;

    assign stall_load_o         = 1'b0;
    assign stall_store_o        = 1'b0;
  end else begin : gen_commit_non_speculative
    // In-order list of the accepted offloaded instructions that are not
    // committed (nor killed) yet. Each entry fits in a scoreboard slot.
    localparam int unsigned Depth = CVA6Cfg.NR_SB_ENTRIES;
    localparam int unsigned PtrW = (Depth > 1) ? $clog2(Depth) : 1;

    logic [Depth-1:0][CVA6Cfg.TRANS_ID_BITS-1:0] id_q;
    logic [Depth-1:0] loadstore_q, valid_q;
    logic [PtrW-1:0] wr_ptr_q, rd_ptr_q;

    logic accepted, rejected, empty;
    logic kill_flush, kill_rejected, commit_head;

    assign accepted = issue_valid_o && issue_ready_i && issue_resp_i.accept;
    assign rejected = issue_valid_o && issue_ready_i && !issue_resp_i.accept;
    assign empty = !valid_q[rd_ptr_q];

    // A flush kills every issued instruction: kill the oldest offloaded one
    // (a kill applies to an instruction and all the younger ones).
    assign kill_flush = flush_sb_i && !empty;
    // A rejected instruction is the youngest issued one: kill it right away.
    assign kill_rejected = !flush_sb_i && rejected;
    // The oldest offloaded instruction is no longer speculative once it is
    // the oldest instruction in the scoreboard. Flushes are raised in the
    // cycle the older instruction causing them commits, so the instruction
    // reaches the head after the flush unless the flush is happening now.
    assign commit_head = !flush_sb_i && !rejected && !empty && commit_head_is_cvxif_i &&
                         (commit_head_trans_id_i == id_q[rd_ptr_q]);

    always_comb begin
      commit_valid_o       = kill_flush || kill_rejected || commit_head;
      commit_o.hartid      = issue_req_o.hartid;
      commit_o.id          = kill_rejected ? issue_req_o.id : id_q[rd_ptr_q];
      commit_o.commit_kill = kill_flush || kill_rejected;
    end

    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        id_q        <= '0;
        loadstore_q <= '0;
        valid_q     <= '0;
        wr_ptr_q    <= '0;
        rd_ptr_q    <= '0;
      end else if (flush_sb_i) begin
        valid_q  <= '0;
        wr_ptr_q <= '0;
        rd_ptr_q <= '0;
      end else begin
        if (commit_head) begin
          valid_q[rd_ptr_q] <= 1'b0;
          rd_ptr_q <= (rd_ptr_q == PtrW'(Depth - 1)) ? '0 : rd_ptr_q + 1'b1;
        end
        if (accepted) begin
          id_q[wr_ptr_q]        <= issue_req_o.id;
          loadstore_q[wr_ptr_q] <= issue_resp_i.loadstore;
          valid_q[wr_ptr_q]     <= 1'b1;
          wr_ptr_q <= (wr_ptr_q == PtrW'(Depth - 1)) ? '0 : wr_ptr_q + 1'b1;
        end
      end
    end

    // Memory ordering. Offloaded instructions are performed after they are
    // committed, i.e. after the younger scalar loads and stores could have
    // been issued: those wait for the older uncommitted offloaded memory
    // instructions. Once committed, the coprocessor reports its pending
    // accesses: a scalar load waits for the coprocessor stores (RAW), a
    // scalar store for both its loads (WAR) and stores (WAW).
    logic uncommitted_loadstore;
    assign uncommitted_loadstore = |(valid_q & loadstore_q);
    assign stall_load_o  = uncommitted_loadstore || x_st_pending_i;
    assign stall_store_o = uncommitted_loadstore || x_st_pending_i || x_ld_pending_i;

    //pragma translate_off
    no_overflow :
    assert property (@(posedge clk_i) disable iff (!rst_ni)
        accepted |-> !valid_q[wr_ptr_q])
    else $error("[cvxif] more uncommitted offloaded instructions than scoreboard entries");
    //pragma translate_on
  end

endmodule
