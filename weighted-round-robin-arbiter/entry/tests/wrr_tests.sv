// wrr_tests.sv - UVM tests, one per test-plan scenario (TS-xx).
// Pass = no UVM_ERROR/UVM_FATAL, no SVA failure, non-vacuous (min acked grants /
// fairness rounds). "TEST PASSED"/"TEST FAILED" is printed and failures end in $fatal.
`timescale 1ns/1ps
package wrr_test_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"
  import wrr_pkg::*;
  `include "wrr_seq_lib.sv"

  class wrr_base_test extends uvm_test;
    `uvm_component_utils(wrr_base_test)
    wrr_env     env;
    wrr_env_cfg cfg;
    bit         failed;
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    virtual function void configure(wrr_env_cfg c); endfunction
    virtual function wrr_base_seq make_seq(); return null; endfunction

    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      cfg = wrr_env_cfg::type_id::create("cfg");
      configure(cfg);
      uvm_config_db#(wrr_env_cfg)::set(this, "env", "cfg", cfg);
      env = wrr_env::type_id::create("env", this);
    endfunction

    task run_phase(uvm_phase phase);
      wrr_base_seq seq = make_seq();
      phase.raise_objection(this);
      `uvm_info("TEST", $sformatf("N=%0d PRIORITY_W=%0d running %s", N, PRIORITY_W, seq.get_type_name()), UVM_NONE)
      seq.start(env.agent.sqr);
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

  `define WRR_TEST(TNAME, SEQ, MING, MINF) \
  class TNAME extends wrr_base_test; \
    `uvm_component_utils(TNAME) \
    function new(string name, uvm_component parent); super.new(name, parent); endfunction \
    function void configure(wrr_env_cfg c); c.min_grants = MING; c.min_fair_checks = MINF; endfunction \
    function wrr_base_seq make_seq(); return SEQ::type_id::create("seq"); endfunction \
  endclass

  `WRR_TEST(wrr_smoke_test,        wrr_smoke_seq,        30,   4)   // TS-01
  `WRR_TEST(wrr_weight_sweep_test, wrr_weight_sweep_seq, 2000, 64)  // TS-02
  `WRR_TEST(wrr_saturate_test,     wrr_saturate_seq,     5000, 64)  // TS-03
  `WRR_TEST(wrr_backpressure_test, wrr_backpressure_seq, 300,  0)   // TS-04
  `WRR_TEST(wrr_prio_update_test,  wrr_prio_update_seq,  1000, 16)  // TS-05
  `WRR_TEST(wrr_reset_test,        wrr_reset_seq,        200,  0)   // TS-06
  `WRR_TEST(wrr_corner_test,       wrr_corner_seq,       50,   0)   // TS-07
  `WRR_TEST(wrr_random_test,       wrr_random_seq,       1000, 0)   // TS-08

  // TS-08b: random mix including reset glitches between edges
  class wrr_random_glitch_test extends wrr_random_test;
    `uvm_component_utils(wrr_random_glitch_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function wrr_base_seq make_seq();
      wrr_random_seq s = wrr_random_seq::type_id::create("seq");
      s.with_glitches = 1;
      return s;
    endfunction
  endclass
endpackage
