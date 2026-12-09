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
      if (seq == null)
        `uvm_fatal("NOSEQ", $sformatf("%s does not override make_seq(): the base test has no stimulus", get_type_name()))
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

  `BR_TEST(br_smoke_test,     br_smoke_seq,     c.need_cov = "K_CSR_RD K_CSR_WR K_APB_RD K_APB_WR_FULL rmw wait_state"; c.min_resp = 12; c.min_apb = 8; c.max_wait = 0;)          // TS-01
  `BR_TEST(br_csr_test,       br_csr_seq,       c.need_cov = "K_CSR_RD K_CSR_WR csr_wstrb_none csr_wstrb_partial csr_lane0_ctrl csr_lane1_ctrl csr_lane2_ctrl csr_lane3_ctrl csr_lane0_timeout csr_lane1_timeout csr_lane2_timeout csr_lane3_timeout edge_csr_top_en edge_csr_top_dis edge_apb_base_en edge_apb_base_dis edge_apb_top_en edge_apb_top_dis"; c.min_resp = 100;)                                       // TS-02
  `BR_TEST(br_apb_rw_test,    br_apb_rw_seq,    c.need_cov = "K_APB_RD K_APB_WR_FULL wait_state resp_backpressure aw_first w_first"; c.min_resp = 300; c.min_apb = 300; c.max_wait = 4;)     // TS-03
  `BR_TEST(br_strobe_test,    br_strobe_seq,    c.need_cov = "rmw pslverr_rmw_read pslverr_write data_zero_wr data_ones_wr data_alt55_wr data_altaa_wr data_walk1_wr data_zero_rd data_ones_rd data_alt55_rd data_altaa_rd data_walk1_rd"; c.min_resp = 80; c.min_apb = 100; c.min_err = 32;)      // TS-04
  `BR_TEST(br_error_test,     br_error_seq,     c.need_cov = "pslverr_read pslverr_write pslverr_rmw_read decerr K_DEC_RD K_DEC_WR pslverr_win_first pslverr_win_last pslverr_upper"; c.min_resp = 150; c.min_err = 30;)                      // TS-05
  `BR_TEST(br_timeout_test,   br_timeout_seq,   c.need_cov = "timeout_read timeout_write timeout_rmw_read timeout_at_limit to_off_zero_threshold timeout_reset_thr timeout_max_thr limit_reset_thr limit_max_thr timeout_rmw_write_after_wait"; c.min_resp = 60; c.min_err = 30; c.noise = 1;)          // TS-06 (all families)
  // TS-06 scenario families, each runnable alone (testplan §5, TS-06a..d)
  `BR_TEST(br_timeout_limits_test,   br_timeout_seq, c.ts_case = "limits";   c.need_cov = "timeout_read timeout_write timeout_rmw_read timeout_at_limit"; c.min_resp = 40; c.min_err = 20; c.noise = 1;)   // TS-06a
  `BR_TEST(br_timeout_rmw_legs_test, br_timeout_seq, c.ts_case = "rmw_legs"; c.need_cov = "timeout_rmw_write_after_wait timeout_at_limit"; c.min_resp = 12; c.min_err = 3; c.noise = 1;)               // TS-06b
  `BR_TEST(br_timeout_off_test,      br_timeout_seq, c.ts_case = "off";      c.need_cov = "to_off_zero_threshold"; c.min_resp = 10; c.noise = 1;)                                                       // TS-06c
  `BR_TEST(br_timeout_wide_test,     br_timeout_seq, c.ts_case = "wide";     c.need_cov = "timeout_reset_thr timeout_max_thr limit_reset_thr limit_max_thr"; c.min_resp = 8; c.min_err = 2; c.noise = 1;) // TS-06d
  `BR_TEST(br_ordering_test,  br_ordering_seq,  c.need_cov = "aw_first w_first queued resp_backpressure aw_stall w_stall ar_stall"; c.min_resp = 120; c.min_apb = 100;)                     // TS-07 (all families)
  // TS-07 scenario families, each runnable alone (testplan §5, TS-07a..e)
  `BR_TEST(br_ordering_order_test, br_ordering_seq, c.ts_case = "order"; c.need_cov = "aw_first w_first"; c.min_resp = 12; c.min_apb = 12;)          // TS-07a
  `BR_TEST(br_ordering_race_test,  br_ordering_seq, c.ts_case = "race";  c.need_cov = "ar_stall"; c.min_resp = 50; c.min_apb = 40;)                  // TS-07b
  `BR_TEST(br_ordering_bp_test,    br_ordering_seq, c.ts_case = "bp";    c.need_cov = "resp_backpressure"; c.min_resp = 70; c.min_apb = 50;)         // TS-07c
  `BR_TEST(br_ordering_busy_test,  br_ordering_seq, c.ts_case = "busy";  c.need_cov = "queued"; c.min_resp = 12; c.min_apb = 8;)                     // TS-07d
  `BR_TEST(br_ordering_pipe_test,  br_ordering_seq, c.ts_case = "pipe";  c.need_cov = "queued"; c.min_resp = 50; c.min_apb = 30;)                    // TS-07e
  `BR_TEST(br_reset_test,     br_reset_seq,     c.need_cov = "rst_phase0 rst_phase1 rst_phase2 rst_phase3 rst_phase4 rst_phase5 rst_mid rst_in_armed_wait"; c.min_resp = 80;)                                       // TS-08
  `BR_TEST(br_unaligned_test, br_unaligned_seq, c.need_cov = "unaligned rmw"; c.min_resp = 20; c.min_apb = 12;)                       // TS-09
  `BR_TEST(br_random_test,    br_random_seq,    c.need_cov = "rmw decerr pslverr_read queued unaligned ar_stall rst_mid"; c.min_resp = 450; c.min_apb = 300; c.min_err = 10;)     // TS-10
endpackage
