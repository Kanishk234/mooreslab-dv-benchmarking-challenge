// serial_timing_checker.sv - done timing: latency, done-to-done spacing, minimum frame spacing
//                            (REQ-TIM-01, REQ-TIM-02, REQ-OUT-02)
//
// A separate checker from serial_scoreboard: the scoreboard judges each done pulse against the
// predictor's exact cycle and byte; this component judges when dones happen, with two oracles
// of its own:
//   * the predictor's per-done spacing (exp_imp, from serial_predictor.exp_ap), for cadence;
//   * the input monitor's framer (frame_imp, from serial_in_monitor.frame_ap), which frames the
//     line from the pins without the predictor. A valid frame whose start bit was sampled at
//     cycle S must raise done in cycle S + SER_DONE_AFTER_START (MAS §5.4/§9.2 fixed latency of
//     10 clocks from the start-bit sample to the edge that registers done, visible one cycle
//     after the stop bit, §17 waveform; REQ-TIM-01, W-02).
// Observed dones come from serial_out_monitor.ap (act_imp); the per-edge line sample (tick_imp)
// expires latency expectations whose cycle has passed.
//
// Checks (CHK-* IDs referenced from testplan.md):
//   CHK-SB-SPACING   a done that matches a prediction has the predicted spacing from the
//                    previous done (cadence after reset / back-to-back; REQ-TIM-02, REQ-OUT-02).
//                    Skipped for the first done after a missed or unexpected one: both sides
//                    would count from different previous dones (the scoreboard reports those).
//   CHK-TIM-LATENCY  every valid frame framed from the pins has its done exactly
//                    SER_DONE_AFTER_START cycles after its start bit, and every done ends such a
//                    frame (predictor-independent second oracle for REQ-TIM-01 / REQ-OUT-01).
//   CHK-TIM-MINSPACE no two dones closer than SER_FRAME_BITS cycles out of reset: a frame is 11
//                    bit-times (MAS §5.4), so a closer pair cannot both end a frame (REQ-OUT-02).
//   TPUT10-ASWRITTEN study only (+TPUT10_ASWRITTEN, scripts/amb_check.sh case G): MAS §12.1 "1
//                    byte every 10 cycles" read literally on back-to-back dones (ISSUE-002).
//   CHK-TIM-LATENCY-NOTDUE  a latency expectation still pending at the end whose done cycle lies
//                    beyond the last edge: the test stopped too early (test error, not a DUT failure).
//   CHK-TIM-ACCOUNT  every latency expectation ends as met / missed / flushed by reset / not due,
//                    every observed done as on-time / unexplained, and every spacing prediction
//                    (exp_q) as spacing-checked / matched while resyncing / passed without a done /
//                    flushed by reset / pending at the end (pending ones must not be due).
//   CHK-TIM-NONVACUOUS at least cfg.min_matches dones latency-checked, and at least one spacing
//                    compared when the test produced two dones in a row.
//   CHK-SB-RSTEVT    the global reset_asserted event and the in-band reset field agree.
// Reset: the global reset_asserted event (serial_reset_evt_cb) and the in-band field of every
// line sample both drop expectations for cycles after the reset edge (REQ-RST-02) and restart
// the spacing reference; a done for the reset cycle itself was registered before the reset.
`uvm_analysis_imp_decl(_tc_exp)
`uvm_analysis_imp_decl(_tc_act)
`uvm_analysis_imp_decl(_tc_frame)
`uvm_analysis_imp_decl(_tc_tick)

