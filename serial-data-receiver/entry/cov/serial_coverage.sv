// serial_coverage.sv - functional coverage model (transaction level)
//
// Sampling events:
//   cg_frame : every frame completed on the line   (in monitor frame_ap, aborted == 0)
//   cg_reset : every reset pulse, sampled when reset is released, with the frame position
//              it interrupted and its width in cycles (aborted == 1)
//   cg_out   : every done pulse observed at the outputs (out monitor)
// Non-vacuity: each group has its own sample counter, and report_phase prints one
// "FCOV <name> samples=<n> pct=<p>" line per covergroup (the bound cg_fsm prints its own).
// The covergroups take their values through sample() arguments, so the coverage
// components at the end of this file decide exactly when each group samples.
// The FSM state/transition model is white-box and lives in cov/serial_fsm_cov.sv.
// COV-* IDs are referenced from testplan.md.
//
// Spec-derived exclusions. Three value sets are impossible under the MAS line discipline, so they
// are illegal_bins (a hit fails the run) rather than ignore_bins:
//   (1) cp_prev_gap b2b_after_error / cp_break_gap b2b_after_break: MAS §6 leaves WAIT_STOP only
//       (code 10, gap 0 after a parity error, depends on AMB-04; it is not sampled under the
//       +AMB04_IDLE study reading, see serial_cov_amb04_idle)
//       on a sampled high line, and that high sample is idle line, so a start bit after any error
//       frame comes at least one idle bit later: gap class 0 after an error or a break cannot occur.
//   (2) cg_reset.cp_where start_bit: MAS §10.3, reset wins over a start bit in the same cycle, so
//       the frame never begins and the reset is a reset in idle.
// The input monitor implements exactly these two rules; if it ever classified a frame against
// them, the illegal bin would fail that run, and the monitor's verdicts are cross-checked against
// the DUT's own FSM every run (CHK-SB-FRAMING). cg_fsm (white-box) does not depend on them.
// cg_glitch takes the input monitor's glitch record: a sub-cycle reset pulse covers no clock
// edge, so serial_if latches it (rst_hi_seen) for the monitor to sample at the next edge.

