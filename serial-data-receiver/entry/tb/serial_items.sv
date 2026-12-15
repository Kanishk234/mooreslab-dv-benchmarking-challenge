// serial_items.sv - transaction types
//
//  serial_item       : stimulus (sequence -> driver). One unit of line activity.
//  serial_line_item  : one sampled clock of the input side (in monitor -> predictor/scoreboard).
//  serial_frame_obs  : one frame as framed on the line by the in monitor (-> coverage).
//  serial_out_item   : one done pulse observed at the outputs (out monitor -> scoreboard/coverage),
//                      or one predicted done pulse (predictor -> scoreboard).

typedef enum {SER_FRAME, SER_IDLE, SER_RESET, SER_RAW} serial_kind_e;

// Outcome classes of a framed byte (MAS §8.3, §13.3, §17)
typedef enum {OUT_NONE, OUT_VALID, OUT_PARITY_ERR, OUT_STOP_ERR, OUT_BOTH_ERR} serial_outcome_e;

// Frame bit index used for "where did reset hit" (REQ-RST-02):
//   -1 idle/hunt, 1..8 data D0..D7, 9 parity, 10 stop, 11 break/resync after bad stop
localparam int SER_BIT_IDLE   = -1;
localparam int SER_BIT_PARITY = 9;
localparam int SER_BIT_STOP   = 10;
localparam int SER_BIT_BREAK  = 11;   // WAIT_STOP after a bad stop bit (line break)
localparam int SER_BIT_WAIT_PE = 12;  // WAIT_STOP after a parity error with a good stop bit (AMB-04)

class serial_item extends uvm_sequence_item;
  rand serial_kind_e kind;

  // ---- SER_FRAME: start(0), D0..D7 (LSB first), odd parity bit, stop(1)  [MAS §2.1, §5.4]
  rand bit [7:0]    data;
  rand bit          parity_err;    // 1: drive the even (wrong) parity bit
  rand bit          stop_err;      // 1: drive stop bit = 0
  rand int unsigned break_cycles;  // extra low cycles held after a bad stop bit (line break)
  rand int unsigned idle_before;   // idle-high cycles before the start bit (0 = back-to-back)
  rand int          reset_at_bit;  // -1 none; 0..10: assert reset in place of frame bit N
  rand int unsigned reset_cycles;  // reset width for SER_RESET and mid-frame resets
  rand int          glitch_at_bit; // -1 none; 0..10: pulse reset high between two clock edges during frame bit N;
                                  // 11: the same pulse in the last idle-high cycle before the start bit (idle line);
                                  // 12: in the first cycle of the line break after a bad stop bit (WAIT_STOP, line low);
                                  // 13: in the idle-high cycle right after a parity-error frame's good stop bit
                                  //     (WAIT_STOP entered on a parity error, MAS §6, exit sample)
                                   // (never sampled at an edge: a synchronous reset must ignore it, MAS §5.2, §10.2)

  // ---- SER_IDLE / SER_RESET
  rand bit          line_level;    // SER_IDLE: level held (1 idle, 0 stuck-low); SER_RESET: `in` during reset
  rand bit          reset_toggle;  // SER_RESET: 1 = `in` toggles every cycle (from line_level) while reset is held
  rand int unsigned cycles;        // SER_IDLE / SER_RESET duration

  // ---- SER_RAW: arbitrary line pattern, raw_bits[0] driven first
  rand bit [63:0]   raw_bits;
  rand int unsigned raw_len;

  // Legal ranges only. Scenario weighting (gap classes, kind mix, mid-frame reset rate)
  // is chosen per sequence with randcase and pinned through inline constraints.
  constraint c_idle   { idle_before inside {[0:40]}; }
  constraint c_err    { parity_err dist {0 := 85, 1 := 15};
                        stop_err   dist {0 := 88, 1 := 12}; }
  constraint c_break  { if (!stop_err) break_cycles == 0; else break_cycles inside {[0:16]}; }
  constraint c_glitch { soft glitch_at_bit == -1; glitch_at_bit inside {[-1:13]};
                      glitch_at_bit == 11 -> idle_before >= 1;
                      glitch_at_bit == 12 -> (stop_err && break_cycles >= 1);
                      glitch_at_bit == 13 -> (parity_err && !stop_err); }
  constraint c_rst    { soft reset_at_bit == -1; reset_at_bit inside {[-1:10]};
                        reset_cycles inside {[1:4]}; }
  constraint c_len    { cycles inside {[1:64]}; raw_len inside {[1:64]}; }
  constraint c_rtog   { soft reset_toggle == 0; }

  `uvm_object_utils_begin(serial_item)
    `uvm_field_enum(serial_kind_e, kind, UVM_ALL_ON)
    `uvm_field_int(data,          UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(parity_err,    UVM_ALL_ON)
    `uvm_field_int(stop_err,      UVM_ALL_ON)
    `uvm_field_int(break_cycles,  UVM_ALL_ON | UVM_DEC)
    `uvm_field_int(idle_before,   UVM_ALL_ON | UVM_DEC)
    `uvm_field_int(reset_at_bit,  UVM_ALL_ON | UVM_DEC)
    `uvm_field_int(reset_cycles,  UVM_ALL_ON | UVM_DEC)
    `uvm_field_int(glitch_at_bit, UVM_ALL_ON | UVM_DEC)
    `uvm_field_int(line_level,    UVM_ALL_ON)
    `uvm_field_int(reset_toggle,  UVM_ALL_ON)
    `uvm_field_int(cycles,        UVM_ALL_ON | UVM_DEC)
    `uvm_field_int(raw_bits,      UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(raw_len,       UVM_ALL_ON | UVM_DEC)
  `uvm_object_utils_end

  function new(string name = "serial_item");
    super.new(name);
    reset_at_bit = -1;
    glitch_at_bit = -1;
    reset_cycles = 1;
    line_level   = 1;
    reset_toggle = 0;
  endfunction

  // Odd parity over D0..D7 + P (MAS §4.4, §6.3): P makes the total count of ones odd.
  function bit parity_bit();
    return (~^data) ^ parity_err;
  endfunction

  // Line value for frame bit index i (0 = start, 1..8 = D0..D7, 9 = parity, 10 = stop)
  function bit frame_bit(int i);
    if (i == 0)  return 1'b0;
    if (i <= 8)  return data[i-1];
    if (i == 9)  return parity_bit();
    return !stop_err;
  endfunction

  function string convert2string();
    case (kind)
      SER_FRAME: return $sformatf("FRAME data=%02h perr=%0b serr=%0b gap=%0d brk=%0d rst@%0d",
                                  data, parity_err, stop_err, idle_before, break_cycles, reset_at_bit);
      SER_IDLE:  return $sformatf("IDLE level=%0b cycles=%0d", line_level, cycles);
      SER_RESET: return $sformatf("RESET cycles=%0d in=%0b", cycles, line_level);
      default:   return $sformatf("RAW len=%0d bits=%016h", raw_len, raw_bits);
    endcase
  endfunction
