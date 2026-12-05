// br_tests.sv - UVM tests, one per test-plan scenario (TS-xx).
//
// Pass criteria (self-checking): zero UVM_ERROR/UVM_FATAL, zero SVA failures (the run
// script also greps for %Error), the scoreboard drained, and the non-vacuity floors in
// br_env_cfg met. The test prints "TEST PASSED"/"TEST FAILED" and ends in $fatal on
// failure so the simulator exit status is non-zero.
`timescale 1ns/1ps
package br_test_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"
  import br_pkg::*;
  `include "br_seq_lib.sv"

  class br_base_test extends uvm_test;
    `uvm_component_utils(br_base_test)
    br_env     env;
    br_env_cfg cfg;
    bit        failed;

    function new(string name, uvm_component parent); super.new(name, parent); endfunction

    virtual function void configure(br_env_cfg c); endfunction
    virtual function br_base_seq make_seq(); return null; endfunction

    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      cfg = br_env_cfg::type_id::create("cfg");
      configure(cfg);
      uvm_config_db#(br_env_cfg)::set(this, "*", "cfg", cfg);
      env = br_env::type_id::create("env", this);
    endfunction

    task run_phase(uvm_phase phase);
      br_base_seq seq = make_seq();
      phase.raise_objection(this);
      `uvm_info("TEST", $sformatf("DW=%0d running %s", DW, seq.get_type_name()), UVM_NONE)
      seq.start(env.axi.sqr);
      seq.idle(10);                            // let the last response and monitors settle
      phase.drop_objection(this);
    endtask

    function void report_phase(uvm_phase phase);
      uvm_report_server rs = uvm_report_server::get_server();
      int n_err = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
      failed = (n_err != 0);
      `uvm_info("TEST", $sformatf("%s: %s (uvm errors=%0d)", get_type_name(),
                failed ? "TEST FAILED" : "TEST PASSED", n_err), UVM_NONE)
    endfunction

    function void final_phase(uvm_phase phase);
      if (failed) $fatal(1, "%s FAILED", get_type_name());
    endfunction
  endclass

  `define BR_TEST(NAME, SEQ, CFG) \
    class NAME extends br_base_test; \
      `uvm_component_utils(NAME) \
      function new(string name, uvm_component parent); super.new(name, parent); endfunction \
      function void configure(br_env_cfg c); CFG endfunction \
      function br_base_seq make_seq(); SEQ s = SEQ::type_id::create("seq"); return s; endfunction \
    endclass

  `BR_TEST(br_smoke_test,     br_smoke_seq,     c.min_resp = 12; c.min_apb = 8; c.max_wait = 0;)          // TS-01
  `BR_TEST(br_csr_test,       br_csr_seq,       c.min_resp = 100;)                                       // TS-02
  `BR_TEST(br_apb_rw_test,    br_apb_rw_seq,    c.min_resp = 300; c.min_apb = 300; c.max_wait = 4;)     // TS-03
  `BR_TEST(br_strobe_test,    br_strobe_seq,    c.min_resp = 80; c.min_apb = 100; c.min_err = 32;)      // TS-04
  `BR_TEST(br_error_test,     br_error_seq,     c.min_resp = 150; c.min_err = 30;)                      // TS-05
  `BR_TEST(br_timeout_test,   br_timeout_seq,   c.min_resp = 60; c.min_err = 30; c.noise = 1;)          // TS-06
  `BR_TEST(br_ordering_test,  br_ordering_seq,  c.min_resp = 120; c.min_apb = 100;)                     // TS-07
  `BR_TEST(br_reset_test,     br_reset_seq,     c.min_resp = 80;)                                       // TS-08
  `BR_TEST(br_unaligned_test, br_unaligned_seq, c.min_resp = 20; c.min_apb = 12;)                       // TS-09
  `BR_TEST(br_random_test,    br_random_seq,    c.min_resp = 450; c.min_apb = 300; c.min_err = 10;)     // TS-10
endpackage
