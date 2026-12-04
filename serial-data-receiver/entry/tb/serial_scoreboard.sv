// serial_scoreboard.sv - exact-cycle comparison of predicted vs observed done pulses
//
// Checks (CHK-* IDs referenced from testplan.md):
//   CHK-SB-MATCH      done at the predicted cycle with the predicted out_byte
//   CHK-SB-DATA       out_byte mismatch at a predicted done           (REQ-FRM-02, REQ-OUT-01)
//   CHK-SB-UNEXPECTED done with no prediction for that cycle: corrupt byte accepted,
//                     duplicate/extended done, early done, done after reset   (REQ-ERR-*, REQ-OUT-02, REQ-RST-*)
//   CHK-SB-MISSING    predicted done never seen at its cycle: valid byte lost or late (REQ-OUT-01, REQ-TIM-01)
//   CHK-SB-DRAIN      predictions still pending at end of test                 (end-of-test accounting)
//   CHK-SB-NONVACUOUS at least cfg.min_matches bytes compared (test-specific)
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

  int unsigned n_match, n_data_err, n_unexpected, n_missing;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    exp_imp  = new("exp_imp", this);
    act_imp  = new("act_imp", this);
    tick_imp = new("tick_imp", this);
  endfunction

  function void write_exp(serial_out_item e);
    exp_q.push_back(e);
  endfunction

  // Every edge: anything predicted for an earlier cycle and still queued was missed.
  // (Predictions for cycle N are queued at cycle N-1, so by the tick of N+1 the
  //  done of cycle N has been reported regardless of analysis-write ordering.)
  function void write_tick(serial_line_item t);
    while (exp_q.size() && exp_q[0].cycle < t.cycle) begin
      serial_out_item e = exp_q.pop_front();
      n_missing++;
      `uvm_error("CHK-SB-MISSING", $sformatf("expected done@%0d out_byte=%02h, DUT did not assert done in that cycle",
                                             e.cycle, e.data))
    end
  endfunction

  function void write_act(serial_out_item a);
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
      if (e.data !== a.data) begin
        n_data_err++;
        `uvm_error("CHK-SB-DATA", $sformatf("done@%0d out_byte=%02h, expected %02h", a.cycle, a.data, e.data))
      end else begin
        n_match++;
        `uvm_info("CHK-SB-MATCH", a.convert2string(), UVM_HIGH)
      end
    end
  endfunction

  function void check_phase(uvm_phase phase);
    foreach (exp_q[i])
      `uvm_error("CHK-SB-DRAIN", $sformatf("end of test with predicted done@%0d out_byte=%02h never observed",
                                           exp_q[i].cycle, exp_q[i].data))
    if (n_match < cfg.min_matches)
      `uvm_error("CHK-SB-NONVACUOUS", $sformatf("only %0d bytes compared, test requires >= %0d",
                                                n_match, cfg.min_matches))
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SB", $sformatf("matched=%0d data_err=%0d unexpected=%0d missing=%0d pending=%0d",
                              n_match, n_data_err, n_unexpected, n_missing, exp_q.size()), UVM_NONE)
  endfunction
endclass
