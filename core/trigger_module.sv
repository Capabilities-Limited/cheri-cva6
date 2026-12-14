// Copyright 2026 10x Engineers
// Copyright 2026 Thales DIS design services SAS
// Copyright 2026 Capabilities Limited
//
// Licensed under the Solderpad Hardware Licence, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
// You may obtain a copy of the License at https://solderpad.org/licenses/
//
// Original Author: Munail Waqar - 10x Engineers
// Contributors : Mounsaf YOUSFI - Thales DIS
//
// Sdtrig trigger module.
//
// mcontrol6 triggers are matched where the value they compare is known:
//   - execute address/data: on each issue port, as the instruction is decoded
//   - load/store address and store data: on the request the LSU presents to
//     the MMU, as a pre-translation exception
//   - load data: on the load result, and on the value an AMO or lr returns
// A match never changes the state of the trigger module. It returns an
// exception that travels with its instruction: a "before" match is a valid
// exception, a load data match is a "timing" exception that the commit stage
// takes once the load has retired. Both name the triggers that matched in
// sdtrig_hit. Only when the commit stage takes that exception (ex_i) does the
// module set the hit bits. A match on a wrong-path instruction is flushed with
// it and leaves no trace.
//
// The chain of a group of mcontrol6 triggers is resolved on the operation a
// match point looks at: all the triggers of the chain must match the same
// instruction or access, at the same match point.
//
// icount, etrigger and itrigger watch the instructions and traps that the
// commit stage retires and take their action through it.

module trigger_module
  import ariane_pkg::*;
  import triggers_pkg::*;
