// dma_tests.sv - UVM tests, one per test-plan scenario (TS-xx).
//
// Pass criteria (self-checking): zero UVM_ERROR/UVM_FATAL, zero SVA failures (the run
// script also greps for %Error), every started transfer completed (CHK-DRAIN), and the
// non-vacuity floors in dma_env_cfg met. The test prints "TEST PASSED"/"TEST FAILED" and
// ends in $fatal on failure so the simulator exit status is non-zero.
`timescale 1ns/1ps
package dma_test_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"
  import dma_pkg::*;
  import dma_sva_pkg::*;        // SVA failure count and cover hits (UVM-free checker package)
  `include "dma_seq_lib.sv"

  class dma_base_test extends uvm_test;
    `uvm_component_utils(dma_base_test)
    dma_env     env;
    dma_env_cfg cfg;
    bit         failed;

    function new(string name, uvm_component parent); super.new(name, parent); endfunction

    virtual function void configure(dma_env_cfg c); endfunction
    static function int unsigned scale(int unsigned v); return (v == 0) ? 0 : ((v * N_CH / 8 > 0) ? v * N_CH / 8 : 1); endfunction
    virtual function dma_base_seq make_seq(); return null; endfunction

    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      cfg = dma_env_cfg::type_id::create("cfg");
      configure(cfg);
      // The floors are written for the default N_CH = 8. Sequences that loop over every
      // channel do proportionally less work in a variant build (+define+DMA_N_CH=<n>), so the
      // count floors scale by N_CH/8 there (rounded down, at least 1 where non-zero).
      if (N_CH < 8) begin
        cfg.min_xfers  = scale(cfg.min_xfers);  cfg.min_bytes = scale(cfg.min_bytes);
        cfg.min_reg_rd = scale(cfg.min_reg_rd); cfg.min_err   = scale(cfg.min_err);
        cfg.min_retrig = scale(cfg.min_retrig); cfg.min_arb   = scale(cfg.min_arb);
      end
      uvm_config_db#(dma_env_cfg)::set(this, "*", "cfg", cfg);
      env = dma_env::type_id::create("env", this);
    endfunction

    task run_phase(uvm_phase phase);
      dma_base_seq seq = make_seq();
      phase.raise_objection(this);
      seq.env = env;
      `uvm_info("TEST", $sformatf("N_CH=%0d running %s (ready_pct=%0d b_lat=%0d..%0d)", N_CH, seq.get_type_name(),
                cfg.ready_pct, cfg.b_lat_min, cfg.b_lat_max), UVM_NONE)
      repeat (6) @(posedge env.host.drv.ctl.clk);          // power-on reset
      seq.start(env.host.sqr);
      seq.idle(50);                                        // let the last interrupt and monitors settle
      phase.drop_objection(this);
    endtask

    function void report_phase(uvm_phase phase);
      uvm_report_server rs = uvm_report_server::get_server();
      int n_err = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
      failed = (n_err != 0) || (sva_errors != 0);      // SVA failures count toward the verdict
      foreach (sva_hits[k]) `uvm_info("SVA-COVER", $sformatf("SVA-COVER %s hits=%0d", k, sva_hits[k]), UVM_NONE)
      `uvm_info("SVA-COVER", $sformatf("SVA-COVER summary: %0d distinct cover properties hit in this run", sva_hits.num()), UVM_NONE)
      `uvm_info("TEST", $sformatf("%s: %s (uvm errors=%0d, sva failures=%0d)", get_type_name(),
                failed ? "TEST FAILED" : "TEST PASSED", n_err, sva_errors), UVM_NONE)
    endfunction

    function void final_phase(uvm_phase phase);
      if (failed) $fatal(1, "%s FAILED", get_type_name());
    endfunction
  endclass

  `define DMA_TEST(NAME, SEQ, CFG) \
    class NAME extends dma_base_test; \
      `uvm_component_utils(NAME) \
      function new(string name, uvm_component parent); super.new(name, parent); endfunction \
      function void configure(dma_env_cfg c); CFG endfunction \
      function dma_base_seq make_seq(); SEQ s = SEQ::type_id::create("seq"); return s; endfunction \
    endclass

  `DMA_TEST(dma_smoke_test,  dma_smoke_seq,  c.min_xfers = 2;  c.min_bytes = 84; c.min_reg_rd = 2; c.req_cov.push_back("dma_irq");)
  `DMA_TEST(dma_reg_test,    dma_reg_seq,    c.min_xfers = 0;  c.min_reg_rd = 200; c.req_cov.push_back("len_saturating"); c.req_cov.push_back("apb_b2b");)
  `DMA_TEST(dma_len_test,    dma_len_seq,    c.min_xfers = 26; c.min_bytes = 18409; c.req_cov.push_back("tail"); c.req_cov.push_back("strb_tail"); c.req_cov.push_back("burst_16");)
  `DMA_TEST(dma_4k_test,     dma_4k_seq,     c.min_xfers = 36; c.min_bytes = 4194304; c.b_lat_max = 2; c.req_cov.push_back("burst_4k_end");)
  `DMA_TEST(dma_multi_test,  dma_multi_seq,  c.min_xfers = 32; c.min_bytes = 2000; c.req_cov.push_back("arb_wait"); c.req_cov.push_back("aw_while_b");)
  `DMA_TEST(dma_err_test,    dma_err_seq,    c.min_xfers = 30; c.min_err = 13; c.req_cov.push_back("rd_err"); c.req_cov.push_back("wr_err");)
  `DMA_TEST(dma_zero_test,   dma_zero_seq,   c.min_xfers = 8;  c.min_err = 4; c.min_bytes = 128; c.req_cov.push_back("zero_len");)
  `DMA_TEST(dma_sync_test,   dma_sync_seq,   c.min_xfers = 17; c.min_bytes = 200; c.req_cov.push_back("start_ext"); c.req_cov.push_back("start_sync_latch"); c.req_cov.push_back("start_ctrl");)
  `DMA_TEST(dma_irq_test,    dma_irq_seq,    c.min_xfers = 32; c.min_err = 4; c.req_cov.push_back("dma_irq"); c.req_cov.push_back("irqst_live"); c.req_cov.push_back("rd_err");)
  `DMA_TEST(dma_reset_test,  dma_reset_seq,  c.min_xfers = 16; c.min_reg_rd = 100; c.req_cov.push_back("rst"); c.req_cov.push_back("rst_mid_xfer"); c.req_cov.push_back("rst_in_apb"); c.req_cov.push_back("rst_irq_pending");)
  `DMA_TEST(dma_glitch_test, dma_glitch_seq, c.min_xfers = 24; c.min_bytes = 1536; c.req_cov.push_back("arb_wait");)
  `DMA_TEST(dma_fifo_test,   dma_fifo_seq,   c.min_xfers = 24; c.min_bytes = 29000; c.ready_pct = 100; c.r_gap_max = 0; c.req_cov.push_back("aw_while_b");   // no r_backpressure: unreachable under the MAS §6.4 headroom rule (see cp_rbp)
                                              c.w_ready_pct = 15; c.b_lat_min = 4; c.b_lat_max = 16;)
  `DMA_TEST(dma_random_test, dma_random_seq, c.min_xfers = 30; c.min_bytes = 2000; c.min_retrig = 1; c.ready_pct = $urandom_range(30, 100);
                                             c.r_gap_max = $urandom_range(0, 3); c.b_lat_max = $urandom_range(0, 12);)
  `DMA_TEST(dma_max_test,    dma_max_seq,    c.min_xfers = 2;  c.min_bytes = 1048580; c.chk_stream = 1; c.req_cov.push_back("len_1MiB"); c.ready_pct = 100; c.r_gap_max = 0; c.b_lat_max = 3;)
  `DMA_TEST(dma_busy_test,   dma_busy_seq,   c.min_xfers = 26; c.min_retrig = 11; c.min_bytes = 339968; c.req_cov.push_back("retrig");)
  `DMA_TEST(dma_errpos_test, dma_errpos_seq, c.min_xfers = 24; c.min_err = 12; c.b_lat_min = 6; c.b_lat_max = 14;
                                              c.req_cov.push_back("wr_err_out2"); c.req_cov.push_back("wr_err_then_okay"); c.req_cov.push_back("wr_err_after_progress"); c.req_cov.push_back("rd_err_after_progress");)
  `DMA_TEST(dma_outs_test,   dma_outs_seq,   c.min_xfers = 6;  c.min_bytes = 1500; c.ready_pct = 100; c.r_gap_max = 8; c.b_lat_max = 2; c.req_cov.push_back("burst_4k_end");)   // TS-18
  `DMA_TEST(dma_arb_test,    dma_arb_seq,    c.min_xfers = 16; c.min_arb = 20; c.req_cov.push_back("arb_wait");)
  `DMA_TEST(dma_dqfull_test, dma_dqfull_seq, c.min_xfers = 20; c.min_retrig = 4; c.min_dq_full = 3; c.req_cov.push_back("dq_full"); c.req_cov.push_back("retrig");)   // TS-20
  `DMA_TEST(dma_sticky_test, dma_sticky_seq, c.min_xfers = 6; c.min_err = 2; c.req_cov.push_back("status_busy_and_sticky");)   // TS-21
  `DMA_TEST(dma_irqhold_test, dma_irqhold_seq, c.min_xfers = 5; c.min_err = 2; c.req_cov.push_back("dma_irq");)   // TS-22 (BUG-010)
  `DMA_TEST(dma_errcode_test, dma_errcode_seq, c.min_xfers = 6; c.min_err = 3;)                                 // TS-25 (BUG-011)
  `DMA_TEST(dma_latched_test, dma_latched_seq, c.min_xfers = 5; c.min_reg_rd = 8;)                             // TS-26 (BUG-012)
  `DMA_TEST(dma_lencap_test,  dma_lencap_seq,  c.min_xfers = 1; c.min_reg_rd = 48; c.req_cov.push_back("len_saturating");)   // TS-27
  `DMA_TEST(dma_top_test,    dma_top_seq,    c.min_xfers = 5;  c.min_bytes = 4437;)                             // TS-23 (AMB-09)
  // TS-24: unaligned SOURCE / DESTINATION. Fails on the shipped and fixed RTL (BUG-014); run it with
  // scripts/run.sh dma_unaligned_test 1 <tag>. Not in tests/directed.list (bug reproduction).
  `DMA_TEST(dma_unaligned_test, dma_unaligned_seq, c.min_xfers = 80; c.min_bytes = 1280;)
  // TS-19 negative: wrong RID on 4 R beats and wrong BID on 3 B responses (in tests/directed.list);
  // scripts/run.sh passes it only if the RTL's §24.3 ID assertion fires exactly once per injected fault.
  `DMA_TEST(dma_idfault_test, dma_idfault_seq, c.min_xfers = 6; c.min_bytes = 1500; c.id_fault_r = 4; c.id_fault_b = 3; c.b_lat_max = 8;)
endpackage
