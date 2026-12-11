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
      if ($test$plusargs("SB_ONLY"))
        `uvm_warning("SB-ONLY", "+SB_ONLY: COVERAGE SAMPLING IS OFF (scoreboard-alone mutation pass). NOT A SIGN-OFF RUN.")
      seq.start(env.agent.sqr);
      phase.drop_objection(this);
    endtask

    function void report_phase(uvm_phase phase);
      uvm_report_server rs = uvm_report_server::get_server();
      int n_err = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
      failed = (n_err != 0) || (wrr_sva_pkg::n_sva_fail != 0);
      foreach (wrr_sva_pkg::sva_hits[k]) `uvm_info("SVA-COVER", $sformatf("SVA-COVER %s hits=%0d", k, wrr_sva_pkg::sva_hits[k]), UVM_NONE)
      `uvm_info("SVA-COVER", $sformatf("SVA-COVER summary: %0d distinct cover properties hit in this run", wrr_sva_pkg::sva_hits.num()), UVM_NONE)
      `uvm_info("TEST", $sformatf("%s: %s (uvm errors=%0d, sva failures=%0d)", get_type_name(),
                failed ? "TEST FAILED" : "TEST PASSED", n_err, wrr_sva_pkg::n_sva_fail), UVM_NONE)
    endfunction
    function void final_phase(uvm_phase phase);
      if (failed) $fatal(1, "%s FAILED", get_type_name());
    endfunction
  endclass

  `define WRR_TEST(TNAME, SEQ, MING, MINF, COVERS) \
  class TNAME extends wrr_base_test; \
    `uvm_component_utils(TNAME) \
    function new(string name, uvm_component parent); super.new(name, parent); endfunction \
    function void configure(wrr_env_cfg c); c.min_grants = MING; c.min_fair_checks = MINF; c.set_covers(COVERS); endfunction \
    function wrr_base_seq make_seq(); return SEQ::type_id::create("seq"); endfunction \
  endclass

  // TS-01 and TS-07 bundle sub-scenarios (testplan §4, TS-01a..e, TS-07 corners). The full run
  // uses the floors and CHK-COVER events of the whole test. A run that selects one scenario
  // (+SCENARIO=<A..E> or +CORNER=<name>) gets the floors and required events of that scenario
  // alone, so every sub-scenario is an independently passing, self-checking test. An unknown
  // name falls back to the full-test floors, so a typo fails CHK-NONVACUOUS / CHK-COVER.
  class wrr_smoke_test extends wrr_base_test;   // TS-01
    `uvm_component_utils(wrr_smoke_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure(wrr_env_cfg c);
      string sel = "all";
      void'($value$plusargs("SCENARIO=%s", sel));
      case (sel)
        "A":     begin c.min_grants = 8;  c.min_fair_checks = 0; c.set_covers("hold refill_req upt_hold reset_to_grant"); end   // TS-01a
        "B":     begin c.min_grants = 8;  c.min_fair_checks = 0; c.set_covers("hold upt_hold reset_to_grant"); end              // TS-01b
        "C":     begin c.min_grants = 8;  c.min_fair_checks = 0; c.set_covers("upt_with_ack reset_to_grant"); end               // TS-01c
        "D":     begin c.min_grants = 20; c.min_fair_checks = 3; c.set_covers("hold refill_req wrap"); end                      // TS-01d (weights set through idle cycles: no reset_to_grant)
        "E":     begin c.min_grants = 20; c.min_fair_checks = 2; c.set_covers("hold upt_hold upt_with_ack upt_hits_winner"); end // TS-01e (weights set through idle cycles)
        default: begin c.min_grants = 60; c.min_fair_checks = 5; c.set_covers("hold refill_req upt_with_ack upt_hold reset_to_grant"); end
      endcase
      if (sel != "all") `uvm_info("SCOPE", $sformatf("+SCENARIO=%s: floors and CHK-COVER events scoped to this scenario", sel), UVM_NONE)
    endfunction
    function wrr_base_seq make_seq(); return wrr_smoke_seq::type_id::create("seq"); endfunction
  endclass
  // TS-02 floor scales with PRIORITY_W: the sweep drives 2^PW weight settings x 12*(2^PW+1)
  // saturated cycles; at least 3/4 of those cycles must be acked grants (lowest weight set
  // {0,1,2,3} gives credits 1..4, i.e. 10 grants per 11 cycles). PW4: 2448, PW2: 180, PW5: 9504.
  localparam int TS02_MIN_GRANTS = 9 * (2 ** PRIORITY_W) * (2 ** PRIORITY_W + 1);
  `WRR_TEST(wrr_weight_sweep_test, wrr_weight_sweep_seq, TS02_MIN_GRANTS, 64, "wrap prio_zero_grant prio_max_grant refill_req")  // TS-02
  `WRR_TEST(wrr_saturate_test,     wrr_saturate_seq,     5000, 64, "all_req_grant prio_max_grant prio_zero_grant")  // TS-03
  `WRR_TEST(wrr_backpressure_test, wrr_backpressure_seq, 300,  4,  "hold long_hold hold_to_other")   // TS-04
  `WRR_TEST(wrr_prio_update_test,  wrr_prio_update_seq,  1000, 16, "upt_refill upt_hits_winner upt_with_ack")  // TS-05
  `WRR_TEST(wrr_reset_test,        wrr_reset_seq,        200,  8,  "rst_ctx_idle rst_ctx_grant_ack rst_ctx_grant_hold rst_ctx_refill rst_multi glitch rst_low_pulse upt_during_reset reset_to_grant")   // TS-06
  class wrr_corner_test extends wrr_base_test;   // TS-07
    `uvm_component_utils(wrr_corner_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure(wrr_env_cfg c);
      string sel = "all";
      void'($value$plusargs("CORNER=%s", sel));
      case (sel)
        "idle_ack":     begin c.min_grants = 0;  c.min_fair_checks = 0; c.set_covers("ack_no_gnt idle"); end
        "single":       begin c.min_grants = N;  c.min_fair_checks = 0; c.set_covers("reset_to_grant refill_req"); end
        "wrap":         begin c.min_grants = 8;  c.min_fair_checks = 0; c.set_covers("wrap reset_to_grant"); end
        "all_req":      begin c.min_grants = 30; c.min_fair_checks = 0; c.set_covers("all_req_grant reset_to_grant"); end
        "long_idle":    begin c.min_grants = 0;  c.min_fair_checks = 0; c.set_covers("idle"); end
        "held":         begin c.min_grants = 1;  c.min_fair_checks = 0; c.set_covers("hold long_hold reset_to_grant"); end
        "load_classes": begin c.min_grants = 4;  c.min_fair_checks = 0; c.set_covers("hold refill_req reset reset_to_grant"); end
        default:        begin c.min_grants = 50; c.min_fair_checks = 4; c.set_covers("ack_no_gnt wrap all_req_grant idle long_hold"); end
      endcase
      if (sel != "all") `uvm_info("SCOPE", $sformatf("+CORNER=%s: floors and CHK-COVER events scoped to this scenario", sel), UVM_NONE)
    endfunction
    function wrr_base_seq make_seq(); return wrr_corner_seq::type_id::create("seq"); endfunction
  endclass
  `WRR_TEST(wrr_random_test,       wrr_random_seq,       1000, 50, "hold refill_req reset upt_with_ack")   // TS-08

  // TS-09: directed worst-case wait. CHK-WORST-WAIT requires the longest wait to equal
  // STARVE_BOUND = (N-1)*CREDIT_MAX + 1 + (N-2) progressing cycles exactly, i.e. the derived
  // bound is reached (tight) and never exceeded (A_LIVE, CHK-STARVE).
  class wrr_worst_wait_test extends wrr_base_test;
    `uvm_component_utils(wrr_worst_wait_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    // +WORST=<a..d> runs one sub-scenario (TS-09a..d) alone, with its own pass criterion:
    // a, b and c each reach STARVE_BOUND exactly (CHK-WORST-WAIT); d waits past every other
    // requestor's credits but stays short of the bound (worst_wait event; CHK-STARVE still
    // bounds it), so it has no exact-bound check. Only b stalls, so only b requires "hold".
    function void configure(wrr_env_cfg c);
      string sel = "all";
      void'($value$plusargs("WORST=%s", sel));
      case (sel)
        "a", "c": begin c.min_grants = (N - 1) * CREDIT_MAX; c.expect_max_wait = STARVE_BOUND; c.set_covers("worst_wait"); end
        "b":      begin c.min_grants = (N - 1) * CREDIT_MAX; c.expect_max_wait = STARVE_BOUND; c.set_covers("worst_wait hold"); end
        "d":      begin c.min_grants = (N - 1) * CREDIT_MAX; c.expect_max_wait = 0;            c.set_covers("worst_wait"); end
        default:  begin c.min_grants = 2 * (N - 1) * CREDIT_MAX; c.expect_max_wait = STARVE_BOUND; c.set_covers("worst_wait hold"); end
      endcase
      if (sel != "all") `uvm_info("SCOPE", $sformatf("+WORST=%s: floors and CHK-COVER events scoped to this sub-scenario", sel), UVM_NONE)
    endfunction
    function wrr_base_seq make_seq(); return wrr_worst_wait_seq::type_id::create("seq"); endfunction
  endclass

  // TS-08b: random mix including reset glitches between edges
  class wrr_random_glitch_test extends wrr_random_test;
    `uvm_component_utils(wrr_random_glitch_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function wrr_base_seq make_seq();
      wrr_random_seq s = wrr_random_seq::type_id::create("seq");
      s.with_glitches = 1;
      s.stream_salt   = 32'h7362_0008;   // own random trajectory, not TS-08's (same +SEED)
      return s;
    endfunction
    function void configure(wrr_env_cfg c); super.configure(c); c.set_covers("glitch"); endfunction
  endclass
endpackage