endclass

// serial_rst_item: one sampled reset pulse on the pin, published by serial_rst_monitor at release.
class serial_rst_item extends uvm_object;
  int unsigned start_cycle;   // cycle counter at the first edge that sampled reset high
  int unsigned width;         // edges sampled with reset high
  bit          power_on;      // the first pulse of the run (power-on reset)
  bit          line_low;      // the line was low at some edge under reset
  bit          held_at_end;   // still high when the run ended (published by the monitor's extract_phase)
  `uvm_object_utils_begin(serial_rst_item)
    `uvm_field_int(start_cycle, UVM_ALL_ON | UVM_DEC)
    `uvm_field_int(width,       UVM_ALL_ON | UVM_DEC)
    `uvm_field_int(power_on,    UVM_ALL_ON)
    `uvm_field_int(line_low,    UVM_ALL_ON)
    `uvm_field_int(held_at_end, UVM_ALL_ON)
  `uvm_object_utils_end
  function new(string name = "serial_rst_item"); super.new(name); endfunction
  function string convert2string();
    return $sformatf("RESET %s at cycle %0d width=%0d%s%s", power_on ? "power-on" : "pulse", start_cycle, width,
                     line_low ? " (line low under reset)" : "", held_at_end ? " (still held at end of run)" : "");
  endfunction
endclass

class serial_line_item extends uvm_object;
  int unsigned cycle;
  // 4-state on purpose: an X/Z on the line or on reset reaches the predictor as such and is
  // reported there (CHK-SB-XIN) instead of being coerced to 0 by a 2-state field.
  logic        reset;
  logic        in;
  // A reset pulse rose and fell between the previous edge and this one (serial_if rst_hi_seen
  // with reset low at this edge): a sub-cycle glitch, observed on the pins.
  bit          rst_glitch;
  `uvm_object_utils(serial_line_item)
  function new(string name = "serial_line_item"); super.new(name); endfunction
