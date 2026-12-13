// serial_out_cov.sv - output coverage: serial_out_cg and the serial_out_cov subscriber
//   (COV-OUT-*; helpers in cov/serial_cov_common.svh)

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

// COV-OUT-*: every done pulse, by what preceded it and its spacing from the previous done.
class serial_out_cov extends uvm_component implements serial_fcov_src;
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
    fcov_idx = serial_fcov_registry::add(this);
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

  int fcov_idx = -1;   // serial_fcov_registry entry (FCOV-FINAL fallback)
  virtual function string fcov_line();
    return $sformatf("FCOV %s.cg_out samples=%0d pct=%0.1f", get_full_name(), n_outs, cg_out.get_inst_coverage());
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("FCOV", fcov_line(), UVM_NONE)
    serial_fcov_registry::printed(fcov_idx);
    if (n_outs == 0) `uvm_warning("FCOV-VACUOUS", "cg_out never sampled")
  endfunction
endclass
