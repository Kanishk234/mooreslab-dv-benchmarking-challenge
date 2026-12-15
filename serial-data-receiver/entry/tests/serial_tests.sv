// serial_tests.sv - UVM tests. One test per test-plan scenario (TS-xx).
//
// Pass criteria for every test (self-checking):
//   * zero UVM_ERROR / UVM_FATAL (scoreboard, monitors)
//   * zero SVA failures: every assertion action block counts into serial_sva_pkg, and
//     report_phase adds that count to the verdict (the regression script also greps %Error)
//   * scoreboard compared at least cfg.min_matches bytes (CHK-SB-NONVACUOUS)
//   * no prediction left pending at end of test (CHK-SB-DRAIN), every prediction accounted
//     for (CHK-SB-ACCOUNT)
//   * every cover property named in req_covers was hit (CHK-COVER-REQ): a directed test
//     fails if it no longer reaches the corner it exists for
// The test prints "TEST PASSED" / "TEST FAILED" and ends with $fatal on failure so the
// simulator exit status is non-zero.
`timescale 1ns/1ps
package serial_test_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"
  `include "serial_study.svh"
  import serial_pkg::*;
  `include "serial_seq_lib.sv"

  class serial_base_test extends uvm_test;
    `uvm_component_utils(serial_base_test)
    serial_env     env;
    serial_env_cfg cfg;
    bit            failed;
    string         req_covers[$];   // cover properties this test must hit (set in configure_covers)

    function new(string name, uvm_component parent); super.new(name, parent); endfunction

    virtual function void configure(serial_env_cfg c); endfunction
    virtual function void configure_covers(); endfunction
    virtual function serial_base_seq make_seq(); return null; endfunction
    // > 0: the reset agent owns reset after power-on and drives this many mid-run pulses, and the
    // line driver abandons its item at each one (TS-07d, serial_ext_reset_test)
    virtual function int unsigned ext_reset_pulses(); return 0; endfunction

    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      cfg = serial_env_cfg::type_id::create("cfg");
      configure(cfg);
      // +RST_EXT_PULSES=<n> (external reset owner, tb/serial_rst_driver.sv): each pulse can cost
      // two bytes, the frame being driven and the one whose done it cancels (a reset on the edge
      // after a stop bit drops that done, REQ-RST-02), so the byte floor drops by 2n; every other
      // check is unchanged.
      begin
        int unsigned n_ext = ext_reset_pulses();
        if (n_ext > 0) uvm_config_db#(int unsigned)::set(this, "env.*", "rst_ext_pulses", n_ext);
        else void'($value$plusargs("RST_EXT_PULSES=%d", n_ext));
        if (n_ext > 0) begin
          cfg.min_matches = (cfg.min_matches > 2 * n_ext) ? cfg.min_matches - 2 * n_ext : 1;
          `uvm_info("TEST", $sformatf("%0d external reset pulses: min_matches lowered to %0d (at most two bytes per external reset)", n_ext, cfg.min_matches), UVM_NONE)
        end
      end
      configure_covers();
      uvm_config_db#(serial_env_cfg)::set(this, "env", "cfg", cfg);
      env = serial_env::type_id::create("env", this);
      // +SB_ONLY (scripts/mutate.sh only): every SVA failure and every coverage illegal bin is
      // muted, so only the scoreboard can fail the run. Never a sign-off run: say so loudly.
      if (serial_sva_pkg::sb_only)
        `uvm_warning("SB-ONLY", "+SB_ONLY: ALL SVA FAILURES AND COVERAGE ILLEGAL BINS ARE MUTED (scoreboard-only mutation study). NOT A SIGN-OFF RUN.")
    endfunction

    task run_phase(uvm_phase phase);
      serial_base_seq seq = make_seq();
      if (seq == null)
        `uvm_fatal("NOSEQ", $sformatf("%s has no stimulus: serial_base_test is abstract, run one of the TS-xx tests (make_seq() returned null)", get_type_name()))
      phase.raise_objection(this);
      `uvm_info("TEST", $sformatf("running %s with min_matches=%0d", seq.get_type_name(), cfg.min_matches), UVM_NONE)
      seq.start(env.in_agt.sqr);
      phase.drop_objection(this);
    endtask

    // CHK-SVA-BOUND: every assertion checker elaborated exactly once (one serial_dp instance).
    // The checkers are attached with bind on the DUT module type; if the DUT were renamed or
    // wrapped, a bind would match nothing and its rules would silently never run. Each checker
    // registers itself from an initial block (SER_SVA_BOUND), so a missing one fails here.
    string req_checkers[$] = '{"serial_if_sva", "serial_rst_sva", "serial_out_sva", "serial_x_sva",
                               "serial_dp_wb_sva", "serial_dp_err_sva", "serial_dp_datapath_sva"};

    // CHK-COVER-REQ: the corners this test is for were actually reached.
    function void check_phase(uvm_phase phase);
      foreach (req_checkers[i]) begin
        int unsigned n = serial_sva_pkg::bound_by_name.exists(req_checkers[i]) ? serial_sva_pkg::bound_by_name[req_checkers[i]] : 0;
        if (n != 1)
          `uvm_error("CHK-SVA-BOUND", $sformatf("assertion checker %s elaborated %0d times, expected 1 (bind on serial_dp matched nothing, or twice)",
                                                req_checkers[i], n))
      end
      foreach (req_covers[i])
        if (serial_sva_pkg::hits(req_covers[i]) == 0)
          `uvm_error("CHK-COVER-REQ", $sformatf("required cover %s was never hit by %s", req_covers[i], get_type_name()))
    endfunction

    static function int sva_fails(string nm);
      return serial_sva_pkg::fail_by_name.exists(nm) ? int'(serial_sva_pkg::fail_by_name[nm]) : 0;
    endfunction

    function void report_phase(uvm_phase phase);
      uvm_report_server rs = uvm_report_server::get_server();
      int n_uvm = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
      int n_sva = serial_sva_pkg::fail_count;
      string names[$];
      // An alternative golden (+AMB01_START / +AMB04_IDLE / +AMB05_DONTCARE, ambiguity study only) is tagged in
      // the verdict line itself, and scripts/run.sh reports it as PASS-ALT, never as a plain PASS.
      bit alt_golden = `SER_STUDY_ARG("AMB01_START") || `SER_STUDY_ARG("AMB04_IDLE") || `SER_STUDY_ARG("AMB05_DONTCARE");
      // Cover hit table: runtime non-vacuity evidence for every assertion antecedent.
      foreach (serial_sva_pkg::hit_by_name[nm])
        `uvm_info("SVA-COVER", $sformatf("SVA-COVER %s hits=%0d", nm, serial_sva_pkg::hit_by_name[nm]), UVM_NONE)
      foreach (serial_sva_pkg::fail_by_name[nm])
        `uvm_info("SVA-FAIL", $sformatf("SVA-FAIL %s count=%0d", nm, serial_sva_pkg::fail_by_name[nm]), UVM_NONE)
      // VERDICT-SPLIT: failures of the checks that rest on a DV decision (an ambiguity
      // closed by DV under the rules of testplan §1.1, with a non-gating erratum request in §1.3)
      // are counted apart from the checks of unambiguous MAS text. Both fail the run; the split
      // says which verdicts an erratum answer could change. AMB-01: WB_FRAME_TIMING and every rule
      // whose checked cycle follows the AMB-01 timing (A_DONE_START, A_DONE_PARITY, A_DONE_DATA,
      // A_VALID_FRAME_DONE, A_DONE_ONLY_VALID, WB_DATA_NEXT) (Q-01);
      // AMB-04: WB_STOP_PERR (Q-03); AMB-05: A_OUT_STABLE, CHK-SB-HOLD and CHK-SB-STABLE (REQ-OUT-04) and A_KNOWN_PRE (part b) (Q-04).
      begin
        int p01 = sva_fails("WB_FRAME_TIMING") + sva_fails("A_DONE_START") + sva_fails("A_DONE_PARITY") +
                  sva_fails("A_DONE_DATA") + sva_fails("A_VALID_FRAME_DONE") + sva_fails("A_DONE_ONLY_VALID") +
                  sva_fails("WB_DATA_NEXT");
        int p04 = sva_fails("WB_STOP_PERR");
        int p05 = sva_fails("A_OUT_STABLE") + sva_fails("A_KNOWN_PRE") + int'(env.out_chk.n_hold_err) + int'(env.out_chk.n_stab_err);
        int spec = n_uvm + n_sva - p01 - p04 - p05;
        `uvm_info("VERDICT-SPLIT", $sformatf("VERDICT-SPLIT spec_unambiguous=%0d by_decision AMB-01=%0d AMB-04=%0d AMB-05=%0d",
                  spec, p01, p04, p05), UVM_NONE)
      end
      failed = (n_uvm != 0) || (n_sva != 0);
      `uvm_info("TEST", $sformatf("%s: %s%s (uvm errors=%0d, sva failures=%0d, bytes checked=%0d)",
                get_type_name(), failed ? "TEST FAILED" : "TEST PASSED",
                {serial_sva_pkg::sb_only ? " [SB_ONLY: SVA muted, not a sign-off run]" : "",
                 alt_golden ? " [ALTERNATIVE GOLDEN: ambiguity study, not a sign-off run]" : ""},
                n_uvm, n_sva, env.sb.n_match), UVM_NONE)
    endfunction

    function void final_phase(uvm_phase phase);
      if (failed) $fatal(1, "%s FAILED", get_type_name());
    endfunction
  endclass

  // TS-01
  class serial_smoke_test extends serial_base_test;
    `uvm_component_utils(serial_smoke_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure_covers(); req_covers = '{"C_DONE", "WC_STOP_GOOD", "WC_STOP_PERR", "WC_STOP_SERR", "C_VALID_FRAME"}; endfunction
    // The MAS §17 scenarios are the only spec-given vectors, so their bytes are pinned by a
    // hand-derived list (CHK-SB-GOLDEN), independent of the predictor: 0x4B and 0x62 (first
    // waveform), 0x4B (second waveform; its 0x62 has bad parity), 0x3C after the stop bit error
    // (0xA5 discarded). Every frame starts from IDLE after >= 2 idle cycles, so the list is the
    // same under the AMB-04 study reading; under the AMB-01 study (+AMB01_START) the predictor is
    // the only golden, as in TS-06.
    function void configure(serial_env_cfg c);
      c.min_matches  = 4;
      c.golden_bytes = '{8'h4B, 8'h62, 8'h4B, 8'h3C};
      if (`SER_STUDY_ARG("AMB01_START")) c.golden_bytes.delete();
    endfunction
    function serial_base_seq make_seq(); return serial_smoke_seq::type_id::create("seq"); endfunction
  endclass

  // TS-02
  class serial_all_data_test extends serial_base_test;
    `uvm_component_utils(serial_all_data_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure_covers(); req_covers = '{"C_DONE_DATA_00", "C_DONE_DATA_FF", "WC_BITCNT_MAX"}; endfunction
    function void configure(serial_env_cfg c); c.min_matches = 256; endfunction
    function serial_base_seq make_seq(); return serial_all_data_seq::type_id::create("seq"); endfunction
  endclass

  // TS-07d: the reset agent owns reset after power-on and drives 5 mid-run pulses (1-3 edges
  // wide, 40-160 cycles apart) over TS-02's traffic; the line driver abandons its item at each
  // one (external-reset abort path). REQ-RST-02..03.
  class serial_ext_reset_test extends serial_all_data_test;
    `uvm_component_utils(serial_ext_reset_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function int unsigned ext_reset_pulses(); return 5; endfunction
    // CHK-EXT-STIM: every pulse was driven by the reset agent and the line driver really took the
    // abort path at least once, so the external-reset mode is not passed vacuously.
    function void check_phase(uvm_phase phase);
      super.check_phase(phase);
      if (env.rst_agt.drv.n_ext_driven != 5)
        `uvm_error("CHK-EXT-STIM", $sformatf("expected 5 external reset pulses, the reset agent drove %0d", env.rst_agt.drv.n_ext_driven))
      if (env.in_agt.drv.n_ext_abort == 0)
        `uvm_error("CHK-EXT-STIM", "no item was abandoned at an external reset: the driver's abort path was not exercised")
      // The first pulse is aimed at a stop-bit edge (serial_rst_driver): the driver must have held
      // that reset out at the end of the item, before the next one (B9 path, n_ext_tail).
      if (env.rst_agt.drv.n_ext_aimed != 1 || env.in_agt.drv.n_ext_tail == 0)
        `uvm_error("CHK-EXT-STIM", $sformatf("aimed pulses=%0d, end-of-item holds=%0d: the reset-on-the-last-cycle path was not exercised",
                                             env.rst_agt.drv.n_ext_aimed, env.in_agt.drv.n_ext_tail))
    endfunction
  endclass

  // TS-03
  class serial_parity_err_test extends serial_base_test;
    `uvm_component_utils(serial_parity_err_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure_covers(); req_covers = '{"WC_STOP_PERR", "WC_WAIT_EXIT"}; endfunction
    function void configure(serial_env_cfg c); c.min_matches = 256; endfunction
    function serial_base_seq make_seq(); return serial_parity_err_seq::type_id::create("seq"); endfunction
  endclass

  // TS-04
  class serial_stop_err_test extends serial_base_test;
    `uvm_component_utils(serial_stop_err_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure_covers(); req_covers = '{"WC_STOP_SERR", "WC_STOP_BOTH", "WC_WAIT_HOLD", "WC_WAIT_EXIT"}; endfunction
    function void configure(serial_env_cfg c); c.min_matches = 43; endfunction
    function serial_base_seq make_seq(); return serial_stop_err_seq::type_id::create("seq"); endfunction
  endclass

  // TS-05
  class serial_b2b_test extends serial_base_test;
    `uvm_component_utils(serial_b2b_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure_covers(); req_covers = '{"C_DONE_B2B"}; endfunction
    function void configure(serial_env_cfg c); c.min_matches = 64; endfunction
    function serial_base_seq make_seq(); return serial_b2b_seq::type_id::create("seq"); endfunction
  endclass

  // TS-06
  class serial_err_recovery_test extends serial_base_test;
    `uvm_component_utils(serial_err_recovery_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure_covers(); req_covers = '{"WC_STOP_PERR", "WC_STOP_SERR", "WC_STOP_BOTH", "C_TRK_WAIT_RECOVER"}; endfunction
    // 13 bytes, exactly (derivation in serial_seq_lib.sv TS-06 and testplan.md TS-06): the
    // floor and the hand-derived golden list agree, and CHK-SB-GOLDEN pins the exact sequence.
    function void configure(serial_env_cfg c);
      c.min_matches  = 13;
      c.golden_bytes = '{8'hF9, 8'h44, 8'h3C,                       // gap 0 (0x96 mis-framed -> F9)
                         8'h96, 8'h69, 8'hC3, 8'h44, 8'h3C,         // gap 1
                         8'h96, 8'h69, 8'hC3, 8'h44, 8'h3C};        // gap 2
      // Alternative AMB-04 reading (+AMB04_IDLE, ambiguity study only): a parity error with a
      // good stop bit returns to IDLE, so at gap 0 the start bit of 0x96 is taken and 0x96 is
      // received instead of the mis-framed 0xF9. Every other byte is the same. The two lists
      // differ in exactly this byte, which is how TS-06 tells the readings apart.
      if (`SER_STUDY_ARG("AMB04_IDLE")) c.golden_bytes[0] = 8'h96;
      // Alternative AMB-01 reading (+AMB01_START, ambiguity study only): every start bit is two
      // clocks wide, so the gap-0 mis-framing this list is derived for does not happen. The
      // hand-derived list is for the MAS timing reading only; under the study the predictor is
      // the only golden (CHK-SB-DATA still compares every byte) and the 13-byte floor stays.
      if (`SER_STUDY_ARG("AMB01_START")) c.golden_bytes.delete();
    endfunction
    function serial_base_seq make_seq(); return serial_err_recovery_seq::type_id::create("seq"); endfunction
  endclass

  // TS-07 reset in each frame phase, in the done cycle, long / toggling resets
  class serial_reset_test extends serial_base_test;
    `uvm_component_utils(serial_reset_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure_covers(); req_covers = '{"C_RST_MID_FRAME", "WC_RST_DATA", "WC_RST_ANY_STATE", "C_DONE_SOON_AFTER_RST", "C_DONE_AT_RST_EDGE"}; endfunction
    // 11 frames after the mid-frame resets + 81/7E (done-cycle reset) + 18 + 66 + 7E (stop-bit reset) + 00/FF
    // + 3C (after the reset re-asserted on the first edge after release)
    function void configure(serial_env_cfg c); c.min_matches = 19; endfunction
    function serial_base_seq make_seq(); return serial_reset_seq::type_id::create("seq"); endfunction
  endclass

  // TS-07b reset in WAIT_STOP (after a line break and after a parity error with a good stop bit)
  class serial_reset_wait_test extends serial_base_test;
    `uvm_component_utils(serial_reset_wait_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure_covers(); req_covers = '{"C_RST_IN_WAIT", "WC_RST_ANY_STATE", "C_DONE_SOON_AFTER_RST"}; endfunction
    // the frame after each of the six WAIT_STOP resets (E1, C3, D4 after a break; 69, CC, F0 after a parity error)
    function void configure(serial_env_cfg c); c.min_matches = 6; endfunction
    function serial_base_seq make_seq(); return serial_reset_wait_seq::type_id::create("seq"); endfunction
  endclass

  // TS-07c sub-cycle reset glitches in every frame bit and on the idle line (REQ-RST-01)
  class serial_reset_glitch_test extends serial_base_test;
    `uvm_component_utils(serial_reset_glitch_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure(serial_env_cfg c); c.min_matches = 14; endfunction   // the 11 glitched frames and the valid frame after each of the 3 glitches outside a frame
    function serial_base_seq make_seq(); return serial_reset_glitch_seq::type_id::create("seq"); endfunction
    // CHK-GLITCH-STIM: the sub-cycle reset pulses were really driven (one per frame bit, plus one
    // on the idle line, one in a line break and one in WAIT_STOP after a parity error), so
    // REQ-RST-01 (synchronous) is not passed vacuously; that each glitched frame was decoded is CHK-SB-*'s job.
    function void check_phase(uvm_phase phase);
      super.check_phase(phase);
      if (env.in_agt.drv.n_glitch != 14)
        `uvm_error("CHK-GLITCH-STIM", $sformatf("expected 14 sub-cycle reset glitches (11 frame bits + idle + line break + WAIT_STOP after a parity error), driver drove %0d", env.in_agt.drv.n_glitch))
      // CHK-GLITCH-OBS: the input monitor saw every one of them on the pins (serial_if
      // rst_hi_seen), so cg_glitch is sampled from observation, not from the driver's intent.
      if (env.in_agt.in_mon.n_glitch_obs != env.in_agt.drv.n_glitch)
        `uvm_error("CHK-GLITCH-OBS", $sformatf("driver drove %0d sub-cycle reset glitches, input monitor observed %0d",
                                                env.in_agt.drv.n_glitch, env.in_agt.in_mon.n_glitch_obs))
    endfunction
  endclass

  // TS-08
  class serial_line_noise_test extends serial_base_test;
    `uvm_component_utils(serial_line_noise_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    // Floor: well under the lowest valid-byte count on seeds 1-5 (90), so a receiver that
    // silently drops a large share of frames fails while seed variation passes. Checked on
    // seeds 1-20: lowest 88 (seed 16), still above the floor (results/evidence/seed_sweep.txt).
    function void configure(serial_env_cfg c); c.min_matches = 55; endfunction
    // Gate on the behaviours noise exists to provoke: every STOP verdict, WAIT_STOP dwell
    // and exit, recovery into a new frame, back-to-back frames (hit on every seed 1-20).
    function void configure_covers(); req_covers = '{"WC_STOP_GOOD", "WC_STOP_PERR", "WC_STOP_SERR", "WC_STOP_BOTH",
                                                     "WC_WAIT_HOLD", "WC_WAIT_EXIT", "C_TRK_WAIT_RECOVER", "C_DONE_B2B"}; endfunction
    function serial_base_seq make_seq(); return serial_line_noise_seq::type_id::create("seq"); endfunction
  endclass

  // TS-09
  class serial_random_test extends serial_base_test;
    `uvm_component_utils(serial_random_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure(serial_env_cfg c); c.min_matches = 500; endfunction
    // Gate: every error class, WAIT_STOP recovery, back-to-back frames and reset in a frame
    // and in WAIT_STOP must occur on every seed. The data corners C_DONE_DATA_00/FF are not
    // gated here: with uniform data a seed misses one value about 3 % of the time (seed 9 did),
    // so they are gated where they are driven deterministically, in TS-02 (every byte value).
    function void configure_covers(); req_covers = '{"WC_STOP_PERR", "WC_STOP_SERR", "WC_STOP_BOTH", "C_TRK_WAIT_RECOVER",
                                                     "C_DONE_B2B",
                                                     "C_RST_MID_FRAME", "C_RST_IN_WAIT", "C_DONE_SOON_AFTER_RST"}; endfunction
    function serial_base_seq make_seq(); return serial_random_seq::type_id::create("seq"); endfunction
  endclass
endpackage