// AMB-04 study reading (+AMB04_IDLE, scripts/amb_check.sh cases B/D only): a parity error with a
// good stop bit returns straight to IDLE, so a frame CAN follow it at gap 0 (code 10). The cell set
// of cp_prev_gap is defined for the MAS §6 diagram reading the entry adopts; under the study reading
// code 10 is not sampled, so the illegal bin keeps guarding the adopted reading only.
bit serial_cov_amb04_idle = `SER_STUDY_ARG("AMB04_IDLE");

// COV-FRM: what was put on the line
covergroup serial_frame_cg with function sample(bit [7:0] data, bit parity_bit,
                                                serial_outcome_e outcome, serial_outcome_e prev_outcome,
                                                int unsigned gap_before, int unsigned break_len,
                                                int prev_break, int prev_wait_low,
                                                int unsigned prev_gap_code, int unsigned break_gap_code);
  option.per_instance = 1;
  // COV-FRM-DATA: data corners for an LSB-first shift register (bit ordering, stuck bits)
  cp_data: coverpoint data {
    bins zero      = {8'h00};
    bins all_ones  = {8'hFF};
    bins alt_55    = {8'h55};
    bins alt_AA    = {8'hAA};
    bins lsb_only  = {8'h01};
    bins msb_only  = {8'h80};
    bins walk1[]   = {8'h02, 8'h04, 8'h08, 8'h10, 8'h20, 8'h40};
    bins walk0[]   = {8'hFE, 8'hFD, 8'hFB, 8'hF7, 8'hEF, 8'hDF, 8'hBF, 8'h7F};
    // value quarters: every region of the byte range is exercised, so a stuck high-order
    // bit cannot hide behind the named corners above. The ranges skip the named values,
    // so each byte value falls in exactly one bin of cp_data.
    bins low_q     = {8'h03, [8'h05:8'h07], [8'h09:8'h0F], [8'h11:8'h1F], [8'h21:8'h3F]};
    bins mid_q     = {[8'h41:8'h54], [8'h56:8'h7E]};
    bins high_q    = {[8'h81:8'hA9], [8'hAB:8'hBE]};
    bins top_q     = {[8'hC0:8'hDE], [8'hE0:8'hEE], [8'hF0:8'hF6], [8'hF8:8'hFA], 8'hFC};
  }
  // COV-FRM-DATAV: the bit-order corners on frames whose line verdict is valid. cp_data also
  // counts errored frames; this point counts only frames the input monitor classifies as
  // valid, which the spec FSM must accept (MAS §2.1 LSB first, §3.2). It is a stimulus-side
  // (predicted) verdict: it says the corner was offered as an acceptable frame, not that the
  // DUT emitted it. There is deliberately no result-value coverpoint on out_byte: whether
  // each emitted byte is right is checked by CHK-SB-DATA (every done, exact value and cycle),
  // not by coverage. The input framer follows the spec line discipline
  // (WAIT_STOP after every invalid frame), so a frame the spec FSM swallows is never framed.
  cp_data_valid: coverpoint data iff (outcome == OUT_VALID) {
    bins zero      = {8'h00};
    bins all_ones  = {8'hFF};
    bins alt_55    = {8'h55};
    bins alt_AA    = {8'hAA};
    bins lsb_only  = {8'h01};
    bins msb_only  = {8'h80};
    bins walk1[]   = {8'h02, 8'h04, 8'h08, 8'h10, 8'h20, 8'h40};
    bins walk0[]   = {8'hFE, 8'hFD, 8'hFB, 8'hF7, 8'hEF, 8'hDF, 8'hBF, 8'h7F};
    // value quarters on accepted frames (same ranges as cp_data): every region of the byte
    // range is offered as a valid frame, not only as an errored one
    bins low_q     = {8'h03, [8'h05:8'h07], [8'h09:8'h0F], [8'h11:8'h1F], [8'h21:8'h3F]};
    bins mid_q     = {[8'h41:8'h54], [8'h56:8'h7E]};
    bins high_q    = {[8'h81:8'hA9], [8'hAB:8'hBE]};
    bins top_q     = {[8'hC0:8'hDE], [8'hE0:8'hEE], [8'hF0:8'hF6], [8'hF8:8'hFA], 8'hFC};
  }
  // COV-FRM-ONES: number of ones in D0..D7 -> decides the required parity bit value
  // One explicit bin per count. (Verilator 5.049 merges an array bin over a value list,
  // bins x[] = {0, 2, ...}, into a single bin in this coverpoint, so the bins are written
  // out; scripts/fcov_union.py checks the merged count against cov/fcov_expected.txt.)
  cp_ones: coverpoint $countones(data) {
    bins ones_0 = {0}; bins ones_1 = {1}; bins ones_2 = {2};
    bins ones_3 = {3}; bins ones_4 = {4}; bins ones_5 = {5};
    bins ones_6 = {6}; bins ones_7 = {7}; bins ones_8 = {8};
  }
  // COV-FRM-PBIT: the parity bit itself at 0 and 1 (MAS §4.4); crossed with the verdict
  // below so both values are seen accepted and rejected
  cp_parity_bit: coverpoint parity_bit { bins p0 = {1'b0}; bins p1 = {1'b1}; }   // explicit named bins
  // COV-FRM-OUTCOME: every error class (MAS §8.3, §17)
  cp_outcome: coverpoint outcome {
    bins valid      = {OUT_VALID};
    bins parity_err = {OUT_PARITY_ERR};
    bins stop_err   = {OUT_STOP_ERR};
    bins both_err   = {OUT_BOTH_ERR};
    illegal_bins none = {OUT_NONE};   // a completed frame always has an outcome
  }
  // COV-FRM-GAP: idle time before the start bit (0 = back-to-back, MAS §12.1 throughput)
  cp_gap: coverpoint gap_before {
    bins back_to_back = {0};
    bins one          = {1};
    bins short_gap    = {[2:4]};
    bins medium_gap   = {[5:15]};
    bins long_gap     = {[16:$]};
  }
  // COV-FRM-PREV: what happened to the previous byte (recovery after errors / reset)
  cp_prev: coverpoint prev_outcome {
    bins after_reset      = {OUT_NONE};
    bins after_valid      = {OUT_VALID};
    bins after_parity_err = {OUT_PARITY_ERR};
    bins after_stop_err   = {OUT_STOP_ERR};
    bins after_both_err   = {OUT_BOTH_ERR};
  }
  // COV-FRM-BREAK: line held low after a bad stop bit (WAIT_STOP dwell)
  cp_break: coverpoint break_len iff (outcome == OUT_STOP_ERR || outcome == OUT_BOTH_ERR) {
    bins none   = {0};
    bins short_ = {[1:3]};
    bins long_  = {[4:$]};
  }
  // COV-X-PREV-OUT: previous frame's outcome against this frame's outcome, so chained
  // error frames (parity error after parity error, stop error after a double error, ...)
  // are distinct cells from an error after a valid byte or after reset. All 20 cells are
  // reachable: each frame's parity and stop bits are chosen independently of the last one.
  x_prev_vs_outcome: cross cp_prev, cp_outcome;
  // COV-X-PARITY: both parity-bit values reach both verdicts
  x_parity_value_vs_outcome: cross cp_parity_bit, cp_outcome;
  // COV-X-OUT-GAP: the frame's own verdict against the idle time before its start bit, so an
  // error frame arriving back-to-back (gap 0, MAS §12.1) is a distinct cell from one after idle.
  // All 20 cells are reachable: gap 0 needs only a valid previous frame, and the current frame's
  // parity and stop bits are chosen independently of the gap.
  x_outcome_vs_gap: cross cp_outcome, cp_gap;
  // COV-X-ONES: every data weight (0..8 ones) with every outcome. Each cell is reachable:
  // the parity bit and the stop bit are chosen independently of the data, so a stop error
  // (good parity) and a double error (bad parity) exist for every weight.
  x_ones_vs_outcome: cross cp_ones, cp_outcome;
  // COV-FRM-PREVBRK: length of the line break that ended the previous (bad-stop) frame
  cp_prev_break: coverpoint prev_break iff (prev_break >= 0) {
    bins none   = {0};
    bins short_ = {[1:3]};
    bins long_  = {[4:$]};
  }
  // COV-FRM-PEWAIT (AMB-04): after a parity error with a good stop bit the spec FSM is in
  // WAIT_STOP for one sample. Either the line is high there (idle bit: immediate exit) or a
  // start bit follows with no idle bit and is swallowed (WAIT_STOP stays until the first
  // high sample inside that frame). Both arcs of the AMB-04 decision, seen on the line.
  cp_pe_wait: coverpoint prev_wait_low iff (prev_outcome == OUT_PARITY_ERR) {
    bins exit_at_once = {0};
    bins swallowed    = {[1:$]};
  }
  // COV-X-RECOVERY: every error class followed by every reachable recovery gap
  // (STOP -> WAIT_STOP -> IDLE), as one point-level coverpoint on code = prev * 5 + gap class
  // (prev: 0 reset, 1 valid, 2 parity err, 3 stop err, 4 both; gap class: 0 back-to-back,
  // 1 one, 2 short 2..4, 3 medium 5..15, 4 long 16+; see gap_code() in serial_coverage).
  // Every invalid frame passes through WAIT_STOP, which is left only on a high sample that
  // is idle line (MAS §6), so a framed byte never follows an error class at gap 0: codes 10, 15, 20
  // are impossible under the spec and are illegal_bins (a DUT that accepts such a frame is caught
  // by the scoreboard, CHK-SB-UNEXPECTED; an input monitor that framed one fails here).
  // Point-level illegal_bins are honored by Verilator 5.049, so the local percentage counts only
  // the 22 reachable cells.
  cp_prev_gap: coverpoint prev_gap_code iff (!(serial_cov_amb04_idle && prev_gap_code == 10)) {
    bins after_reset[]  = {[0:4]};
    bins after_valid[]  = {[5:9]};
    bins after_perr[]   = {[11:14]};
    bins after_serr[]   = {[16:19]};
    bins after_both[]   = {[21:24]};
    illegal_bins b2b_after_error = {10, 15, 20};
  }
  // COV-X-BREAK-GAP: every break length after a bad stop bit followed by every reachable
  // recovery gap (WAIT_STOP dwell, then the first idle-high samples before the next start
  // bit), code = break class * 5 + gap class (break class: 0 none, 1 short 1..3, 2 long 4+).
  // Gap 0 after a break is impossible for the reason given for cp_prev_gap (12 reachable).
  cp_break_gap: coverpoint break_gap_code iff (prev_break >= 0) {
    bins none_[]   = {[1:4]};
    bins short_[]  = {[6:9]};
    bins long_[]   = {[11:14]};
    illegal_bins b2b_after_break = {0, 5, 10};
  }
endgroup

// COV-RST: reset arriving in every phase of reception (MAS §10.2/10.3)
covergroup serial_reset_cg with function sample(int abort_bit, bit abort_in, int unsigned rst_len);
  option.per_instance = 1;
  cp_where: coverpoint abort_bit {
    bins idle        = {SER_BIT_IDLE};
    bins d0 = {1}; bins d1 = {2}; bins d2 = {3}; bins d3 = {4};   // data bits written out, as the
    bins d4 = {5}; bins d5 = {6}; bins d6 = {7}; bins d7 = {8};   // 5.049 simulator merges data_bit[] = {[1:8]}
    bins parity_bit  = {SER_BIT_PARITY};
    bins stop_bit    = {SER_BIT_STOP};
    // WAIT_STOP entered two ways (MAS §6): a bad stop bit (line break, framer M_BREAK) or a
    // parity error with a good stop bit (framer M_WAIT_PE, AMB-04). Separate bins, so a reset
    // in each kind of WAIT_STOP dwell is shown on its own.
    bins wait_stop_break  = {SER_BIT_BREAK};
    bins wait_stop_parity = {SER_BIT_WAIT_PE};
    illegal_bins start_bit = {0};    // MAS §10.3: reset wins over a start bit in the same cycle, so the
                                     // frame never begins; a reset there is a reset in idle, never bit 0
  }
  // COV-RST-LINE: line level in the cycle the reset landed (MAS §10.3: reset wins over
  // a start bit, and over a high line in WAIT_STOP)
  cp_line: coverpoint abort_in { bins line_low = {1'b0}; bins line_high = {1'b1}; }   // explicit named bins
  // COV-RST-LEN: reset width (MAS §10.2 gives no minimum; one sampled edge is enough)
  cp_rst_len: coverpoint rst_len {
    bins one_cycle = {1};
    bins two_three = {[2:3]};
    bins long_rst  = {[4:$]};
  }
  // Every phase with both line levels. wait_stop_* x high is reachable: reset lands on the
  // first high sample of the WAIT_STOP dwell, after a bad stop bit or after a parity error
  // (TS-07 and TS-07b drive both directly).
  x_where_line: cross cp_where, cp_line;
  // COV-X-RST-LEN: every phase hit by short and long resets
  x_where_len: cross cp_where, cp_rst_len;
endgroup

// COV-OUT: what the DUT produced, sampled from the out monitor on each done (output path):
// each done classified by what preceded it and by its spacing from the previous done. There is
// no out_byte value coverpoint here: byte values are covered on the input side (cg_frame
// cp_data_valid) and compared by the scoreboard.
// after_spacing is a point-level code (after * 4 + spacing class, see serial_out_code() below), so
// the forbidden combinations are illegal_bins on a coverpoint: Verilator 5.049 ignores
// binsof() selections inside cross-level illegal_bins, which would leave them inert.
covergroup serial_out_cg with function sample(serial_outcome_e after, int unsigned spacing,
                                              int unsigned after_spacing,
                                              bit amb04_alt);
  option.per_instance = 1;
  // COV-OUT-AFTER: done for a frame that followed a reset, a valid byte or each error class
  cp_done_after: coverpoint after {
    bins after_reset      = {OUT_NONE};
    bins after_valid      = {OUT_VALID};
    bins after_parity_err = {OUT_PARITY_ERR};
    bins after_stop_err   = {OUT_STOP_ERR};
    bins after_both_err   = {OUT_BOTH_ERR};
  }
  // COV-OUT-SPACING: done cadence; back-to-back frames give done every 11 cycles.
  // Anything closer than 11 cycles is impossible for a legal receiver (also asserted). The 11 is
  // the §5.4 frame arithmetic: 1 start + 8 data + 1 parity + 1 stop = 11 bits at one bit per
  // clock (§5.4 / §12.1 say "10 cycles": AMB-02, W-02, spec erratum request ISSUE-002). Under
  // the literal 10-cycle reading the back_to_back bin would move to 10 and too_close to 1..9;
  // scripts/amb_check.sh case G shows no receiver of the §5.4 frame can do that.
  cp_spacing: coverpoint spacing {
    bins first_after_reset = {0};
    bins back_to_back      = {11};
    bins near              = {[12:15]};
    bins far               = {[16:$]};
    illegal_bins too_close = {[1:10]};
  }
  // COV-X-OUT: what preceded each done, against its cadence, as one point-level coverpoint
  // (code = after * 4 + spacing class; class 0 first after reset, 1 back-to-back 11,
  // 2 near 12..15, 3 far 16+). Ten combinations are reachable and are bins. The other ten
  // are illegal: a hit means a done the spec forbids, each for a stated reason:
  //   after_reset  : the out monitor restarts spacing at reset, so only spacing 0 exists;
  //   after_valid  : "first after reset" needs a valid frame that produced no done (a frame
  //                  framed as valid always produces a done on a spec-correct receiver);
  //   after error  : the error frame (>= 11 cycles) sits between the two dones, so the spacing
  //                  is >= 22: back-to-back (11) and 12..15 cannot occur.
  // Codes with too_close spacing (1..10) never get here: cp_spacing.too_close is illegal.
  // Not sampled under +AMB04_IDLE (ambiguity study, scripts/amb_check.sh): "after" comes from
  // the input framer, which follows the spec line discipline (WAIT_STOP after every invalid
  // frame), so under the alternative reading its classification of the frame before a done no
  // longer matches the DUT's. Same rule as cg_fsm.cp_stop_arc.
  cp_after_spacing: coverpoint after_spacing iff (!amb04_alt && (spacing == 0 || spacing >= 11)) {
    bins reset_first       = {0};                     // OUT_NONE (0)  x first
    bins valid_b2b         = {5};                     // OUT_VALID (1) x 11
    bins valid_near        = {6};                     //               x 12..15
    bins valid_far         = {7};                     //               x 16+
    bins perr_first        = {8};                     // OUT_PARITY_ERR (2) x first
    bins perr_far          = {11};                    //                    x 16+
    bins serr_first        = {12};                    // OUT_STOP_ERR (3)   x first
    bins serr_far          = {15};
    bins both_first        = {16};                    // OUT_BOTH_ERR (4)   x first
    bins both_far          = {19};
    illegal_bins reset_only_first    = {1, 2, 3};
    illegal_bins valid_never_first   = {4};
    illegal_bins error_frame_between = {9, 10, 13, 14, 17, 18};
  }
endgroup

`uvm_analysis_imp_decl(_frame)
`uvm_analysis_imp_decl(_out)
`uvm_analysis_imp_decl(_glitch)

