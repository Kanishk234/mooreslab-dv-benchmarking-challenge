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
class serial_predictor extends uvm_subscriber #(serial_line_item);
  `uvm_component_utils(serial_predictor)

  uvm_analysis_port #(serial_out_item) exp_ap;

  typedef enum {P_IDLE, P_DATA, P_PARITY, P_STOP, P_WAIT_STOP} pstate_e;
  pstate_e     st = P_IDLE;
  // AMB-04 decision switch. Default (0): the MAS §6 diagram, the only normative statement
  // on this arc: a parity error with a good stop bit goes to WAIT_STOP. +AMB04_IDLE selects
  // the alternative reading (back to IDLE, as the shipped RTL does). It exists to show that
  // BUG-002 is exactly this one arc: scripts/amb_check.sh runs both readings.
  bit          amb04_idle = $test$plusargs("AMB04_IDLE");
  int          nbits;
  bit [7:0]    shreg;
  bit          ones_odd;
  int unsigned last_exp_cycle;
  bit          have_last;

  // statistics, printed in report_phase (PRED line)
  int unsigned n_frames_valid, n_parity_err, n_stop_err, n_resets, n_wait_exits;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    exp_ap = new("exp_ap", this);
  endfunction

  function void write(serial_line_item t);
    if (t.reset) begin
      // REQ-RST-01/02: sync reset returns to IDLE, an in-flight frame is discarded.
      if (st != P_IDLE) n_resets++;
      st = P_IDLE;
      have_last = 0;
      return;
    end
    case (st)
      P_IDLE: if (!t.in) begin          // start bit (REQ-FRM-01)
        st = P_DATA; nbits = 0; shreg = '0; ones_odd = 0;
      end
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
          e.cycle   = t.cycle + 1;      // done visible in the cycle after the stop bit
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
    endcase
  endfunction

  function void report_phase(uvm_phase phase);
    // A run with the alternative AMB-04 reading can never pass as sign-off: it is tagged here
    // (and printed again by the test next to its verdict line).
    if (amb04_idle)
      `uvm_warning("AMB04-ALT", "+AMB04_IDLE active: golden model follows the alternative AMB-04 reading (parity error with good stop -> IDLE). NOT a sign-off run; the spec-default verdict needs a run without +AMB04_IDLE.")
    `uvm_info("PRED", $sformatf("valid_bytes=%0d parity_errors=%0d stop_errors=%0d wait_stop_exits=%0d frames_cut_by_reset=%0d",
                                n_frames_valid, n_parity_err, n_stop_err, n_wait_exits, n_resets), UVM_NONE)
  endfunction
endclass
