// nic_tests.sv - UVM tests, one per test-plan scenario (TS-xx).
//
// Pass criteria (self-checking): zero UVM_ERROR/UVM_FATAL, zero SVA failures (the run
// script also greps for %Error), every transaction completed (CHK-DRAIN), and the
// non-vacuity floors in nic_env_cfg met. The test prints "TEST PASSED"/"TEST FAILED" and
// ends in $fatal on failure so the simulator exit status is non-zero.
`timescale 1ns/1ps
package nic_test_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"
  import nic_pkg::*;
  `include "nic_seq_lib.sv"

  class nic_base_test extends uvm_test;
    `uvm_component_utils(nic_base_test)
    nic_env     env;
    nic_env_cfg cfg;
    bit         failed;
    int unsigned sva_reported;   // SVA failures already reported as UVM_ERROR (bridge in run_phase)

    function new(string name, uvm_component parent); super.new(name, parent); endfunction

    virtual function void configure(nic_env_cfg c); endfunction
    virtual function nic_base_vseq make_seq(); return null; endfunction

    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      cfg = nic_env_cfg::type_id::create("cfg");
      configure(cfg);
      // +NIC_R_ILV_SAME_PORT: targets interleave a part-way R burst only with bursts to the same
      // subordinate port, which steps around BUG-010 (read-path deadlock) on the shipped RTL.
      if ($test$plusargs("NIC_R_ILV_SAME_PORT")) cfg.m_r_ilv_xport = 0;
      uvm_report_server::get_server().set_max_quit_count(200);   // stop a broken run early, keep logs small
      uvm_config_db#(nic_env_cfg)::set(this, "*", "cfg", cfg);
      env = nic_env::type_id::create("env", this);
    endfunction

    task run_phase(uvm_phase phase);
      nic_base_vseq seq = make_seq();
      phase.raise_objection(this);
      seq.env = env;
      `uvm_info("TEST", $sformatf("running %s (bready=%0d%% rready=%0d%% m_ready=%0d%% m_lat<=%0d reorder=%0b r_interleave=%0b w_early=%0d%% ready_after_valid=%0b)",
                seq.get_type_name(), cfg.bready_pct, cfg.rready_pct, cfg.m_ready_pct, cfg.m_lat_max, cfg.m_reorder, cfg.m_r_ilv, cfg.w_early_pct,
                cfg.rdy_after_valid), UVM_NONE)
      // SVA -> UVM bridge: every assertion failure recorded by the checkers (nic_sva_cov_pkg) is
      // reported as a UVM_ERROR with the assertion name as its ID, in the cycle it is recorded.
      fork
        forever begin
          @(posedge env.ctl.clk);
          while (sva_reported < nic_sva_cov_pkg::sva_fail_name.size()) begin
            uvm_report_error(nic_sva_cov_pkg::sva_fail_name[sva_reported], nic_sva_cov_pkg::sva_fail_msg[sva_reported], UVM_NONE);
            sva_reported++;
          end
        end
      join_none
      repeat (5) @(posedge env.ctl.clk);
      #1 env.ctl.rst = 0;                                  // release power-on reset (synchronous)
      repeat (2) @(posedge env.ctl.clk);
      seq.start(null);
      seq.wait_idle();
      repeat (20) @(posedge env.ctl.clk);
      phase.drop_objection(this);
    endtask

    function void report_phase(uvm_phase phase);
      uvm_report_server rs;
      int n_err;
      // failures recorded after the last clock edge of the run
      while (sva_reported < nic_sva_cov_pkg::sva_fail_name.size()) begin
        uvm_report_error(nic_sva_cov_pkg::sva_fail_name[sva_reported], nic_sva_cov_pkg::sva_fail_msg[sva_reported], UVM_NONE);
        sva_reported++;
      end
      rs = uvm_report_server::get_server();
      n_err = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
      failed = (n_err != 0);
      foreach (nic_sva_cov_pkg::sva_hits[k]) `uvm_info("SVA-COVER", $sformatf("SVA-COVER %s hits=%0d", k, nic_sva_cov_pkg::sva_hits[k]), UVM_NONE)
      foreach (nic_sva_cov_pkg::sva_hits_at[k]) `uvm_info("SVA-COVER", $sformatf("SVA-COVER-AT %s hits=%0d", k, nic_sva_cov_pkg::sva_hits_at[k]), UVM_NONE)
      `uvm_info("TEST", $sformatf("%s: %s (uvm errors=%0d)", get_type_name(),
                failed ? "TEST FAILED" : "TEST PASSED", n_err), UVM_NONE)
    endfunction

    function void final_phase(uvm_phase phase);
      if (failed) $fatal(1, "%s FAILED", get_type_name());
    endfunction
  endclass

  `define NIC_TEST(NAME, SEQ, CFG) \
    class NAME extends nic_base_test; \
      `uvm_component_utils(NAME) \
      function new(string name, uvm_component parent); super.new(name, parent); endfunction \
      function void configure(nic_env_cfg c); CFG endfunction \
      function nic_base_vseq make_seq(); SEQ s = SEQ::type_id::create("seq"); return s; endfunction \
    endclass

  `NIC_TEST(nic_smoke_test,  nic_smoke_vseq,  c.min_wr = 18; c.min_rd = 18; c.min_bytes = 18 * 4 * 16; c.cov_goal["route"] = 20;)
  `NIC_TEST(nic_route_test,  nic_route_vseq,  c.min_wr = 48; c.min_rd = 66; c.min_decerr = 24; c.min_bytes = 5000; c.cov_goal["route"] = 90;)
  `NIC_TEST(nic_burst_test,  nic_burst_vseq,  c.min_wr = 200; c.min_rd = 200; c.min_bytes = 20000; c.cov_goal["burst"] = 75;)
  `NIC_TEST(nic_width_test,  nic_width_vseq,  c.min_wr = 200; c.min_rd = 400; c.min_bytes = 10000; c.cov_goal["width"] = 65; c.cov_goal["strb"] = 60;)
  `NIC_TEST(nic_id_test,     nic_id_vseq,     c.min_wr = 150; c.min_rd = 150; c.m_reorder = 1; c.cov_goal["resp"] = 40;
                                              c.m_id_upper_noise = 1;)   // responses carry non-zero ID bits above bit 6
  `NIC_TEST(nic_err_test,    nic_err_vseq,    c.min_wr = 40; c.min_rd = 40; c.min_decerr = 30; c.min_slverr = 40; c.min_tdecerr = 20;
                                              c.w_early_pct = 40; c.min_w_early = 5; c.cov_goal["err"] = 70;)   // 19 W-before-AW at seed 1
  // Stress / bp floors = the transactions nic_stress_vseq always issues (4 rounds x 8: flows 1, 2, 4
  // write + flow 3's 4 writes = 112, flows 5, 6 read + flow 3's 4 reads = 80); the random tail adds
  // to these.
  `NIC_TEST(nic_stress_test, nic_stress_vseq, c.min_wr = 112; c.min_rd = 80; c.bready_pct = 100; c.rready_pct = 100;
                                              c.m_ready_pct = 100; c.m_lat_max = 0; c.m_gap_max = 0; c.cov_goal["resp"] = 30;)
  `NIC_TEST(nic_bp_test,     nic_stress_vseq, c.min_wr = 112; c.min_rd = 80; c.bready_pct = 30; c.rready_pct = 30;
                                              c.m_ready_pct = 25; c.m_lat_max = 20; c.m_gap_max = 3; c.rdy_after_valid = 1; c.cov_goal["time"] = 40;
                                              c.min_req_held = 40; c.min_rsp_held = 40;)   // TS-07b's own back-pressure floors
  // TS-07d throughput floors: every burst of nic_tput_vseq (4 single-port + 24 all-port writes, the
  // same reads), 4 KB per burst, and port 0's utilisation (PERF line) at least the regression floor
  // (CHK-PERF-FLOOR; the MAS states no bandwidth target, see the testplan TS-07d row).
  `NIC_TEST(nic_tput_test,   nic_tput_vseq,   c.min_wr = 28; c.min_rd = 28; c.min_bytes = 28 * 4096; c.bready_pct = 100; c.rready_pct = 100;
                                              c.m_ready_pct = 100; c.m_lat_max = 0; c.m_gap_max = 0; c.min_util[0] = 90.0;)
  `NIC_TEST(nic_arb_test,    nic_arb_vseq,    c.min_wr = 100; c.min_rd = 100; c.bready_pct = 100; c.rready_pct = 100;
                                              c.m_ready_pct = 100; c.m_lat_max = 0; c.m_gap_max = 0;)
  `NIC_TEST(nic_reset_test,  nic_reset_vseq,  c.min_wr = 10; c.min_rd = 10; c.cov_goal["reset"] = 40;)
  `NIC_TEST(nic_random_test, nic_random_vseq, c.min_wr = 50; c.min_rd = 50; c.min_bytes = 2000; c.bready_pct = $urandom_range(30, 100);
                                              c.rready_pct = $urandom_range(30, 100); c.m_ready_pct = $urandom_range(30, 100);
                                              c.m_lat_max = $urandom_range(0, 12); c.m_reorder = $urandom_range(0, 1);
                                              c.m_r_ilv = $urandom_range(0, 1); c.w_early_pct = $urandom_range(0, 1) ? 50 : 0;
                                              c.rdy_after_valid = ($urandom_range(0, 2) == 0);
                                              c.m_id_upper_noise = $urandom_range(0, 1);)   // BID/RID[17:7] noise with errors, resets, interleave
  `NIC_TEST(nic_excl_test,   nic_excl_vseq,   c.min_wr = 100; c.min_rd = 100; c.min_exokay = 30; c.min_xfail = 30;
                                              c.min_slverr = 10; c.min_decerr = 10; c.cov_goal["attr"] = 50;)
  `NIC_TEST(nic_ilv_test,    nic_ilv_vseq,    c.min_rd = 400; c.min_ilv = 20; c.m_r_ilv = 1; c.m_reorder = 1; c.m_lat_max = 2;
                                              c.m_gap_max = 0; c.rready_pct = 90; c.cov_goal["time"] = 30;)
  `NIC_TEST(nic_out_test,    nic_out_vseq,    c.min_wr = 70; c.min_rd = 70; c.m_lat_max = 40; c.m_ready_pct = 100; c.m_reorder = 1;
                                              c.bready_pct = 10; c.rready_pct = 10; c.cov_goal["out"] = 80;
                                              c.set_out_phase_floors();)   // CHK-PHASE: one verdict per phase a..e
endpackage
