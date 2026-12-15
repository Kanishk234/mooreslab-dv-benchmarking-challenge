// serial_fsm_cov.sv - white-box FSM coverage bound into serial_dp (MAS §6, §16.1
// "FSM transitions are trackable for test coverage").
//
// cp_trans uses {previous state, current state}. Both are read at the same rising
// edge before the flops update, so the pair is one real transition; reset-caused
// transitions are excluded with reset_q (reset that caused the transition).
`include "serial_study.svh"
`timescale 1ns/1ps
module serial_fsm_cov (
  input logic       clk,
  input logic       reset,
  input logic       in,
  input logic [2:0] state,
  input logic       odd_parity,
  input logic       done
);
  // State codes by name from the shared header (the same constants the WB_* checkers use);
  // WB_ENC_CONTRACT in sva/serial_dp_wb_sva.sv checks every edge that they match serial_dp.sv.
  `include "serial_dp_state_enc.svh"
  logic [2:0] prev_state;
  logic       reset_q;
  logic [1:0] stop_dec_q;   // {in, odd_parity} sampled while the FSM was in STOP
  // Non-vacuity evidence: cg_fsm samples on every clock; n_samples counts the edges on
  // which its coverpoints were enabled (reset low), and final prints one FCOV line.
  int unsigned n_samples = 0, n_trans = 0, n_stop_dec = 0;
  // wait_run: edges spent in WAIT_STOP so far (cp_wait_dwell reads it on the WAIT_STOP -> IDLE
  // arc, where it equals the dwell of the visit that is ending).
  int unsigned wait_run = 0;
  int unsigned n_dwell[3] = '{0, 0, 0};
  int unsigned n_rst_in[6] = '{0, 0, 0, 0, 0, 0};
  int unsigned n_rst_done = 0;   // resets that arrived in a done cycle (cp_rst_done.with_done)
  bit amb04_idle = `SER_STUDY_ARG("AMB04_IDLE");
  // +SB_ONLY (scripts/mutate.sh scoreboard-only rerun): the white-box illegal bins are not
  // evaluated, so a mutant is judged by the black-box scoreboard alone.
  bit sb_only    = `SER_STUDY_ARG("SB_ONLY");
  // This module only samples covergroups and prints its FCOV lines; it writes no checker
  // state (the CHK-SB-FRAMING counts come from sva/serial_fsm_probe.sv) and has no package
  // dependency.
  // wait_cause: the STOP decision {stop bit, odd parity} that sent the FSM into the current
  // WAIT_STOP visit, latched on the STOP -> WAIT_STOP arc (cp_wait_cause_dwell).
  logic [1:0] wait_cause = 2'b11;
  int unsigned n_cause_dwell[4][3];
  always @(posedge clk) begin
    wait_run   <= (reset || state != S_WAIT_STOP) ? 0 : wait_run + 1;
    if (!sb_only && !reset && !reset_q && prev_state == S_WAIT_STOP && state == S_IDLE)
      n_dwell[(wait_run >= 4) ? 2 : (wait_run >= 2) ? 1 : 0]++;
    if (!sb_only && reset && reset_q === 1'b0 && state <= S_WAIT_STOP) n_rst_in[state]++;
    if (!sb_only && reset && reset_q === 1'b0 && done === 1'b1) n_rst_done++;
    prev_state <= state;
    reset_q    <= reset;
    stop_dec_q <= {in, odd_parity};
    // The FCOV counters follow the same +SB_ONLY gate as the coverpoints, so the FCOV line
    // reports what was really sampled (zero in a scoreboard-only rerun).
    if (!sb_only && !reset)                    n_samples++;
    if (!sb_only && !reset && !reset_q)        n_trans++;
    if (!sb_only && !reset && state == S_STOP)   n_stop_dec++;
    if (!reset && !reset_q && prev_state == S_STOP && state == S_WAIT_STOP) wait_cause <= stop_dec_q;
    if (!sb_only && !reset && !reset_q && prev_state == S_WAIT_STOP && state == S_IDLE)
      n_cause_dwell[wait_cause][(wait_run >= 4) ? 2 : (wait_run >= 2) ? 1 : 0]++;
  end

  covergroup cg_fsm @(posedge clk);
    option.per_instance = 1;
    // COV-FSM-STATE: every state visited
    cp_state: coverpoint state iff (!reset && !sb_only) {
      bins idle = {S_IDLE}; bins start = {S_START}; bins data = {S_DATA};
      bins parity = {S_PARITY}; bins stop = {S_STOP}; bins wait_stop = {S_WAIT_STOP};
      illegal_bins undefined = {6, 7};
    }
    // COV-FSM-TRANS: every arc of the MAS §6 diagram (plus self-loops);
    // any arc not in the diagram is illegal.
    cp_trans: coverpoint {prev_state, state} iff (!reset_q && !reset && !sb_only) {
      bins idle_idle   = {{S_IDLE, S_IDLE}};
      bins idle_start  = {{S_IDLE, S_START}};
      bins start_data  = {{S_START, S_DATA}};
      bins data_data   = {{S_DATA, S_DATA}};
      bins data_parity = {{S_DATA, S_PARITY}};
      bins parity_stop = {{S_PARITY, S_STOP}};
      bins stop_idle   = {{S_STOP, S_IDLE}};
      bins stop_wait   = {{S_STOP, S_WAIT_STOP}};
      bins wait_wait   = {{S_WAIT_STOP, S_WAIT_STOP}};
      bins wait_idle   = {{S_WAIT_STOP, S_IDLE}};
      illegal_bins skip_arcs = {{S_IDLE, S_DATA}, {S_IDLE, S_PARITY}, {S_IDLE, S_STOP}, {S_IDLE, S_WAIT_STOP},
                                {S_START, S_IDLE}, {S_START, S_START}, {S_START, S_PARITY}, {S_START, S_STOP}, {S_START, S_WAIT_STOP},
                                {S_DATA, S_IDLE}, {S_DATA, S_START}, {S_DATA, S_STOP}, {S_DATA, S_WAIT_STOP},
                                {S_PARITY, S_IDLE}, {S_PARITY, S_START}, {S_PARITY, S_DATA}, {S_PARITY, S_PARITY}, {S_PARITY, S_WAIT_STOP},
                                {S_STOP, S_START}, {S_STOP, S_DATA}, {S_STOP, S_PARITY}, {S_STOP, S_STOP},
                                {S_WAIT_STOP, S_START}, {S_WAIT_STOP, S_DATA}, {S_WAIT_STOP, S_PARITY}, {S_WAIT_STOP, S_STOP}};
    }
    // COV-FSM-STOPDEC: the four STOP-state decisions (stop bit x parity verdict)
    cp_stop_decision: coverpoint {in, odd_parity} iff (!sb_only && !reset && state == S_STOP) {
      bins valid      = {2'b11};
      bins parity_err = {2'b10};
      bins stop_err   = {2'b01};
      bins both_err   = {2'b00};
    }
    // COV-FSM-STOPARC: each STOP decision followed by the arc the FSM really took on the
    // next edge, {decision, next state}. MAS §6 (and AMB-04): only a valid byte returns to
    // IDLE; parity, stop and double errors go to WAIT_STOP. The opposite pairings are
    // illegal, so a parity error that skips WAIT_STOP (BUG-002) is a coverage error too.
    // Not sampled for a parity error with a good stop bit under +AMB04_IDLE (alternative
    // reading, scripts/amb_check.sh), where that arc legitimately returns to IDLE.
    cp_stop_arc: coverpoint {stop_dec_q, state} iff (!sb_only && !reset && !reset_q && prev_state == S_STOP &&
                                                     !(amb04_idle && stop_dec_q == 2'b10)) {
      bins valid_to_idle      = {{2'b11, S_IDLE}};
      bins parity_err_to_wait = {{2'b10, S_WAIT_STOP}};
      bins stop_err_to_wait   = {{2'b01, S_WAIT_STOP}};
      bins both_err_to_wait   = {{2'b00, S_WAIT_STOP}};
      illegal_bins valid_to_wait  = {{2'b11, S_WAIT_STOP}};
      illegal_bins error_to_idle  = {{2'b10, S_IDLE}, {2'b01, S_IDLE}, {2'b00, S_IDLE}};
    }
    // COV-FSM-WAITDWELL: how long WAIT_STOP lasted on its way back to IDLE (MAS §6, §8.3): one
    // edge (parity error with a good stop bit, or a line that is high again at once), a short
    // break of 2-3 edges, or a long break of 4 or more. Sampled on the wait -> idle arc only.
    cp_wait_dwell: coverpoint wait_run iff (!sb_only && !reset && !reset_q && prev_state == S_WAIT_STOP && state == S_IDLE) {
      bins one   = {1};
      bins short_break = {[2:3]};
      bins long_break  = {[4:$]};
      // a wait -> idle arc with a zero dwell is impossible (the arc itself takes one edge):
      // a counter bug surfaces here instead of falling into no bin
      illegal_bins zero = {0};
    }
    // COV-FSM-WAITCAUSE: the same dwell attributed to the STOP decision that started the visit
    // ({wait_cause, dwell class}, MAS §6, §8.3). A parity error with a good stop bit leaves at
    // once unless the next frame's start bit follows with no idle (gap 0, line low on entry);
    // a stop or double error waits for the line to rise, so each cause has its own dwell
    // classes. A valid decision never enters WAIT_STOP (cp_stop_arc valid_to_wait is illegal).
    cp_wait_cause_dwell: coverpoint {wait_cause, 2'((wait_run >= 4) ? 2 : (wait_run >= 2) ? 1 : 0)}
        iff (!sb_only && !reset && !reset_q && prev_state == S_WAIT_STOP && state == S_IDLE) {
      bins parity_err_one   = {4'b10_00};
      bins parity_err_short = {4'b10_01};
      bins parity_err_long  = {4'b10_10};
      bins stop_err_one     = {4'b01_00};
      bins stop_err_short   = {4'b01_01};
      bins stop_err_long    = {4'b01_10};
      bins both_err_one     = {4'b00_00};
      bins both_err_short   = {4'b00_01};
      bins both_err_long    = {4'b00_10};
      illegal_bins from_valid = {[4'b11_00:4'b11_11]};
    }
    // COV-FSM-RSTENTRY: the FSM state a reset arrives in (REQ-RST-02, MAS §10.2), read on the
    // first edge at which reset is sampled high, before the synchronous reset takes effect.
    // Every state of the diagram must be reset-able; reset in each one is checked by
    // WB_RST_IDLE / A_RST_DONE.
    cp_rst_entry: coverpoint state iff (!sb_only && reset && !reset_q) {
      bins idle = {S_IDLE}; bins start = {S_START}; bins data = {S_DATA};
      bins parity = {S_PARITY}; bins stop = {S_STOP}; bins wait_stop = {S_WAIT_STOP};
    }
    // COV-FSM-RSTDONE: whether that first reset edge fell in a done cycle (the cycle right after
    // a valid stop bit, DUT already back in IDLE). The byte is already delivered, so done must
    // still be seen exactly once (CHK-SB-MISSING / CHK-SB-UNEXPECTED) and the reset must clear
    // the FSM as usual (WB_RST_IDLE); TS-07 drives the with_done case (reset in the done cycle).
    cp_rst_done: coverpoint done iff (!sb_only && reset && !reset_q) {
      bins no_done   = {1'b0};
      bins with_done = {1'b1};
    }
  endgroup
  cg_fsm cg = new();

  final begin
    // Canonical record first (FCOV <instance> samples=<n> pct=<p>); extra counters follow pct=.
    $display("FCOV %m.cg_fsm samples=%0d pct=%0.1f trans_samples=%0d stop_decisions=%0d",
             n_samples, cg.get_inst_coverage(), n_trans, n_stop_dec);
    // Hit counts behind cp_wait_dwell and cp_rst_entry (Verilator 5.049 has no per-coverpoint
    // get_inst_coverage), so each bin's evidence is in the log: dwell one/short/long and the
    // reset-entry state IDLE..WAIT_STOP.
    $display("FCOV-HIST %m.cg_fsm wait_dwell one=%0d short=%0d long=%0d rst_entry idle=%0d start=%0d data=%0d parity=%0d stop=%0d wait_stop=%0d rst_in_done=%0d",
             n_dwell[0], n_dwell[1], n_dwell[2], n_rst_in[0], n_rst_in[1], n_rst_in[2], n_rst_in[3], n_rst_in[4], n_rst_in[5], n_rst_done);
    $display("FCOV-HIST %m.cg_fsm wait_cause_dwell parity_err=%0d/%0d/%0d stop_err=%0d/%0d/%0d both_err=%0d/%0d/%0d (one/short/long)",
             n_cause_dwell[2][0], n_cause_dwell[2][1], n_cause_dwell[2][2], n_cause_dwell[1][0], n_cause_dwell[1][1],
             n_cause_dwell[1][2], n_cause_dwell[0][0], n_cause_dwell[0][1], n_cause_dwell[0][2]);
  end
endmodule

bind serial_dp serial_fsm_cov u_fsm_cov (
  .clk        (clk),
  .reset      (reset),
  .in         (in),
  .state      (state),
  .odd_parity (odd_parity),
  .done       (done)
);
