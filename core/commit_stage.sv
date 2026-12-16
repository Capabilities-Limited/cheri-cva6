// Copyright 2018 ETH Zurich and University of Bologna.
// Copyright 2025 Bruno Sá and Zero-Day Labs.
// Copyright 2025 Capabilities Limited.
// Copyright and related rights are licensed under the Solderpad Hardware
// License, Version 0.51 (the "License"); you may not use this file except in
// compliance with the License.  You may obtain a copy of the License at
// http://solderpad.org/licenses/SHL-0.51. Unless required by applicable law
// or agreed to in writing, software, hardware and materials distributed under
// this License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR
// CONDITIONS OF ANY KIND, either express or implied. See the License for the
// specific language governing permissions and limitations under the License.
//
// Author: Florian Zaruba, ETH Zurich
// Date: 15.04.2017
// Description: Commits to the architectural state resulting from the scoreboard.


module commit_stage
  import ariane_pkg::*;
#(
    parameter config_pkg::cva6_cfg_t CVA6Cfg = config_pkg::cva6_cfg_empty,
    parameter type exception_t = logic,
    parameter type scoreboard_entry_t = logic
) (
    // Subsystem Clock - SUBSYSTEM
    input logic clk_i,
    // Asynchronous reset active low - SUBSYSTEM
    input logic rst_ni,
    // Request to halt the core - CONTROLLER
    input logic halt_i,
    // request to flush dcache, also flush the pipeline - CACHE
    input logic flush_dcache_i,
    // TO_BE_COMPLETED - EX_STAGE
    output exception_t exception_o,
    // Mark the F state as dirty - CSR_REGFILE
    output logic dirty_fp_state_o,
    // TO_BE_COMPLETED - CSR_REGFILE
    input logic single_step_i,
    // TO_BE_COMPLETED - CSR_REGFILE
    input logic halt_for_single_step_i,
    // TO_BE_COMPLETED - CSR_REGFILE
    output logic commit_single_step_o,
    // The instruction we want to commit - ISSUE_STAGE
    input scoreboard_entry_t [CVA6Cfg.NrCommitPorts-1:0] commit_instr_i,
    // The instruction is cancelled - ISSUE_STAGE
    input logic [CVA6Cfg.NrCommitPorts-1:0] commit_drop_i,
    // Acknowledge that we are indeed committing - ISSUE_STAGE
    output logic [CVA6Cfg.NrCommitPorts-1:0] commit_ack_o,
    // Acknowledge that we are indeed committing - CSR_REGFILE
    output logic [CVA6Cfg.NrCommitPorts-1:0] commit_macro_ack_o,
    // Register file write address - ISSUE_STAGE
    output logic [CVA6Cfg.NrCommitPorts-1:0][4:0] waddr_o,
    // Register file write data - ISSUE_STAGE
    output logic [CVA6Cfg.NrCommitPorts-1:0][CVA6Cfg.REGLEN-1:0] wdata_o,
    // Register file write enable - ISSUE_STAGE
    output logic [CVA6Cfg.NrCommitPorts-1:0] we_gpr_o,
    // Floating point register enable - ISSUE_STAGE
    output logic [CVA6Cfg.NrCommitPorts-1:0] we_fpr_o,
    // Result of AMO operation - CACHE
    input amo_resp_t amo_resp_i,
    // Cap filter to apply to amo result - EX_STAGE
    input cva6_cheri_pkg::cap_load_filter_t amo_cap_filter_i,
    // Current PCC - ISSUE_STAGE
    input logic [CVA6Cfg.PCLEN-1:0] pcc_i,
    // TO_BE_COMPLETED - FRONTEND_CSR_REGFILE
    output logic [CVA6Cfg.PCLEN-1:0] pc_o,
    // Last committed DII ID - FRONTEND
    output logic [CVA6Cfg.DIIIDLEN-1 : 0] dii_id_o,
    // Decoded CSR operation - CSR_REGFILE
    output fu_op csr_op_o,
    // Whether the CSR operation is immediate-based - CSR_REGFILE
    output logic csr_op_is_imm_o,
    // Data to write to CSR - CSR_REGFILE
    output logic [CVA6Cfg.REGLEN-1:0] csr_wdata_o,
    // Data to read from CSR - CSR_REGFILE
    input logic [CVA6Cfg.REGLEN-1:0] csr_rdata_i,
    // Write the fflags CSR - CSR_REGFILE
    output logic csr_write_fflags_o,
    // Exception or interrupt occurred in CSR stage (the same as commit) - CSR_REGFILE
    input exception_t csr_exception_i,
    // Commit the pending store - EX_STAGE
    output logic commit_lsu_o,
    // Commit buffer of LSU is ready - EX_STAGE
    input logic commit_lsu_ready_i,
    // Transaction id of first commit port - ID_STAGE
    output logic [CVA6Cfg.TRANS_ID_BITS-1:0] commit_tran_id_o,
    // Valid AMO in commit stage - EX_STAGE
    output logic amo_valid_commit_o,
    // No store is pending - EX_STAGE
    input logic no_st_pending_i,
    // Commit the pending CSR instruction - EX_STAGE
    output logic commit_csr_o,
    // Flush I$ and pipeline - CONTROLLER
    output logic fence_i_o,
    // Flush D$ and pipeline - CONTROLLER
    output logic fence_o,
    // Request a pipeline flush - CONTROLLER
    output logic flush_commit_o,
    // Flush TLBs and pipeline - CONTROLLER
    output logic sfence_vma_o,
    // TO_BE_COMPLETED - CONTROLLER
    output logic hfence_vvma_o,
    // TO_BE_COMPLETED - CONTROLLER
    output logic hfence_gvma_o,
    // Trigger module
    input logic sdtrig_commit_icount_valid_i,
    input logic [(CVA6Cfg.NrCommitPorts > 1 ? $clog2(
CVA6Cfg.NrCommitPorts
) : 1)-1:0] sdtrig_commit_icount_nr_instr_i,
    input logic [CVA6Cfg.XLEN-1:0] sdtrig_commit_action_i,
    input logic sdtrig_commit_std_exception_valid_i,
    // Load data trigger match on the value an AMO or lr returns - TRIGGER MODULE
    input exception_t sdtrig_amo_ex_i,
    // Debug mode is active - CSR
    input logic debug_mode_i
);

  // ila_0 i_ila_commit (
  //     .clk(clk_i), // input wire clk
  //     .probe0(commit_instr_i[0].pc), // input wire [63:0]  probe0
  //     .probe1(commit_instr_i[1].pc), // input wire [63:0]  probe1
  //     .probe2(commit_instr_i[0].valid), // input wire [0:0]  probe2
  //     .probe3(commit_instr_i[1].valid), // input wire [0:0]  probe3
  //     .probe4(commit_ack_o[0]), // input wire [0:0]  probe4
  //     .probe5(commit_ack_o[0]), // input wire [0:0]  probe5
  //     .probe6(1'b0), // input wire [0:0]  probe6
  //     .probe7(1'b0), // input wire [0:0]  probe7
  //     .probe8(1'b0), // input wire [0:0]  probe8
  //     .probe9(1'b0) // input wire [0:0]  probe9
  // );

  for (genvar i = 0; i < CVA6Cfg.NrCommitPorts; i++) begin : gen_waddr
    assign waddr_o[i] = commit_instr_i[i].rd;
  end

  always_comb begin : prepare_pc_o
    // Recalculate the PCC with correct address.
    // Representability check _is_ required because this will be used in exception cases
    // TODO note that this metadata calculation is currently duplicated with the issue stage
    automatic cva6_cheri_pkg::cap_meta_data_t pcc_meta;
    automatic cva6_cheri_pkg::cap_reg_t pcc_o;
    pcc_meta = cva6_cheri_pkg::get_cap_reg_meta_data(pcc_i);
    pcc_o = cva6_cheri_pkg::set_cap_reg_address(pcc_i, commit_instr_i[0].pc, pcc_meta);
    pcc_o = cva6_cheri_pkg::set_cap_reg_int_mode(pcc_o, commit_instr_i[0].int_mode);
    pc_o = pcc_o;
  end
  if (CVA6Cfg.RVFI_DII) assign dii_id_o = commit_instr_i[0].dii_id;
  // Dirty the FP state if we are committing anything related to the FPU
  always_comb begin : dirty_fp_state
    dirty_fp_state_o = 1'b0;
    for (int i = 0; i < CVA6Cfg.NrCommitPorts; i++) begin
      dirty_fp_state_o |= commit_ack_o[i] & ((commit_instr_i[i].fu inside {FPU, FPU_VEC} & CVA6Cfg.FpPresent & ariane_pkg::fd_changes_rd_state(
          commit_instr_i[i].op
      )) || (CVA6Cfg.FpPresent && ariane_pkg::is_rd_fpr(
          commit_instr_i[i].op
          // Check if we issued a vector floating-point instruction to the accelerator
      ))) | (commit_instr_i[i].fu == ACCEL && commit_instr_i[i].vfp);
    end
  end

  assign commit_tran_id_o = commit_instr_i[0].trans_id;
  assign csr_op_is_imm_o  = commit_instr_i[0].use_zimm;

  logic do_halt;
  assign do_halt = commit_instr_i[0].valid && !commit_drop_i[0] && (halt_for_single_step_i || halt_i);
  assign commit_single_step_o = do_halt && halt_for_single_step_i;

  // A load data trigger breaks after its load: the load retires, then the
  // break is taken on the next instruction, before it executes. sdtrig_after_q
  // holds the break in between. While it is pending no instruction commits.
  exception_t sdtrig_after_d, sdtrig_after_q;
  logic sdtrig_after_pending;
  assign sdtrig_after_pending = CVA6Cfg.SdtrigMcontrol6LoadData && sdtrig_after_q.timing && !debug_mode_i;

  logic instr_0_is_amo;
  logic [CVA6Cfg.NrCommitPorts-1:0] commit_macro_ack;
  assign instr_0_is_amo = is_amo(commit_instr_i[0].op);
  // The LR, SC or AMO at the head of the commit stage failed in the data cache (bus error or
  // uncorrectable ECC error): it is not committed and raises a HARDWARE_ERROR exception instead.
  logic amo_error;
  assign amo_error = (CVA6Cfg.RVZalrsc || CVA6Cfg.RVZaamo) && instr_0_is_amo && amo_resp_i.ack && amo_resp_i.error;
  // -------------------
  // Commit Instruction
  // -------------------
  // write register file or commit instruction in LSU or CSR Buffer
  always_comb begin : commit
    // default assignments
    commit_ack_o[0] = 1'b0;
    commit_macro_ack[0] = 1'b0;

    amo_valid_commit_o = 1'b0;

    we_gpr_o[0] = 1'b0;
    we_fpr_o = '{default: 1'b0};
    commit_lsu_o = 1'b0;
    commit_csr_o = 1'b0;
    // amos will commit on port 0
    if ((CVA6Cfg.RVZalrsc || CVA6Cfg.RVZaamo) && amo_resp_i.ack) begin
      wdata_o[0] = cva6_cheri_pkg::cap_mem_to_cap_reg({amo_resp_i.cap_vld,
                                                       amo_resp_i.result[CVA6Cfg.CLEN-1:0]});
      wdata_o[0] = cva6_cheri_pkg::apply_cap_load_filter(wdata_o[0], amo_cap_filter_i);
    end else begin
      wdata_o[0] = commit_instr_i[0].result;
    end

    csr_op_o = ADD;  // this corresponds to a CSR NOP
    csr_wdata_o = {CVA6Cfg.REGLEN{1'b0}};
    fence_i_o = 1'b0;
    fence_o = 1'b0;
    sfence_vma_o = 1'b0;
    hfence_vvma_o = 1'b0;
    hfence_gvma_o = 1'b0;
    csr_write_fflags_o = 1'b0;
    flush_commit_o = 1'b0;

    // we do not commit the instruction yet if we requested a halt
    if (commit_instr_i[0].valid && !do_halt) begin
      // we will not commit the instruction if we took an exception
      if (commit_instr_i[0].ex.valid || sdtrig_after_pending
      || ((CVA6Cfg.SdtrigEtrigger || CVA6Cfg.SdtrigItrigger) && sdtrig_commit_std_exception_valid_i || (CVA6Cfg.SdtrigIcount && sdtrig_commit_icount_valid_i && sdtrig_commit_icount_nr_instr_i == 0))) begin
        // However we can drop it (with its exception)
        if (commit_drop_i[0]) begin
          commit_ack_o[0] = 1'b1;
        end
      end else begin
        commit_ack_o[0] = 1'b1;

        if (CVA6Cfg.RVZCMP && commit_instr_i[0].is_macro_instr && commit_instr_i[0].is_last_macro_instr)
          commit_macro_ack[0] = 1'b1;
        else commit_macro_ack[0] = 1'b0;

        if (!commit_drop_i[0]) begin
          // we can definitely write the register file
          // if the instruction is not committing anything the destination
          if (CVA6Cfg.FpPresent && ariane_pkg::is_rd_fpr(commit_instr_i[0].op)) begin
            we_fpr_o[0] = 1'b1;
          end else begin
            we_gpr_o[0] = 1'b1;
          end
        end

        // check whether the instruction we retire was a store
        if (commit_instr_i[0].fu == STORE && !((CVA6Cfg.RVZalrsc || CVA6Cfg.RVZaamo) && instr_0_is_amo)) begin
          // check if the LSU is ready to accept another commit entry (e.g.: a non-speculative store)
          if (commit_lsu_ready_i) begin
            commit_lsu_o = 1'b1;
            // stall in case the store buffer is not able to accept anymore instructions
          end else begin
            commit_ack_o[0] = 1'b0;
          end
        end
        // ---------
        // FPU Flags
        // ---------
        if (CVA6Cfg.FpPresent) begin
          if (commit_instr_i[0].fu inside {FPU, FPU_VEC}) begin
            if (!commit_drop_i[0]) begin
              // write the CSR with potential exception flags from retiring floating point instruction
              csr_wdata_o[CVA6Cfg.XLEN-1:0] = {
                {CVA6Cfg.XLEN - 5{1'b0}}, commit_instr_i[0].ex.cause[4:0]
              };
              csr_write_fflags_o = 1'b1;
            end
          end
        end
        // ---------
        // CSR Logic
        // ---------
        // check whether the instruction we retire was a CSR instruction and it did not
        // throw an exception
        if (commit_instr_i[0].fu == CSR) begin
          // write the CSR file
          csr_op_o    = commit_instr_i[0].op;
          csr_wdata_o = commit_instr_i[0].result;
          if (!commit_drop_i[0]) begin
            if (!csr_exception_i.valid) begin
              commit_csr_o = 1'b1;
              wdata_o[0]   = csr_rdata_i;
            end else begin
              commit_ack_o[0] = 1'b0;
              we_gpr_o[0] = 1'b0;
            end
          end
        end
        // ------------------
        // SFENCE.VMA Logic
        // ------------------
        // sfence.vma is idempotent so we can safely re-execute it after returning
        // from interrupt service routine
        // check if this instruction was a SFENCE_VMA
        if (CVA6Cfg.RVS && commit_instr_i[0].op == SFENCE_VMA) begin
          if (!commit_drop_i[0]) begin
            // no store pending so we can flush the TLBs and pipeline
            sfence_vma_o = no_st_pending_i;
            // wait for the store buffer to drain until flushing the pipeline
            commit_ack_o[0] = no_st_pending_i;
          end
        end
        // ------------------
        // HFENCE.VVMA Logic
        // ------------------
        // hfence.vvma is idempotent so we can safely re-execute it after returning
        // from interrupt service routine
        // check if this instruction was a HFENCE_VVMA
        if (CVA6Cfg.RVH && commit_instr_i[0].op == HFENCE_VVMA) begin
          if (!commit_drop_i[0]) begin
            // no store pending so we can flush the TLBs and pipeline
            hfence_vvma_o   = no_st_pending_i;
            // wait for the store buffer to drain until flushing the pipeline
            commit_ack_o[0] = no_st_pending_i;
          end
        end
        // ------------------
        // HFENCE.GVMA Logic
        // ------------------
        // hfence.gvma is idempotent so we can safely re-execute it after returning
        // from interrupt service routine
        // check if this instruction was a HFENCE_GVMA
        if (CVA6Cfg.RVH && commit_instr_i[0].op == HFENCE_GVMA) begin
          if (!commit_drop_i[0]) begin
            // no store pending so we can flush the TLBs and pipeline
            hfence_gvma_o   = no_st_pending_i;
            // wait for the store buffer to drain until flushing the pipeline
            commit_ack_o[0] = no_st_pending_i;
          end
        end
        // ------------------
        // FENCE.I Logic
        // ------------------
        // fence.i is idempotent so we can safely re-execute it after returning
        // from interrupt service routine
        // Fence synchronizes data and instruction streams. That means that we need to flush the private icache
        // and the private dcache. This is the most expensive instruction.
        if (commit_instr_i[0].op == FENCE_I || (flush_dcache_i && CVA6Cfg.DCacheType == config_pkg::WB && commit_instr_i[0].fu != STORE)) begin
          if (!commit_drop_i[0]) begin
            commit_ack_o[0] = no_st_pending_i;
            // tell the controller to flush the I$
            fence_i_o = no_st_pending_i;
          end
        end
        // ------------------
        // FENCE Logic
        // ------------------
        // fence is idempotent so we can safely re-execute it after returning
        // from interrupt service routine
        if (commit_instr_i[0].op == FENCE) begin
          if (!commit_drop_i[0]) begin
            commit_ack_o[0] = no_st_pending_i;
            // tell the controller to flush the D$
            fence_o = no_st_pending_i;
          end
        end
        // ------------------
        // AMO
        // ------------------
        if ((CVA6Cfg.RVZalrsc || CVA6Cfg.RVZaamo) && instr_0_is_amo) begin
          // AMO finished
          commit_ack_o[0] = amo_resp_i.ack;
          // flush the pipeline
          flush_commit_o = amo_resp_i.ack;
          amo_valid_commit_o = 1'b1;
          we_gpr_o[0] = amo_resp_i.ack;
          // failed: no commit, no register write and no commit flush (the exception flushes)
          if (amo_error) begin
            commit_ack_o[0] = 1'b0;
            flush_commit_o  = 1'b0;
            we_gpr_o[0]     = 1'b0;
          end
        end
      end
    end

    if (CVA6Cfg.NrCommitPorts > 1) begin
      commit_macro_ack[1] = 1'b0;
      commit_ack_o[1]     = 1'b0;
      we_gpr_o[1]         = 1'b0;
      wdata_o[1]          = commit_instr_i[1].result;

      // -----------------
      // Commit Port 2
      // -----------------
      // check if the second instruction can be committed as well and the first wasn't a CSR instruction
      // also if we are in single step mode don't retire the second instruction
      if (commit_ack_o[0] && commit_instr_i[1].valid
                                && !halt_i
                                && !(commit_instr_i[0].fu inside {CSR})
                                && !flush_dcache_i
                                && !((CVA6Cfg.RVZalrsc || CVA6Cfg.RVZaamo) && instr_0_is_amo)
                                && !single_step_i
                                && !(CVA6Cfg.Sdtrig && sdtrig_commit_icount_valid_i && 32'(sdtrig_commit_icount_nr_instr_i) < CVA6Cfg.NrCommitPorts)
                                && !(CVA6Cfg.SdtrigMcontrol6LoadData && commit_instr_i[0].ex.timing)) begin
        // only if the first instruction didn't throw an exception and this instruction won't throw an exception
        // and the functional unit is of type ALU, LOAD, CTRL_FLOW, MULT, FPU or FPU_VEC
        if (!commit_instr_i[1].ex.valid && (commit_instr_i[1].fu inside {ALU, LOAD, CTRL_FLOW, MULT, FPU, FPU_VEC, CLU})) begin

          if (CVA6Cfg.RVZCMP && commit_instr_i[1].is_macro_instr && commit_instr_i[1].is_last_macro_instr)
            commit_macro_ack[1] = 1'b1;
          else commit_macro_ack[1] = 1'b0;

          commit_ack_o[1] = 1'b1;

          if (!commit_drop_i[1]) begin
            if (CVA6Cfg.FpPresent && ariane_pkg::is_rd_fpr(commit_instr_i[1].op))
              we_fpr_o[1] = 1'b1;
            else we_gpr_o[1] = 1'b1;

            // additionally check if we are retiring an FPU instruction because we need to make sure that we write all
            // exception flags
            if (CVA6Cfg.FpPresent) begin
              if (commit_instr_i[1].fu inside {FPU, FPU_VEC}) begin
                if (csr_write_fflags_o)
                  csr_wdata_o[CVA6Cfg.XLEN-1:0] = {
                    {CVA6Cfg.XLEN - 5{1'b0}},
                    (commit_instr_i[0].ex.cause[4:0] | commit_instr_i[1].ex.cause[4:0])
                  };
                else
                  csr_wdata_o[CVA6Cfg.XLEN-1:0] = {
                    {CVA6Cfg.XLEN - 5{1'b0}}, commit_instr_i[1].ex.cause[4:0]
                  };
                csr_write_fflags_o = 1'b1;
              end
            end
          end
        end
      end
    end
    if (CVA6Cfg.RVZCMP) begin
      for (int i = 0; i < CVA6Cfg.NrCommitPorts; i++) begin
        commit_macro_ack_o[i] = commit_instr_i[i].is_macro_instr ? commit_macro_ack[i] : commit_ack_o[i];
      end
    end else commit_macro_ack_o = commit_ack_o;
  end

  // -----------------------------
  // Exception & Interrupt Logic
  // -----------------------------
  // here we know for sure that we are taking the exception
  always_comb begin : exception_handling
    // Multiple simultaneous interrupts and traps at the same privilege level are handled in the following decreasing
    // priority order: external interrupts, software interrupts, timer interrupts, then finally any synchronous traps. (1.10 p.30)
    // interrupts are correctly prioritized in the CSR reg file, exceptions are prioritized here
    exception_o.valid = 1'b0;
    exception_o.cause = '0;
    exception_o.tval = '0;
    exception_o.tval2 = '0;
    exception_o.tinst = '0;
    exception_o.gva = 1'b0;
    exception_o.timing = 1'b0;
    exception_o.sdtrig_hit = '0;

    // A load data trigger match on an instruction that retires, or on the
    // value an AMO or lr returns, breaks before the next instruction
    sdtrig_after_d = sdtrig_after_q;
    if (CVA6Cfg.SdtrigMcontrol6LoadData) begin
      if (commit_ack_o[0] && !commit_drop_i[0] && commit_instr_i[0].ex.timing) begin
        sdtrig_after_d = commit_instr_i[0].ex;
      end else if (CVA6Cfg.NrCommitPorts > 1 && commit_ack_o[CVA6Cfg.NrCommitPorts-1] &&
                   !commit_drop_i[CVA6Cfg.NrCommitPorts-1] &&
                   commit_instr_i[CVA6Cfg.NrCommitPorts-1].ex.timing) begin
        sdtrig_after_d = commit_instr_i[CVA6Cfg.NrCommitPorts-1].ex;
      end else if (CVA6Cfg.RVA && commit_ack_o[0] && !commit_drop_i[0] && sdtrig_amo_ex_i.timing) begin
        sdtrig_after_d = sdtrig_amo_ex_i;
      end
    end

    // we need a valid instruction in the commit stage
    if (commit_instr_i[0].valid && !commit_drop_i[0]) begin
      // ------------------------
      // check for CSR exception
      // ------------------------
      if (csr_exception_i.valid) begin
        exception_o = csr_exception_i;
        exception_o.tval = commit_instr_i[0].ex.tval;
        if (CVA6Cfg.RVH) begin
          exception_o.tinst = commit_instr_i[0].ex.tinst;
          exception_o.tval2 = commit_instr_i[0].ex.tval2;
          exception_o.gva   = commit_instr_i[0].ex.gva;
        end
      end
      // ------------------------
      // LR/SC/AMO error
      // ------------------------
      // tval is 0: the address is not known here as a virtual address. The physical address
      // (amo_resp_i.addr) is meant to be logged in a RAS error record (RERI addr_info).
      if (amo_error) begin
        exception_o.valid = 1'b1;
        exception_o.cause = riscv::HARDWARE_ERROR;
        exception_o.tval  = '0;
        exception_o.tval2 = '0;
        exception_o.tinst = '0;
        exception_o.gva   = 1'b0;
      end
      // ------------------------
      // Earlier Exceptions
      // ------------------------
      // but we give precedence to exceptions which happened earlier e.g.: instruction page
      // faults for example
      if (commit_instr_i[0].ex.valid) begin
        exception_o = commit_instr_i[0].ex;
      end
    end
    // Don't take any exceptions iff:
    // - If we halted the processor
    // - We completed a single step
    if (do_halt) begin
      exception_o.valid = 1'b0;
    end

    // A commit-time trigger takes its action on the next instruction to
    // execute: icount once its counter has run out, or an exception/interrupt
    // trigger at the start of the trap handler. They write 0 to tval.
    if (commit_instr_i[0].valid && !commit_drop_i[0] && !do_halt
    && ((CVA6Cfg.SdtrigIcount && sdtrig_commit_icount_valid_i && sdtrig_commit_icount_nr_instr_i == '0)
    || ((CVA6Cfg.SdtrigEtrigger || CVA6Cfg.SdtrigItrigger) && sdtrig_commit_std_exception_valid_i))) begin
      exception_o       = '0;
      exception_o.valid = 1'b1;
      exception_o.cause = sdtrig_commit_action_i;
    end

    // The break of a load data trigger is taken on the instruction that
    // follows its load, which does not commit. It comes before any exception
    // of that instruction.
    if (sdtrig_after_pending && commit_instr_i[0].valid && !commit_drop_i[0] && !do_halt) begin
      exception_o        = sdtrig_after_q;
      exception_o.valid  = 1'b1;
      // tells the trigger module the trigger fired after its instruction
      exception_o.timing = 1'b1;
      sdtrig_after_d     = '0;
    end
  end

  if (CVA6Cfg.SdtrigMcontrol6LoadData) begin : gen_sdtrig_after
    always_ff @(posedge clk_i, negedge rst_ni) begin
      if (!rst_ni) begin
        sdtrig_after_q <= '0;
      end else begin
        sdtrig_after_q <= sdtrig_after_d;
      end
    end
  end else begin : gen_no_sdtrig_after
    assign sdtrig_after_q = '0;
  end

  //pragma translate_off
  // An instruction never commits while the break of a load data trigger waits for it
  sdtrig_after_blocks_commit :
  assert property (@(posedge clk_i) disable iff (!rst_ni)
        sdtrig_after_pending |-> !(commit_ack_o[0] && !commit_drop_i[0]))
  else $error("[commit_stage] instruction committed before the break of a load data trigger");
  //pragma translate_on
endmodule
