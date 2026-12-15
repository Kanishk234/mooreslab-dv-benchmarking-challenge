// serial_cov_common.svh - shared part of the transaction-level functional coverage model
//
// The model is one file per coverage component; each file holds one covergroup and the
// subscriber component that decides exactly when it samples (the covergroups take their values
// through sample() arguments):
//   cov/serial_frame_cov.sv  : serial_frame_cg  + serial_frame_cov  every frame completed on the
//                              line (input monitor frame_ap, aborted == 0)
//   cov/serial_reset_cov.sv  : serial_reset_cg  + serial_reset_cov  every reset pulse an edge
//                              sampled, at release, with the frame position it interrupted and
//                              its width (frame_ap, aborted == 1)
//   cov/serial_glitch_cov.sv : serial_glitch_cg + serial_glitch_cov every sub-cycle reset pulse no
//                              edge sampled (glitch_ap; serial_if latches it in rst_hi_seen)
//   cov/serial_out_cov.sv    : serial_out_cg    + serial_out_cov    every done pulse at the outputs
//                              (output monitor ap), classified by the frame before it
//   cov/serial_toggle_cov.sv : serial_toggle_cg + serial_toggle_cov every out_byte bit that rose or
//                              fell between two consecutive dones (output monitor ap)
//   cov/serial_rst_pin_cov.sv: serial_rst_pin_cg + serial_rst_pin_cov every reset pulse on the pin,
//                              at release, by how soon it followed the previous one (reset agent
//                              monitor ap)
//   cov/serial_fsm_cov.sv    : cg_fsm, the white-box FSM state/transition model bound into serial_dp
// Non-vacuity: each component has its own sample counter, and report_phase prints one
// "FCOV <name> samples=<n> pct=<p>" line per covergroup (the bound cg_fsm prints its own).
// COV-* IDs are referenced from testplan.md.
//
// Spec-derived exclusions. Two MAS rules make three value sets impossible, so each is an
// illegal_bins (a hit fails the run), never an ignore_bins:
//   (1) MAS §6: WAIT_STOP is left only on a sampled high line, and that high sample is idle line,
//       so a start bit after an error frame or a line break comes at least one idle bit later.
//       Gap class 0 after an error cannot occur: serial_frame_cg.cp_prev_gap
//       illegal_bins b2b_after_error = {10, 15, 20} (gap 0 after a parity error, a stop error,
//       both errors). Gap class 0 after a break cannot occur: serial_frame_cg.cp_break_gap
//       illegal_bins b2b_after_break = {0, 5, 10}.
//   (2) MAS §10.3: reset wins over a start bit sampled in the same cycle, so the frame never
//       begins and the reset is a reset in idle: serial_reset_cg.cp_where illegal_bins start_bit = {0}.
// The input monitor implements exactly these rules; if it ever classified a frame against them,
// the illegal bin would fail that run, and the monitor's verdicts are cross-checked against the
// DUT's own FSM every run (CHK-SB-FRAMING). cg_fsm (white box) does not depend on them.
//
// AMB-04 dependence of code 10 only. Under the MAS §6 diagram reading the entry adopts, a parity
// error with a good stop bit goes to WAIT_STOP, so code 10 is impossible. Under the +AMB04_IDLE
// study reading (scripts/amb_check.sh cases B/D only) it returns straight to IDLE and a frame CAN
// follow at gap 0, so in such a run cp_prev_gap is not sampled for code 10
// (serial_cov_amb04_idle below) and the illegal bin keeps guarding the adopted reading only.
bit serial_cov_amb04_idle = `SER_STUDY_ARG("AMB04_IDLE");

`uvm_analysis_imp_decl(_frame)
`uvm_analysis_imp_decl(_out)

// ---------------------------------------------------------------------------------------
// Coverage components. One subscriber per behaviour area, each with its own sampling event,
// sample counter, FCOV line and non-vacuity message:
//   serial_frame_cov : cg_frame  - completed frames (input monitor frame_ap, aborted == 0)
//   serial_reset_cov : cg_reset  - sampled reset pulses (frame_ap, aborted == 1)
//   serial_glitch_cov: cg_glitch - sub-cycle reset pulses no edge samples (glitch_ap, pin-observed)
//   serial_out_cov   : cg_out    - done pulses (output monitor ap), classified by the outcome of
//                      the frame before them (it follows frame_ap for that)
//   serial_toggle_cov: cg_toggle - out_byte bit rises/falls between consecutive dones (output monitor ap)
//   serial_rst_pin_cov: cg_rst_pin - reset pulses on the pin, recurrence (reset agent monitor ap)
// Each prints "FCOV <instance> samples=<n> pct=<p>" in report_phase; the instance name is the
// component's full name plus the group, kept by set_inst_name in new().
// +SB_ONLY (scripts/mutate.sh scoreboard-only rerun, study build only): nothing is sampled, so
// an illegal bin cannot end the run before the scoreboard has judged the mutant.
// ---------------------------------------------------------------------------------------

// Gap class used by the point-level codes of cg_frame.cp_prev_gap / cp_break_gap, same
// ranges as cg_frame.cp_gap: 0 back-to-back, 1 one, 2 short 2..4, 3 medium 5..15, 4 long 16+.
function automatic int unsigned serial_gap_class(int unsigned gap);
  return (gap == 0) ? 0 : (gap == 1) ? 1 : (gap <= 4) ? 2 : (gap <= 15) ? 3 : 4;
endfunction

// Point-level code for cg_out.cp_after_spacing: what preceded the done (enum value 0..4)
// times 4, plus the spacing class (0 first, 1 = 11, 2 = 12..15, 3 = 16+).
function automatic int unsigned serial_out_code(serial_outcome_e after, int unsigned spacing);
  int unsigned cls = (spacing == 0) ? 0 : (spacing == 11) ? 1 : (spacing <= 15) ? 2 : 3;
  return int'(after) * 4 + cls;
endfunction

// Point-level code for the 5 x 5 encoded crosses of cg_frame (cp_prev_gap, cp_break_gap,
// cp_rst_recovery): first factor (0..4) times 5, plus a gap class from serial_gap_class.
function automatic int unsigned serial_code5(int unsigned hi, int unsigned gap_cls);
  return hi * 5 + gap_cls;
endfunction

// One-time self-check of the code mapping above (called once from serial_frame_cov at
// end_of_elaboration): the gap-class boundaries, the cg_out codes named in
// its bins, and that every (factor, class) pair of serial_code5 maps to its own code. Returns
// the number of mismatches; fcov_union.py separately checks the declared goal-bin counts.
function automatic int unsigned serial_cov_code_selfcheck();
  int unsigned n = 0;
  bit seen[25];
  int unsigned gap_in[7]  = '{0, 1, 2, 4, 5, 15, 16};
  int unsigned gap_cls[7] = '{0, 1, 2, 2, 3, 3,  4};
  foreach (gap_in[i]) if (serial_gap_class(gap_in[i]) != gap_cls[i]) n++;
  if (serial_out_code(OUT_NONE, 0)        != 0)  n++;   // reset_first
  if (serial_out_code(OUT_VALID, 11)      != 5)  n++;   // valid_b2b
  if (serial_out_code(OUT_VALID, 12)      != 6)  n++;   // valid_near
  if (serial_out_code(OUT_VALID, 16)      != 7)  n++;   // valid_far
  if (serial_out_code(OUT_PARITY_ERR, 0)  != 8)  n++;   // perr_first
  if (serial_out_code(OUT_STOP_ERR, 16)   != 15) n++;   // serr_far
  if (serial_out_code(OUT_BOTH_ERR, 16)   != 19) n++;   // both_far
  for (int a = 0; a < 5; a++)
    for (int g = 0; g < 5; g++) begin
      int unsigned c = serial_code5(a, g);
      if (c >= 25 || seen[c]) n++;
      else seen[c] = 1'b1;
    end
  return n;
endfunction

// FCOV record that survives a fatal end of run. Every class-based coverage component prints its
// "FCOV <instance> samples=<n> pct=<p>" line from report_phase; a run that ends in UVM_FATAL
// never reaches report_phase. Each component therefore registers here, and the final block in
// tb/tb_top.sv calls serial_fcov_registry::flush(), which prints "FCOV-FINAL <the same line>"
// for every component whose report_phase did not run. A normal run prints nothing extra.
// (The bound cg_fsm already prints from a final block.)
interface class serial_fcov_src;
  pure virtual function string fcov_line();
endclass

class serial_fcov_registry;
  static serial_fcov_src srcs[$];
  static bit             shown[$];
  static function int add(serial_fcov_src s);
    srcs.push_back(s); shown.push_back(1'b0);
    return srcs.size() - 1;
  endfunction
  static function void printed(int idx);
    if (idx >= 0 && idx < shown.size()) shown[idx] = 1'b1;
  endfunction
  static function void flush();
    foreach (srcs[i]) if (!shown[i]) $display("FCOV-FINAL %s (report_phase did not run)", srcs[i].fcov_line());
  endfunction
endclass
