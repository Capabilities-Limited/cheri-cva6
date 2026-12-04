// Copyright 2020 Thales DIS design services SAS
//
// Licensed under the Solderpad Hardware Licence, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
// You may obtain a copy of the License at https://solderpad.org/licenses/
//
// Original Author: Jean-Roch COULON - Thales
//
`ifndef DII
`ifndef READ_SYMBOL_T
`define READ_SYMBOL_T
import "DPI-C" function byte read_symbol (input string symbol_name, inout longint unsigned address);
`endif

`ifndef READ_ELF_T
`define READ_ELF_T
import "DPI-C" function void read_elf(input string filename);
import "DPI-C" function byte get_section(output longint address, output longint len);
import "DPI-C" context function void read_section_sv(input longint address, inout byte buffer[]);
`endif
`endif


module rvfi_tracer #(
  parameter config_pkg::cva6_cfg_t CVA6Cfg = config_pkg::cva6_cfg_empty,
  parameter type rvfi_instr_t = logic,
  parameter type rvfi_csr_t = logic,
  //
  parameter logic [7:0] HART_ID      = '0,
  parameter int unsigned DEBUG_START = 0,
  parameter int unsigned DEBUG_STOP  = 0
)(
  input logic                           clk_i,
  input logic                           rst_ni,
  input rvfi_instr_t[CVA6Cfg.NrCommitPorts-1:0] rvfi_i,
  input rvfi_csr_t                      rvfi_csr_i,
  output logic[31:0]                    end_of_test_o
);

  longint unsigned TOHOST_ADDR;
  string binary;
  int f;
  int unsigned SIM_FINISH;
  initial begin
    TOHOST_ADDR = '0;
    f = $fopen($sformatf("trace_rvfi_hart_%h.dasm", HART_ID), "w");
    if (!$value$plusargs("time_out=%d", SIM_FINISH)) SIM_FINISH = 2000000;
    if (!$value$plusargs("tohost_addr=%h", TOHOST_ADDR)) TOHOST_ADDR = '0;
