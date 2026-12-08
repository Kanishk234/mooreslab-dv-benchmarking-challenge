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
//   CHK-SB-NONVACUOUS at least cfg.min_matches bytes compared (test-specific floor)
//   CHK-SB-GOLDEN     the bytes the DUT emitted, in order, equal cfg.golden_bytes exactly (when the
//                     test sets it): hand-derived oracle, independent of the predictor  (TS-06)
`uvm_analysis_imp_decl(_exp)
`uvm_analysis_imp_decl(_act)
`uvm_analysis_imp_decl(_tick)

class serial_scoreboard extends uvm_component;
  `uvm_component_utils(serial_scoreboard)

  uvm_analysis_imp_exp  #(serial_out_item,  serial_scoreboard) exp_imp;
  uvm_analysis_imp_act  #(serial_out_item,  serial_scoreboard) act_imp;
  uvm_analysis_imp_tick #(serial_line_item, serial_scoreboard) tick_imp;

  serial_env_cfg  cfg;
  serial_out_item exp_q[$];
  logic [7:0]     act_bytes[$];   // every observed done's out_byte, in order (CHK-SB-GOLDEN)

  int unsigned n_exp, n_act, n_match, n_data_err, n_unexpected, n_missing, n_spacing_err, n_flushed, n_resets;
  bit          in_rst;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    exp_imp  = new("exp_imp", this);
    act_imp  = new("act_imp", this);
    tick_imp = new("tick_imp", this);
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
      // CHK-SB-SPACING (secondary diagnostic). The exact-cycle compare above already fails any
      // done on the wrong cycle, so a spacing error normally appears together with a timing
      // error. It is kept because it names the symptom directly (done-to-done cadence, MAS
      // §12.1 / AMB-02) and stays meaningful when the absolute cycle of one done is off but the
      // cadence afterwards is right. Both sides count from the previous done and restart at reset.
      if (e.spacing != a.spacing) begin
        n_spacing_err++;
        `uvm_error("CHK-SB-SPACING", $sformatf("done@%0d spacing=%0d cycles, spec model expects %0d",
                                               a.cycle, a.spacing, e.spacing))
      end
    end
  endfunction

  function void check_phase(uvm_phase phase);
    foreach (exp_q[i])
      `uvm_error("CHK-SB-DRAIN", $sformatf("end of test with predicted done@%0d out_byte=%02h never observed",
                                           exp_q[i].cycle, exp_q[i].data))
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
    `uvm_info("SB", $sformatf("predicted=%0d observed=%0d matched=%0d data_err=%0d unexpected=%0d missing=%0d spacing_err=%0d flushed_by_reset=%0d resets=%0d pending=%0d",
                              n_exp, n_act, n_match, n_data_err, n_unexpected, n_missing, n_spacing_err, n_flushed,
                              n_resets, exp_q.size()), UVM_NONE)
  endfunction
endclass
