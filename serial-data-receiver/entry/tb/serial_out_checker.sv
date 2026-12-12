// serial_out_checker.sv - output-port rules between done pulses (REQ-OUT-03, REQ-OUT-04)
//
// A separate checker from serial_scoreboard: the scoreboard judges each done pulse (cycle,
// byte, spacing); this component judges every other edge of the output port against the
// predictor, with its own copy of the predictions (exp_imp, from serial_predictor.exp_ap) and
// the output monitor's per-edge 4-state sample (obyte_imp, from serial_out_monitor.obyte_ap).
//
// Checks (CHK-* IDs referenced from testplan.md):
//   CHK-SB-HOLD   out of reset and outside a done cycle, out_byte equals the reference: the
//                 predictor's byte for the last predicted done (MAS §7.1 "out_byte latched when
//                 STOP bit is verified"; REQ-OUT-04, AMB-05). One error per wrong change.
//   CHK-SB-XDONE  done is 0 or 1 at every edge out of reset (REQ-OUT-03; fires only on a 4-state
//                 simulator, A_KNOWN_DONE is the SVA counterpart).
//
// Reference rules (predictor-derived, never re-seeded from the DUT):
//   * a done cycle that the predictor predicted (a prediction for exactly that cycle) makes the
//     predicted byte the reference; out_byte may change in that cycle (its value is CHK-SB-DATA,
//     in the scoreboard);
//   * an unexpected done (no prediction for that cycle; the scoreboard reports it as
//     CHK-SB-UNEXPECTED) leaves the reference unchanged, so a byte the spec model never accepted
//     is never adopted as "held";
//   * after reset the reset value of out_byte is not specified (AMB-05): the first out-of-reset
//     sample is adopted until the next predicted done (counted as hold_seed_after_reset).
// Reset: a sample with reset !== 0 drops predictions for later cycles (a synchronous reset
// cancels the frame in flight, REQ-RST-02; same rule as the scoreboard's tick) and clears the
// reference. Predictions for cycle N arrive at the edge of cycle N-1, before the sample of N.
`uvm_analysis_imp_decl(_oc_exp)
`uvm_analysis_imp_decl(_oc_obyte)

class serial_out_checker extends uvm_component;
  `uvm_component_utils(serial_out_checker)
  uvm_analysis_imp_oc_exp   #(serial_out_item,   serial_out_checker) exp_imp;
  uvm_analysis_imp_oc_obyte #(serial_obyte_item, serial_out_checker) obyte_imp;

  serial_out_item exp_q[$];      // predictions not yet reached (cycle >= the current sample)
  logic [7:0]  hold_ref;
  bit          hold_valid;
  logic [7:0]  bad_val;          // wrong value already reported (one error per change)
  bit          bad_valid;
  int unsigned n_samples, n_hold_checked, n_hold_err, n_hold_seed_rst, n_hold_seed_err, n_xdone;
  int unsigned n_ref_pred;       // references taken from a predicted done
  int unsigned n_done_unpred;    // done cycles with no prediction (reference kept)
  bit          amb05_dontcare = `SER_STUDY_ARG("AMB05_DONTCARE");
  // +AMB05_ACK acknowledges that a +AMB05_DONTCARE run is an ambiguity study (scripts/amb_check.sh
  // case F). Without it, +AMB05_DONTCARE is a uvm_error, so a run with CHK-SB-HOLD and
  // A_OUT_STABLE switched off can never pass (same guard as +AMB04_IDLE / +AMB04_ACK).
  bit          amb05_ack      = `SER_STUDY_ARG("AMB05_ACK");

  function new(string name, uvm_component parent);
    super.new(name, parent);
    exp_imp   = new("exp_imp", this);
    obyte_imp = new("obyte_imp", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (amb05_dontcare && !amb05_ack)
      `uvm_error("AMB05-ALT", "+AMB05_DONTCARE active without +AMB05_ACK: CHK-SB-HOLD and A_OUT_STABLE are off (MAS §17-only reading of out_byte). This run cannot pass; the spec-default verdict needs a run without +AMB05_DONTCARE.")
    else if (amb05_dontcare)
      `uvm_warning("AMB05-ALT", "+AMB05_DONTCARE +AMB05_ACK: ambiguity study with the out_byte hold rule (REQ-OUT-04) off. NOT a sign-off run.")
  endfunction

  function void write_oc_exp(serial_out_item e);
    exp_q.push_back(e);
  endfunction

  function void write_oc_obyte(serial_obyte_item s);
    bit predicted;
    n_samples++;
    // CHK-SB-XDONE: an X/Z done would never produce a done item and would pass unseen.
    if (s.reset === 1'b0 && $isunknown(s.done)) begin
      n_xdone++;
      `uvm_error("CHK-SB-XDONE", $sformatf("cycle %0d: done=%b out of reset", s.cycle, s.done))
    end
    // Predictions for earlier cycles are behind us (a missed one is CHK-SB-MISSING in the scoreboard).
    while (exp_q.size() && exp_q[0].cycle < s.cycle) void'(exp_q.pop_front());
    predicted = exp_q.size() && exp_q[0].cycle == s.cycle;
    if (s.reset !== 1'b0) begin
      for (int i = exp_q.size() - 1; i >= 0; i--) if (exp_q[i].cycle > s.cycle) exp_q.delete(i);
      hold_valid = 0; bad_valid = 0;
      return;
    end
    if (s.done === 1'b1) begin
      if (predicted) begin hold_ref = exp_q[0].data; hold_valid = 1; n_ref_pred++; end
      else n_done_unpred++;
      bad_valid = 0;
      return;
    end
    if (!hold_valid) begin hold_ref = s.data; hold_valid = 1; n_hold_seed_rst++; return; end
    n_hold_checked++;
    if (s.data !== hold_ref && !amb05_dontcare) begin
      if (!bad_valid || s.data !== bad_val) begin
        n_hold_err++;
        `uvm_error("CHK-SB-HOLD", $sformatf("cycle %0d: out_byte=%02h without done; it must hold %02h, the predictor's last accepted byte (MAS §7.1)",
                                            s.cycle, s.data, hold_ref))
      end else n_hold_seed_err++;   // repeat of the value already reported
      bad_val = s.data; bad_valid = 1;
    end else bad_valid = 0;
  endfunction

  // Non-vacuity: a run that sampled the port but never checked a hold cycle proves nothing.
  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (n_samples > 0 && n_hold_checked == 0)
      `uvm_error("CHK-HOLD-VACUOUS", $sformatf("%0d output samples, no hold cycle checked", n_samples))
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("OUTCHK", $sformatf("samples=%0d hold_cycles_checked=%0d hold_err=%0d hold_seed_after_reset=%0d hold_err_repeat_cycles=%0d ref_from_prediction=%0d done_without_prediction=%0d xdone=%0d",
                                  n_samples, n_hold_checked, n_hold_err, n_hold_seed_rst, n_hold_seed_err, n_ref_pred, n_done_unpred, n_xdone), UVM_NONE)
  endfunction
endclass
