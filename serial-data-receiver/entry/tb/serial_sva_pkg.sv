// serial_sva_pkg.sv - bookkeeping shared by the SVA checkers and the UVM tests.
//
// Assertion action blocks call fail(): the failure still prints %Error through
// $error (the regression scripts grep for it), and it is also counted here, so the
// UVM test adds SVA failures to its own verdict (serial_base_test::report_phase).
// Cover properties call hit(): the per-cover hit counts are printed at the end of every
// run ("SVA-COVER <name> hits=<n>"), and a directed test can require named covers to be
// hit (serial_base_test::check_phase, CHK-COVER-REQ).
`timescale 1ns/1ps
`include "serial_study.svh"
package serial_sva_pkg;
  int unsigned fail_count = 0;
  int unsigned fail_by_name[string];
  int unsigned hit_by_name[string];
  // scoreboard-only rerun (scripts/mutate.sh): SVA failures are not reported or counted
  bit          sb_only = `SER_STUDY_ARG("SB_ONLY");
  // STOP-state decisions the DUT's own FSM took (sva/serial_fsm_probe.sv, white box), indexed by
  // {stop bit, odd parity}: 3 valid, 2 parity error, 1 stop error, 0 both. serial_scoreboard
  // compares them with the frame outcomes the input monitor reconstructed (CHK-SB-FRAMING).
  int unsigned fsm_stop_dec[4] = '{0, 0, 0, 0};
  bit          fsm_probe_bound = 1'b0;   // set by sva/serial_fsm_probe.sv when it is bound

  function automatic void fail(string name);
    fail_count++;
    if (fail_by_name.exists(name)) fail_by_name[name]++; else fail_by_name[name] = 1;
  endfunction

  function automatic void hit(string name);
    if (hit_by_name.exists(name)) hit_by_name[name]++; else hit_by_name[name] = 1;
  endfunction

  // Checker instances that elaborated (SER_SVA_BOUND in each checker module's initial block).
  // serial_base_test::check_phase requires exactly one of each expected checker (CHK-SVA-BOUND),
  // so a renamed or re-wrapped DUT whose binds silently match nothing fails the run.
  int unsigned bound_by_name[string];
  function automatic void bound(string name);
    if (bound_by_name.exists(name)) bound_by_name[name]++; else bound_by_name[name] = 1;
  endfunction

  function automatic int unsigned hits(string name);
    return hit_by_name.exists(name) ? hit_by_name[name] : 0;
  endfunction
endpackage

// The action-block macros (`SER_SVA_FAIL, `SER_SVA_HIT) live in sva/serial_sva_defs.svh.