endclass

class serial_frame_obs extends uvm_object;
  int unsigned     start_cycle;
  // 4-state: an X/Z sampled on the line is kept in the record (line_x is set), not coerced to
  // 0, so a frame built from illegal stimulus is visible as such (the coverage collector
  // skips it; the X checks are CHK-SB-XIN and serial_x_sva).
  logic [7:0]      data;
  logic            parity_bit;
  logic            stop_bit;
  bit              line_x;        // any data, parity or stop sample was X/Z
  bit              parity_ok;
  serial_outcome_e outcome;
  serial_outcome_e prev_outcome;  // outcome of the previous framed byte (OUT_NONE after reset)
  int unsigned     gap_before;    // idle-high samples between previous frame end and this start
  int unsigned     break_len;     // low samples after a bad stop bit
  bit              open_at_end;   // stop-error frame whose line break was still running when the run ended (break_len = seen so far)
  bit              aborted;       // reset hit this frame
  int              abort_bit;     // SER_BIT_* index where reset was seen
  bit              abort_in;      // line level while reset was seen
  int unsigned     rst_len;       // aborted records: number of consecutive samples with reset high
  int              prev_break;    // break_len of the previous frame if it ended with a bad stop bit, else -1
  int              prev_wait_low; // previous frame was a parity error: low samples WAIT_STOP spent (>0: a start bit was swallowed), else -1
  `uvm_object_utils(serial_frame_obs)
  function new(string name = "serial_frame_obs"); super.new(name); endfunction
endclass

// One sample of the output port per clock edge, from the output monitor to the scoreboard,
// which owns the out_byte hold rule (CHK-SB-HOLD). 4-state fields, so X/Z is kept.
class serial_obyte_item extends uvm_object;
  int unsigned cycle;
  logic [7:0]  data;     // out_byte sampled at this edge
  logic        done;     // done sampled at this edge
  logic        reset;    // reset sampled at this edge
  `uvm_object_utils(serial_obyte_item)
  function new(string name = "serial_obyte_item"); super.new(name); endfunction
endclass

class serial_out_item extends uvm_object;
  int unsigned cycle;    // monitor cycle at which done is (or must be) sampled high
  logic [7:0]  data;     // out_byte at that cycle (4-state: an X/Z is kept, not coerced to 0)
  int unsigned spacing;  // cycles since previous done (0 = first done since reset)
  `uvm_object_utils(serial_out_item)
  function new(string name = "serial_out_item"); super.new(name); endfunction
  function string convert2string();
    return $sformatf("done@%0d out_byte=%02h", cycle, data);
  endfunction
endclass

// Global reset event. serial_in_monitor triggers uvm_event_pool::get_global("reset_asserted")
// on the first edge of every reset pulse (reset sampled !== 0 after a sample with reset == 0,
// or the first sample of the run), with that edge's serial_line_item as the event data, and it
// does so before it writes the same sample to line_ap. Checkers that keep pending work
// (serial_scoreboard, serial_out_checker, serial_timing_checker) implement
// serial_reset_listener and attach a serial_reset_evt_cb in build_phase: the callback runs
// inside trigger(), in the monitor's process, so the flush happens on the same edge and before
// that edge's analysis writes, with no separate process to race against. The in-band field of
// every line sample stays the second path; each checker counts both and reports a mismatch as
// CHK-SB-RSTEVT. A larger environment can trigger the same named event from its own reset
// agent and the checkers need no change.
interface class serial_reset_listener;
  pure virtual function void on_reset_asserted(serial_line_item t);
endclass

class serial_reset_evt_cb extends uvm_event_callback #(uvm_object);
  serial_reset_listener target;
  function new(string name = "serial_reset_evt_cb"); super.new(name); endfunction
  virtual function void post_trigger(uvm_event #(uvm_object) e, uvm_object data);
    serial_line_item t;
    if (target != null && $cast(t, data)) target.on_reset_asserted(t);
  endfunction
  static function void attach(serial_reset_listener l);
    serial_reset_evt_cb cb = new("reset_evt_cb");
    cb.target = l;
    uvm_event_pool::get_global("reset_asserted").add_callback(cb);
  endfunction
endclass