`ifndef DII
    if (TOHOST_ADDR == '0) begin
        if (!$value$plusargs("elf_file=%s", binary)) binary = "";
        if (binary != "") begin
            read_elf(binary);
            read_symbol("tohost", TOHOST_ADDR);
        end
        $display("*** [rvf_tracer] INFO: Loading binary : %s", binary);
        $display("*** [rvf_tracer] INFO: tohost_addr: %h", TOHOST_ADDR);
        if (TOHOST_ADDR == '0) begin
            $display("*** [rvf_tracer] WARNING: No valid address of 'tohost' (tohost == 0x%h), termination possible only by timeout or Ctrl-C!\n", TOHOST_ADDR);
            $fwrite(f, "*** [rvfi_tracer] WARNING No valid address of 'tohost' (tohost == 0x%h), termination possible only by timeout or Ctrl-C!\n", TOHOST_ADDR);
        end
    end
`endif
  end

  final $fclose(f);

  logic [31:0] cycles;
  logic[31:0] end_of_test_d;
  logic[31:0] end_of_test_q;

  function automatic logic fp_instr_writes_gpr(logic [31:0] insn);
    logic [6:0] opcode;
    logic [4:0] funct5;
    logic [2:0] rm;

    opcode = insn[6:0];
    funct5 = insn[31:27];
    rm = insn[14:12];

    if (opcode != riscv::OpcodeOpFp) begin
      return 1'b0;
    end

    if (funct5 == 5'b11000) begin
      return 1'b1;
    end

    if (funct5 == 5'b10100) begin
      return 1'b1;
    end

    if (funct5 == 5'b11100) begin
      if ((rm == 3'b000) || (rm == 3'b001)) begin
        return 1'b1;
      end
      if (CVA6Cfg.XF16ALT && ((rm == 3'b100) || (rm == 3'b101))) begin
        return 1'b1;
      end
    end

    return 1'b0;
  endfunction

  assign end_of_test_o = end_of_test_q;

  //  End of test, through the HTIF tohost register. tohost is 64 bits: the payload in [47:0], the
  //  command in [55:48] and the device in [63:56]. Device 0, command 0 with payload bit 0 set is
  //  an exit, with the exit code in payload[47:1]. Any other device/command (e.g. a console
  //  character: device 1, command 1) is not an exit.
  //  A 64-bit store is decided at once. A 32-bit store to the low word is held pending until the
  //  upper word is written: a zero upper word confirms the exit (riscv-tests, basic-rvy-tests),
  //  a non-zero one cancels it (console output, which writes the upper word straight after the
  //  low word). Some tests never write the upper word: older riscv-tests store the same low word
  //  in a loop, and the riscv-arch-test halt stores it once and spins. The pending exit is also
  //  confirmed by storing the same low word again, or by HtifConfirmInsns more instructions
  //  without a store to the upper word.
  localparam int unsigned HtifConfirmInsns = 8;
  logic        htif_pending_d, htif_pending_q;
  logic [31:0] htif_low_d, htif_low_q;
  logic [3:0]  htif_count_d, htif_count_q;

  always_comb begin
    end_of_test_d  = end_of_test_q;
    htif_pending_d = htif_pending_q;
    htif_low_d     = htif_low_q;
    htif_count_d   = htif_count_q;

    for (int i = 0; i < CVA6Cfg.NrCommitPorts; i++) begin
      if (rvfi_i[i].valid) begin
        if ((rvfi_i[i].mem_wmask != 0) && (TOHOST_ADDR != '0) &&
            (rvfi_i[i].mem_paddr == TOHOST_ADDR)) begin
          if ((rvfi_i[i].mem_wmask >> 4) != 0) begin
            //  64-bit store: an exit if device and command ([63:48]) are 0
            if (rvfi_i[i].mem_wdata[0] && ((rvfi_i[i].mem_wdata >> 48) & 16'hffff) == 0)
              end_of_test_d = rvfi_i[i].mem_wdata[31:0];
            htif_pending_d = 1'b0;
          end else if (htif_pending_d && (rvfi_i[i].mem_wdata[31:0] == htif_low_d)) begin
            //  the same low word again: an older riscv-tests exit loop
            end_of_test_d  = htif_low_d;
            htif_pending_d = 1'b0;
          end else begin
            htif_pending_d = rvfi_i[i].mem_wdata[0];
            htif_low_d     = rvfi_i[i].mem_wdata[31:0];
            htif_count_d   = '0;
          end
        end else if ((rvfi_i[i].mem_wmask != 0) && (TOHOST_ADDR != '0) &&
                     (rvfi_i[i].mem_paddr == TOHOST_ADDR + 4)) begin
          //  upper word: device and command in [31:16]
          if (htif_pending_d && (rvfi_i[i].mem_wdata[31:16] == 0))
            end_of_test_d = htif_low_d;
          htif_pending_d = 1'b0;
        end else if (htif_pending_d) begin
          //  no upper word after the low word: the low word alone is the exit
          htif_count_d = htif_count_d + 1;
          if (htif_count_d >= HtifConfirmInsns) begin
            end_of_test_d  = htif_low_d;
            htif_pending_d = 1'b0;
          end
        end
      end
    end

    if (cycles > SIM_FINISH)
      end_of_test_d = 32'hffff_ffff;
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (~rst_ni) begin
      cycles <= 0;
      end_of_test_q <= 0;
      htif_pending_q <= 1'b0;
      htif_low_q <= '0;
      htif_count_q <= '0;
    end else begin
      cycles <= cycles+1;
      end_of_test_q <= end_of_test_d;
      htif_pending_q <= htif_pending_d;
      htif_low_q <= htif_low_d;
      htif_count_q <= htif_count_d;

      for (int i = 0; i < CVA6Cfg.NrCommitPorts; i++) begin
        automatic logic [63:0] pc64 = {{CVA6Cfg.XLEN-CVA6Cfg.VLEN{rvfi_i[i].pc_rdata[CVA6Cfg.VLEN-1]}}, rvfi_i[i].pc_rdata};
        // print the instruction information if the instruction is valid or a trap is taken
        if (rvfi_i[i].valid) begin
          // Instruction information
          if (rvfi_i[i].intr[2]) begin
            $fwrite(f, "core   INTERRUPT 0: 0x%h (0x%h) DASM(%h)\n",
              pc64, rvfi_i[i].insn, rvfi_i[i].insn);
          end
          else begin
            $fwrite(f, "core   0: 0x%h (0x%h) DASM(%h)\n",
              pc64, rvfi_i[i].insn, rvfi_i[i].insn);
          end
          if (rvfi_i[i].trap) begin
            automatic string cause;
            case (rvfi_i[i].cause)
              32'h0: cause = "INSTR_ADDR_MISALIGNED";
              32'h1: cause = "INSTR_ACCESS_FAULT";
              32'h2: cause = "ILLEGAL_INSTR";
              32'h3: cause = "BREAKPOINT";
              32'h4: cause = "LD_ADDR_MISALIGNED";
              32'h5: cause = "LD_ACCESS_FAULT";
              32'h6: cause = "ST_ADDR_MISALIGNED";
              32'h7: cause = "ST_ACCESS_FAULT";
              32'hb: cause = "ENV_CALL_MMODE";
              32'h8: cause = "ENV_CALL_UMODE";
              32'h9: cause = "ENV_CALL_SMODE";
              32'hc: cause = "INSTR_PAGE_FAULT";
              32'hd: cause = "LOAD_PAGE_FAULT";
              32'hf: cause = "STORE_PAGE_FAULT";
            endcase;
            if (rvfi_i[i].insn[1:0] != 2'b11) begin
              $fwrite(f, "%s exception @ 0x%h (0x%h)\n", cause, pc64, rvfi_i[i].insn[15:0]);
            end else begin
              $fwrite(f, "%s exception @ 0x%h (0x%h)\n", cause, pc64, rvfi_i[i].insn);
            end
          end else begin
            automatic logic dest_is_fp;
            // Destination register information
            if (rvfi_i[i].insn[1:0] != 2'b11) begin
              $fwrite(f, "%h 0x%h (0x%h)",
                rvfi_i[i].mode, pc64, rvfi_i[i].insn[15:0]);
            end else begin
              $fwrite(f, "%h 0x%h (0x%h)",
                rvfi_i[i].mode, pc64, rvfi_i[i].insn);
            end
            // Decode instruction to know if destination register is FP register.
            // Handle both uncompressed and compressed instructions.
            dest_is_fp = 1'b0;
            if ( rvfi_i[i].insn[6:0] == 7'b1001111 ||
                rvfi_i[i].insn[6:0] == 7'b1001011 ||
                rvfi_i[i].insn[6:0] == 7'b1000111 ||
                rvfi_i[i].insn[6:0] == 7'b1000011 ||
                rvfi_i[i].insn[6:0] == 7'b0000111 ||
                (rvfi_i[i].insn[6:0] == 7'b1010011 && rvfi_i[i].insn[31:26] != 6'b111000
                                                  && rvfi_i[i].insn[31:26] != 6'b101000
                                                  && rvfi_i[i].insn[31:26] != 6'b110000) ||
                (rvfi_i[i].insn[0] == 1'b0 && ((rvfi_i[i].insn[15:13] == 3'b001 && CVA6Cfg.XLEN == 64) ||
                                              (rvfi_i[i].insn[15:13] == 3'b011 && CVA6Cfg.XLEN == 32) ))) begin
              if (fp_instr_writes_gpr(rvfi_i[i].insn)) begin
                dest_is_fp = 1'b0;
              end else begin
                dest_is_fp = 1'b1;
              end
            end

            if (dest_is_fp) begin
              $fwrite(f, " f%d 0x%h", rvfi_i[i].rd_addr, rvfi_i[i].rd_wdata[CVA6Cfg.XLEN-1:0]);
            end else if (rvfi_i[i].rd_addr != 0) begin
              $fwrite(f, " x%d 0x%h", rvfi_i[i].rd_addr, rvfi_i[i].rd_wdata[CVA6Cfg.XLEN-1:0]);
              if (rvfi_i[i].mem_rmask != 0) begin
                $fwrite(f, " mem 0x%h", rvfi_i[i].mem_addr);
              end
            end
            // Handle memory writes (including for AMO instructions which have both rd and mem_wmask)
            if (rvfi_i[i].mem_wmask != 0) begin
              $fwrite(f, " mem 0x%h 0x%h", rvfi_i[i].mem_addr, rvfi_i[i].mem_wdata);
              if (end_of_test_d != end_of_test_q) begin
                $display("*** [rvfi_tracer] INFO: Simulation terminated after %d cycles!\n", cycles);
              end
            end
            $fwrite(f, "\n");
          end
        end
      end
    end
  end


  // Trace any custom signals
  // Define signals to be traced by adding them into debug and name arrays
  localparam int unsigned DEBUG_SIZE = 11;
  string name [0:DEBUG_SIZE-1];
  logic [63:0] debug [0:DEBUG_SIZE-1], debug_previous [0:DEBUG_SIZE-1];

  always_ff @(posedge clk_i) begin
    if (cycles > DEBUG_START && cycles < DEBUG_STOP)
      for (int index = 0; index < DEBUG_SIZE; index++)
        if (debug_previous[index] != debug[index])
          $fwrite(f, "%d %s %x\n", cycles, name[index], debug[index]);
    debug_previous <= debug;
  end

endmodule // rvfi_tracer