class serial_timing_checker extends uvm_component implements serial_reset_listener;
  `uvm_component_utils(serial_timing_checker)
  uvm_analysis_imp_tc_exp   #(serial_out_item,  serial_timing_checker) exp_imp;
  uvm_analysis_imp_tc_act   #(serial_out_item,  serial_timing_checker) act_imp;
  uvm_analysis_imp_tc_frame #(serial_frame_obs, serial_timing_checker) frame_imp;
  uvm_analysis_imp_tc_tick  #(serial_line_item, serial_timing_checker) tick_imp;

  localparam int unsigned SER_FRAME_BITS       = `SER_FRAME_BITS;        // sva/serial_spec_const.svh (MAS §5.4)
  localparam int unsigned SER_DONE_AFTER_START = `SER_DONE_AFTER_START;  // start sampled at S, done sampled high at S+11

  serial_env_cfg  cfg;
  serial_out_item exp_q[$];         // predictions not yet matched (spacing reference)
  int unsigned    lat_q[$];         // done cycles owed by valid frames framed from the pins
  bit             spacing_resync;   // next CHK-SB-SPACING skipped
  bit             in_rst;
  int unsigned    n_spacing_chk, n_spacing_err, n_lat_owed, n_lat_ok, n_lat_missed, n_lat_flushed, n_lat_notdue;
  int unsigned    n_act, n_act_unexplained, n_minspace_err, n_b2b_seen, n_resets, n_rst_evt;
  int unsigned    n_exp, n_exp_resync, n_exp_passed, n_exp_flushed;   // exp_q accounting
  int unsigned    last_cycle;       // last line-sample edge (classifies exp_q left at the end)
  // +TPUT10_ASWRITTEN (scripts/amb_check.sh case G only): MAS §12.1 read literally, "1 byte every
  // 10 cycles". Every back-to-back done (spec spacing 11, a new start bit right after a good stop
  // bit) is also checked against a spacing of at most 10. The default model (AMB-02 / W-02) keeps
  // 11: a frame is 11 bit-times (§5.4), so no receiver that samples every bit can deliver one
  // byte per 10 cycles. Case G shows that the spec-correct RTL, which passes every other check,
  // fails only this one: the as-written statement is unsatisfiable (ISSUE-002).
  bit             tput10 = `SER_STUDY_ARG("TPUT10_ASWRITTEN");
  // +AMB01_START (study only, see serial_predictor): the START clock adds one clock between the
  // start-bit sample and done, so the latency expectation moves by one clock with the golden.
  bit             amb01_start = `SER_STUDY_ARG("AMB01_START");
  int unsigned    n_tput10_err;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    exp_imp   = new("exp_imp", this);
    act_imp   = new("act_imp", this);
    frame_imp = new("frame_imp", this);
    tick_imp  = new("tick_imp", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    serial_reset_evt_cb::attach(this);
    if (tput10)
      `uvm_warning("TPUT10-ALT", "+TPUT10_ASWRITTEN: MAS §12.1 '1 byte every 10 cycles' checked literally on back-to-back frames (ISSUE-002 study). NOT a sign-off run.")
  endfunction

  // Reset (both paths): drop what a synchronous reset at rcycle cancels.
  function void flush_after(int unsigned rcycle);
    for (int i = exp_q.size() - 1; i >= 0; i--)
      if (exp_q[i].cycle > rcycle) begin exp_q.delete(i); n_exp_flushed++; end
    for (int i = lat_q.size() - 1; i >= 0; i--)
      if (lat_q[i] > rcycle) begin lat_q.delete(i); n_lat_flushed++; end
  endfunction

  virtual function void on_reset_asserted(serial_line_item t);
    n_rst_evt++;
    flush_after(t.cycle);
  endfunction

  function void write_tc_tick(serial_line_item t);
    last_cycle = t.cycle;
    if (t.reset !== 1'b0) begin
      if (!in_rst) n_resets++;
      in_rst = 1;
      flush_after(t.cycle);
    end else in_rst = 0;
    // A latency expectation for an earlier cycle that no done consumed was missed.
    while (lat_q.size() && lat_q[0] < t.cycle) begin
      int unsigned c = lat_q.pop_front();
      n_lat_missed++;
      `uvm_error("CHK-TIM-LATENCY", $sformatf("valid frame with start bit @%0d needs done@%0d (%0d cycles after the start bit, MAS §9.2); none seen",
                                              c - SER_DONE_AFTER_START, c, SER_DONE_AFTER_START))
    end
  endfunction

  function void write_tc_exp(serial_out_item e);
    n_exp++;
    exp_q.push_back(e);
  endfunction

  // Frames come from the pins at their stop bit, one cycle before the done they owe.
  function void write_tc_frame(serial_frame_obs f);
    if (f.aborted || f.line_x || f.outcome != OUT_VALID) return;
    lat_q.push_back(f.start_cycle + SER_DONE_AFTER_START + amb01_start);
    n_lat_owed++;
  endfunction

  function void write_tc_act(serial_out_item a);
    bit matched = 0;
    n_act++;
    // CHK-TIM-MINSPACE: spec bound, independent of both oracles (spacing 0 = first since reset).
    if (a.spacing != 0 && a.spacing < SER_FRAME_BITS) begin
      n_minspace_err++;
      `uvm_error("CHK-TIM-MINSPACE", $sformatf("done@%0d only %0d cycles after the previous done; a frame is %0d bit-times (MAS §5.4)",
                                               a.cycle, a.spacing, SER_FRAME_BITS))
    end
    if (a.spacing == SER_FRAME_BITS) n_b2b_seen++;
    // CHK-TIM-LATENCY against the pin framer.
    while (lat_q.size() && lat_q[0] < a.cycle) begin
      int unsigned c = lat_q.pop_front();
      n_lat_missed++;
      `uvm_error("CHK-TIM-LATENCY", $sformatf("valid frame with start bit @%0d needs done@%0d; the next done is @%0d",
                                              c - SER_DONE_AFTER_START, c, a.cycle))
    end
    if (lat_q.size() && lat_q[0] == a.cycle) begin
      void'(lat_q.pop_front());
      n_lat_ok++;
    end else begin
      n_act_unexplained++;
      `uvm_error("CHK-TIM-LATENCY", $sformatf("done@%0d does not end a valid frame whose start bit was sampled %0d cycles earlier",
                                              a.cycle, SER_DONE_AFTER_START))
    end
    // CHK-SB-SPACING against the predictor.
    while (exp_q.size() && exp_q[0].cycle < a.cycle) begin void'(exp_q.pop_front()); n_exp_passed++; spacing_resync = 1; end
    if (exp_q.size() && exp_q[0].cycle == a.cycle) begin
      serial_out_item e = exp_q.pop_front();
      matched = 1;
      if (spacing_resync) n_exp_resync++;
      else begin
        n_spacing_chk++;
        if (e.spacing != a.spacing) begin
          n_spacing_err++;
          `uvm_error("CHK-SB-SPACING", $sformatf("done@%0d spacing=%0d cycles, spec model expects %0d",
                                                 a.cycle, a.spacing, e.spacing))
        end
      end
      // TPUT10-ASWRITTEN (study only, see tput10 above)
      if (tput10 && e.spacing == SER_FRAME_BITS && a.spacing > 10) begin
        n_tput10_err++;
        `uvm_error("TPUT10-ASWRITTEN", $sformatf("done@%0d: back-to-back frames delivered a byte after %0d cycles; MAS §12.1 as written requires 1 byte every 10",
                                                 a.cycle, a.spacing))
      end
    end
    spacing_resync = !matched;
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    // Latency expectations still queued, classified against the last line-sample edge as the
    // scoreboard's CHK-SB-DRAIN / CHK-SB-DRAIN-NOTDUE do: one whose done cycle is at or before
    // that edge was due and never came (a DUT latency failure, CHK-TIM-LATENCY); one whose done
    // cycle lies beyond it was cut off by the end of the test (a test error, CHK-TIM-LATENCY-NOTDUE:
    // the sequence needs more trailing idle). Every sequence ends with 16 idle bit-times
    // (serial_base_seq::drain), so neither is expected in a passing run, and both fail the test.
    foreach (lat_q[i])
      if (lat_q[i] <= last_cycle) begin
        n_lat_missed++;
        `uvm_error("CHK-TIM-LATENCY", $sformatf("end of test with done@%0d due (last edge %0d) and never observed for a valid frame",
                                                lat_q[i], last_cycle))
      end else begin
        n_lat_notdue++;
        `uvm_error("CHK-TIM-LATENCY-NOTDUE", $sformatf("test ended at edge %0d before done@%0d of a valid frame was due: add trailing idle to the sequence (test error, not a DUT failure)",
                                                       last_cycle, lat_q[i]))
      end
    if (n_lat_owed != n_lat_ok + n_lat_missed + n_lat_flushed + n_lat_notdue)
      `uvm_error("CHK-TIM-ACCOUNT", $sformatf("latency expectations=%0d but met=%0d missed=%0d flushed=%0d not_due=%0d",
                                              n_lat_owed, n_lat_ok, n_lat_missed, n_lat_flushed, n_lat_notdue))
    if (n_act != n_lat_ok + n_act_unexplained)
      `uvm_error("CHK-TIM-ACCOUNT", $sformatf("observed done=%0d but on_time=%0d unexplained=%0d",
                                              n_act, n_lat_ok, n_act_unexplained))
    // Spacing predictions: each one checked, matched while resyncing, passed without a done
    // (the scoreboard reports that as CHK-SB-MISSING), flushed by reset, or still pending.
    // A pending one that was due (cycle at or before the last edge) never met its done.
    foreach (exp_q[i])
      if (exp_q[i].cycle <= last_cycle)
        `uvm_error("CHK-TIM-ACCOUNT", $sformatf("end of test with spacing prediction done@%0d due (last edge %0d) and never matched",
                                                exp_q[i].cycle, last_cycle))
    if (n_exp != n_spacing_chk + n_exp_resync + n_exp_passed + n_exp_flushed + exp_q.size())
      `uvm_error("CHK-TIM-ACCOUNT", $sformatf("spacing predictions=%0d but checked=%0d resync=%0d passed=%0d flushed=%0d pending=%0d",
                                              n_exp, n_spacing_chk, n_exp_resync, n_exp_passed, n_exp_flushed, exp_q.size()))
    if (cfg != null && n_lat_ok < cfg.min_matches)
      `uvm_error("CHK-TIM-NONVACUOUS", $sformatf("only %0d dones latency-checked, test requires >= %0d", n_lat_ok, cfg.min_matches))
    if (n_act >= 2 && n_spacing_chk == 0)
      `uvm_error("CHK-TIM-NONVACUOUS", $sformatf("%0d dones observed, no spacing compared", n_act))
    if (n_rst_evt != n_resets)
      `uvm_error("CHK-SB-RSTEVT", $sformatf("timing checker: global reset_asserted events=%0d but in-band reset pulses=%0d", n_rst_evt, n_resets))
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("TIMCHK", $sformatf("dones=%0d latency_owed=%0d latency_ok=%0d latency_missed=%0d flushed_by_reset=%0d unexplained=%0d spacing_predicted=%0d spacing_checked=%0d spacing_resync=%0d spacing_passed=%0d spacing_flushed=%0d spacing_pending=%0d spacing_err=%0d minspace_err=%0d b2b_spacing11=%0d reset_events=%0d latency_notdue=%0d",
                                  n_act, n_lat_owed, n_lat_ok, n_lat_missed, n_lat_flushed, n_act_unexplained, n_exp, n_spacing_chk,
                                  n_exp_resync, n_exp_passed, n_exp_flushed, exp_q.size(), n_spacing_err, n_minspace_err, n_b2b_seen, n_rst_evt, n_lat_notdue), UVM_NONE)
  endfunction
endclass
