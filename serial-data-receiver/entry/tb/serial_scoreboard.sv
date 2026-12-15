// serial_scoreboard.sv - exact-cycle comparison of predicted vs observed done pulses
//
// Checks (CHK-* IDs referenced from testplan.md):
//   CHK-SB-MATCH      done at the predicted cycle with the predicted out_byte
//   CHK-SB-DATA       out_byte mismatch at a predicted done           (REQ-FRM-02, REQ-OUT-01)
//   CHK-SB-UNEXPECTED done with no prediction for that cycle: corrupt byte accepted,
//                     duplicate/extended done, early done, done after reset   (REQ-ERR-*, REQ-OUT-02, REQ-RST-*)
//   CHK-SB-MISSING    predicted done never seen at its cycle: valid byte lost or late (REQ-OUT-01, REQ-TIM-01)
//   CHK-SB-DRAIN      predictions still pending at end of test                 (end-of-test accounting)
//   CHK-SB-ACCOUNT    every prediction ends as exactly one of matched / data error / missing / pending,
//                     and every observed done as exactly one of matched / data error / unexpected
//   CHK-SB-RESET      a reset sample flushes predictions the reset cancelled  (REQ-RST-02)
//   CHK-SB-RSTEVT     the global reset_asserted event and the in-band reset field agree on the
//                     number of reset pulses (two independent reset paths, see serial_reset_evt_cb)
//   (CHK-SB-HOLD / CHK-SB-XDONE, the output port between done pulses, are in serial_out_checker;
//    CHK-SB-SPACING / CHK-TIM-* / TPUT10-ASWRITTEN, done-to-done timing, in serial_timing_checker.)
//   CHK-SB-NONVACUOUS at least cfg.min_matches bytes compared (test-specific floor)
//   CHK-SB-GOLDEN     the bytes the DUT emitted, in order, equal cfg.golden_bytes exactly (when the
//                     test sets it): hand-derived oracle, independent of the predictor  (TS-06)
`uvm_analysis_imp_decl(_exp)
`uvm_analysis_imp_decl(_act)
`uvm_analysis_imp_decl(_tick)
`uvm_analysis_imp_decl(_obyte)
`uvm_analysis_imp_decl(_frame_sb)

class serial_scoreboard extends uvm_component implements serial_reset_listener;
  `uvm_component_utils(serial_scoreboard)

  uvm_analysis_imp_exp  #(serial_out_item,  serial_scoreboard) exp_imp;
  uvm_analysis_imp_act  #(serial_out_item,  serial_scoreboard) act_imp;
  uvm_analysis_imp_tick #(serial_line_item, serial_scoreboard) tick_imp;
  uvm_analysis_imp_obyte #(serial_obyte_item, serial_scoreboard) obyte_imp;
  uvm_analysis_imp_frame_sb #(serial_frame_obs, serial_scoreboard) frame_imp;   // CHK-SB-FRAMING
  int unsigned n_frame_by_outcome[5];   // input-monitor frames by serial_outcome_e
  bit          sb_only_run = `SER_STUDY_ARG("SB_ONLY");   // the FSM STOP counter is off under +SB_ONLY

  serial_env_cfg  cfg;
  serial_out_item exp_q[$];
  int unsigned last_cycle;   // last output-monitor edge seen (CHK-SB-DRAIN classification)
  logic [7:0]     act_bytes[$];   // every observed done's out_byte, in order (CHK-SB-GOLDEN)

  int unsigned n_exp, n_act, n_match, n_data_err, n_unexpected, n_missing, n_flushed, n_resets;
  int unsigned n_rst_evt;        // global reset_asserted events received (CHK-SB-RSTEVT)
  bit          in_rst;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    exp_imp  = new("exp_imp", this);
    act_imp  = new("act_imp", this);
    tick_imp = new("tick_imp", this);
    obyte_imp = new("obyte_imp", this);
    frame_imp = new("frame_imp", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    serial_reset_evt_cb::attach(this);
  endfunction

  // Reset path 1 of 2: the global reset_asserted event, delivered on the first edge of a reset
  // pulse before that edge's line sample reaches write_tick. A synchronous reset at R cancels
  // every frame in flight, so every prediction for a cycle after R is flushed (REQ-RST-02).
  virtual function void on_reset_asserted(serial_line_item t);
    n_rst_evt++;
    flush_after(t.cycle);
  endfunction

  function void flush_after(int unsigned rcycle);
    for (int i = exp_q.size() - 1; i >= 0; i--)
      if (exp_q[i].cycle > rcycle) begin
        `uvm_info("CHK-SB-RESET", $sformatf("reset @%0d cancels predicted done@%0d out_byte=%02h",
                                           rcycle, exp_q[i].cycle, exp_q[i].data), UVM_MEDIUM)
        exp_q.delete(i);
        n_flushed++;
      end
  endfunction

  // Per-edge output sample: only the edge count is used here (CHK-SB-DRAIN classifies a
  // prediction still queued at the end as due or not yet due against the last sampled edge).
  function void write_obyte(serial_obyte_item s);
    last_cycle = s.cycle;
  endfunction

  function void write_exp(serial_out_item e);
    n_exp++;
    exp_q.push_back(e);
  endfunction

  // Every edge: anything predicted for an earlier cycle and still queued was missed.
  // (Predictions for cycle N are queued at cycle N-1, so by the tick of N+1 the
  //  done of cycle N has been reported regardless of analysis-write ordering.)
  // A reset sample at cycle R flushes every prediction for a cycle after R: a synchronous
  // reset at R cancels any frame still in flight (REQ-RST-02). A done predicted for R itself
  // was registered before the reset took effect, so it stays and must be seen.
  // Defensive path: serial_predictor applies the same synchronous reset before it looks at the
  // line, so it never queues a done past a reset sample, and flushed_by_reset is 0 in every
  // regression log. The flush is there so that a predictor/scoreboard ordering change (or a
  // predictor bug) shows up as a counted flush rather than a spurious CHK-SB-MISSING.
  // Reset path 2 of 2 (in-band): reset is also a field of every line sample (write_tick), the
  // same sample the predictor uses. The global event (path 1) has normally flushed already, so
  // this flush finds nothing; it keeps the scoreboard correct in a bench that never triggers the
  // event, and CHK-SB-RSTEVT compares the two pulse counts at the end.
  function void write_tick(serial_line_item t);
    // X/Z reset counts as reset, as in the predictor and both monitors (t.reset !== 1'b0).
    if (t.reset !== 1'b0) begin
      if (!in_rst) n_resets++;
      in_rst = 1;
      flush_after(t.cycle);
    end else in_rst = 0;
    while (exp_q.size() && exp_q[0].cycle < t.cycle) begin
      serial_out_item e = exp_q.pop_front();
      n_missing++;
      `uvm_error("CHK-SB-MISSING", $sformatf("expected done@%0d out_byte=%02h, DUT did not assert done in that cycle",
                                             e.cycle, e.data))
    end
  endfunction

  function void write_act(serial_out_item a);
    n_act++;
    act_bytes.push_back(a.data);
    // drop stale predictions first (reported as missing)
    while (exp_q.size() && exp_q[0].cycle < a.cycle) begin
      serial_out_item e = exp_q.pop_front();
      n_missing++;
      `uvm_error("CHK-SB-MISSING", $sformatf("expected done@%0d out_byte=%02h, got nothing (next done is @%0d)",
                                             e.cycle, e.data, a.cycle))
    end
    if (exp_q.size() == 0 || exp_q[0].cycle != a.cycle) begin
      n_unexpected++;
      `uvm_error("CHK-SB-UNEXPECTED", $sformatf("DUT asserted done@%0d out_byte=%02h but the spec model predicts no valid byte then",
                                                a.cycle, a.data))
      return;
    end
    begin
      serial_out_item e = exp_q.pop_front();
      // CHK-SB-XDATA (REQ-OUT-03): out_byte must be known whenever done is high. The item
      // keeps 4-state data, so an X/Z is reported as such and never compares equal below.
      if ($isunknown(a.data)) begin
        n_data_err++;
        `uvm_error("CHK-SB-XDATA", $sformatf("done@%0d with unknown out_byte=%b", a.cycle, a.data))
      end else if (e.data !== a.data) begin
        n_data_err++;
        `uvm_error("CHK-SB-DATA", $sformatf("done@%0d out_byte=%02h, expected %02h", a.cycle, a.data, e.data))
      end else begin
        n_match++;
        `uvm_info("CHK-SB-MATCH", a.convert2string(), UVM_HIGH)
      end
    end
  endfunction

  // Completed frames (not aborted by reset) as framed by the input monitor from the pins.
  function void write_frame_sb(serial_frame_obs t);
    if (!t.aborted) n_frame_by_outcome[int'(t.outcome)]++;
  endfunction

  function void check_phase(uvm_phase phase);
    int unsigned want[4];
    // CHK-SB-FRAMING: the input monitor frames the line independently of the DUT; the DUT FSM
    // (sva/serial_fsm_probe.sv, white box) counts the STOP decisions it took. On a spec-correct DUT every
    // completed frame reaches STOP exactly once with the same verdict, so the per-class counts
    // must agree; a mismatch means the DUT framed the line differently from the MAS (or the
    // monitor did), and the frame-outcome coverage cannot be trusted either.
    if (!sb_only_run && cfg.chk_framing && !serial_sva_pkg::fsm_probe_bound)
      `uvm_error("CHK-SB-FRAMING", "cfg.chk_framing = 1 but sva/serial_fsm_probe.sv is not bound, so there are no DUT STOP decisions to compare (bind the probe, or set cfg.chk_framing = 0 on a black-box bench)")
    if (!sb_only_run && cfg.chk_framing && serial_sva_pkg::fsm_probe_bound) begin
      want[3] = n_frame_by_outcome[int'(OUT_VALID)];
      want[2] = n_frame_by_outcome[int'(OUT_PARITY_ERR)];
      want[1] = n_frame_by_outcome[int'(OUT_STOP_ERR)];
      want[0] = n_frame_by_outcome[int'(OUT_BOTH_ERR)];
      `uvm_info("CHK-SB-FRAMING", $sformatf("frame outcomes valid/parity/stop/both=%0d/%0d/%0d/%0d, DUT FSM STOP decisions=%0d/%0d/%0d/%0d",
                want[3], want[2], want[1], want[0], serial_sva_pkg::fsm_stop_dec[3], serial_sva_pkg::fsm_stop_dec[2],
                serial_sva_pkg::fsm_stop_dec[1], serial_sva_pkg::fsm_stop_dec[0]), UVM_NONE)
      foreach (want[k])
        if (want[k] != serial_sva_pkg::fsm_stop_dec[k])
          `uvm_error("CHK-SB-FRAMING", $sformatf("%s: input-monitor frames=%0d but DUT FSM STOP decisions=%0d",
                     k == 3 ? "valid" : k == 2 ? "parity_err" : k == 1 ? "stop_err" : "both_err", want[k], serial_sva_pkg::fsm_stop_dec[k]))
    end
    // CHK-SB-DRAIN: a prediction still queued at the end is classified by whether it was due.
    // Due (its cycle is at or before the last sampled edge) and unseen = a missing done, a DUT
    // failure. Not yet due = the test stopped before the frame could complete, a test
    // construction error (every sequence ends with serial_base_seq::drain(), 16 idle bit-times),
    // reported under its own ID so it is never mistaken for a DUT bug. Both fail the run.
    foreach (exp_q[i])
      if (exp_q[i].cycle <= last_cycle)
        `uvm_error("CHK-SB-DRAIN", $sformatf("end of test with predicted done@%0d out_byte=%02h never observed (last edge %0d)",
                                             exp_q[i].cycle, exp_q[i].data, last_cycle))
      else
        `uvm_error("CHK-SB-DRAIN-NOTDUE", $sformatf("test ended at edge %0d before predicted done@%0d out_byte=%02h was due: add trailing idle to the sequence (test error, not a DUT failure)",
                                                    last_cycle, exp_q[i].cycle, exp_q[i].data))
    // Every prediction is accounted for exactly once (flushed ones were cancelled by reset).
    if (n_exp != n_match + n_data_err + n_missing + n_flushed + exp_q.size())
      `uvm_error("CHK-SB-ACCOUNT", $sformatf("predictions=%0d but matched=%0d data_err=%0d missing=%0d flushed=%0d pending=%0d",
                                             n_exp, n_match, n_data_err, n_missing, n_flushed, exp_q.size()))
    // Actual side: every observed done was compared (match or data error) or flagged unexpected.
    if (n_act != n_match + n_data_err + n_unexpected)
      `uvm_error("CHK-SB-ACCOUNT", $sformatf("observed done=%0d but matched=%0d data_err=%0d unexpected=%0d",
                                             n_act, n_match, n_data_err, n_unexpected))
    // CHK-SB-RSTEVT: both reset paths saw the same number of reset pulses.
    if (n_rst_evt != n_resets)
      `uvm_error("CHK-SB-RSTEVT", $sformatf("global reset_asserted events=%0d but in-band reset pulses=%0d", n_rst_evt, n_resets))
    if (n_match < cfg.min_matches)
      `uvm_error("CHK-SB-NONVACUOUS", $sformatf("only %0d bytes compared, test requires >= %0d",
                                                n_match, cfg.min_matches))
    if (cfg.golden_bytes.size() > 0) begin
      string got = "", exp = "";
      bit    same = (act_bytes.size() == cfg.golden_bytes.size());
      foreach (act_bytes[i])        got = {got, $sformatf(" %02h", act_bytes[i])};
      foreach (cfg.golden_bytes[i]) begin
        exp = {exp, $sformatf(" %02h", cfg.golden_bytes[i])};
        if (i < act_bytes.size() && act_bytes[i] !== cfg.golden_bytes[i]) same = 0;
      end
      if (!same)
        `uvm_error("CHK-SB-GOLDEN", $sformatf("DUT emitted %0d bytes {%s }, the spec derivation requires exactly %0d {%s }",
                                              act_bytes.size(), got, cfg.golden_bytes.size(), exp))
      else
        `uvm_info("CHK-SB-GOLDEN", $sformatf("DUT emitted exactly the %0d hand-derived bytes {%s }", act_bytes.size(), got), UVM_NONE)
    end
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SB", $sformatf("predicted=%0d observed=%0d matched=%0d data_err=%0d unexpected=%0d missing=%0d flushed_by_reset=%0d resets=%0d reset_events=%0d pending=%0d",
                              n_exp, n_act, n_match, n_data_err, n_unexpected, n_missing, n_flushed,
                              n_resets, n_rst_evt, exp_q.size()), UVM_NONE)
  endfunction
endclass
