// serial_coverage.sv - functional coverage model (transaction level)
//
// Sampling events:
//   cg_frame : every frame completed on the line   (in monitor frame_ap, aborted == 0)
//   cg_reset : every reset edge, with the frame position it interrupted (aborted == 1)
//   cg_out   : every done pulse observed at the outputs (out monitor)
// The covergroups take their values through sample() arguments, so the coverage
// subscriber below decides exactly when each group samples.
// The FSM state/transition model is white-box and lives in cov/serial_fsm_cov.sv.
// COV-* IDs are referenced from testplan.md.

// COV-FRM: what was put on the line
covergroup serial_frame_cg with function sample(bit [7:0] data, bit parity_bit,
                                                serial_outcome_e outcome, serial_outcome_e prev_outcome,
                                                int unsigned gap_before, int unsigned break_len);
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
    bins low_q     = {[8'h03:8'h3F]};
    bins mid_q     = {[8'h41:8'h7E]};
    bins high_q    = {[8'h81:8'hBF]};
    bins top_q     = {[8'hC0:8'hFC]};
  }
  // COV-FRM-ONES: number of ones in D0..D7 -> decides the required parity bit value
  cp_ones: coverpoint $countones(data) {
    bins even_cnt[] = {0, 2, 4, 6, 8};
    bins odd_cnt[]  = {1, 3, 5, 7};
  }
  cp_parity_bit: coverpoint parity_bit;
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
  // COV-X-PARITY: both parity-bit values reach both verdicts
  x_parity_value_vs_outcome: cross cp_parity_bit, cp_outcome;
  // COV-X-ONES: odd and even data weights, each with good and bad parity
  x_ones_vs_outcome: cross cp_ones, cp_outcome {
    ignore_bins stop_classes = binsof(cp_outcome.stop_err) || binsof(cp_outcome.both_err);
  }
  // COV-X-RECOVERY: every error class followed by a back-to-back / short-gap frame
  // (exercises STOP -> WAIT_STOP -> IDLE, and the RTL's STOP -> IDLE shortcut, BUG-002)
  x_prev_vs_gap: cross cp_prev, cp_gap {
    ignore_bins far = binsof(cp_gap.medium_gap) || binsof(cp_gap.long_gap);
  }
endgroup

// COV-RST: reset arriving in every phase of reception (MAS §10.2/10.3)
covergroup serial_reset_cg with function sample(int abort_bit, bit abort_in);
  option.per_instance = 1;
  cp_where: coverpoint abort_bit {
    bins idle        = {SER_BIT_IDLE};
    bins data_bit[]  = {[1:8]};
    bins parity_bit  = {SER_BIT_PARITY};
    bins stop_bit    = {SER_BIT_STOP};
    bins wait_stop   = {SER_BIT_BREAK};
    illegal_bins start_bit = {0};    // the monitor never reports bit 0 (reset in place of start = idle)
  }
  cp_line: coverpoint abort_in;
  x_where_line: cross cp_where, cp_line {
    ignore_bins wait_high = binsof(cp_where.wait_stop) && binsof(cp_line) intersect {1};
  }
endgroup

// COV-OUT: what the DUT produced
covergroup serial_out_cg with function sample(bit [7:0] data, int unsigned spacing);
  option.per_instance = 1;
  cp_out_byte: coverpoint data {
    bins zero = {8'h00}; bins all_ones = {8'hFF};
    bins alt[] = {8'h55, 8'hAA};
    bins others = default;
  }
  // COV-OUT-SPACING: done cadence; back-to-back frames give done every 11 cycles.
  // Anything closer than 11 cycles is impossible for a legal receiver (also asserted).
  cp_spacing: coverpoint spacing {
    bins first_after_reset = {0};
    bins back_to_back      = {11};
    bins near              = {[12:15]};
    bins far               = {[16:$]};
    illegal_bins too_close = {[1:10]};
  }
endgroup

`uvm_analysis_imp_decl(_frame)
`uvm_analysis_imp_decl(_out)

class serial_coverage extends uvm_component;
  `uvm_component_utils(serial_coverage)

  uvm_analysis_imp_frame #(serial_frame_obs, serial_coverage) frame_imp;
  uvm_analysis_imp_out   #(serial_out_item,  serial_coverage) out_imp;

  serial_frame_cg cg_frame;
  serial_reset_cg cg_reset;
  serial_out_cg   cg_out;
  int unsigned    n_frames, n_resets, n_outs;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    frame_imp = new("frame_imp", this);
    out_imp   = new("out_imp", this);
    cg_frame  = new();
    cg_reset  = new();
    cg_out    = new();
  endfunction

  function void write_frame(serial_frame_obs t);
    if (t.aborted) begin
      n_resets++;
      cg_reset.sample(t.abort_bit, t.abort_in);
    end else begin
      n_frames++;
      cg_frame.sample(t.data, t.parity_bit, t.outcome, t.prev_outcome, t.gap_before, t.break_len);
    end
  endfunction

  function void write_out(serial_out_item t);
    n_outs++;
    cg_out.sample(t.data, t.spacing);
  endfunction

  function void report_phase(uvm_phase phase);
    // Informational only: the coverage model, not this number, is the deliverable.
    `uvm_info("COV", $sformatf("frames=%0d resets=%0d dones=%0d | cg_frame=%0.1f%% cg_reset=%0.1f%% cg_out=%0.1f%%",
              n_frames, n_resets, n_outs, cg_frame.get_inst_coverage(),
              cg_reset.get_inst_coverage(), cg_out.get_inst_coverage()), UVM_NONE)
  endfunction
endclass
