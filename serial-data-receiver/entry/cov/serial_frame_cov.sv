// serial_frame_cov.sv - frame coverage: serial_frame_cg and the serial_frame_cov subscriber
//   (COV-FRM-*; shared exclusions and helpers in cov/serial_cov_common.svh)

// COV-FRM: what was put on the line
covergroup serial_frame_cg with function sample(bit [7:0] data, bit parity_bit,
                                                serial_outcome_e outcome, serial_outcome_e prev_outcome,
                                                int unsigned gap_before, int unsigned break_len,
                                                int prev_break, int prev_wait_low,
                                                int unsigned prev_gap_code, int unsigned break_gap_code,
                                                int held_cmp, int rst_recovery_code);
  option.per_instance = 1;
  // COV-FRM-DATA: data corners for an LSB-first shift register (bit ordering, stuck bits) on
  // frames the line verdict rejects (parity and/or stop error). Split from cp_data_valid by
  // outcome, so the two points count disjoint frames: every corner offered on a frame that
  // must be discarded (REQ-ERR-01/02, no done, out_byte held) as well as on one that must be
  // accepted.
  cp_data: coverpoint data iff (outcome != OUT_VALID) {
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
  // COV-FRM-DATAV: the bit-order corners on frames whose line verdict is valid (cp_data counts
  // only the errored ones): frames the input monitor classifies as valid, which the spec FSM
  // must accept (MAS §2.1 LSB first, §3.2). It is a stimulus-side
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
  // (No parity-bit x outcome cross: the parity bit is fixed by the data weight and the parity
  // verdict, so every such cell is already implied by x_ones_vs_outcome below; cp_parity_bit
  // stays as a point so both parity-bit values are still required.)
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
  // 1 one, 2 short 2..4, 3 medium 5..15, 4 long 16+; see serial_gap_class() in cov/serial_cov_common.svh).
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
  // COV-FRM-HELD (MAS §8.3 discard, §7.1 hold): an errored frame's data against the byte
  // out_byte must keep holding, as the output checker's hold reference gives it (its byte of
  // the last predicted done; none after a reset until the next one, AMB-05). 'differs' is the case that makes the discard observable: a DUT that latched
  // the errored byte would change out_byte (CHK-SB-HOLD, A_OUT_STABLE). 'same' is the case
  // where it could not be seen, covered so the hold check is known to have been exercised on
  // both. held_cmp: -1 no hold reference (not sampled), 0 differs, 1 same. TS-03 hits
  // 'same' deterministically (bad 0x80 right after good 0x80, at v = 128).
  cp_data_vs_held: coverpoint held_cmp iff (outcome != OUT_VALID && held_cmp >= 0) {
    bins differs = {0};
    bins same    = {1};
  }
  // COV-X-RST-RECOVERY (MAS §10.3, REQ-RST-03): the phase a reset interrupted against the idle
  // gap before the first frame after that reset, so recovery is attributed to what was cut.
  // code = where class * 5 + gap class (where class: 0 idle, 1 data bits D0..D7, 2 parity or
  // stop bit, 3 WAIT_STOP (break or after a parity error); gap class as in cp_prev_gap). All 20
  // cells are reachable: reset returns the FSM to IDLE whatever it cut, and the next start bit
  // may follow the release at any gap, including at once (REQ-RST-03). -1: not the first frame
  // after a reset (not sampled).
  cp_rst_recovery: coverpoint rst_recovery_code iff (rst_recovery_code >= 0) {
    bins after_idle[]   = {[0:4]};
    bins after_data[]   = {[5:9]};
    bins after_pstop[]  = {[10:14]};
    bins after_wait[]   = {[15:19]};
  }
endgroup

// COV-FRM-*: every completed frame, with its data, parity, outcome and what preceded it.
class serial_frame_cov extends uvm_component implements serial_fcov_src;
  `uvm_component_utils(serial_frame_cov)
  uvm_analysis_imp_frame #(serial_frame_obs, serial_frame_cov) frame_imp;
  uvm_analysis_imp_out   #(serial_out_item,  serial_frame_cov) out_imp;   // dones seen on the port
  serial_frame_cg cg_frame;
  int unsigned    n_frames, n_xline, n_open_end;
  int unsigned    n_by_outcome[5];   // indexed by serial_outcome_e (OUT_NONE..OUT_BOTH_ERR)
  // cp_data_vs_held: the byte out_byte holds is the byte of the last done the output monitor
  // observed on the port since the last reset (no checker state, no prediction). A reset (an
  // aborted record on frame_imp) clears it; until the next done there is nothing to compare.
  logic [7:0]     last_done_byte;
  bit             last_done_valid = 1'b0;
  int unsigned    n_dones_seen;
  // cp_rst_recovery: where class of the last reset not yet followed by a frame (-1: none)
  int             pending_rst_class = -1;
  bit sb_only = `SER_STUDY_ARG("SB_ONLY");

  function new(string name, uvm_component parent);
    super.new(name, parent);
    fcov_idx = serial_fcov_registry::add(this);
    frame_imp = new("frame_imp", this);
    out_imp   = new("out_imp", this);
    cg_frame  = new();
    cg_frame.set_inst_name({get_full_name(), ".cg_frame"});
  endfunction

  static function int where_class(int abort_bit);
    if (abort_bit == SER_BIT_IDLE)                                  return 0;
    if (abort_bit >= 1 && abort_bit <= 8)                           return 1;
    if (abort_bit == SER_BIT_PARITY || abort_bit == SER_BIT_STOP)   return 2;
    return 3;   // SER_BIT_BREAK, SER_BIT_WAIT_PE
  endfunction

  // Each done observed on the port (output monitor ap): the byte out_byte now holds.
  function void write_out(serial_out_item t);
    if (sb_only) return;
    n_dones_seen++;
    last_done_byte  = t.data;
    last_done_valid = !$isunknown(t.data);
  endfunction

  function void write_frame(serial_frame_obs t);
    int held_cmp, rst_code;
    if (sb_only) return;
    if (t.aborted) begin   // a reset: remembered only for cp_rst_recovery
      pending_rst_class = where_class(t.abort_bit);
      last_done_valid   = 1'b0;
      return;
    end
    // A frame with an X/Z line sample is illegal stimulus: it is not a behaviour to cover (the
    // X checks report it), so it is not sampled. Never true on 2-state Verilator.
    if (t.line_x) begin n_xline++; return; end
    // A stop-error frame cut off by the end of the run: its break length is unknown, so it is
    // not sampled (cp_break would credit a truncated length); counted for the report only.
    if (t.open_at_end) begin n_open_end++; return; end
    n_frames++;
    n_by_outcome[int'(t.outcome)]++;
    held_cmp = last_done_valid ? int'(t.data === last_done_byte) : -1;
    rst_code = (pending_rst_class >= 0) ? serial_code5(pending_rst_class, serial_gap_class(t.gap_before)) : -1;
    pending_rst_class = -1;
    cg_frame.sample(t.data, t.parity_bit, t.outcome, t.prev_outcome, t.gap_before, t.break_len, t.prev_break, t.prev_wait_low,
                    serial_code5(int'(t.prev_outcome), serial_gap_class(t.gap_before)),
                    serial_code5(t.prev_break <= 0 ? 0 : t.prev_break <= 3 ? 1 : 2, serial_gap_class(t.gap_before)),
                    held_cmp, rst_code);
  endfunction

  int fcov_idx = -1;   // serial_fcov_registry entry (FCOV-FINAL fallback)
  virtual function string fcov_line();
    return $sformatf("FCOV %s.cg_frame samples=%0d pct=%0.1f", get_full_name(), n_frames, cg_frame.get_inst_coverage());
  endfunction

  // FCOV-CODE-SELFCHECK: the hand-computed point-level codes match their bins (once per run).
  function void end_of_elaboration_phase(uvm_phase phase);
    int unsigned bad = serial_cov_code_selfcheck();
    if (bad != 0) begin
      `uvm_error("FCOV-CODE-SELFCHECK", $sformatf("%0d coverage code mapping mismatches (cov/serial_cov_common.svh)", bad))
    end
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("FCOV", fcov_line(), UVM_NONE)
    serial_fcov_registry::printed(fcov_idx);
    if (n_frames == 0) `uvm_warning("FCOV-VACUOUS", "cg_frame never sampled")
    if (!sb_only && n_frames > 0 && n_dones_seen == 0) begin
      `uvm_warning("FCOV-HOLD-SRC", "no done reached out_imp: cg_frame.cp_data_vs_held had no held byte to compare (serial_env connects out_mon.ap)")
    end
    if (n_xline > 0) `uvm_info("FCOV", $sformatf("FCOV-XLINE %0d frames with an X/Z line sample not sampled", n_xline), UVM_NONE)
    // Measured stimulus mix: shows the error-class distribution the constraints really
    // produced on this simulator (class-level dist weights are solver dependent).
    `uvm_info("FCOV", $sformatf("FCOV-MIX frames=%0d valid=%0d parity_err=%0d stop_err=%0d both_err=%0d",
              n_frames, n_by_outcome[int'(OUT_VALID)], n_by_outcome[int'(OUT_PARITY_ERR)], n_by_outcome[int'(OUT_STOP_ERR)],
              n_by_outcome[int'(OUT_BOTH_ERR)]), UVM_NONE)
  endfunction
endclass
