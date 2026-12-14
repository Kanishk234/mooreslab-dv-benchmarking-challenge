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
//   CHK-SB-STABLE between reset release and the first predicted done (no value reference, AMB-05),
//                 out_byte does not change: it is compared with its own first out-of-reset value.
//                 That anchor is a stability reference only, never a value expectation: it is
//                 never used as the hold reference and is dropped at the next done or reset, so
//                 the DUT's value is never adopted as "correct" (REQ-OUT-04, MAS §7.1 latched).
//                 A_OUT_STABLE is the SVA counterpart; this check keeps the rule in the black-box
//                 checker too. One error per change.
//   CHK-SB-XDONE  done is 0 or 1 at every edge out of reset (REQ-OUT-03; fires only on a 4-state
//                 simulator, A_KNOWN_DONE is the SVA counterpart).
//   CHK-OC-ACCOUNT every prediction this checker received ends as exactly one of: became the
//                 hold reference at its done cycle / due on a reset edge / passed without a done at its cycle (the
//                 scoreboard reports that as CHK-SB-MISSING) / cancelled by reset / pending; so
//                 the checker is self-accounting when reused without the scoreboard.
//   CHK-SB-RSTEVT the global reset_asserted event and the in-band reset field agree.
//   CHK-SB-RSTVAL with +OUT_RST_VAL=<hex> only: the first out-of-reset out_byte equals that value,
//                 which then is the hold reference until the first predicted done. The MAS gives
//                 no reset value (AMB-05, query Q-04), so by default there is no value reference
//                 between reset and the first predicted done (see the reference rules below);
//                 once Q-04 is answered with a value, the regression scripts pass the plusarg
//                 and that window is checked by value too, with no code change.
//
// Reference rules (predictor-derived, never re-seeded from the DUT):
//   * a done cycle that the predictor predicted (a prediction for exactly that cycle) makes the
//     predicted byte the reference; out_byte may change in that cycle (its value is CHK-SB-DATA,
//     in the scoreboard);
//   * an unexpected done (no prediction for that cycle; the scoreboard reports it as
//     CHK-SB-UNEXPECTED) leaves the reference unchanged, so a byte the spec model never accepted
//     is never adopted as "held";
//   * after reset the reset value of out_byte is not specified (AMB-05), so no value reference
//     exists until the next predicted done: those cycles are not compared by value (counted as
//     unref_cycles_after_reset) and the DUT's value is never adopted as a value reference. That
//     the value does not change in the window is checked here (CHK-SB-STABLE, stability anchor
//     only) and by A_OUT_STABLE (sva/serial_out_sva.sv). With +OUT_RST_VAL the window is checked
//     by value against the given reset value instead.
// Reset: the global reset_asserted event (serial_reset_evt_cb) and, in-band, every sample with
// reset !== 0 drop predictions for later cycles (a synchronous reset cancels the frame in
// flight, REQ-RST-02; same rule as the scoreboard) and clear the reference. Predictions for cycle N arrive at the edge of cycle N-1, before the sample of N.
`uvm_analysis_imp_decl(_oc_exp)
`uvm_analysis_imp_decl(_oc_obyte)

