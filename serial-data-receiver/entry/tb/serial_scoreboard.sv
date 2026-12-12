// serial_scoreboard.sv - exact-cycle comparison of predicted vs observed done pulses
//
// Checks (CHK-* IDs referenced from testplan.md):
//   CHK-SB-MATCH      done at the predicted cycle with the predicted out_byte
//   CHK-SB-DATA       out_byte mismatch at a predicted done           (REQ-FRM-02, REQ-OUT-01)
//   CHK-SB-UNEXPECTED done with no prediction for that cycle: corrupt byte accepted,
//                     duplicate/extended done, early done, done after reset   (REQ-ERR-*, REQ-OUT-02, REQ-RST-*)
//   CHK-SB-MISSING    predicted done never seen at its cycle: valid byte lost or late (REQ-OUT-01, REQ-TIM-01)
//   CHK-SB-SPACING    matched done whose spacing from the previous done differs from the
//                     spec model's (cadence after reset / back-to-back)          (REQ-TIM-02, REQ-OUT-02)
//   CHK-SB-DRAIN      predictions still pending at end of test                 (end-of-test accounting)
//   CHK-SB-ACCOUNT    every prediction ends as exactly one of matched / data error / missing / pending,
//                     and every observed done as exactly one of matched / data error / unexpected
//   CHK-SB-RESET      a reset sample flushes predictions the reset cancelled  (REQ-RST-02)
//   CHK-SB-HOLD       out_byte changes outside a done cycle, or differs from the predictor's
//                     last accepted byte between done pulses       (REQ-OUT-04, MAS §7.1, AMB-05)
//   CHK-SB-NONVACUOUS at least cfg.min_matches bytes compared (test-specific floor)
//   CHK-SB-GOLDEN     the bytes the DUT emitted, in order, equal cfg.golden_bytes exactly (when the
//                     test sets it): hand-derived oracle, independent of the predictor  (TS-06)
`uvm_analysis_imp_decl(_exp)
`uvm_analysis_imp_decl(_act)
`uvm_analysis_imp_decl(_tick)
`uvm_analysis_imp_decl(_obyte)
`uvm_analysis_imp_decl(_frame_sb)

class serial_scoreboard extends uvm_component;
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

  int unsigned n_exp, n_act, n_match, n_data_err, n_unexpected, n_missing, n_spacing_err, n_flushed, n_resets;
  bit          in_rst;
  // CHK-SB-HOLD state. hold_ref is the value out_byte must show between done pulses: the
  // predictor's byte of the last matched done, kept across an unexpected done (reported as
  // CHK-SB-UNEXPECTED) and across a hold error; after reset, the first out-of-reset value (the
  // reset value is not specified, AMB-05).
  logic [7:0]  hold_ref;
  bit          hold_valid;
  bit          spacing_resync;   // next CHK-SB-SPACING skipped: the previous done was missed or unexpected
  logic [7:0]  bad_val;     // CHK-SB-HOLD: wrong value already reported (one error per change)
  bit          bad_valid;
  bit          pred_done_valid;     // write_act matched a prediction at pred_done_cycle
  int unsigned pred_done_cycle;
  logic [7:0]  pred_done_byte;
  int unsigned n_hold_err, n_hold_checked, n_xdone;
  // Counted so each is visible in the SB summary line:
  //   n_hold_seed_rst  first out-of-reset sample after a reset, before any done. The reset value
  //                    of out_byte is not specified (AMB-05), so it is adopted, not checked.
  //   n_hold_seed_err  cycles that repeat a wrong out_byte already reported by CHK-SB-HOLD (the
  //                    reference is not re-seeded from the DUT; one error per wrong change).
  int unsigned n_hold_seed_rst, n_hold_seed_err;
  bit          amb05_dontcare = `SER_STUDY_ARG("AMB05_DONTCARE");
  // +AMB05_ACK acknowledges that a +AMB05_DONTCARE run is an ambiguity study (scripts/amb_check.sh
  // case F). Without it, +AMB05_DONTCARE is a uvm_error, so a run with CHK-SB-HOLD and
  // A_OUT_STABLE switched off can never pass (same guard as +AMB04_IDLE / +AMB04_ACK).
  bit          amb05_ack      = `SER_STUDY_ARG("AMB05_ACK");
  // +TPUT10_ASWRITTEN (scripts/amb_check.sh case G only): MAS §12.1 read literally, "1 byte every
  // 10 cycles". Every back-to-back done (spec spacing 11, a new start bit right after a good stop
  // bit) is also checked against a spacing of at most 10 (TPUT10-ASWRITTEN). The default model
  // (AMB-02 / W-02) keeps 11: a frame is 11 bit-times (§5.4), so no receiver that samples every
  // bit can deliver one byte per 10 cycles. Case G shows that the spec-correct RTL, which passes
  // every other check, fails only this one: the as-written statement is unsatisfiable (ISSUE-002).
  bit          tput10         = `SER_STUDY_ARG("TPUT10_ASWRITTEN");
  int unsigned n_tput10_err;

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
    if (amb05_dontcare && !amb05_ack)
      `uvm_error("AMB05-ALT", "+AMB05_DONTCARE active without +AMB05_ACK: CHK-SB-HOLD and A_OUT_STABLE are off (MAS §17-only reading of out_byte). This run cannot pass; the spec-default verdict needs a run without +AMB05_DONTCARE.")
    else if (amb05_dontcare)
      `uvm_warning("AMB05-ALT", "+AMB05_DONTCARE +AMB05_ACK: ambiguity study with the out_byte hold rule (REQ-OUT-04) off. NOT a sign-off run.")
    if (tput10)
      `uvm_warning("TPUT10-ALT", "+TPUT10_ASWRITTEN: MAS §12.1 '1 byte every 10 cycles' checked literally on back-to-back frames (ISSUE-002 study). NOT a sign-off run.")
  endfunction

  // CHK-SB-HOLD (REQ-OUT-04, MAS §7.1 "out_byte latched when STOP bit is verified"): one
  // output-port sample per edge. In a done cycle out_byte may change (its value is compared by
  // CHK-SB-DATA), and the reference becomes the predictor's byte for that done. In every other
  // out-of-reset cycle out_byte must equal the reference. One error per change, not per cycle.
  function void write_obyte(serial_obyte_item s);
    last_cycle = s.cycle;   // CHK-SB-DRAIN: the last edge the output monitor sampled
    // CHK-SB-XDONE (REQ-OUT-03): done must be 0/1 out of reset. The output monitor publishes
    // the 4-state done of every edge; an X/Z done would otherwise never produce a done item and
    // pass unseen. (Verilator is 2-state, so this fires only on a 4-state simulator; A_KNOWN_DONE
    // covers it at the SVA level.)
    if (s.reset === 1'b0 && $isunknown(s.done)) begin
      n_xdone++;
      `uvm_error("CHK-SB-XDONE", $sformatf("cycle %0d: done=%b out of reset", s.cycle, s.done))
    end
    if (s.reset !== 1'b0) begin hold_valid = 0; bad_valid = 0; return; end
    if (s.done === 1'b1) begin
      // A predicted done: its byte becomes the reference. An unexpected done (no prediction,
      // already reported by CHK-SB-UNEXPECTED) leaves the reference at the predictor's last
      // accepted byte, so a byte the spec model never accepted is never adopted as "held".
      if (pred_done_valid && pred_done_cycle == s.cycle) begin
        hold_ref = pred_done_byte; hold_valid = 1;
      end
      bad_valid = 0;
      return;
    end
    // After reset: REQ-OUT-04 leaves the reset value of out_byte unspecified (AMB-05), so the
    // first out-of-reset sample is the only legal reference until the next predicted done.
    if (!hold_valid) begin hold_ref = s.data; hold_valid = 1; n_hold_seed_rst++; return; end
    n_hold_checked++;
    if (s.data !== hold_ref && !amb05_dontcare) begin
      // The reference is not re-seeded from the DUT: it stays the predictor's byte. A wrong
      // value that persists is reported once (bad_val), a further change is reported again.
      if (!bad_valid || s.data !== bad_val) begin
        n_hold_err++;
        `uvm_error("CHK-SB-HOLD", $sformatf("cycle %0d: out_byte=%02h without done; it must hold %02h, the predictor's last accepted byte (MAS §7.1)",
                                            s.cycle, s.data, hold_ref))
      end else n_hold_seed_err++;   // repeat of the value already reported
      bad_val = s.data; bad_valid = 1;
    end else bad_valid = 0;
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
  // Reset contract (in-band, by design): reset reaches the scoreboard as a field of every
  // line sample (write_tick), the same sample the predictor uses, so both see a reset on the
  // same edge with no separate event to race against. In a larger environment that has a
  // global reset event, connect it to a write_tick-equivalent; nothing else here assumes it.
  function void write_tick(serial_line_item t);
    // X/Z reset counts as reset, as in the predictor and both monitors (t.reset !== 1'b0).
    if (t.reset !== 1'b0) begin
      if (!in_rst) n_resets++;
      in_rst = 1;
      for (int i = exp_q.size() - 1; i >= 0; i--)
        if (exp_q[i].cycle > t.cycle) begin
          `uvm_info("CHK-SB-RESET", $sformatf("reset @%0d cancels predicted done@%0d out_byte=%02h",
                                             t.cycle, exp_q[i].cycle, exp_q[i].data), UVM_MEDIUM)
          exp_q.delete(i);
          n_flushed++;
        end
    end else in_rst = 0;
    while (exp_q.size() && exp_q[0].cycle < t.cycle) begin
      serial_out_item e = exp_q.pop_front();
      n_missing++;
      spacing_resync = 1;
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
      spacing_resync = 1;
      `uvm_error("CHK-SB-MISSING", $sformatf("expected done@%0d out_byte=%02h, got nothing (next done is @%0d)",
                                             e.cycle, e.data, a.cycle))
    end
    if (exp_q.size() == 0 || exp_q[0].cycle != a.cycle) begin
      n_unexpected++;
      spacing_resync = 1;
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
      // the predictor's byte for this done becomes the hold reference (CHK-SB-HOLD)
      pred_done_valid = 1; pred_done_cycle = a.cycle; pred_done_byte = e.data;
      // CHK-SB-SPACING (secondary diagnostic). The exact-cycle compare above already fails any
      // done on the wrong cycle, so a spacing error normally appears together with a timing
      // error. It is kept because it names the symptom directly (done-to-done cadence, MAS
      // §12.1 / AMB-02) and stays meaningful when the absolute cycle of one done is off but the
      // cadence afterwards is right. Both sides count from the previous done and restart at reset.
      // Skipped for the first done after a CHK-SB-MISSING / CHK-SB-UNEXPECTED: both sides would
      // count from different previous dones, so the mismatch would only repeat that error.
      if (e.spacing != a.spacing && !spacing_resync) begin
        n_spacing_err++;
        `uvm_error("CHK-SB-SPACING", $sformatf("done@%0d spacing=%0d cycles, spec model expects %0d",
                                               a.cycle, a.spacing, e.spacing))
      end
      spacing_resync = 0;
      // TPUT10-ASWRITTEN (study only, see tput10 above): a back-to-back done must come within 10
      if (tput10 && e.spacing == 11 && a.spacing > 10) begin
        n_tput10_err++;
        `uvm_error("TPUT10-ASWRITTEN", $sformatf("done@%0d: back-to-back frames delivered a byte after %0d cycles; MAS §12.1 as written requires 1 byte every 10",
                                                 a.cycle, a.spacing))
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
      `uvm_warning("CHK-SB-FRAMING", "skipped: sva/serial_fsm_probe.sv is not bound, so there are no DUT STOP decisions to compare (set cfg.chk_framing = 0 on such a bench)")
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
    `uvm_info("SB", $sformatf("predicted=%0d observed=%0d matched=%0d data_err=%0d unexpected=%0d missing=%0d spacing_err=%0d flushed_by_reset=%0d resets=%0d pending=%0d hold_cycles_checked=%0d hold_err=%0d hold_seed_after_reset=%0d hold_err_repeat_cycles=%0d",
                              n_exp, n_act, n_match, n_data_err, n_unexpected, n_missing, n_spacing_err, n_flushed,
                              n_resets, exp_q.size(), n_hold_checked, n_hold_err, n_hold_seed_rst, n_hold_seed_err), UVM_NONE)
  endfunction
endclass
