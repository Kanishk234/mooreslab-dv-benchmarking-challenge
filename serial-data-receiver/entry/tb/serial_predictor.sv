// serial_predictor.sv - cycle-accurate reference model written from MAS-SERIAL-RX-001
//
// The model consumes one serial_line_item per rising edge and decides, purely from
// the specification, whether and when `done` must pulse and what `out_byte` must be.
// It never looks at DUT internals.
//
// Spec facts used (see testplan.md for the requirement IDs):
//   §2.1, §3.2  LSB-first; frame = start(0), D0..D7, parity, stop(1)        REQ-FRM-01..04
//   §4.4, §6.3  odd parity over D0..D7 + P                                  REQ-PAR-01
//   §5.4, §9.2  done one cycle; fixed latency of 10 cycles from the start    REQ-OUT-01/02, REQ-TIM-01
//               bit to done: start sampled at edge E, done registered at
//               edge E+10 (one edge after the stop bit), i.e. visible in the
//               cycle after the stop bit. Matches the §17 waveform.
//   §6 FSM      STOP: in==1 && odd_parity -> IDLE (done);
//               in==0 || !odd_parity -> WAIT_STOP (no done);
//               WAIT_STOP: stay until in==1, then IDLE                       REQ-ERR-01..04
//   §8.3, §13.3 bad parity or bad stop bit: byte discarded                  REQ-ERR-01/02
//   §10.2/10.3  active-high synchronous reset -> IDLE, nothing pending       REQ-RST-01..03
//
// Spec ambiguity resolved here (AMB-01 in testplan.md): the diagram's START state is
// "next clock" after in==0 is seen in IDLE, but §5.4/§9.2/§17 make every bit one
// cycle wide with done 10 cycles after the start bit. The model therefore treats the
// 8 samples immediately after the start-bit sample as D0..D7.
class serial_predictor extends uvm_subscriber #(serial_line_item) implements serial_reset_listener;
  `uvm_component_utils(serial_predictor)

  uvm_analysis_port #(serial_out_item) exp_ap;

  // P_UNKNOWN: an X/Z input was sampled after the first known reset. The DUT's state is then
  // undefined, so the model predicts nothing until the next reset sampled as 1.
  typedef enum {P_IDLE, P_START, P_DATA, P_PARITY, P_STOP, P_WAIT_STOP, P_UNKNOWN} pstate_e;
  pstate_e     st = P_IDLE;
  // AMB-04 decision switch. Default (0): the MAS §6 diagram, the only normative statement
  // on this arc: a parity error with a good stop bit goes to WAIT_STOP. +AMB04_IDLE selects
  // the alternative reading (back to IDLE, as the shipped RTL does). It exists to show that
  // BUG-002 is exactly this one arc: scripts/amb_check.sh runs both readings.
  bit          amb04_idle = `SER_STUDY_ARG("AMB04_IDLE");
  // +AMB04_ACK acknowledges that a +AMB04_IDLE run is an ambiguity study (scripts/amb_check.sh).
  // Without it, +AMB04_IDLE is a uvm_error, so a run on the alternative golden can never pass.
  bit          amb04_ack  = `SER_STUDY_ARG("AMB04_ACK");
  // AMB-01 decision switch. Default (0): the MAS I/O timing (§5.4, §9.2, §12.2, §17): a 1-clock
  // start bit, D0 in the next clock, done 10 clocks after the start-bit sample. +AMB01_START
  // selects the alternative reading of the §6 diagram: a START clock that follows the start-bit
  // sample and ignores `in` ("next clock"), so D0 is the sample after it and a frame needs a
  // 2-clock start bit (serial_driver drives one under the same switch). It exists to show that
  // BUG-001 is exactly this reading: scripts/amb_check.sh cases H and I. +AMB01_ACK plays the
  // role of +AMB04_ACK: without it the run fails (AMB01-ALT error).
  bit          amb01_start = `SER_STUDY_ARG("AMB01_START");
  bit          amb01_ack   = `SER_STUDY_ARG("AMB01_ACK");
  int          nbits;
  bit [7:0]    shreg;
  bit          ones_odd;
  int unsigned last_exp_cycle;
  bit          have_last;
  bit          seen_known_rst;   // a reset sampled as 1 (not X) has happened

  // Global reset_asserted event (serial_in_monitor, before that edge's line sample): the
  // model aborts the frame in flight from the event, like the scoreboard, timing checker and
  // output checker, so every reset consumer reacts to the same source. The in-band reset
  // field then holds the model in IDLE for the rest of the pulse.
  int unsigned n_rst_evt;           // events received
  int unsigned n_rst_inband;        // first edges of a known reset pulse seen in-band
  int unsigned last_evt_cycle = '1; // cycle of the last event
  bit          prev_rst_zero  = 1;  // previous sample had reset == 0

  // statistics, printed in report_phase (PRED line)
  int unsigned n_frames_valid, n_parity_err, n_stop_err, n_resets, n_wait_exits;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    exp_ap = new("exp_ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    serial_reset_evt_cb::attach(this);
  endfunction

  virtual function void on_reset_asserted(serial_line_item t);
    n_rst_evt++;
    last_evt_cycle = t.cycle;
    if (t.reset === 1'b1) abort_frame();   // an X reset is handled in write() (P_UNKNOWN)
  endfunction

  // REQ-RST-01/02: sync reset returns to IDLE, an in-flight frame is discarded.
  function void abort_frame();
    if (st != P_IDLE) n_resets++;
    st = P_IDLE;
    have_last = 0;
  endfunction

  function void write(serial_line_item t);
    // CHK-PRED-RSTEVT: the first edge of every reset pulse (reset !== 0 after a 0) must have
    // delivered the global event for this same cycle before its line sample arrives here.
    if (t.reset !== 1'b0 && prev_rst_zero) begin
      n_rst_inband++;
      if (last_evt_cycle != t.cycle)
        `uvm_error("CHK-PRED-RSTEVT", $sformatf("cycle %0d: reset pulse starts in-band but no reset_asserted event for this cycle (last event @%0d)",
                                                t.cycle, last_evt_cycle))
    end
    prev_rst_zero = (t.reset === 1'b0);
    // CHK-SB-XIN (REQ-RST-01, MAS §10): the model is only defined for 0/1 inputs. An X/Z
    // on reset, or on the line while reset is 0 (4-state simulators; Verilator is 2-state), is reported, and the
    // model enters P_UNKNOWN: whatever the DUT does with an unknown bit is undefined, so no
    // prediction is made (and none is built on that bit) until the next reset sampled as 1.
    // Reset-aware like the A_KNOWN_* assertions: before the first reset sampled as 1, X is
    // ordinary power-up (the SER_LATE_RST flow holds reset at X for 5 edges on purpose), so
    // it is not an error; the model still waits for the reset in P_UNKNOWN.
    // A reset sampled as 1 is a reset whatever the line does (MAS §10.2: synchronous, active-high,
    // FSM to IDLE), so it is handled before the unknown-input check: an X/Z line under a known
    // reset is not an error, and it never leaves the model in P_UNKNOWN on the last reset edge
    // (which would suppress every post-reset prediction). P_UNKNOWN stays for an X/Z reset, or an
    // X/Z line with reset known 0.
    if (t.reset === 1'b1) begin
      seen_known_rst = 1;
      abort_frame();                  // already done by the event on the first edge
      return;
    end
    if ($isunknown({t.reset, t.in})) begin
      if (seen_known_rst && st != P_UNKNOWN)
        `uvm_error("CHK-SB-XIN", $sformatf("cycle %0d: reset=%b in=%b, the spec model needs known inputs; no prediction until the next reset",
                                           t.cycle, t.reset, t.in))
      st = P_UNKNOWN;
      // The done-spacing reference restarts only when reset itself is unknown, exactly as in
      // the output monitor (seen_done = 0 on reset !== 0). An X on `in` with reset known-0
      // does not reset the DUT, so both sides keep counting from the same previous done.
      if (t.reset !== 1'b0) have_last = 0;
      return;
    end
    if (st == P_UNKNOWN) return;        // waiting for a known reset after an X/Z input
    case (st)
      P_IDLE: if (!t.in) begin          // start bit (REQ-FRM-01)
        st = amb01_start ? P_START : P_DATA; nbits = 0; shreg = '0; ones_odd = 0;
      end
      P_START: st = P_DATA;             // alternative AMB-01 reading only: START ignores `in`
      P_DATA: begin                     // D0..D7, LSB first (REQ-FRM-02)
        shreg[nbits] = t.in;
        ones_odd    ^= t.in;
        nbits++;
        if (nbits == 8) st = P_PARITY;
      end
      P_PARITY: begin                   // parity bit joins the odd-parity check (REQ-PAR-01)
        ones_odd ^= t.in;
        st = P_STOP;
      end
      P_STOP: begin                     // stop bit + parity verdict (REQ-ERR-01..03)
        if (t.in && ones_odd) begin
          serial_out_item e = serial_out_item::type_id::create("e");
          e.cycle   = t.cycle + `SER_DONE_AFTER_STOP;   // done visible in the cycle after the stop bit (sva/serial_spec_const.svh)
          e.data    = shreg;
          e.spacing = have_last ? e.cycle - last_exp_cycle : 0;
          last_exp_cycle = e.cycle; have_last = 1;
          n_frames_valid++;
          exp_ap.write(e);
          st = P_IDLE;
        end else begin
          if (!ones_odd) n_parity_err++;
          if (!t.in)     n_stop_err++;
          st = (amb04_idle && t.in) ? P_IDLE      // alternative AMB-04 reading only
                                    : P_WAIT_STOP; // MAS §6 diagram: invalid frame -> WAIT_STOP
        end
      end
      P_WAIT_STOP: if (t.in) begin st = P_IDLE; n_wait_exits++; end // re-sync on a high line (REQ-ERR-04)
      default: ;                        // P_UNKNOWN returned above
    endcase
  endfunction

  function void report_phase(uvm_phase phase);
    // A run with the alternative AMB-04 reading can never pass as sign-off: it is tagged here
    // (and printed again by the test next to its verdict line).
    if (amb04_idle && !amb04_ack)
      `uvm_error("AMB04-ALT", "+AMB04_IDLE active without +AMB04_ACK: golden model follows the alternative AMB-04 reading (parity error with good stop -> IDLE). This run cannot pass; the spec-default verdict needs a run without +AMB04_IDLE.")
    else if (amb04_idle)
      `uvm_warning("AMB04-ALT", "+AMB04_IDLE +AMB04_ACK: ambiguity study on the alternative AMB-04 reading (parity error with good stop -> IDLE). NOT a sign-off run.")
    if (amb01_start && !amb01_ack)
      `uvm_error("AMB01-ALT", "+AMB01_START active without +AMB01_ACK: golden model follows the alternative AMB-01 reading (a START clock that ignores the line, 2-clock start bits). This run cannot pass; the spec-default verdict needs a run without +AMB01_START.")
    else if (amb01_start)
      `uvm_warning("AMB01-ALT", "+AMB01_START +AMB01_ACK: ambiguity study on the alternative AMB-01 reading (START clock ignores the line, 2-clock start bits). NOT a sign-off run.")
    if (n_rst_evt != n_rst_inband)
      `uvm_error("CHK-PRED-RSTEVT", $sformatf("global reset_asserted events=%0d but in-band reset pulses=%0d", n_rst_evt, n_rst_inband))
    `uvm_info("PRED", $sformatf("valid_bytes=%0d parity_errors=%0d stop_errors=%0d wait_stop_exits=%0d frames_cut_by_reset=%0d reset_events=%0d",
                                n_frames_valid, n_parity_err, n_stop_err, n_wait_exits, n_resets, n_rst_evt), UVM_NONE)
  endfunction
endclass