class serial_out_checker extends uvm_component implements serial_reset_listener;
  `uvm_component_utils(serial_out_checker)
  uvm_analysis_imp_oc_exp   #(serial_out_item,   serial_out_checker) exp_imp;
  uvm_analysis_imp_oc_obyte #(serial_obyte_item, serial_out_checker) obyte_imp;

  serial_out_item exp_q[$];      // predictions not yet reached (cycle >= the current sample)
  logic [7:0]  hold_ref;
  bit          hold_valid;
  // Read-only view of the hold reference for coverage (cg_frame.cp_data_vs_held): the one owner
  // of the hold rule, its reset handling and the AMB-05 decision is this checker; coverage only
  // asks it which byte out_byte must hold right now. Returns 0 when there is no reference
  // (after a reset, before the first predicted done, unless +OUT_RST_VAL gives one).
  function bit hold_reference(output logic [7:0] v);
    v = hold_ref;
    return hold_valid;
  endfunction
  logic [7:0]  bad_val;          // wrong value already reported (one error per change)
  bit          bad_valid;
  logic [7:0]  stab_anchor;      // CHK-SB-STABLE: first out-of-reset out_byte (stability only)
  bit          stab_valid;
  int unsigned n_samples, n_hold_checked, n_hold_err, n_unref_rst, n_stab_checked, n_stab_err, n_hold_err_rep, n_xdone;
  int unsigned n_ref_pred;       // references taken from a predicted done
  int unsigned n_done_unpred;    // done cycles with no prediction (reference kept)
  int unsigned n_exp_in, n_exp_passed, n_exp_flushed, n_exp_rst_edge;   // CHK-OC-ACCOUNT
  int unsigned n_rst_evt, n_resets;                     // CHK-SB-RSTEVT
  bit          rst_val_set;                             // +OUT_RST_VAL=<hex> given (CHK-SB-RSTVAL)
  logic [7:0]  rst_val;
  int unsigned n_rst_val_chk, n_rst_val_err;
  bit          in_rst;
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
    serial_reset_evt_cb::attach(this);
    begin
      int unsigned v;
      if ($value$plusargs("OUT_RST_VAL=%h", v)) begin
        rst_val_set = 1; rst_val = v[7:0];
        `uvm_info("CHK-SB-RSTVAL", $sformatf("+OUT_RST_VAL: out_byte must be %02h after every reset (spec-predicted hold reference)", rst_val), UVM_NONE)
      end
    end
    if (amb05_dontcare && !amb05_ack)
      `uvm_error("AMB05-ALT", "+AMB05_DONTCARE active without +AMB05_ACK: CHK-SB-HOLD and A_OUT_STABLE are off (MAS §17-only reading of out_byte). This run cannot pass; the spec-default verdict needs a run without +AMB05_DONTCARE.")
    else if (amb05_dontcare)
      `uvm_warning("AMB05-ALT", "+AMB05_DONTCARE +AMB05_ACK: ambiguity study with the out_byte hold rule (REQ-OUT-04) off. NOT a sign-off run.")
  endfunction

  function void write_oc_exp(serial_out_item e);
    n_exp_in++;
    exp_q.push_back(e);
  endfunction

  function void flush_after(int unsigned rcycle);
    for (int i = exp_q.size() - 1; i >= 0; i--)
      if (exp_q[i].cycle > rcycle) begin exp_q.delete(i); n_exp_flushed++; end
  endfunction

  // Reset path 1 of 2: the global event, on the first edge of a reset pulse.
  virtual function void on_reset_asserted(serial_line_item t);
    n_rst_evt++;
    flush_after(t.cycle);
    hold_valid = 0; bad_valid = 0; stab_valid = 0;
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
    while (exp_q.size() && exp_q[0].cycle < s.cycle) begin void'(exp_q.pop_front()); n_exp_passed++; end
    predicted = exp_q.size() && exp_q[0].cycle == s.cycle;
    // Reset path 2 of 2 (in-band).
    if (s.reset !== 1'b0) begin
      // A done predicted for the reset edge itself was registered before the reset: its value
      // is the scoreboard's (CHK-SB-DATA); reset clears the hold reference, so it is not adopted.
      if (predicted) begin void'(exp_q.pop_front()); n_exp_rst_edge++; end
      if (!in_rst) n_resets++;
      in_rst = 1;
      flush_after(s.cycle);
      hold_valid = 0; bad_valid = 0; stab_valid = 0;
      return;
    end
    in_rst = 0;
    if (s.done === 1'b1) begin
      if (predicted) begin hold_ref = exp_q.pop_front().data; hold_valid = 1; n_ref_pred++; end
      else n_done_unpred++;
      bad_valid = 0; stab_valid = 0;
      return;
    end
    if (!hold_valid) begin
      // Out of reset, no predicted done yet: the reset value of out_byte (first sample only, if given).
      if (rst_val_set) begin
        n_rst_val_chk++;
        if (s.data !== rst_val) begin
          n_rst_val_err++;
          `uvm_error("CHK-SB-RSTVAL", $sformatf("cycle %0d: out_byte=%02h after reset, +OUT_RST_VAL requires %02h", s.cycle, s.data, rst_val))
        end
        hold_ref = rst_val;          // spec-predicted reference, never the DUT's value
        hold_valid = 1;
      end else begin
        n_unref_rst++;               // AMB-05: reset value unspecified, no value to compare with
        // CHK-SB-STABLE: whatever the value is, it must not change without done.
        if (!stab_valid) begin stab_anchor = s.data; stab_valid = 1; end
        else if (!amb05_dontcare) begin
          n_stab_checked++;
          if (s.data !== stab_anchor) begin
            n_stab_err++;
            `uvm_error("CHK-SB-STABLE", $sformatf("cycle %0d: out_byte changed %02h -> %02h after reset with no done (MAS §7.1: out_byte changes only when a stop bit is verified)",
                                                  s.cycle, stab_anchor, s.data))
            stab_anchor = s.data;    // one error per change
          end
        end
      end
      return;
    end
    n_hold_checked++;
    if (s.data !== hold_ref && !amb05_dontcare) begin
      if (!bad_valid || s.data !== bad_val) begin
        n_hold_err++;
        `uvm_error("CHK-SB-HOLD", $sformatf("cycle %0d: out_byte=%02h without done; it must hold %02h, the predictor's last accepted byte (MAS §7.1)",
                                            s.cycle, s.data, hold_ref))
      end else n_hold_err_rep++;   // repeat of the value already reported
      bad_val = s.data; bad_valid = 1;
    end else bad_valid = 0;
  endfunction

  // Non-vacuity: a run that sampled the port but never checked a hold cycle proves nothing.
  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (n_samples > 0 && n_hold_checked == 0)
      `uvm_error("CHK-HOLD-VACUOUS", $sformatf("%0d output samples, no hold cycle checked", n_samples))
    if (n_exp_in != n_ref_pred + n_exp_rst_edge + n_exp_passed + n_exp_flushed + exp_q.size())
      `uvm_error("CHK-OC-ACCOUNT", $sformatf("predictions=%0d but reference_taken=%0d due_on_reset_edge=%0d passed_without_done=%0d flushed=%0d pending=%0d",
                                             n_exp_in, n_ref_pred, n_exp_rst_edge, n_exp_passed, n_exp_flushed, exp_q.size()))
    if (rst_val_set && n_rst_val_chk == 0 && n_resets > 0)
      `uvm_error("CHK-SB-RSTVAL", "+OUT_RST_VAL given but no out-of-reset sample was checked")
    if (n_rst_evt != n_resets)
      `uvm_error("CHK-SB-RSTEVT", $sformatf("out checker: global reset_asserted events=%0d but in-band reset pulses=%0d", n_rst_evt, n_resets))
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("OUTCHK", $sformatf("samples=%0d hold_cycles_checked=%0d hold_err=%0d unref_cycles_after_reset=%0d stable_checked=%0d stable_err=%0d hold_err_repeat_cycles=%0d ref_from_prediction=%0d done_on_reset_edge=%0d done_without_prediction=%0d predictions_passed=%0d flushed_by_reset=%0d reset_events=%0d rst_val_checked=%0d rst_val_err=%0d xdone=%0d",
                                  n_samples, n_hold_checked, n_hold_err, n_unref_rst, n_stab_checked, n_stab_err, n_hold_err_rep, n_ref_pred, n_exp_rst_edge, n_done_unpred, n_exp_passed, n_exp_flushed, n_rst_evt, n_rst_val_chk, n_rst_val_err, n_xdone), UVM_NONE)
  endfunction
endclass
