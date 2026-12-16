// serial_in_monitor.sv - input-line monitor of serial_in_agent
//
// REQ trace: observes `in`/`reset` at every edge (line_ap feeds the predictor, the scoreboard's
// per-edge tick and the timing checker, REQ-* all), frames bytes from the pins (frame_ap: coverage,
// CHK-SB-FRAMING, CHK-TIM-LATENCY), reports sub-cycle reset glitches (glitch_ap) and triggers the
// global reset_asserted event. Built in active and passive agents alike.
//------------------------------------------------------------------------------
// Input monitor: publishes every sampled edge (line_ap) and frames bytes on the
// line for coverage (frame_ap). The framing here is purely observational; the
// predictor implements the spec FSM independently. The framer follows the MAS §6 line
// discipline so that coverage only counts frames a spec-correct receiver actually frames:
// after any invalid frame it waits for the line to go high (WAIT_STOP) before hunting for
// the next start bit. In particular, after a parity error with a good stop bit (AMB-04) a
// start bit that follows with no idle bit is swallowed exactly as the spec FSM swallows it,
// and the next framed byte is whatever the line holds after the first high sample.
//------------------------------------------------------------------------------
class serial_in_monitor extends uvm_monitor;
  `uvm_component_utils(serial_in_monitor)
  virtual serial_if vif;
  uvm_analysis_port #(serial_line_item) line_ap;
  uvm_analysis_port #(serial_frame_obs) frame_ap;

  typedef enum {M_HUNT, M_BITS, M_BREAK, M_WAIT_PE} mstate_e;   // M_WAIT_PE: WAIT_STOP after a parity error
  mstate_e         st = M_HUNT;
  int              idx;
  int unsigned     gap;
  serial_outcome_e prev_outcome = OUT_NONE;
  int              prev_break   = -1;
  int              prev_wait_low = -1;  // low samples spent in WAIT_STOP after a parity error (-1: n/a)
  int unsigned     wait_low;
  serial_frame_obs cur;
  serial_frame_obs rst_rec;        // reset record being built while reset stays high
  // Pin-observed sub-cycle reset glitches (serial_if rst_hi_seen), published with the frame bit
  // the line carried in that cycle (0 start .. 10 stop; 11 = outside a frame: idle, break or
  // WAIT_STOP). Feeds cg_glitch (COV-RST-GLITCH) in active and passive agents alike.
  uvm_analysis_port #(int unsigned) glitch_ap;
  int unsigned     n_glitch_obs;
  bit              in_rst;
  bit              rst_evt_hi;     // reset was high at the previous edge (reset_asserted edge detect)
  int unsigned     n_rst_evt;      // reset_asserted triggers
  // Same AMB-04 switch as the predictor (tb/serial_predictor.sv): the framer's WAIT_STOP entry
  // after a parity error follows the golden model that is in force.
  bit              amb04_idle = `SER_STUDY_ARG("AMB04_IDLE");
  // Same AMB-01 switch as the predictor: under +AMB01_START (study only) the framer skips the
  // START clock after the start-bit sample (idx 0), so D0 is the sample after it.
  bit              amb01_start = `SER_STUDY_ARG("AMB01_START");

  function new(string name, uvm_component parent);
    super.new(name, parent);
    line_ap  = new("line_ap", this);
    frame_ap = new("frame_ap", this);
    glitch_ap = new("glitch_ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual serial_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "serial_in_monitor: no virtual interface")
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      serial_line_item li;
      @(vif.mon_cb);
      li       = serial_line_item::type_id::create("li");
      li.cycle = vif.mon_cb.cycle;
      li.reset = vif.mon_cb.reset;
      li.in    = vif.mon_cb.in;
      li.rst_glitch = (vif.mon_cb.rst_hi_seen === 1'b1) && (vif.mon_cb.reset === 1'b0);
      // Global reset event first (see serial_reset_evt_cb): listeners flush on this edge
      // before any analysis write of the same sample. X/Z reset counts as reset, as everywhere.
      if (li.reset !== 1'b0 && !rst_evt_hi) begin
        n_rst_evt++;
        uvm_event_pool::get_global("reset_asserted").trigger(li);
      end
      rst_evt_hi = (li.reset !== 1'b0);
      line_ap.write(li);
      frame(li);
    end
  endtask

  function void frame(serial_line_item li);
    // An X/Z reset (4-state simulators) is treated as a reset: no frame is built on a cycle
    // whose reset state is unknown. The output monitor and the scoreboard apply the same rule;
    // the predictor (CHK-SB-XIN) reports it and predicts nothing until the next known reset.
    if (li.reset !== 1'b0) begin
      if (!in_rst) begin
        // First reset sample: record where reset hit (REQ-RST-02 coverage). A frame that
        // already completed with a bad stop bit and is only waiting out its line break is
        // a finished frame: publish it before the reset record so coverage keeps it.
        rst_rec = serial_frame_obs::type_id::create("rst_rec");
        rst_rec.aborted     = 1;
        rst_rec.abort_in    = li.in;
        // A reset sampled at the edge where the line first goes low is binned as idle: at that
        // edge the spec FSM (and the DUT) is still in IDLE, the start bit has not been taken,
        // so no frame was in flight (cov/serial_reset_cov.sv: illegal_bins start_bit).
        rst_rec.abort_bit   = (st == M_HUNT) ? SER_BIT_IDLE : (st == M_BREAK) ? SER_BIT_BREAK :
                              (st == M_WAIT_PE) ? SER_BIT_WAIT_PE : idx;
        rst_rec.start_cycle = li.cycle;
        rst_rec.rst_len     = 1;
        if (st == M_BREAK) publish();
        in_rst = 1;
      end else begin
        rst_rec.rst_len++;
      end
      st = M_HUNT; gap = 0; prev_outcome = OUT_NONE; prev_break = -1; prev_wait_low = -1;
      return;
    end
    if (in_rst) begin
      // Reset released: the record now carries the reset width (cg_reset cp_rst_len).
      frame_ap.write(rst_rec);
      in_rst = 0;
    end
    if (li.rst_glitch) begin
      // frame bit carried by the line in the glitch cycle, from the framer state before this
      // sample is consumed: HUNT with the line low is the start bit, BITS is bit idx
      n_glitch_obs++;
      // outside a frame: 11 = idle line (HUNT, line high), 12 = line break after a bad stop bit
      // (WAIT_STOP, M_BREAK), 13 = WAIT_STOP after a parity error with a good stop bit (M_WAIT_PE)
      glitch_ap.write((st == M_HUNT && !li.in) ? 0 : (st == M_BITS)    ? idx :
                      (st == M_BREAK)          ? 12 : (st == M_WAIT_PE) ? 13 : 11);
    end
    case (st)
      // Line tests use !== 1'b1 / === 1'b1, so an X or Z on the line (an illegal input, A_KNOWN_IN)
      // is never taken as idle-high: in a 4-state run it starts a frame or extends a break.
      M_HUNT: begin
        if (li.in !== 1'b1) begin
          cur = serial_frame_obs::type_id::create("cur");
          cur.start_cycle  = li.cycle;
          cur.gap_before   = gap;
          cur.prev_outcome = prev_outcome;
          cur.prev_break   = prev_break;
          cur.prev_wait_low = prev_wait_low;
          idx = amb01_start ? 0 : 1;
          st  = M_BITS;
        end else gap++;
      end
      M_BITS: begin
        if (idx == 0)                 ;   // +AMB01_START only: the START clock carries no frame bit
        else if (idx <= 8)            cur.data[idx-1] = li.in;
        else if (idx == SER_BIT_PARITY) cur.parity_bit = li.in;
        else begin
          cur.stop_bit  = li.in;
          cur.line_x    = $isunknown({cur.data, cur.parity_bit, li.in});
          cur.parity_ok = ^{cur.data, cur.parity_bit};
          cur.outcome   = cur.parity_ok ? (li.in ? OUT_VALID : OUT_STOP_ERR)
                                        : (li.in ? OUT_PARITY_ERR : OUT_BOTH_ERR);
          if (li.in) begin
            publish();
            // MAS §6: STOP -> WAIT_STOP on odd_parity == 0. Under the alternative AMB-04 reading
            // (+AMB04_IDLE, ambiguity study only) the spec FSM goes straight to IDLE, and the
            // framer follows the same reading as the predictor.
            if (cur.outcome == OUT_PARITY_ERR && !amb04_idle) begin
              st = M_WAIT_PE; wait_low = 0;
            end
          end else begin
            cur.break_len = 0;
            st = M_BREAK;
          end
        end
        idx++;
      end
      M_BREAK: begin
        if (li.in !== 1'b1) cur.break_len++;
        else begin publish(); gap = 1; end
      end
      M_WAIT_PE: begin
        // WAIT_STOP after a parity error: leave on the first high sample (it counts as idle)
        if (li.in !== 1'b1) wait_low++;
        else begin st = M_HUNT; gap = 1; prev_wait_low = int'(wait_low); end
      end
    endcase
  endfunction

  // A reset still held when the run ends never reaches the release branch of frame(); publish
  // its record here so cg_reset counts it (rst_len is the width seen so far). Likewise a
  // stop-error frame whose line break has not ended: its verdict was final at the stop bit (the
  // DUT FSM already took that STOP decision), so it is published, flagged open_at_end, and
  // CHK-SB-FRAMING sees the same frame count as the DUT. Its break_len is only the part seen.
  function void extract_phase(uvm_phase phase);
    super.extract_phase(phase);
    if (st == M_BREAK && !in_rst) begin
      cur.open_at_end = 1'b1;
      publish();
    end
    if (in_rst && rst_rec != null) begin
      frame_ap.write(rst_rec);
      in_rst = 0;
    end
  endfunction

  function void publish();
    frame_ap.write(cur);
    prev_outcome = cur.outcome;
    prev_break   = (cur.outcome == OUT_STOP_ERR || cur.outcome == OUT_BOTH_ERR) ? int'(cur.break_len) : -1;
    prev_wait_low = -1;
    gap = 0;
    st  = M_HUNT;
  endfunction
endclass
