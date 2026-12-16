// Unit test of the trigger module: CSR write rules, the mcontrol6 match
// points, chaining, and the hit bits, which only the commit stage sets.
`timescale 1ns / 100ps
module trigger_module_test;
  import ariane_pkg::*;

  function automatic config_pkg::cva6_cfg_t test_config();
    config_pkg::cva6_cfg_t cfg;
    cfg = build_config_pkg::build_config(cva6_config_pkg::cva6_cfg);
    cfg.Sdtrig = 1;
    cfg.SdtrigMcontrol6 = 1;
    cfg.SdtrigMcontrol6ExecAddr = 1;
    cfg.SdtrigMcontrol6ExecData = 1;
    cfg.SdtrigMcontrol6Store = 1;
    cfg.SdtrigMcontrol6LoadAddr = 1;
    cfg.SdtrigMcontrol6LoadData = 1;
    cfg.SdtrigIcount = 1;
    cfg.SdtrigNrTriggers = 4;
    cfg.SdtrigTriggerChaining = 1;
    cfg.SdtrigSupportedActions = 2'b11;
    cfg.SdtrigSupportedMatch = 10'b11_1111_1111;
    cfg.NrIssuePorts = 2;
    return cfg;
  endfunction

  localparam config_pkg::cva6_cfg_t TestCfg = test_config();
  localparam int XLEN = TestCfg.XLEN;
  localparam int NT = TestCfg.SdtrigNrTriggers;

  typedef struct packed {
    logic [XLEN-1:0] cause;
    logic [XLEN-1:0] tval;
    logic [TestCfg.GPLEN-1:0] tval2;
    logic [31:0] tinst;
    logic gva;
    logic valid;
    logic timing;
    logic [NT-1:0] sdtrig_hit;
  } exception_t;

  // mcontrol6 tdata1 (RV64): type 6, then the fields from bit 26 down
  localparam logic [63:0] MC6 = 64'h6000_0000_0000_0000;
  localparam logic [63:0] DMODE = 64'h0800_0000_0000_0000;
  localparam logic [63:0] HIT1 = 64'(1) << 25;
  localparam logic [63:0] HIT0 = 64'(1) << 22;
  localparam logic [63:0] SELECT = 64'(1) << 21;
  localparam logic [63:0] ACTION_DEBUG = 64'(1) << 12;
  localparam logic [63:0] CHAIN = 64'(1) << 11;
  localparam logic [63:0] NAPOT = 64'(1) << 7;  // match = 1
  localparam logic [63:0] M = 64'(1) << 6;
  localparam logic [63:0] S = 64'(1) << 4;
  localparam logic [63:0] U = 64'(1) << 3;
  localparam logic [63:0] EXEC = 64'(1) << 2;
  localparam logic [63:0] STT = 64'(1) << 1;
  localparam logic [63:0] LDT = 64'(1) << 0;

  logic clk = 0;
  logic rst_n = 0;
  always #1 clk = !clk;

  riscv::priv_lvl_t priv_lvl;
  logic debug_mode, mie;
  logic [XLEN-1:0] tselect_i, tdata1_i, tdata2_i;
  logic tselect_we, tdata1_we, tdata2_we;
  logic [XLEN-1:0] tdata1_o, tdata2_o;
  logic flush;
  logic [TestCfg.NrIssuePorts-1:0][TestCfg.VLEN-1:0] exec_pc;
  logic [TestCfg.NrIssuePorts-1:0][31:0] exec_instr;
  exception_t [TestCfg.NrIssuePorts-1:0] exec_ex;
  logic [3:0] exec_addr_prio;
  logic lsu_valid, lsu_is_load, lsu_is_store;
  logic [TestCfg.VLEN-1:0] lsu_vaddr;
  logic [XLEN-1:0] lsu_data;
  logic [2:0] lsu_size;
  exception_t lsu_ex;
  logic ld_valid;
  logic [XLEN-1:0] ld_data;
  logic [2:0] ld_size;
  exception_t ld_ex, amo_ex;
  exception_t ex;

  trigger_module #(
      .CVA6Cfg(TestCfg),
      .exception_t(exception_t)
  ) dut (
      .clk_i(clk),
      .rst_ni(rst_n),
      .priv_lvl_i(priv_lvl),
      .v_i(1'b0),
      .debug_mode_i(debug_mode),
      .mstatus_mie_i(mie),
      .mstatus_sie_i(1'b0),
      .medeleg_breakpoint_i(1'b0),
      .scontext_i('0),
      .tdata1_i(tdata1_i),
      .tdata2_i(tdata2_i),
      .tdata3_i('0),
      .tselect_i(tselect_i),
      .tselect_we(tselect_we),
      .tdata1_we(tdata1_we),
      .tdata2_we(tdata2_we),
      .tdata3_we(1'b0),
      .tselect_o(),
      .tdata1_o(tdata1_o),
      .tdata2_o(tdata2_o),
      .tdata3_o(),
      .flush_o(flush),
      .exec_pc_i(exec_pc),
      .exec_instr_i(exec_instr),
      .exec_instr_valid_i('1),
      .exec_ex_o(exec_ex),
      .exec_addr_prio_o(exec_addr_prio),
      .lsu_valid_i(lsu_valid),
      .lsu_vaddr_i(lsu_vaddr),
      .lsu_data_i(lsu_data),
      .lsu_is_load_i(lsu_is_load),
      .lsu_is_store_i(lsu_is_store),
      .lsu_size_i(lsu_size),
      .lsu_ex_o(lsu_ex),
      .ld_valid_i(ld_valid),
      .ld_data_i(ld_data),
      .ld_size_i(ld_size),
      .ld_ex_o(ld_ex),
      .amo_valid_i(1'b0),
      .amo_data_i('0),
      .amo_size_i('0),
      .amo_ex_o(amo_ex),
      .commit_ack_i('0),
      .ex_i(ex),
      .sdtrig_commit_std_exception_valid_o(),
      .sdtrig_commit_icount_valid_o(),
      .sdtrig_commit_action_o(),
      .sdtrig_commit_icount_nr_instr_o()
  );

  int errors = 0;
  task automatic check(input logic cond, input string what);
    if (!cond) begin
      $display("FAIL: %s", what);
      errors++;
    end
  endtask

  task automatic step();
    @(posedge clk);
    #0.5;
  endtask

  task automatic select(input int t);
    tselect_i  = XLEN'(t);
    tselect_we = 1;
    step();
    tselect_we = 0;
  endtask

  task automatic program_trig(input int t, input logic [63:0] tdata1, input logic [63:0] tdata2);
    select(t);
    tdata1_i  = tdata1;
    tdata1_we = 1;
    step();
    tdata1_we = 0;
    tdata2_i  = tdata2;
    tdata2_we = 1;
    step();
    tdata2_we = 0;
  endtask

  task automatic disable_all();
    for (int t = 0; t < NT; t++) program_trig(t, '0, '0);
  endtask

  task automatic idle();
    exec_pc = '0;
    exec_instr = '0;
    lsu_valid = 0;
    lsu_is_load = 0;
    lsu_is_store = 0;
    lsu_vaddr = '0;
    lsu_data = '0;
    lsu_size = 3'd3;
    ld_valid = 0;
    ld_data = '0;
    ld_size = 3'd3;
    ex = '0;
  endtask

  // The commit stage takes the exception of a match
  task automatic take(input exception_t e);
    ex = e;
    ex.valid = 1'b1;
    step();
    ex = '0;
  endtask

  initial begin
    priv_lvl = riscv::PRIV_LVL_M;
    debug_mode = 0;
    mie = 1;
    tselect_i = '0;
    tdata1_i = '0;
    tdata2_i = '0;
    tselect_we = 0;
    tdata1_we = 0;
    tdata2_we = 0;
    idle();
    repeat (2) step();
    rst_n = 1;
    step();

    // --- dmode: only Debug Mode sets it, and then M-mode cannot write the trigger
    program_trig(0, MC6 | DMODE | EXEC, '0);
    check(!tdata1_o[59] && tdata1_o[2], "dmode is not writable outside Debug Mode");
    debug_mode = 1;
    program_trig(0, MC6 | DMODE | EXEC | M, 64'h55);
    check(tdata1_o[59] && tdata2_o == 64'h55, "Debug Mode writes dmode");
    debug_mode = 0;
    program_trig(0, MC6, 64'hAA);
    check(tdata1_o[59] && tdata1_o[2] && tdata2_o == 64'h55, "M-mode cannot write a dmode trigger");
    // action=1 is legal only with dmode=1
    select(1);
    tdata1_i = MC6 | ACTION_DEBUG | EXEC | M;
    tdata1_we = 1;
    step();
    tdata1_we = 0;
    check(tdata1_o[15:12] == 0, "action=1 without dmode reads back 0");
    check(flush, "a tdata write flushes the pipeline") ;
    debug_mode = 1;
    disable_all();
    debug_mode = 0;

    // --- execute address, on both issue ports
    program_trig(0, MC6 | M | EXEC, 64'h8000_1000);
    exec_pc[0] = 'h8000_1000;
    exec_pc[1] = 'h8000_1004;
    #0.1;
    check(exec_ex[0].valid && exec_ex[0].cause == riscv::BREAKPOINT && exec_ex[0].sdtrig_hit == 4'b0001,
          "execute address match on port 0");
    check(exec_addr_prio == 4'b0001, "an execute address breakpoint comes before a PCC fault");
    check(exec_ex[0].tval == 'h8000_1000, "execute address match reports the pc in tval");
    check(!exec_ex[1].valid, "port 1 does not match");
    exec_pc[0] = 'h8000_0ffc;
    exec_pc[1] = 'h8000_1000;
    #0.1;
    check(!exec_ex[0].valid && exec_ex[1].valid, "execute address match on port 1");
    // a match is not a hit: the instruction may be on a wrong path
    step();
    step();
    select(0);
    check(!tdata1_o[22] && !tdata1_o[25], "a match alone does not set hit");
    // hit is set when the commit stage takes the exception
    take(exec_ex[1]);
    check(tdata1_o[22] && !tdata1_o[25], "taken execute match sets hit0 (before)");
    // modes: not enabled in U-mode
    priv_lvl = riscv::PRIV_LVL_U;
    #0.1;
    check(!exec_ex[1].valid, "no match in a mode the trigger is not enabled in");
    priv_lvl = riscv::PRIV_LVL_M;
    // native triggers: an action=0 trigger does not match in M-mode with MIE=0
    mie = 0;
    #0.1;
    check(!exec_ex[1].valid, "no action=0 match in M-mode while MIE=0");
    mie = 1;
    // nothing matches in Debug Mode
    debug_mode = 1;
    #0.1;
    check(!exec_ex[1].valid, "no match in Debug Mode");
    debug_mode = 0;
    idle();
    disable_all();

    // --- execute data, with a compressed instruction zero-extended
    program_trig(1, MC6 | SELECT | M | EXEC, 64'h4505);
    exec_instr[0] = 32'h0000_4505;
    #0.1;
    check(exec_ex[0].valid && exec_ex[0].sdtrig_hit == 4'b0010, "execute data match");
    check(exec_addr_prio == 4'b0000, "an execute data breakpoint comes after a PCC fault");
    // a compressed instruction is a 16-bit access: only the lower 16 bits of tdata2 count
    program_trig(1, MC6 | SELECT | M | EXEC, 64'hffff_4505);
    #0.1;
    check(exec_ex[0].valid, "execute data match of a compressed instruction looks at 16 bits");
    exec_instr[0] = 32'hffff_4507;
    #0.1;
    check(!exec_ex[0].valid, "execute data match of a 32-bit instruction looks at 32 bits");
    idle();
    disable_all();

    // --- NAPOT: tdata2 ends with a run of ones that sets the range size
    program_trig(2, MC6 | NAPOT | M | EXEC, 64'h8000_1007);  // 0x8000_1000 to 0x8000_100f
    exec_pc[0] = 'h8000_100c;
    #0.1;
    check(exec_ex[0].valid && exec_ex[0].sdtrig_hit == 4'b0100, "NAPOT execute address match");
    exec_pc[0] = 'h8000_1010;
    #0.1;
    check(!exec_ex[0].valid, "no NAPOT execute address match outside the range");
    idle();
    // a byte store compares the byte with the range of the lower byte of tdata2
    program_trig(2, MC6 | NAPOT | SELECT | M | STT, 64'h1223);  // bytes 0x20 to 0x27
    lsu_valid = 1;
    lsu_is_store = 1;
    lsu_size = 3'd0;
    lsu_data = 'h5525;
    #0.1;
    check(lsu_ex.valid && lsu_ex.sdtrig_hit == 4'b0100, "NAPOT store data match on the byte stored");
    lsu_data = 'h5528;
    #0.1;
    check(!lsu_ex.valid, "no NAPOT store data match outside the range");
    // a lower byte of ones covers every byte, not a halfword
    program_trig(2, MC6 | NAPOT | SELECT | M | STT, 64'h12ff);
    lsu_data = 'h5500;
    #0.1;
    check(lsu_ex.valid, "a NAPOT byte of ones matches any byte stored");
    lsu_size = 3'd1;
    #0.1;
    check(!lsu_ex.valid, "the NAPOT range of a halfword store is that of the lower halfword");
    idle();
    disable_all();

    // --- load/store address and store data
    program_trig(0, MC6 | M | LDT, 64'h1000);
    program_trig(1, MC6 | M | STT, 64'h2000);
    program_trig(2, MC6 | SELECT | M | STT, 64'hdead);
    lsu_valid = 1;
    lsu_vaddr = 'h1000;
    lsu_is_load = 1;
    #0.1;
    check(lsu_ex.valid && lsu_ex.sdtrig_hit == 4'b0001 && lsu_ex.tval == 'h1000, "load address match");
    lsu_is_load = 0;
    lsu_is_store = 1;
    #0.1;
    check(!lsu_ex.valid, "a load trigger does not match a store");
    lsu_vaddr = 'h2000;
    #0.1;
    check(lsu_ex.valid && lsu_ex.sdtrig_hit == 4'b0010, "store address match");
    lsu_vaddr = 'h3000;
    lsu_data = 'hdead;
    #0.1;
    check(lsu_ex.valid && lsu_ex.sdtrig_hit == 4'b0100, "store data match");
    // a store of N bits compares the lower N bits of the data and of tdata2
    lsu_data = 'h12ad;
    #0.1;
    check(!lsu_ex.valid, "a doubleword store compares all the data");
    lsu_size = 3'd0;
    #0.1;
    check(lsu_ex.valid && lsu_ex.sdtrig_hit == 4'b0100, "a byte store compares its byte");
    lsu_data = 'h12ac;
    #0.1;
    check(!lsu_ex.valid, "a byte store with another byte does not match");
    lsu_size = 3'd3;
    // an AMO is a load and a store
    lsu_is_load = 1;
    lsu_vaddr = 'h1000;
    lsu_data = '0;
    #0.1;
    check(lsu_ex.valid && lsu_ex.sdtrig_hit == 4'b0001, "an AMO matches a load trigger");
    idle();
    disable_all();

    // --- load data breaks after the load
    program_trig(3, MC6 | SELECT | M | LDT, 64'h1234);
    ld_valid = 1;
    ld_data = 'h1234;
    #0.1;
    check(!ld_ex.valid && ld_ex.timing && ld_ex.sdtrig_hit == 4'b1000, "load data match is a timing exception");
    // the commit stage takes it on the next instruction, with timing set
    take(ld_ex);
    select(3);
    check(tdata1_o[22] && tdata1_o[25], "taken load data match sets hit1 and hit0 (just after)");
    // a byte load is compared as loaded, not as sign-extended into the register
    program_trig(3, MC6 | SELECT | M | LDT, 64'h80);
    ld_data = '1;
    ld_data[7:0] = 8'h80;
    #0.1;
    check(!ld_ex.timing, "a doubleword load compares all the data");
    ld_size = 3'd0;
    #0.1;
    check(ld_ex.timing, "a sign-extended byte load matches on its byte");
    idle();
    disable_all();

    // --- chain: both triggers must match the same instruction
    program_trig(0, MC6 | M | EXEC | CHAIN, 64'h100);
    select(0);
    check(tdata1_o[11], "chain is writable");
    program_trig(1, MC6 | SELECT | M | EXEC, 64'h13);
    exec_pc[0] = 'h100;
    exec_instr[0] = 32'h13;
    #0.1;
    check(exec_ex[0].valid && exec_ex[0].sdtrig_hit == 4'b0011, "chain fires when both match");
    check(exec_addr_prio == 4'b0000, "a chain with an execute data trigger has its priority");
    exec_instr[0] = 32'h33;
    #0.1;
    check(!exec_ex[0].valid, "chain does not fire when one does not match");
    // each match on a different port, or in another cycle, is not a chain match
    exec_pc[1] = 'h104;
    exec_instr[1] = 32'h13;
    #0.1;
    check(!exec_ex[0].valid && !exec_ex[1].valid, "chain does not match across ports");
    idle();
    exec_pc[0] = 'h100;
    step();
    exec_pc[0] = 'h0;
    exec_instr[0] = 32'h13;
    #0.1;
    check(!exec_ex[0].valid, "chain does not match across cycles");
    idle();
    // the last trigger has no next one: chain reads back 0
    program_trig(NT - 1, MC6 | M | EXEC | CHAIN, 64'h100);
    select(NT - 1);
    check(!tdata1_o[11], "chain is not writable on the last trigger");
    disable_all();

    // --- a trigger whose next one is a debugger trigger cannot chain into it
    debug_mode = 1;
    program_trig(1, MC6 | DMODE | M | EXEC, 64'h100);
    debug_mode = 0;
    program_trig(0, MC6 | M | EXEC | CHAIN, 64'h100);
    select(0);
    check(!tdata1_o[11], "chain to a dmode trigger is not writable from M-mode");
    debug_mode = 1;
    disable_all();
    debug_mode = 0;

    // --- action=1 wins over action=0, only its triggers report a hit
    debug_mode = 1;
    program_trig(0, MC6 | M | EXEC, 64'h200);
    program_trig(1, MC6 | DMODE | ACTION_DEBUG | M | EXEC, 64'h200);
    debug_mode = 0;
    exec_pc[0] = 'h200;
    #0.1;
    check(exec_ex[0].valid && exec_ex[0].cause == riscv::DEBUG_TRIGGER && exec_ex[0].sdtrig_hit == 4'b0010,
          "debug action wins and only its trigger hits");
    idle();
    debug_mode = 1;
    disable_all();
    debug_mode = 0;

    if (errors == 0) $display("PASS: trigger_module_test");
    else $fatal(1, "trigger_module_test: %0d failures", errors);
    $finish;
  end
endmodule