// COV-RST-GLITCH: where in the frame a sub-cycle reset glitch landed (MAS §10.2: a pulse that
// covers no clock edge must not reset the receiver). One bin per frame bit, written out one by
// one (Verilator 5.049 can merge array bins). Sampled from the input monitor, which observes the
// pulse on the pins (serial_if rst_hi_seen), so it works the same in a passive agent.
covergroup serial_glitch_cg with function sample(int unsigned glitch_bit);
  option.per_instance = 1;
  cp_glitch_bit: coverpoint glitch_bit {
    bins start_bit = {0};
    bins d0 = {1}; bins d1 = {2}; bins d2 = {3}; bins d3 = {4};
    bins d4 = {5}; bins d5 = {6}; bins d6 = {7}; bins d7 = {8};
    bins parity = {9};
    bins stop   = {10};
    // 11: the pulse landed outside a frame (idle line, or the WAIT_STOP dwell); TS-07c drives
    // one in the idle cycle before a start bit. 12+ cannot occur.
    bins outside_frame = {11};
    illegal_bins bad_code = {[12:$]};
  }
endgroup

// ---------------------------------------------------------------------------------------
// Coverage components. One subscriber per behaviour area, each with its own sampling event,
// sample counter, FCOV line and non-vacuity message:
//   serial_frame_cov : cg_frame  - completed frames (input monitor frame_ap, aborted == 0)
//   serial_reset_cov : cg_reset, cg_glitch - reset pulses (frame_ap, aborted == 1) and
//                      sub-cycle reset glitches (glitch_ap)
//   serial_out_cov   : cg_out    - done pulses (output monitor ap), classified by the outcome of
//                      the frame before them (it follows frame_ap for that)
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