#(
    parameter config_pkg::cva6_cfg_t CVA6Cfg     = config_pkg::cva6_cfg_empty,
    parameter type                   exception_t = logic
) (
    input logic clk_i,
    input logic rst_ni,

    // State of the hart
    input riscv::priv_lvl_t priv_lvl_i,
    input logic v_i,
    input logic debug_mode_i,
    input logic mstatus_mie_i,
    input logic mstatus_sie_i,
    input logic medeleg_breakpoint_i,
    input logic [CVA6Cfg.XLEN-1:0] scontext_i,

    // CSR access
    input logic [CVA6Cfg.XLEN-1:0] tdata1_i,
    input logic [CVA6Cfg.XLEN-1:0] tdata2_i,
    input logic [CVA6Cfg.XLEN-1:0] tdata3_i,
    input logic [CVA6Cfg.XLEN-1:0] tselect_i,
    input logic tselect_we,
    input logic tdata1_we,
    input logic tdata2_we,
    input logic tdata3_we,
    output logic [CVA6Cfg.XLEN-1:0] tselect_o,
    output logic [CVA6Cfg.XLEN-1:0] tdata1_o,
    output logic [CVA6Cfg.XLEN-1:0] tdata2_o,
    output logic [CVA6Cfg.XLEN-1:0] tdata3_o,
    // A trigger CSR changed: the instructions already matched must be refetched
    output logic flush_o,

    // Execute match point, one per issue port
    input logic [CVA6Cfg.NrIssuePorts-1:0][CVA6Cfg.VLEN-1:0] exec_pc_i,
    input logic [CVA6Cfg.NrIssuePorts-1:0][31:0] exec_instr_i,
    // The instruction bits are known: the fetch did not fault
    input logic [CVA6Cfg.NrIssuePorts-1:0] exec_instr_valid_i,
    output exception_t [CVA6Cfg.NrIssuePorts-1:0] exec_ex_o,
    // The execute triggers whose breakpoint comes before a PCC fault: those of a
    // group of execute address triggers only. Set from the trigger configuration.
    output logic [(CVA6Cfg.SdtrigNrTriggers > 0 ? CVA6Cfg.SdtrigNrTriggers : 1)-1:0] exec_addr_prio_o,

    // Load/store address and store data match point
    input logic lsu_valid_i,
    input logic [CVA6Cfg.VLEN-1:0] lsu_vaddr_i,
    input logic [CVA6Cfg.XLEN-1:0] lsu_data_i,
    input logic lsu_is_load_i,
    input logic lsu_is_store_i,
    // Access size (extract_transfer_size): a data match compares that many bytes
    input logic [2:0] lsu_size_i,
    output exception_t lsu_ex_o,

    // Load data match point: the result of a load
    input logic ld_valid_i,
    input logic [CVA6Cfg.XLEN-1:0] ld_data_i,
    input logic [2:0] ld_size_i,
    output exception_t ld_ex_o,
    // Load data match point: the value an AMO or lr returns at commit
    input logic amo_valid_i,
    input logic [CVA6Cfg.XLEN-1:0] amo_data_i,
    input logic [2:0] amo_size_i,
    output exception_t amo_ex_o,

    // Commit stage
    input logic [CVA6Cfg.NrCommitPorts-1:0] commit_ack_i,
    // The exception or interrupt the hart takes in this cycle
    input exception_t ex_i,
    output logic sdtrig_commit_std_exception_valid_o,
    output logic sdtrig_commit_icount_valid_o,
    output logic [CVA6Cfg.XLEN-1:0] sdtrig_commit_action_o,
    output logic [(CVA6Cfg.NrCommitPorts > 1 ? $clog2(
CVA6Cfg.NrCommitPorts
) : 1)-1:0] sdtrig_commit_icount_nr_instr_o
);

  localparam int unsigned NrTriggers = CVA6Cfg.SdtrigNrTriggers > 0 ? CVA6Cfg.SdtrigNrTriggers : 1;
  localparam int unsigned TselectW = NrTriggers > 1 ? $clog2(NrTriggers) : 1;

  // napot_mask: the bits a NAPOT match compares (see trigger_groups)
  function automatic logic std_match(input logic [CVA6Cfg.XLEN-1:0] tdata2_ref,
                                     input logic [CVA6Cfg.XLEN-1:0] comp_val,
                                     input logic [3:0] match_type,
                                     input logic [CVA6Cfg.XLEN-1:0] napot_mask);
    logic match;
    match = 1'b0;
    unique case (match_type)
      4'd0:
      if (CVA6Cfg.SdtrigSupportedMatch[0])  // equal
        match = (tdata2_ref == comp_val);

      4'd1:
      if (CVA6Cfg.SdtrigSupportedMatch[1])  //napot
        match = ((tdata2_ref ^ comp_val) & napot_mask) == '0;

      4'd2:
      if (CVA6Cfg.SdtrigSupportedMatch[2])  //greater or equal than
        match = (comp_val >= tdata2_ref);

      4'd3:
      if (CVA6Cfg.SdtrigSupportedMatch[3])  //lower than
        match = (comp_val < tdata2_ref);

      4'd4:
      if (CVA6Cfg.SdtrigSupportedMatch[4])  //mask low
        match = ((tdata2_ref[CVA6Cfg.XLEN-1:(CVA6Cfg.XLEN)/2] & comp_val[(CVA6Cfg.XLEN)/2-1:0]) == tdata2_ref[(CVA6Cfg.XLEN)/2-1:0]);

      4'd5:
      if (CVA6Cfg.SdtrigSupportedMatch[5])  //mask high
        match = ((tdata2_ref[CVA6Cfg.XLEN-1:(CVA6Cfg.XLEN)/2] & comp_val[CVA6Cfg.XLEN-1:(CVA6Cfg.XLEN)/2]) == tdata2_ref[(CVA6Cfg.XLEN)/2-1:0]);

      4'd8:
      if (CVA6Cfg.SdtrigSupportedMatch[6])  //not equal
        match = (tdata2_ref != comp_val);

      4'd9:
      if (CVA6Cfg.SdtrigSupportedMatch[7])  //not napot
        match = ((tdata2_ref ^ comp_val) & napot_mask) != '0;

      4'd12:
      if (CVA6Cfg.SdtrigSupportedMatch[8])  //not mask low
        match = !((tdata2_ref[CVA6Cfg.XLEN-1:(CVA6Cfg.XLEN)/2] & comp_val[(CVA6Cfg.XLEN)/2-1:0]) == tdata2_ref[(CVA6Cfg.XLEN)/2-1:0]);

      4'd13:
      if (CVA6Cfg.SdtrigSupportedMatch[9])  //not mask high
        match = !((tdata2_ref[CVA6Cfg.XLEN-1:(CVA6Cfg.XLEN)/2] & comp_val[CVA6Cfg.XLEN-1:(CVA6Cfg.XLEN)/2]) == tdata2_ref[(CVA6Cfg.XLEN)/2-1:0]);

      default: match = 1'b0;
    endcase
    return match;
  endfunction

  // A data match (select=1) on an access of N bits only looks at the lower N
  // bits of the value and of tdata2. The mask match types keep tdata2 whole:
  // its halves are the mask and the value compared. The NAPOT mask of tdata2
  // selects the same lower N bits as the NAPOT mask of its lower N bits.
  function automatic logic data_match(input logic [CVA6Cfg.XLEN-1:0] tdata2_ref,
                                      input logic [CVA6Cfg.XLEN-1:0] comp_val,
                                      input logic [3:0] match_type, input logic [2:0] size,
                                      input logic [CVA6Cfg.XLEN-1:0] napot_mask);
    logic [CVA6Cfg.XLEN-1:0] mask;
    unique case (size)
      3'd0: mask = CVA6Cfg.XLEN'(8'hff);
      3'd1: mask = CVA6Cfg.XLEN'(16'hffff);
      3'd2: mask = CVA6Cfg.XLEN'(32'hffff_ffff);
      default: mask = '1;
    endcase
    return std_match(
        (match_type inside {4'd4, 4'd5, 4'd12, 4'd13}) ? tdata2_ref : (tdata2_ref & mask),
        comp_val & mask, match_type, napot_mask
    );
  endfunction

  // tdata1 is WARL. action=1 (enter Debug Mode) is legal only with dmode=1.
  // The actions that are not supported become 0 (breakpoint exception).
  function automatic logic [5:0] legal_action(input logic [5:0] action, input logic dmode);
    return (CVA6Cfg.SdtrigSupportedActions[1] && dmode && action == 6'd1) ? 6'd1 : 6'd0;
  endfunction

  // mcontrol6 match is WARL: a match the configuration does not support reads back as 0 (equal).
  function automatic logic [3:0] legal_match(input logic [3:0] match_type);
    logic supported;
    unique case (match_type)
      4'd0: supported = CVA6Cfg.SdtrigSupportedMatch[0];
      4'd1: supported = CVA6Cfg.SdtrigSupportedMatch[1];
      4'd2: supported = CVA6Cfg.SdtrigSupportedMatch[2];
      4'd3: supported = CVA6Cfg.SdtrigSupportedMatch[3];
      4'd4: supported = CVA6Cfg.SdtrigSupportedMatch[4];
      4'd5: supported = CVA6Cfg.SdtrigSupportedMatch[5];
      4'd8: supported = CVA6Cfg.SdtrigSupportedMatch[6];
      4'd9: supported = CVA6Cfg.SdtrigSupportedMatch[7];
      4'd12: supported = CVA6Cfg.SdtrigSupportedMatch[8];
      4'd13: supported = CVA6Cfg.SdtrigSupportedMatch[9];
      default: supported = 1'b0;
    endcase
    return supported ? match_type : 4'd0;
  endfunction

  // Bit "code" of tdata2 selects the trap with this code. The codes from XLEN up are not selected.
  function automatic logic cause_selected(input logic [CVA6Cfg.XLEN-1:0] tdata2,
                                          input logic [CVA6Cfg.XLEN-1:0] cause);
    return (cause[CVA6Cfg.XLEN-2:$clog2(CVA6Cfg.XLEN)] == '0) &&
        tdata2[cause[$clog2(CVA6Cfg.XLEN)-1:0]];
  endfunction

  // A trigger fires in the privilege mode the current one maps to: M, S/HS or
  // U outside virtualization, VS or VU (vs, vu) when the hart is virtualized.
  function automatic logic mode_match(logic m, logic s, logic u, logic vs, logic vu);
    unique case (priv_lvl_i)
      riscv::PRIV_LVL_M: return m;
      riscv::PRIV_LVL_S: return (CVA6Cfg.RVH && v_i) ? vs : s;
      riscv::PRIV_LVL_U: return (CVA6Cfg.RVH && v_i) ? vu : u;
      default: return 1'b0;
    endcase
  endfunction

  logic [TselectW-1:0] tselect_q, tselect_d;
  logic [3:0] trigger_type_q[NrTriggers], trigger_type_d[NrTriggers];
  logic [CVA6Cfg.XLEN-1:0] tdata2_q[NrTriggers], tdata2_d[NrTriggers];
  trigger_32_tdata1_type trigger_32_tdata1_q[NrTriggers], trigger_32_tdata1_d[NrTriggers];
  textra32_tdata3_t textra32_tdata3_q[NrTriggers], textra32_tdata3_d[NrTriggers];
  textra64_tdata3_t textra64_tdata3_q[NrTriggers], textra64_tdata3_d[NrTriggers];

  logic sdtrig_commit_icount_valid_d;
  logic [CVA6Cfg.XLEN-1:0] sdtrig_commit_action_d;
  logic [(CVA6Cfg.NrCommitPorts > 1 ? $clog2(
CVA6Cfg.NrCommitPorts
) : 1)-1:0] sdtrig_commit_icount_nr_instr_d;
  logic [NrTriggers-1:0] e_matched_q, e_matched_d;
  logic sdtrig_commit_std_exception_valid_q, sdtrig_commit_std_exception_valid_d;
  logic fire_icount, fire_e;
  logic [CVA6Cfg.XLEN-1:0] action_icount, action_e;

  // A trap is taken. A Debug Mode entry is not a trap. An exception in Debug Mode is not a trap.
  logic trap_taken;
  assign trap_taken = ex_i.valid && !debug_mode_i && !(ex_i.cause inside {riscv::DEBUG_REQUEST, riscv::DEBUG_TRIGGER});

  // A write with dmode=0 must not set chain when the next trigger has dmode=1:
  // chain would change the match of a trigger that belongs to the debugger.
  logic next_dmode;
  assign next_dmode = (32'(tselect_q) < NrTriggers - 1) &&
      trigger_32_tdata1_q[TselectW'(32'(tselect_q) + 1)].tdata1_type[27];
  // chain is writable only with chaining support, and not on the last trigger, which has no next
  logic chain_legal;
  assign chain_legal = CVA6Cfg.SdtrigTriggerChaining && (32'(tselect_q) < NrTriggers - 1);

  // A trigger with action=0 does not match or fire in M-mode while MIE=0, and in S-mode while
  // SIE=0 when the breakpoint exceptions go to S-mode (first solution of Native Triggers)
  logic native_allowed;
  assign native_allowed = !(priv_lvl_i == riscv::PRIV_LVL_M && !mstatus_mie_i) &&
                          !(priv_lvl_i == riscv::PRIV_LVL_S && medeleg_breakpoint_i && !mstatus_sie_i);

  // Context match (textra), in all modes
  logic [NrTriggers-1:0] scontext_match;
  always_comb begin : context_match
    for (int i = 0; i < NrTriggers; i++) begin
      scontext_match[i] = 1'b1;
      if (CVA6Cfg.SdtrigSupportTextra) begin
        if (CVA6Cfg.IS_XLEN32)
          scontext_match[i] = match_scontext32(
              scontext_i[31:0],
              textra32_tdata3_q[i].sselect,
              textra32_tdata3_q[i].sbytemask,
              textra32_tdata3_q[i].svalue,
              1'b0
          );
        else
          scontext_match[i] = match_scontext64(
              scontext_i[31:0],
              textra64_tdata3_q[i].sselect,
              textra64_tdata3_q[i].sbytemask,
              textra64_tdata3_q[i].svalue,
              1'b1
          );
      end
    end
  end

  // ---------------------------------------------------------------------------
  // mcontrol6 match points
  // ---------------------------------------------------------------------------
  // An mcontrol6 trigger that can match in the current state of the hart
  logic [NrTriggers-1:0] mc6_enabled, mc6_chain, mc6_dbg;
  always_comb begin : mcontrol6_enabled
    for (int i = 0; i < NrTriggers; i++) begin
      mc6_enabled[i] = CVA6Cfg.Sdtrig && CVA6Cfg.SdtrigMcontrol6 && i < CVA6Cfg.SdtrigNrTriggers &&
          trigger_type_q[i] == 4'd6 && !debug_mode_i && scontext_match[i] &&
          mode_match(
          trigger_32_tdata1_q[i].mc6_type.m,
          trigger_32_tdata1_q[i].mc6_type.s,
          trigger_32_tdata1_q[i].mc6_type.u,
          trigger_32_tdata1_q[i].mc6_type.vs,
          trigger_32_tdata1_q[i].mc6_type.vu
      ) && (trigger_32_tdata1_q[i].mc6_type.action != '0 || native_allowed);
      mc6_chain[i] = CVA6Cfg.SdtrigTriggerChaining && trigger_32_tdata1_q[i].mc6_type.chain;
      mc6_dbg[i] = CVA6Cfg.DebugEn && CVA6Cfg.SdtrigSupportedActions[1] &&
          trigger_32_tdata1_q[i].mc6_type.action == 4'd1;
    end
  end

  // What only depends on the trigger registers is worked out once, for all the
  // match points. A group of chained mcontrol6 triggers ends at a trigger that
  // does not chain (mc6_group_end), and mc6_group[i] holds the triggers of the
  // group that ends at i. Only mcontrol6 triggers chain: another type breaks
  // the group. A NAPOT base ends with a run of ones that sets the range size,
  // and only the bits above the zero that ends the run are compared: bit k is
  // compared unless all the bits below it are ones. That is ~(base ^ (base + 1)),
  // written as one AND of the lower bits per bit so that it is not built as the
  // carry chain of an incrementer.
  logic [NrTriggers-1:0] mc6_group_end;
  logic [NrTriggers-1:0][NrTriggers-1:0] mc6_group;
  logic [NrTriggers-1:0][CVA6Cfg.XLEN-1:0] napot_mask;
  always_comb begin : trigger_groups
    logic [NrTriggers-1:0] group;
    group = '0;
    for (int i = 0; i < NrTriggers; i++) begin
      mc6_group_end[i] = 1'b0;
      mc6_group[i] = '0;
      for (int k = 0; k < CVA6Cfg.XLEN; k++) begin
        napot_mask[i][k] = !(&(tdata2_q[i] | ~((CVA6Cfg.XLEN'(1) << k) - 1'b1)));
      end
      if (trigger_type_q[i] == 4'd6) begin
        group[i] = 1'b1;
        if (!mc6_chain[i]) begin
          mc6_group_end[i] = 1'b1;
          mc6_group[i] = group;
          group = '0;
        end
      end else begin
        group = '0;
      end
    end
  end

  // Turn the matches of one match point into the exception of its instruction.
  // A group of chained triggers fires when every trigger of the group matched.
  // The action of the last trigger of the group is taken. When groups with both
  // actions fire, Debug Mode entry wins, and only the groups that enter Debug
  // Mode report a hit.
  function automatic exception_t resolve(input logic [NrTriggers-1:0] matched,
                                         input logic [CVA6Cfg.XLEN-1:0] tval,
                                         input logic timing);
    exception_t ex;
    logic [NrTriggers-1:0] hit_bp, hit_dbg;
    ex = '0;
    hit_bp = '0;
    hit_dbg = '0;
    for (int i = 0; i < NrTriggers; i++) begin
      if (mc6_group_end[i] && (matched & mc6_group[i]) == mc6_group[i]) begin
        if (mc6_dbg[i]) hit_dbg |= mc6_group[i];
        else hit_bp |= mc6_group[i];
      end
    end
    if (hit_dbg != '0) begin
      ex.cause = riscv::DEBUG_TRIGGER;
      ex.sdtrig_hit = hit_dbg;
    end else if (hit_bp != '0) begin
      ex.cause = riscv::BREAKPOINT;
      ex.sdtrig_hit = hit_bp;
    end
    // A "before" match is an exception of its instruction. A load data match
    // breaks after its instruction: the commit stage takes it on the next one.
    ex.valid  = !timing && (hit_dbg != '0 || hit_bp != '0);
    ex.timing = timing && (hit_dbg != '0 || hit_bp != '0);
    ex.tval   = CVA6Cfg.TvalEn ? tval : '0;
    return ex;
  endfunction

  // Execute: instruction address (select=0) and instruction data (select=1)
  always_comb begin : execute_match
    for (int n = 0; n < CVA6Cfg.NrIssuePorts; n++) begin
      logic [NrTriggers-1:0] matched;
      for (int i = 0; i < NrTriggers; i++) begin
        matched[i] = 1'b0;
        if (mc6_enabled[i] && trigger_32_tdata1_q[i].mc6_type.execute) begin
          if (!trigger_32_tdata1_q[i].mc6_type.select)
            matched[i] = CVA6Cfg.SdtrigMcontrol6ExecAddr && std_match(
                tdata2_q[i],
                CVA6Cfg.XLEN'(exec_pc_i[n]),
                trigger_32_tdata1_q[i].mc6_type.match,
                napot_mask[i]
            );
          else
            // a compressed instruction is a 16-bit access
            matched[i] = CVA6Cfg.SdtrigMcontrol6ExecData && exec_instr_valid_i[n] && data_match(
                tdata2_q[i],
                CVA6Cfg.XLEN'(exec_instr_i[n]),
                trigger_32_tdata1_q[i].mc6_type.match,
                (exec_instr_i[n][1:0] != 2'b11) ? 3'd1 : 3'd2,
                napot_mask[i]
            );
        end
      end
      exec_ex_o[n] = resolve(matched, CVA6Cfg.XLEN'(exec_pc_i[n]), 1'b0);
    end
  end

  // An execute address breakpoint comes before the faults of the fetch, the PCC
  // fault included, and an execute data breakpoint after them. A chain has the
  // priority of its lowest trigger: a group with an execute data trigger has
  // the priority of an execute data match.
  always_comb begin : execute_priority
    logic [NrTriggers-1:0] select;
    for (int i = 0; i < NrTriggers; i++) select[i] = trigger_32_tdata1_q[i].mc6_type.select;
    exec_addr_prio_o = '0;
    for (int i = 0; i < NrTriggers; i++) begin
      if (mc6_group_end[i] && (mc6_group[i] & select) == '0) exec_addr_prio_o |= mc6_group[i];
    end
  end

  // Load/store address (select=0) and store data (select=1). An AMO is a load
  // and a store, lr is a load and sc a store.
  always_comb begin : lsu_match
    logic [NrTriggers-1:0] matched;
    for (int i = 0; i < NrTriggers; i++) begin
      matched[i] = 1'b0;
      if (mc6_enabled[i] && lsu_valid_i) begin
        if (!trigger_32_tdata1_q[i].mc6_type.select) begin
          // a load trigger on a load, or a store trigger on a store
          if ((CVA6Cfg.SdtrigMcontrol6LoadAddr && trigger_32_tdata1_q[i].mc6_type.load && lsu_is_load_i) ||
              (CVA6Cfg.SdtrigMcontrol6Store && trigger_32_tdata1_q[i].mc6_type.store && lsu_is_store_i))
            matched[i] = std_match(
                tdata2_q[i],
                CVA6Cfg.XLEN'(lsu_vaddr_i),
                trigger_32_tdata1_q[i].mc6_type.match,
                napot_mask[i]
            );
        end else begin
          if (CVA6Cfg.SdtrigMcontrol6Store && trigger_32_tdata1_q[i].mc6_type.store && lsu_is_store_i)
            matched[i] = data_match(
                tdata2_q[i], lsu_data_i, trigger_32_tdata1_q[i].mc6_type.match, lsu_size_i, napot_mask[i]
            );
        end
      end
    end
    lsu_ex_o = resolve(matched, CVA6Cfg.XLEN'(lsu_vaddr_i), 1'b0);
  end

  // Load data (select=1): the break is taken after the load
  function automatic exception_t load_data_match(input logic valid,
                                                 input logic [CVA6Cfg.XLEN-1:0] data,
                                                 input logic [2:0] size);
    logic [NrTriggers-1:0] matched;
    for (int i = 0; i < NrTriggers; i++) begin
      matched[i] = CVA6Cfg.SdtrigMcontrol6LoadData && valid && mc6_enabled[i] &&
          trigger_32_tdata1_q[i].mc6_type.load && trigger_32_tdata1_q[i].mc6_type.select &&
          data_match(tdata2_q[i], data, trigger_32_tdata1_q[i].mc6_type.match, size, napot_mask[i]);
    end
    return resolve(matched, '0, 1'b1);
  endfunction

  assign ld_ex_o  = load_data_match(ld_valid_i, ld_data_i, ld_size_i);
  assign amo_ex_o = load_data_match(amo_valid_i, amo_data_i, amo_size_i);

  // mcontrol6 hit: the commit stage takes the exception of a match
  logic mc6_fired;
  assign mc6_fired = ex_i.valid && !debug_mode_i &&
      ex_i.cause inside {riscv::BREAKPOINT, riscv::DEBUG_TRIGGER};
  // The commit stage takes the action of icount, etrigger or itrigger. It gives
  // way only to the break of a load data trigger, which names its triggers.
  logic commit_action_taken;
  assign commit_action_taken = ex_i.valid && ex_i.sdtrig_hit == '0;

  // icount matches on each instruction that retires, or on the trap that is taken
  logic [$clog2(CVA6Cfg.NrCommitPorts+1)-1:0] icount_events;
  always_comb begin : icount_match_events
    icount_events = '0;
    if (trap_taken) icount_events = 1;
    else if (!ex_i.valid && !debug_mode_i)
      for (int p = 0; p < CVA6Cfg.NrCommitPorts; p++) icount_events += commit_ack_i[p];
  end

  // 64-bit views of the CSR write data: the RV64 write branch reads bits above
  // 31, which only exist with XLEN=64.
  logic [63:0] tdata1_w, tdata3_w;
  assign tdata1_w = 64'(tdata1_i);
  assign tdata3_w = 64'(tdata3_i);

  always_comb begin : write_path
    logic ic_enabled, e_enabled, e_is_itrigger, e_dbg;
    ic_enabled = 1'b0;
    e_enabled = 1'b0;
    e_is_itrigger = 1'b0;
    e_dbg = 1'b0;
    // defaults: tdata3 is tied to zero without textra support
    for (int i = 0; i < NrTriggers; i++) begin
      textra32_tdata3_d[i] = (CVA6Cfg.SdtrigSupportTextra && CVA6Cfg.IS_XLEN32) ? textra32_tdata3_q[i] : '0;
      textra64_tdata3_d[i] = (CVA6Cfg.SdtrigSupportTextra && CVA6Cfg.IS_XLEN64) ? textra64_tdata3_q[i] : '0;
    end

    trigger_type_d = trigger_type_q;
    trigger_32_tdata1_d = trigger_32_tdata1_q;
    tdata2_d = tdata2_q;
    tselect_d = tselect_q;
    flush_o = 1'b0;

    sdtrig_commit_icount_valid_d = 1'b0;
    sdtrig_commit_icount_nr_instr_d = '0;
    sdtrig_commit_action_d = '0;
    sdtrig_commit_std_exception_valid_d = 1'b0;
    fire_icount = 1'b0;
    action_icount = '0;
    fire_e = 1'b0;
    action_e = '0;
    e_matched_d = e_matched_q;

    if (CVA6Cfg.Sdtrig) begin
      for (int i = 0; i < NrTriggers; i++) begin
        // mcontrol6: hit records how the trigger fired. A load data match fires
        // just after its load (3), the others before their instruction (1).
        if (CVA6Cfg.SdtrigMcontrol6 && trigger_type_q[i] == 4'd6 && mc6_fired && ex_i.sdtrig_hit[i]) begin
          trigger_32_tdata1_d[i].mc6_type.hit0 = 1'b1;
          trigger_32_tdata1_d[i].mc6_type.hit1 = ex_i.timing;
        end

        // icount
        if (CVA6Cfg.SdtrigIcount && trigger_type_q[i] == 4'd3) begin
          ic_enabled = scontext_match[i] && mode_match(
              trigger_32_tdata1_q[i].icount_type.m,
              trigger_32_tdata1_q[i].icount_type.s,
              trigger_32_tdata1_q[i].icount_type.u,
              trigger_32_tdata1_q[i].icount_type.vs,
              trigger_32_tdata1_q[i].icount_type.vu
          ) && (trigger_32_tdata1_q[i].icount_type.action != '0 || native_allowed);
          // A match in a mode where the trigger is enabled decrements count.
          // pending becomes set when count goes to 0. A write of count=0 does not set it.
          if (ic_enabled && icount_events != 0 && trigger_32_tdata1_q[i].icount_type.count != 0) begin
            if (trigger_32_tdata1_q[i].icount_type.count > 14'(icount_events)) begin
              trigger_32_tdata1_d[i].icount_type.count = trigger_32_tdata1_q[i].icount_type.count - 14'(icount_events);
            end else begin
              trigger_32_tdata1_d[i].icount_type.count   = '0;
              trigger_32_tdata1_d[i].icount_type.pending = 1'b1;
            end
          end
          // The commit stage takes the trigger action on the next instruction to execute
          // in an enabled mode (pending), or retires one instruction at a time (count < NrCommitPorts).
          if (ic_enabled && !debug_mode_i) begin
            if (trigger_32_tdata1_d[i].icount_type.pending ||
                trigger_32_tdata1_d[i].icount_type.count != 0 && 32'(trigger_32_tdata1_d[i].icount_type.count) < CVA6Cfg.NrCommitPorts) begin
              fire_icount = 1'b1;
              sdtrig_commit_icount_nr_instr_d = trigger_32_tdata1_d[i].icount_type.pending ? '0 :
                  $bits(sdtrig_commit_icount_nr_instr_d)'(trigger_32_tdata1_d[i].icount_type.count);
              action_icount = (trigger_32_tdata1_q[i].icount_type.action == 6'd1) ?
                  riscv::DEBUG_TRIGGER : riscv::BREAKPOINT;
            end
          end
          // The trigger fires when the commit stage takes its action. pending is cleared.
          if (trigger_32_tdata1_q[i].icount_type.pending && commit_action_taken && sdtrig_commit_icount_valid_o
              && sdtrig_commit_icount_nr_instr_o == '0) begin
            trigger_32_tdata1_d[i].icount_type.hit = 1'b1;
            trigger_32_tdata1_d[i].icount_type.pending = 1'b0;
            fire_icount = 1'b0;
          end
        end

        // etrigger (exceptions) and itrigger (interrupts)
        if ((CVA6Cfg.SdtrigEtrigger && trigger_type_q[i] == 4'd5) ||
            (CVA6Cfg.SdtrigItrigger && trigger_type_q[i] == 4'd4)) begin
          e_is_itrigger = trigger_type_q[i] == 4'd4;
          // etrigger and itrigger share the layout of the mode and action fields
          e_enabled = scontext_match[i] && mode_match(
              trigger_32_tdata1_q[i].etrigger_type.m,
              trigger_32_tdata1_q[i].etrigger_type.s,
              trigger_32_tdata1_q[i].etrigger_type.u,
              trigger_32_tdata1_q[i].etrigger_type.vs,
              trigger_32_tdata1_q[i].etrigger_type.vu
          );
          e_dbg = trigger_32_tdata1_q[i].etrigger_type.action == 6'd1;
          // The trap matches in the mode it is taken from: an exception for an
          // etrigger, an interrupt for an itrigger
          if (trap_taken && (ex_i.cause[CVA6Cfg.XLEN-1] == e_is_itrigger) &&
              cause_selected(tdata2_q[i], ex_i.cause) && e_enabled) begin
            e_matched_d[i] = 1'b1;
          end
          // The trigger fires just before the first instruction of the trap handler
          if (e_matched_q[i] && !e_dbg && !native_allowed) begin
            // The trap handler runs where an action=0 trigger cannot fire: drop the match
            e_matched_d[i] = 1'b0;
          end else if (e_matched_q[i]) begin
            fire_e   = 1'b1;
            action_e = e_dbg ? riscv::DEBUG_TRIGGER : riscv::BREAKPOINT;
          end
          if (e_matched_q[i] && sdtrig_commit_std_exception_valid_q && (commit_action_taken || debug_mode_i)) begin
            trigger_32_tdata1_d[i].etrigger_type.hit = 1'b1;
            e_matched_d[i] = 1'b0;
            fire_e = 1'b0;
          end
        end
      end

      if (fire_icount) begin
        sdtrig_commit_icount_valid_d = 1'b1;
        sdtrig_commit_action_d = action_icount;
      end
      if (fire_e) begin
        sdtrig_commit_std_exception_valid_d = 1'b1;
        sdtrig_commit_action_d = action_e;
      end
    end

    // Trigger module CSRs
    if (tselect_we) begin
      tselect_d = (tselect_i < CVA6Cfg.XLEN'(CVA6Cfg.SdtrigNrTriggers)) ?
          tselect_i[TselectW-1:0] : tselect_q;
    end
    //  A trigger whose dmode is set belongs to the debugger: machine mode
    //  must not be able to touch it, and cannot set dmode itself either.
    if (tdata1_we && (!trigger_32_tdata1_q[tselect_q].tdata1_type[27] || debug_mode_i)) begin
      if (CVA6Cfg.IS_XLEN32) begin
        if (CVA6Cfg.Sdtrig && CVA6Cfg.SdtrigNrTriggers > 0) begin
          if(   CVA6Cfg.SdtrigIcount && tdata1_i[31:28] == 4'd3
             || CVA6Cfg.SdtrigMcontrol6 && tdata1_i[31:28] == 4'd6
             || CVA6Cfg.SdtrigEtrigger && tdata1_i[31:28] == 4'd5
             || CVA6Cfg.SdtrigItrigger && tdata1_i[31:28] == 4'd4) begin
            trigger_type_d[tselect_q] = tdata1_i[31:28];
          end else begin
            // Type 0, type 15 and the types that are not supported disable the trigger
            trigger_type_d[tselect_q] = 4'd15;
          end
          if (trigger_type_d[tselect_q] == 4'd15) begin
            trigger_32_tdata1_d[tselect_q] = '0;
            trigger_32_tdata1_d[tselect_q].tdata1_type[31:27] = {
              4'd15, debug_mode_i && tdata1_i[27]
            };
            flush_o = 1'b1;
          end else if (CVA6Cfg.SdtrigIcount && trigger_type_d[tselect_q] == 4'd3) begin
            trigger_32_tdata1_d[tselect_q].icount_type.t_type = trigger_type_d[tselect_q];
            trigger_32_tdata1_d[tselect_q].icount_type.dmode = debug_mode_i && tdata1_i[27];
            trigger_32_tdata1_d[tselect_q].icount_type.vs = CVA6Cfg.RVH && tdata1_i[26];
            trigger_32_tdata1_d[tselect_q].icount_type.vu = CVA6Cfg.RVH && tdata1_i[25];
            trigger_32_tdata1_d[tselect_q].icount_type.hit = tdata1_i[24];
            trigger_32_tdata1_d[tselect_q].icount_type.count = tdata1_i[23:10];
            trigger_32_tdata1_d[tselect_q].icount_type.m = tdata1_i[9];
            trigger_32_tdata1_d[tselect_q].icount_type.pending = tdata1_i[8];
            trigger_32_tdata1_d[tselect_q].icount_type.s = tdata1_i[7];
            trigger_32_tdata1_d[tselect_q].icount_type.u = tdata1_i[6];
            trigger_32_tdata1_d[tselect_q].icount_type.action =
                legal_action(tdata1_i[5:0], debug_mode_i && tdata1_i[27]);
            flush_o = 1'b1;
          end else if (CVA6Cfg.SdtrigMcontrol6 && trigger_type_d[tselect_q] == 4'd6) begin
            trigger_32_tdata1_d[tselect_q].mc6_type.t_type = trigger_type_d[tselect_q];
            trigger_32_tdata1_d[tselect_q].mc6_type.dmode = debug_mode_i && tdata1_i[27];
            trigger_32_tdata1_d[tselect_q].mc6_type.uncertain = 0;
            trigger_32_tdata1_d[tselect_q].mc6_type.hit1 = tdata1_i[25];
            trigger_32_tdata1_d[tselect_q].mc6_type.vs = CVA6Cfg.RVH && tdata1_i[24];
            trigger_32_tdata1_d[tselect_q].mc6_type.vu = CVA6Cfg.RVH && tdata1_i[23];
            trigger_32_tdata1_d[tselect_q].mc6_type.hit0 = tdata1_i[22];
            trigger_32_tdata1_d[tselect_q].mc6_type.select = tdata1_i[21];
            trigger_32_tdata1_d[tselect_q].mc6_type.zeroes = '0;
            trigger_32_tdata1_d[tselect_q].mc6_type.size = '0;  // size filtering is not implemented
            trigger_32_tdata1_d[tselect_q].mc6_type.action =
                4'(legal_action(6'(tdata1_i[15:12]), debug_mode_i && tdata1_i[27]));
            trigger_32_tdata1_d[tselect_q].mc6_type.chain =
                tdata1_i[11] && chain_legal && (debug_mode_i && tdata1_i[27] || !next_dmode);
            trigger_32_tdata1_d[tselect_q].mc6_type.match = legal_match(tdata1_i[10:7]);
            trigger_32_tdata1_d[tselect_q].mc6_type.m = tdata1_i[6];
            trigger_32_tdata1_d[tselect_q].mc6_type.uncertainen = 0;
            trigger_32_tdata1_d[tselect_q].mc6_type.s = tdata1_i[4];
            trigger_32_tdata1_d[tselect_q].mc6_type.u = tdata1_i[3];
            trigger_32_tdata1_d[tselect_q].mc6_type.execute = tdata1_i[2];
            trigger_32_tdata1_d[tselect_q].mc6_type.store = tdata1_i[1];
            trigger_32_tdata1_d[tselect_q].mc6_type.load = tdata1_i[0];
            flush_o = 1'b1;
          end else if (CVA6Cfg.SdtrigEtrigger && trigger_type_d[tselect_q] == 4'd5) begin
            trigger_32_tdata1_d[tselect_q].etrigger_type.t_type = trigger_type_d[tselect_q];
            trigger_32_tdata1_d[tselect_q].etrigger_type.dmode = debug_mode_i && tdata1_i[27];
            trigger_32_tdata1_d[tselect_q].etrigger_type.hit = tdata1_i[26];
            trigger_32_tdata1_d[tselect_q].etrigger_type.zeroes = '0;
            trigger_32_tdata1_d[tselect_q].etrigger_type.vs = CVA6Cfg.RVH && tdata1_i[12];
            trigger_32_tdata1_d[tselect_q].etrigger_type.vu = CVA6Cfg.RVH && tdata1_i[11];
            trigger_32_tdata1_d[tselect_q].etrigger_type.zeroed = 0;
            trigger_32_tdata1_d[tselect_q].etrigger_type.m = tdata1_i[9];
            trigger_32_tdata1_d[tselect_q].etrigger_type.zero = 0;
            trigger_32_tdata1_d[tselect_q].etrigger_type.s = tdata1_i[7];
            trigger_32_tdata1_d[tselect_q].etrigger_type.u = tdata1_i[6];
            trigger_32_tdata1_d[tselect_q].etrigger_type.action =
                legal_action(tdata1_i[5:0], debug_mode_i && tdata1_i[27]);
          end else if (CVA6Cfg.SdtrigItrigger && trigger_type_d[tselect_q] == 4'd4) begin
            trigger_32_tdata1_d[tselect_q].itrigger_type.t_type = trigger_type_d[tselect_q];
            trigger_32_tdata1_d[tselect_q].itrigger_type.dmode = debug_mode_i && tdata1_i[27];
            trigger_32_tdata1_d[tselect_q].itrigger_type.hit = tdata1_i[26];
            trigger_32_tdata1_d[tselect_q].itrigger_type.zeroed = '0;
            trigger_32_tdata1_d[tselect_q].itrigger_type.vs = CVA6Cfg.RVH && tdata1_i[12];
            trigger_32_tdata1_d[tselect_q].itrigger_type.vu = CVA6Cfg.RVH && tdata1_i[11];
            trigger_32_tdata1_d[tselect_q].itrigger_type.nmi = 0;
            trigger_32_tdata1_d[tselect_q].itrigger_type.m = tdata1_i[9];
            trigger_32_tdata1_d[tselect_q].itrigger_type.zero = 0;
            trigger_32_tdata1_d[tselect_q].itrigger_type.s = tdata1_i[7];
            trigger_32_tdata1_d[tselect_q].itrigger_type.u = tdata1_i[6];
            trigger_32_tdata1_d[tselect_q].itrigger_type.action =
                legal_action(tdata1_i[5:0], debug_mode_i && tdata1_i[27]);
          end
        end
      end else if (CVA6Cfg.IS_XLEN64) begin
        if (CVA6Cfg.SdtrigIcount && tdata1_w[63:60] == 4'd3) begin
          trigger_type_d[tselect_q] = tdata1_w[63:60];
          trigger_32_tdata1_d[tselect_q].icount_type.t_type  = (tdata1_w[63:60] == 4'd3 || tdata1_w[63:60] == 4'd15) ? tdata1_w[63:60] : trigger_type_q[tselect_q];
          trigger_32_tdata1_d[tselect_q].icount_type.dmode = debug_mode_i && tdata1_w[59];
          trigger_32_tdata1_d[tselect_q].icount_type.vs = CVA6Cfg.RVH && tdata1_w[26];
          trigger_32_tdata1_d[tselect_q].icount_type.vu = CVA6Cfg.RVH && tdata1_w[25];
          trigger_32_tdata1_d[tselect_q].icount_type.hit = tdata1_w[24];
          trigger_32_tdata1_d[tselect_q].icount_type.count = tdata1_w[23:10];
          trigger_32_tdata1_d[tselect_q].icount_type.m = tdata1_w[9];
          trigger_32_tdata1_d[tselect_q].icount_type.pending = tdata1_w[8];
          trigger_32_tdata1_d[tselect_q].icount_type.s = tdata1_w[7];
          trigger_32_tdata1_d[tselect_q].icount_type.u = tdata1_w[6];
          trigger_32_tdata1_d[tselect_q].icount_type.action =
              legal_action(tdata1_w[5:0], debug_mode_i && tdata1_w[59]);
          flush_o = 1'b1;
        end else if (CVA6Cfg.SdtrigMcontrol6 && tdata1_w[63:60] == 4'd6) begin
          trigger_type_d[tselect_q] = tdata1_w[63:60];
          trigger_32_tdata1_d[tselect_q].mc6_type.t_type  = (tdata1_w[63:60] == 4'd6 || tdata1_w[63:60] == 4'd15) ? tdata1_w[63:60] : trigger_type_q[tselect_q];
          trigger_32_tdata1_d[tselect_q].mc6_type.dmode = debug_mode_i && tdata1_w[59];
          trigger_32_tdata1_d[tselect_q].mc6_type.uncertain = 0;
          trigger_32_tdata1_d[tselect_q].mc6_type.hit1 = tdata1_w[25];
          trigger_32_tdata1_d[tselect_q].mc6_type.vs = CVA6Cfg.RVH && tdata1_w[24];
          trigger_32_tdata1_d[tselect_q].mc6_type.vu = CVA6Cfg.RVH && tdata1_w[23];
          trigger_32_tdata1_d[tselect_q].mc6_type.hit0 = tdata1_w[22];
          trigger_32_tdata1_d[tselect_q].mc6_type.select = tdata1_w[21];
          trigger_32_tdata1_d[tselect_q].mc6_type.zeroes = '0;
          trigger_32_tdata1_d[tselect_q].mc6_type.size = '0;  // size filtering is not implemented
          trigger_32_tdata1_d[tselect_q].mc6_type.action =
              4'(legal_action(6'(tdata1_w[15:12]), debug_mode_i && tdata1_w[59]));
          trigger_32_tdata1_d[tselect_q].mc6_type.chain =
              tdata1_w[11] && chain_legal && (debug_mode_i && tdata1_w[59] || !next_dmode);
          trigger_32_tdata1_d[tselect_q].mc6_type.match = legal_match(tdata1_w[10:7]);
          trigger_32_tdata1_d[tselect_q].mc6_type.m = tdata1_w[6];
          trigger_32_tdata1_d[tselect_q].mc6_type.uncertainen = 0;
          trigger_32_tdata1_d[tselect_q].mc6_type.s = tdata1_w[4];
          trigger_32_tdata1_d[tselect_q].mc6_type.u = tdata1_w[3];
          trigger_32_tdata1_d[tselect_q].mc6_type.execute = tdata1_w[2];
          trigger_32_tdata1_d[tselect_q].mc6_type.store = tdata1_w[1];
          trigger_32_tdata1_d[tselect_q].mc6_type.load = tdata1_w[0];
          flush_o = 1'b1;
        end else if (CVA6Cfg.SdtrigEtrigger && tdata1_w[63:60] == 4'd5) begin
          trigger_type_d[tselect_q] = tdata1_w[63:60];
          trigger_32_tdata1_d[tselect_q].etrigger_type.t_type  = (tdata1_w[63:60] == 4'd5 || tdata1_w[63:60] == 4'd15) ? tdata1_w[63:60] : trigger_type_q[tselect_q];
          trigger_32_tdata1_d[tselect_q].etrigger_type.dmode = debug_mode_i && tdata1_w[59];
          trigger_32_tdata1_d[tselect_q].etrigger_type.hit = tdata1_w[58];
          trigger_32_tdata1_d[tselect_q].etrigger_type.zeroes = '0;
          trigger_32_tdata1_d[tselect_q].etrigger_type.vs = CVA6Cfg.RVH && tdata1_w[12];
          trigger_32_tdata1_d[tselect_q].etrigger_type.vu = CVA6Cfg.RVH && tdata1_w[11];
          trigger_32_tdata1_d[tselect_q].etrigger_type.zeroed = 0;
          trigger_32_tdata1_d[tselect_q].etrigger_type.m = tdata1_w[9];
          trigger_32_tdata1_d[tselect_q].etrigger_type.zero = 0;
          trigger_32_tdata1_d[tselect_q].etrigger_type.s = tdata1_w[7];
          trigger_32_tdata1_d[tselect_q].etrigger_type.u = tdata1_w[6];
          trigger_32_tdata1_d[tselect_q].etrigger_type.action =
              legal_action(tdata1_w[5:0], debug_mode_i && tdata1_w[59]);
        end else if (CVA6Cfg.SdtrigItrigger && tdata1_w[63:60] == 4'd4) begin
          trigger_type_d[tselect_q] = tdata1_w[63:60];
          trigger_32_tdata1_d[tselect_q].itrigger_type.t_type  = (tdata1_w[63:60] == 4'd4 || tdata1_w[63:60] == 4'd15) ? tdata1_w[63:60] : trigger_type_q[tselect_q];
          trigger_32_tdata1_d[tselect_q].itrigger_type.dmode = debug_mode_i && tdata1_w[59];
          trigger_32_tdata1_d[tselect_q].itrigger_type.hit = tdata1_w[58];
          trigger_32_tdata1_d[tselect_q].itrigger_type.zeroed = '0;
          trigger_32_tdata1_d[tselect_q].itrigger_type.vs = CVA6Cfg.RVH && tdata1_w[12];
          trigger_32_tdata1_d[tselect_q].itrigger_type.vu = CVA6Cfg.RVH && tdata1_w[11];
          trigger_32_tdata1_d[tselect_q].itrigger_type.nmi = 0;
          trigger_32_tdata1_d[tselect_q].itrigger_type.m = tdata1_w[9];
          trigger_32_tdata1_d[tselect_q].itrigger_type.zero = 0;
          trigger_32_tdata1_d[tselect_q].itrigger_type.s = tdata1_w[7];
          trigger_32_tdata1_d[tselect_q].itrigger_type.u = tdata1_w[6];
          trigger_32_tdata1_d[tselect_q].itrigger_type.action =
              legal_action(tdata1_w[5:0], debug_mode_i && tdata1_w[59]);
        end else begin
          // Type 0, type 15 and the types that are not supported disable the trigger
          trigger_type_d[tselect_q] = 4'd15;
          trigger_32_tdata1_d[tselect_q] = '0;
          trigger_32_tdata1_d[tselect_q].tdata1_type[31:27] = {4'd15, debug_mode_i && tdata1_w[59]};
          flush_o = 1'b1;
        end
      end
    end
    if (tdata2_we && (!trigger_32_tdata1_q[tselect_q].tdata1_type[27] || debug_mode_i)) begin
      tdata2_d[tselect_q] = tdata2_i;
      flush_o = 1'b1;
    end
    if (CVA6Cfg.SdtrigSupportTextra && tdata3_we && (!trigger_32_tdata1_q[tselect_q].tdata1_type[27] || debug_mode_i)) begin
      if (CVA6Cfg.IS_XLEN32) begin
        textra32_tdata3_d[tselect_q].mhvalue   = '0;
        textra32_tdata3_d[tselect_q].mhselect  = '0;
        textra32_tdata3_d[tselect_q].zeroes    = '0;
        textra32_tdata3_d[tselect_q].sbytemask = tdata3_i[19:18];
        textra32_tdata3_d[tselect_q].svalue    = tdata3_i[17:2];
        textra32_tdata3_d[tselect_q].sselect   = (tdata3_i[1:0] == 2'd1) ? 2'd1 : 2'd0;
      end
      if (CVA6Cfg.IS_XLEN64) begin  // textra64
        textra64_tdata3_d[tselect_q].mhvalue    = '0;
        textra64_tdata3_d[tselect_q].mhselect   = '0;
        textra64_tdata3_d[tselect_q].zeroes     = '0;
        textra64_tdata3_d[tselect_q].sbytemask  = tdata3_w[39:36];
        textra64_tdata3_d[tselect_q].zero_field = '0;
        textra64_tdata3_d[tselect_q].svalue     = tdata3_w[33:2];
        textra64_tdata3_d[tselect_q].sselect    = (tdata3_w[1:0] == 2'd1) ? 2'd1 : 2'd0;
      end
    end
    if (CVA6Cfg.SdtrigSupportTextra && tdata3_we) flush_o = 1'b1;
  end

  always_comb begin : read_path
    // TSELECT read
    tselect_o = CVA6Cfg.XLEN'(tselect_q);

    // TDATA1 read (depends on trigger type)
    unique case (trigger_type_q[tselect_q])
      4'd3:
      tdata1_o = (CVA6Cfg.IS_XLEN32) ? CVA6Cfg.XLEN'(trigger_32_tdata1_q[tselect_q]) : CVA6Cfg.XLEN'({ trigger_32_tdata1_q[tselect_q].icount_type.t_type, trigger_32_tdata1_q[tselect_q].icount_type.dmode, 32'd0, trigger_32_tdata1_q[tselect_q][26:0] });
      4'd6:
      tdata1_o = (CVA6Cfg.IS_XLEN32) ? CVA6Cfg.XLEN'(trigger_32_tdata1_q[tselect_q]) : CVA6Cfg.XLEN'({ trigger_32_tdata1_q[tselect_q].mc6_type.t_type, trigger_32_tdata1_q[tselect_q].mc6_type.dmode, 32'd0, trigger_32_tdata1_q[tselect_q][26:0] });
      4'd5:
      tdata1_o = (CVA6Cfg.IS_XLEN32) ? CVA6Cfg.XLEN'(trigger_32_tdata1_q[tselect_q]) : CVA6Cfg.XLEN'({ trigger_32_tdata1_q[tselect_q].etrigger_type.t_type, trigger_32_tdata1_q[tselect_q].etrigger_type.dmode, trigger_32_tdata1_q[tselect_q].etrigger_type.hit, 45'd0, trigger_32_tdata1_q[tselect_q][12:0] });
      4'd4:
      tdata1_o = (CVA6Cfg.IS_XLEN32) ? CVA6Cfg.XLEN'(trigger_32_tdata1_q[tselect_q]) : CVA6Cfg.XLEN'({ trigger_32_tdata1_q[tselect_q].itrigger_type.t_type, trigger_32_tdata1_q[tselect_q].itrigger_type.dmode, trigger_32_tdata1_q[tselect_q].itrigger_type.hit, 45'd0, trigger_32_tdata1_q[tselect_q][12:0] });
      4'd15:
      tdata1_o = {
        4'd15, trigger_32_tdata1_q[tselect_q].tdata1_type[27], {(CVA6Cfg.XLEN - 5) {1'b0}}
      };
      default: tdata1_o = '0;
    endcase

    // TDATA2 read
    tdata2_o = tdata2_q[tselect_q];

    // TDATA3 read
    tdata3_o = '0;
    if (CVA6Cfg.SdtrigSupportTextra)
      tdata3_o = (CVA6Cfg.IS_XLEN32) ? CVA6Cfg.XLEN'(textra32_tdata3_q[tselect_q]) : CVA6Cfg.XLEN'(textra64_tdata3_q[tselect_q]);
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin : state_update
    if (~rst_ni) begin
      tselect_q <= '0;
      e_matched_q <= '0;
      sdtrig_commit_std_exception_valid_q <= 1'b0;
      sdtrig_commit_icount_valid_o <= 1'b0;
      sdtrig_commit_icount_nr_instr_o <= '0;
      sdtrig_commit_action_o <= '0;
      for (int i = 0; i < NrTriggers; ++i) begin
        trigger_type_q[i] <= 4'd15;
        trigger_32_tdata1_q[i] <= {4'd15, 28'd0};
        textra32_tdata3_q[i] <= '0;
        textra64_tdata3_q[i] <= '0;
        tdata2_q[i] <= '0;
      end
    end else if (CVA6Cfg.Sdtrig) begin
      textra32_tdata3_q                   <= textra32_tdata3_d;
      textra64_tdata3_q                   <= textra64_tdata3_d;
      trigger_type_q                      <= trigger_type_d;
      trigger_32_tdata1_q                 <= trigger_32_tdata1_d;
      tselect_q                           <= tselect_d;
      tdata2_q                            <= tdata2_d;
      sdtrig_commit_icount_valid_o        <= sdtrig_commit_icount_valid_d;
      sdtrig_commit_icount_nr_instr_o     <= sdtrig_commit_icount_nr_instr_d;
      sdtrig_commit_action_o              <= sdtrig_commit_action_d;
      sdtrig_commit_std_exception_valid_q <= sdtrig_commit_std_exception_valid_d;
      e_matched_q                         <= e_matched_d;
    end
  end

  assign sdtrig_commit_std_exception_valid_o = sdtrig_commit_std_exception_valid_q;

  //pragma translate_off
`ifndef VERILATOR
  initial assert (CVA6Cfg.SdtrigNrTriggers <= $bits(exception_t'(0).sdtrig_hit))
  else $fatal(1, "[trigger_module] exception_t.sdtrig_hit is narrower than SdtrigNrTriggers");
`endif
  //pragma translate_on

endmodule
