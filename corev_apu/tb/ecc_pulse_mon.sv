// Copyright 2026 Capabilities Limited.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// Simulation-only monitor for the ECC error pulses of the caches, used by
// verif/regress/ecc-fault-inj.sh. It is not part of the normal build: the script adds this file to
// the Verilator command line, and it binds itself into ariane_testharness (CHERI configuration,
// with the tag controller).
//
// It counts the pulses on the cva6 outputs (icache_ecc_cor_err_o, dcache_ecc_cor_err_o,
// dcache_ecc_unc_err_o) and on the tag controller outputs (ecc_cor_err_o, ecc_unc_err_o), and
// checks the D$ pulses against the events that increment the CSR_DCACHE counters:
// - every cycle, each D$ pulse must equal the OR of the directory and data events it combines;
// - at the end, each 4-bit CSR_DCACHE counter must equal its event count, saturated at 15.
// At the end of the simulation it prints "ECCMON" lines for the script to parse, including mcause,
// so that a run ended by a trap can be checked for its cause.

module ecc_pulse_mon (
    input logic clk_i,
    input logic rst_ni
);
  int unsigned ic_cor = 0, dc_cor = 0, dc_unc = 0, tc_cor = 0, tc_unc = 0;
  int unsigned dat_cor = 0, dir_cor = 0, dat_unc = 0, dir_unc = 0;
  int unsigned mismatch = 0;

  logic dc_cor_o, dc_unc_o, dat_cor_i, dir_cor_i, dat_unc_i, dir_unc_i;
  assign dc_cor_o  = ariane_testharness.i_ariane.i_cva6.dcache_ecc_cor_err_o;
  assign dc_unc_o  = ariane_testharness.i_ariane.i_cva6.dcache_ecc_unc_err_o;
  assign dat_cor_i = ariane_testharness.i_ariane.i_cva6.csr_regfile_i.dcache_dat_cor_err_i;
  assign dir_cor_i = ariane_testharness.i_ariane.i_cva6.csr_regfile_i.dcache_dir_cor_err_i;
  assign dat_unc_i = ariane_testharness.i_ariane.i_cva6.csr_regfile_i.dcache_dat_unc_err_i;
  assign dir_unc_i = ariane_testharness.i_ariane.i_cva6.csr_regfile_i.dcache_dir_unc_err_i;

  always @(posedge clk_i) begin
    if (rst_ni) begin
      if (ariane_testharness.i_ariane.i_cva6.icache_ecc_cor_err_o) ic_cor++;
      if (dc_cor_o) dc_cor++;
      if (dc_unc_o) dc_unc++;
      if (ariane_testharness.gen_cheri_tag_controller.i_axi_tagctrl_top.ecc_cor_err_o) tc_cor++;
      if (ariane_testharness.gen_cheri_tag_controller.i_axi_tagctrl_top.ecc_unc_err_o) tc_unc++;
      if (dat_cor_i) dat_cor++;
      if (dir_cor_i) dir_cor++;
      if (dat_unc_i) dat_unc++;
      if (dir_unc_i) dir_unc++;
      if ((dc_cor_o != (dat_cor_i | dir_cor_i)) || (dc_unc_o != (dat_unc_i | dir_unc_i))) begin
        if (mismatch == 0)
          $display("[%0t] ECCMON: D$ pulse does not match the CSR_DCACHE events", $time);
        mismatch++;
      end
    end
  end

  function automatic int unsigned sat15(int unsigned n);
    return (n > 15) ? 15 : n;
  endfunction

  final begin
    automatic int unsigned csr_dat_cor = ariane_testharness.i_ariane.i_cva6.csr_regfile_i.dcache_q.datCorErr;
    automatic int unsigned csr_dir_cor = ariane_testharness.i_ariane.i_cva6.csr_regfile_i.dcache_q.dirCorErr;
    automatic int unsigned csr_dat_unc = ariane_testharness.i_ariane.i_cva6.csr_regfile_i.dcache_q.datUncErr;
    automatic int unsigned csr_dir_unc = ariane_testharness.i_ariane.i_cva6.csr_regfile_i.dcache_q.dirUncErr;
    automatic bit csr_ok = (csr_dat_cor == sat15(dat_cor)) && (csr_dir_cor == sat15(dir_cor)) &&
                           (csr_dat_unc == sat15(dat_unc)) && (csr_dir_unc == sat15(dir_unc));

    $display("ECCMON pulses: icache_cor=%0d dcache_cor=%0d dcache_unc=%0d tagctrl_cor=%0d tagctrl_unc=%0d",
             ic_cor, dc_cor, dc_unc, tc_cor, tc_unc);
    $display("ECCMON csr_events: dat_cor=%0d dir_cor=%0d dat_unc=%0d dir_unc=%0d",
             dat_cor, dir_cor, dat_unc, dir_unc);
    $display("ECCMON csr_dcache: dat_cor=%0d dir_cor=%0d dat_unc=%0d dir_unc=%0d",
             csr_dat_cor, csr_dir_cor, csr_dat_unc, csr_dir_unc);
    $display("ECCMON mcause=%0d", ariane_testharness.i_ariane.i_cva6.csr_regfile_i.mcause_q);
    $display("ECCMON check: %s (pulse/event mismatches=%0d, CSR counters %s)",
             ((mismatch == 0) && csr_ok) ? "OK" : "FAIL", mismatch, csr_ok ? "match" : "differ");
  end
endmodule

bind ariane_testharness ecc_pulse_mon i_ecc_pulse_mon (
    .clk_i (clk_i),
    .rst_ni(rst_ni)
);