// COV-FRM-*: every completed frame, with its data, parity, outcome and what preceded it.
class serial_frame_cov extends uvm_component;
  `uvm_component_utils(serial_frame_cov)
  uvm_analysis_imp_frame #(serial_frame_obs, serial_frame_cov) frame_imp;
  serial_frame_cg cg_frame;
  int unsigned    n_frames, n_xline;
  int unsigned    n_by_outcome[5];   // indexed by serial_outcome_e (OUT_NONE..OUT_BOTH_ERR)
  bit sb_only = `SER_STUDY_ARG("SB_ONLY");

  function new(string name, uvm_component parent);
    super.new(name, parent);
    frame_imp = new("frame_imp", this);
    cg_frame  = new();
    cg_frame.set_inst_name({get_full_name(), ".cg_frame"});
  endfunction

  function void write_frame(serial_frame_obs t);
    if (sb_only || t.aborted) return;
    // A frame with an X/Z line sample is illegal stimulus: it is not a behaviour to cover (the
    // X checks report it), so it is not sampled. Never true on 2-state Verilator.
    if (t.line_x) begin n_xline++; return; end
    n_frames++;
    n_by_outcome[int'(t.outcome)]++;
    cg_frame.sample(t.data, t.parity_bit, t.outcome, t.prev_outcome, t.gap_before, t.break_len, t.prev_break, t.prev_wait_low,
                    int'(t.prev_outcome) * 5 + serial_gap_class(t.gap_before),
                    (t.prev_break <= 0 ? 0 : t.prev_break <= 3 ? 1 : 2) * 5 + serial_gap_class(t.gap_before));
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("FCOV", $sformatf("FCOV %s.cg_frame samples=%0d pct=%0.1f", get_full_name(), n_frames, cg_frame.get_inst_coverage()), UVM_NONE)
    if (n_frames == 0) `uvm_warning("FCOV-VACUOUS", "cg_frame never sampled")
    if (n_xline > 0) `uvm_info("FCOV", $sformatf("FCOV-XLINE %0d frames with an X/Z line sample not sampled", n_xline), UVM_NONE)
    // Measured stimulus mix: shows the error-class distribution the constraints really
    // produced on this simulator (class-level dist weights are solver dependent).
    `uvm_info("FCOV", $sformatf("FCOV-MIX frames=%0d valid=%0d parity_err=%0d stop_err=%0d both_err=%0d",
              n_frames, n_by_outcome[int'(OUT_VALID)], n_by_outcome[int'(OUT_PARITY_ERR)], n_by_outcome[int'(OUT_STOP_ERR)],
              n_by_outcome[int'(OUT_BOTH_ERR)]), UVM_NONE)
  endfunction
endclass

// COV-RST-*: every reset pulse (where in the frame, line level, width) and every sub-cycle
// reset glitch (COV-RST-GLITCH).
class serial_reset_cov extends uvm_component;
  `uvm_component_utils(serial_reset_cov)
  uvm_analysis_imp_frame  #(serial_frame_obs, serial_reset_cov) frame_imp;
  uvm_analysis_imp_glitch #(int unsigned,     serial_reset_cov) glitch_imp;
  serial_reset_cg  cg_reset;
  serial_glitch_cg cg_glitch;
  int unsigned     n_resets, n_glitches;
  bit sb_only = `SER_STUDY_ARG("SB_ONLY");

  function new(string name, uvm_component parent);
    super.new(name, parent);
    frame_imp  = new("frame_imp", this);
    glitch_imp = new("glitch_imp", this);
    cg_reset   = new();
    cg_glitch  = new();
    cg_reset.set_inst_name({get_full_name(), ".cg_reset"});
    cg_glitch.set_inst_name({get_full_name(), ".cg_glitch"});
  endfunction

  function void write_frame(serial_frame_obs t);
    if (sb_only || !t.aborted) return;
    n_resets++;
    cg_reset.sample(t.abort_bit, t.abort_in, t.rst_len);
  endfunction

  function void write_glitch(int unsigned glitch_bit);
    if (sb_only) return;
    n_glitches++;
    cg_glitch.sample(glitch_bit);
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("FCOV", $sformatf("FCOV %s.cg_reset samples=%0d pct=%0.1f", get_full_name(), n_resets, cg_reset.get_inst_coverage()), UVM_NONE)
    `uvm_info("FCOV", $sformatf("FCOV %s.cg_glitch samples=%0d pct=%0.1f", get_full_name(), n_glitches, cg_glitch.get_inst_coverage()), UVM_NONE)
    if (n_resets == 0) `uvm_info("FCOV-VACUOUS", "cg_reset never sampled (this test applies no mid-run reset)", UVM_NONE)
    if (n_glitches == 0) `uvm_info("FCOV-VACUOUS", "cg_glitch never sampled (this test drives no short low pulse on an idle line)", UVM_NONE)
  endfunction
endclass

// COV-OUT-*: every done pulse, by what preceded it and its spacing from the previous done.
class serial_out_cov extends uvm_component;
  `uvm_component_utils(serial_out_cov)
  uvm_analysis_imp_frame #(serial_frame_obs, serial_out_cov) frame_imp;   // outcome of the frame before each done
  uvm_analysis_imp_out   #(serial_out_item,  serial_out_cov) out_imp;
  serial_out_cg    cg_out;
  int unsigned     n_outs;
  serial_outcome_e last_prev = OUT_NONE;   // prev_outcome of the most recent completed frame
  bit sb_only   = `SER_STUDY_ARG("SB_ONLY");
  bit amb04_alt = `SER_STUDY_ARG("AMB04_IDLE");   // alternative AMB-04 reading (cp_after_spacing)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    frame_imp = new("frame_imp", this);
    out_imp   = new("out_imp", this);
    cg_out    = new();
    cg_out.set_inst_name({get_full_name(), ".cg_out"});
  endfunction

  // Tracks the outcome of the frame before the most recent one: a reset restarts it (OUT_NONE).
  function void write_frame(serial_frame_obs t);
    if (t.aborted) last_prev = OUT_NONE;
    else if (!t.line_x) last_prev = t.prev_outcome;
  endfunction

  function void write_out(serial_out_item t);
    if (sb_only) return;
    // The frame that produced this done was published by the input monitor at its stop
    // bit, one cycle before done, so last_prev is the outcome of the frame before it.
    n_outs++;
    cg_out.sample(last_prev, t.spacing, serial_out_code(last_prev, t.spacing), amb04_alt);
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("FCOV", $sformatf("FCOV %s.cg_out samples=%0d pct=%0.1f", get_full_name(), n_outs, cg_out.get_inst_coverage()), UVM_NONE)
    if (n_outs == 0) `uvm_warning("FCOV-VACUOUS", "cg_out never sampled")
  endfunction
endclass
