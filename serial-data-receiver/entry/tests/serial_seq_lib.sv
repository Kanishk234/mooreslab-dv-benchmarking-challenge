// serial_seq_lib.sv - stimulus sequences. Each sequence names the test-plan rows it drives.
//
// Contract for sequence authors (enforced by the driver, tb/serial_in_agent.sv):
//   - generate items in zero simulation time: no delays in body() between items. A frame with
//     idle_before == 0 (gap 0) is then driven on the cycle right after the previous item; if the
//     driver had to insert an idle cycle first, the gap-0 scenario did not happen and the run
//     fails with DRV-GAP0.
//   - end body() with drain() (16 idle bit-times), so every predicted done is due before the
//     test ends; a prediction not yet due at the end is reported as CHK-SB-DRAIN-NOTDUE.

class serial_base_seq extends uvm_sequence #(serial_item);
  `uvm_object_utils(serial_base_seq)
  function new(string name = "serial_base_seq"); super.new(name); endfunction

  // --- directed helpers (fields set explicitly, no solver involvement)
  task send_frame(bit [7:0] d, int unsigned gap = 2, bit perr = 0, bit serr = 0,
                  int unsigned brk = 0, int rst_at = -1, int unsigned rst_len = 1, int glitch_at = -1);
    serial_item it = serial_item::type_id::create("frame");
    start_item(it);
    it.kind = SER_FRAME; it.data = d; it.idle_before = gap;
    it.parity_err = perr; it.stop_err = serr; it.break_cycles = brk;
    it.reset_at_bit = rst_at; it.reset_cycles = rst_len; it.glitch_at_bit = glitch_at;
    finish_item(it);
  endtask

  // --- directed frames with a randomized part (gap, and data when rnd_data = 1): the item's own
  // randomize() with inline constraints, so the random fields go through the solver and the
  // item's constraint blocks like every random sequence (no $urandom in the directed tests).
  // Everything the scenario needs is pinned: frame kind, error bits, break, no reset, no glitch.
  task send_frame_rnd(int unsigned gmin, int unsigned gmax, bit rnd_data = 1, bit [7:0] d = 8'h00,
                      bit perr = 0, bit serr = 0, int unsigned brk = 0);
    serial_item it = serial_item::type_id::create("frame");
    start_item(it);
    // The error bits are pinned by the scenario, so the item's random error-rate weights
    // (c_err dist) do not apply here; Verilator resolves a dist as a hard pick, which would
    // conflict with the pinned value.
    it.c_err.constraint_mode(0);
    if (!it.randomize() with { kind == SER_FRAME; idle_before inside {[gmin:gmax]};
                               (!rnd_data) -> (data == d);
                               parity_err == perr; stop_err == serr;
                               reset_at_bit == -1; glitch_at_bit == -1; })
      `uvm_fatal("RAND", $sformatf("send_frame_rnd: randomize failed (gap %0d..%0d, perr=%0d serr=%0d)", gmin, gmax, perr, serr))
    // The break length is the directed sweep variable (TS-04 runs 0..20, past the random
    // sequences' c_break range of 0..16), so it is set after the solver, not constrained.
    it.break_cycles = serr ? brk : 0;
    finish_item(it);
  endtask

  task send_idle(int unsigned n, bit level = 1);
    serial_item it = serial_item::type_id::create("idle");
    start_item(it);
    it.kind = SER_IDLE; it.cycles = n; it.line_level = level;
    finish_item(it);
  endtask

  task send_reset(int unsigned n = 2, bit in_level = 1, bit toggle = 0);
    serial_item it = serial_item::type_id::create("rst");
    start_item(it);
    it.kind = SER_RESET; it.cycles = n; it.line_level = in_level; it.reset_toggle = toggle;
    finish_item(it);
  endtask

  task send_raw(bit [63:0] bits, int unsigned len);
    serial_item it = serial_item::type_id::create("raw");
    start_item(it);
    it.kind = SER_RAW; it.raw_bits = bits; it.raw_len = len;
    finish_item(it);
  endtask

  // End-of-test drain: long enough for any in-flight frame to finish (11) plus done.
  task drain(); send_idle(16); endtask
endclass

// TS-01 smoke: the MAS §17 example scenarios - the two waveforms, then the stop bit error case
// (REQ-FRM-01..04, REQ-PAR-01, REQ-ERR-01, REQ-ERR-02, REQ-TIM-01)
class serial_smoke_seq extends serial_base_seq;
  `uvm_object_utils(serial_smoke_seq)
  function new(string name = "serial_smoke_seq"); super.new(name); endfunction
  task body();
    send_idle(3);
    send_frame(8'h4B, 2);              // §17 error-free, byte 1
    send_frame(8'h62, 4);              // §17 error-free, byte 2
    send_frame(8'h4B, 6);              // §17 second waveform: parity passes ...
    send_frame(8'h62, 4, 1);           // ... and fails for the second byte -> no done
    send_frame(8'hA5, 4, 0, 1);        // §17 "Stop Bit Error": stop bit 0 -> byte discarded, no done
    send_frame(8'h3C, 4);              // the line is high again: the next valid frame is received
    drain();
  endtask
endclass

// TS-02 every data value with correct parity, random small gaps (REQ-FRM-02, REQ-PAR-01, REQ-OUT-01)
class serial_all_data_seq extends serial_base_seq;
  `uvm_object_utils(serial_all_data_seq)
  function new(string name = "serial_all_data_seq"); super.new(name); endfunction
  task body();
    for (int v = 0; v < 256; v++) send_frame_rnd(0, 3, 0, v[7:0]);   // data pinned, gap 0..3 random
    drain();
  endtask
endclass

// TS-03 parity errors interleaved with good frames: every value once bad, once good (REQ-ERR-01, REQ-PAR-01)
class serial_parity_err_seq extends serial_base_seq;
  `uvm_object_utils(serial_parity_err_seq)
  function new(string name = "serial_parity_err_seq"); super.new(name); endfunction
  task body();
    for (int v = 0; v < 256; v++) begin
      send_frame_rnd(1, 3, 0, v[7:0], 1'b1);            // dropped
      send_frame_rnd(1, 3, 0, ~v[7:0]);                 // accepted
    end
    drain();
  endtask
endclass

// TS-04 stop-bit errors with line breaks of 0..20 cycles, then recovery (REQ-ERR-02, REQ-ERR-04)
class serial_stop_err_seq extends serial_base_seq;
  `uvm_object_utils(serial_stop_err_seq)
  function new(string name = "serial_stop_err_seq"); super.new(name); endfunction
  task body();
    for (int brk = 0; brk <= 20; brk++) begin
      send_frame_rnd(2, 2, 1, 8'h00, 1'b0, 1'b1, brk);       // bad stop, line held low
      send_frame_rnd(1, 3);                                  // must be received
      send_frame_rnd(2, 2, 1, 8'h00, 1'b1, 1'b1, brk % 4);   // parity AND stop bad
      send_frame_rnd(1, 3);
    end
    // stop error (stop bit sampled low), then with no idle gap 16 raw cycles that start high:
    // 1111 0000 1111 0000 (LSB first). The receiver leaves WAIT_STOP on the first 1 and frames
    // a start bit on the first 0, so it must reject a frame built from line noise.
    send_frame(8'hA5, 2, 0, 1, 0);
    send_raw(64'h0000_0000_0000_0F0F, 16);
    send_idle(2);
    send_frame(8'h3C, 1);
    drain();
  endtask
endclass

// TS-05 back-to-back frames, zero idle cycles (REQ-TIM-02 throughput, REQ-OUT-02)
class serial_b2b_seq extends serial_base_seq;
  `uvm_object_utils(serial_b2b_seq)
  function new(string name = "serial_b2b_seq"); super.new(name); endfunction
  task body();
    send_idle(2);
    send_frame(8'h00, 0); send_frame(8'hFF, 0); send_frame(8'h55, 0); send_frame(8'hAA, 0);
    repeat (60) send_frame_rnd(0, 0);              // random data, gap 0
    drain();
  endtask
endclass

// TS-06 each error class followed by a good frame at gap 0, 1 and 2: the
// STOP -> WAIT_STOP -> IDLE recovery path (REQ-ERR-03, REQ-ERR-04).
// Each pair (error frame, good frame) is preceded by 12 idle-high cycles. From any state
// the spec FSM reaches IDLE within 12 high samples (at most 10 to finish a mis-framed
// parse, then one to leave WAIT_STOP), so every error frame starts from IDLE and every
// pair is an independent case: mis-framing in one pair cannot leak into the next.
// Expected result, derived by hand from the MAS §6 FSM (13 bytes, the same on every seed,
// checked exactly by CHK-SB-GOLDEN as well as cycle by cycle against the predictor):
//   gap 0: after each error frame the FSM is in WAIT_STOP when the good frame's start bit
//          arrives, so 0x96, 0x69 and 0xC3 are lost. WAIT_STOP is left on the first 1 inside
//          the lost frame and the next 0 is taken as a start bit (mis-framed resync):
//          - 0x96 (after the parity error, AMB-04): WAIT_STOP sees start=0, D0=0, exits on
//            D1=1; D3=0 starts a frame whose data bits are D4..D7, the parity bit, the stop
//            bit and two idle ones = 1,0,0,1,1,1,1,1 -> phantom byte 0xF9, parity odd, stop high: ACCEPTED
//            (it is a legal frame on the line; the predictor expects it too);
//          - 0x69: the mis-framed parse ends in a bad parity/stop verdict -> no byte;
//          - 0xC3: same -> no byte;
//          - control 0x44 then 0x3C at gap 0: both received.
//          gap-0 bytes: F9 44 3C
//   gap 1: the single idle bit is WAIT_STOP's exit sample, so every good frame is received:
//          96 69 C3 44 3C
//   gap 2: same: 96 69 C3 44 3C
// The gap-0 parity case is where BUG-002 (STOP -> IDLE) differs from the spec once BUG-001
// is fixed (mutant M11): with BUG-002 the FSM is in IDLE for 0x96's start bit and emits 0x96.
class serial_err_recovery_seq extends serial_base_seq;
  `uvm_object_utils(serial_err_recovery_seq)
  function new(string name = "serial_err_recovery_seq"); super.new(name); endfunction
  task body();
    for (int gap = 0; gap <= 2; gap++) begin
      send_frame(8'h11, 12, 1'b1, 1'b0);  send_frame(8'h96, gap);   // parity err, good stop
      send_frame(8'h22, 12, 1'b0, 1'b1);  send_frame(8'h69, gap);   // good parity, bad stop
      send_frame(8'h33, 12, 1'b1, 1'b1);  send_frame(8'hC3, gap);   // both bad
      send_frame(8'h44, 12);              send_frame(8'h3C, gap);   // control: valid then valid
    end
    drain();
  endtask
endclass

// TS-07 reset in every phase of a frame, with both line levels, then recovery
// (REQ-RST-02..03). The WAIT_STOP resets are TS-07b (serial_reset_wait_seq) and the sub-cycle
// glitches TS-07c (serial_reset_glitch_seq), each its own test with its own verdict.
class serial_reset_seq extends serial_base_seq;
  `uvm_object_utils(serial_reset_seq)
  function new(string name = "serial_reset_seq"); super.new(name); endfunction
  task body();
    // reset replacing frame bit N (0 = start .. 10 = stop), 1..3 cycles wide
    for (int b = 0; b <= 10; b++) begin
      send_frame(8'hB7, 2, 0, 0, 0, b, 1 + (b % 3));
      send_frame_rnd(0, 2, 0, 8'h4D);                 // first frame after reset is received
    end
    // reset in the done cycle: the cycle right after a valid stop bit, so the first reset edge
    // samples done = 1 (cg_fsm.cp_rst_done.with_done). The byte was already delivered and must
    // be seen exactly once; the next frame is received normally.
    send_frame(8'h81, 1);
    send_reset(2, 1'b1);
    send_frame(8'h7E, 1);
    // long reset with the line low: no start bit may be taken during reset
    send_reset(12, 1'b0);
    send_frame(8'h18, 1);
    // reset held for 6 cycles while the line toggles 0,1,0,1,0,1: none of that activity may
    // start a frame, and the first frame after the reset is received normally
    send_reset(6, 1'b0, 1'b1);
    send_frame(8'h66, 1);
    // reset coinciding with the cycle where done would be generated (stop bit)
    send_frame(8'h81, 2, 0, 0, 0, 10, 1);
    send_frame(8'h7E, 0);
    // reset back-to-back with a start bit right after it
    send_reset(1);
    send_frame(8'h00, 0);
    send_frame(8'hFF, 0);
    // reset released for exactly one edge and re-asserted at the next (cg_rst_pin
    // cp_since_release.next_edge): the receiver leaves reset, is reset again before it can do
    // anything, and the frame after the second release is still received (REQ-RST-03)
    send_reset(2);
    send_idle(1);
    send_reset(2);
    send_frame(8'h3C, 1);
    drain();
  endtask
endclass

// TS-07b reset while the receiver waits in WAIT_STOP, entered both ways the MAS allows (§6: a bad
// stop bit, i.e. a line break; a parity error with a good stop bit, AMB-04), with the line low, on
// the first high sample of the dwell, and as a long reset; each followed by a frame that must be
// received (REQ-RST-02..03)
class serial_reset_wait_seq extends serial_base_seq;
  `uvm_object_utils(serial_reset_wait_seq)
  function new(string name = "serial_reset_wait_seq"); super.new(name); endfunction
  task body();
    // reset during WAIT_STOP (line held low after a bad stop bit)
    send_frame(8'h5A, 2, 0, 1, 0);
    send_idle(3, 1'b0);
    send_reset(2, 1'b0);
    send_idle(1);
    send_frame(8'hE1, 0);
    // reset on the first high sample after a line break (WAIT_STOP x line high): the
    // stop-error frame is complete and must still reach coverage before the reset record
    send_frame(8'h3C, 2, 0, 1, 0);
    send_idle(2, 1'b0);
    send_reset(1, 1'b1);
    send_frame(8'hC3, 1);
    // long reset (5 cycles) in a line break, line low
    send_frame(8'h2B, 2, 0, 1, 0);
    send_idle(1, 1'b0);
    send_reset(5, 1'b0);
    send_frame(8'hD4, 1);
    // reset in WAIT_STOP after a parity error with a good stop bit (MAS §6, AMB-04): line low
    // (2 cycles), on the first high sample of the dwell (1 cycle), and a long one (5 cycles)
    send_frame(8'h96, 2, 1, 0, 0);
    send_idle(3, 1'b0);
    send_reset(2, 1'b0);
    send_frame(8'h69, 1);
    send_frame(8'h33, 2, 1, 0, 0);
    send_idle(2, 1'b0);
    send_reset(1, 1'b1);
    send_frame(8'hCC, 1);
    send_frame(8'h0F, 2, 1, 0, 0);
    send_idle(1, 1'b0);
    send_reset(5, 1'b0);
    send_frame(8'hF0, 1);
    drain();
  endtask
endclass

// TS-07c sub-cycle reset glitches (REQ-RST-01, synchronous reset)
class serial_reset_glitch_seq extends serial_base_seq;
  `uvm_object_utils(serial_reset_glitch_seq)
  function new(string name = "serial_reset_glitch_seq"); super.new(name); endfunction
  task body();
    // REQ-RST-01 synchronous reset: a reset pulse that starts and ends between two rising edges,
    // in every frame bit (start .. stop) of a valid frame. No edge samples it, so a synchronous
    // receiver must decode every one of these frames normally (an asynchronous reset would
    // drop each of them, CHK-SB-MISSING). Frames back-to-back after the first, so a glitch on
    // the stop bit also lands right before the next start bit.
    for (int b = 0; b <= 10; b++) send_frame(8'hA0 + b, (b == 0) ? 2 : 0, 0, 0, 0, -1, 1, b);
    // The same pulse outside a frame: in the last idle-high cycle before a start bit (glitch
    // code 11, cg_glitch outside_frame). The receiver is idle; the next frame must be received.
    send_frame(8'hB5, 3, 0, 0, 0, -1, 1, 11);
    // The pulse inside WAIT_STOP, entered both ways (MAS §6): in the first cycle of a 3-cycle
    // line break after a bad stop bit (code 12, cg_glitch outside_wait_break), and in the one
    // high cycle WAIT_STOP lasts after a parity error with a good stop bit (code 13,
    // outside_wait_parity). Neither error frame is delivered; the valid frame after each must be.
    send_frame(8'hB6, 2, 0, 1, 3, -1, 1, 12);
    send_frame(8'hB7, 1);
    send_frame(8'hB8, 2, 1, 0, 0, -1, 1, 13);
    send_frame(8'hB9, 1);
    drain();
  endtask
endclass

// TS-08 arbitrary line activity: the predictor and DUT must agree on any input,
// including glitches, short lows and stuck-low lines (REQ-FRM-01, REQ-ERR-04), and resets
// that land in the middle of that noise or cut a frame (REQ-RST-01/02), with the line
// either high or low while reset is held.
class serial_line_noise_seq extends serial_base_seq;
  `uvm_object_utils(serial_line_noise_seq)
  int unsigned n_items = 200;
  // Scenario weights (T4): class fields, so a derived sequence (or a factory override) changes
  // the mix without editing body(). randcase draws with these weights (Verilator 5.049 has no
  // weighted dist on the item's own constraints for this flow).
  int unsigned w_raw = 5, w_frame = 3, w_idle = 2, w_reset = 1;   // item kind
  int unsigned w_uncut = 5, w_cut = 1;                            // frames cut by a reset at bit 0..10
  int unsigned w_noglitch = 9, w_glitch = 1;                      // uncut frames with a sub-cycle glitch
  function new(string name = "serial_line_noise_seq"); super.new(name); endfunction
  task body();
    void'($value$plusargs("N_ITEMS=%d", n_items));   // same override as TS-09 (+N_ITEMS=<n>)
    repeat (n_items) begin
      serial_item   it = serial_item::type_id::create("it");
      serial_kind_e k_kind;
      int           r_bit, g_bit;
      bit           r_tog = $urandom_range(0, 1);   // SER_RESET: line toggling under reset in half of them
      randcase
        w_raw:   k_kind = SER_RAW;     // arbitrary bit patterns: glitches, short lows, partial frames
        w_frame: k_kind = SER_FRAME;   // well-formed frames (random errors) between the noise
        w_idle:  k_kind = SER_IDLE;    // idle-high or stuck-low periods
        w_reset: k_kind = SER_RESET;   // reset between noise items, line level random during reset
      endcase
      randcase                         // by default 1 frame in 6 is cut by a reset at bit 0..10
        w_uncut: r_bit = -1;
        w_cut:   r_bit = $urandom_range(0, 10);
      endcase
      // 1 well-formed frame in 10 that no reset cuts carries a sub-cycle reset glitch in bit
      // 0..10 or in the idle cycle before it (code 11): REQ-RST-01 between line noise, so
      // cg_glitch is also sampled by TS-08, not only by TS-07c and TS-09.
      g_bit = -1;
      if (k_kind == SER_FRAME && r_bit < 0) randcase w_noglitch: g_bit = -1; w_glitch: g_bit = $urandom_range(0, 11); endcase
      start_item(it);
      if (!it.randomize() with { kind == k_kind; idle_before <= 3; cycles <= 24; reset_at_bit == r_bit; reset_toggle == r_tog;
                                 glitch_at_bit == g_bit; })
        `uvm_fatal("RAND", "randomize failed")
      finish_item(it);
    end
    drain();
  endtask
endclass

// TS-09 constrained-random mix: frames with random data/errors/gaps/breaks plus
// occasional mid-frame resets (all REQ rows; closes the coverage crosses).
class serial_random_seq extends serial_base_seq;
  `uvm_object_utils(serial_random_seq)
  int unsigned n_items = 1500;
  // Scenario weights (T4): class fields, so a derived sequence (or a factory override) changes
  // the mix without editing body(); randcase draws with them.
  int unsigned w_frame = 92, w_reset = 3, w_idle = 5;                  // item kind
  int unsigned w_uncut = 94, w_cut = 6;                                // frames cut by a reset
  int unsigned w_gap_b2b = 30, w_gap_tight = 40, w_gap_med = 20, w_gap_long = 10;   // idle gap classes
  int unsigned w_line_hi = 3, w_line_lo = 1;                           // idle high vs stuck-low
  int unsigned w_short = 4, w_long = 1;                                // SER_IDLE/SER_RESET length class
  int unsigned w_noglitch = 98, w_glitch = 2;                          // uncut frames with a glitch
  function new(string name = "serial_random_seq"); super.new(name); endfunction
  task body();
    void'($value$plusargs("N_ITEMS=%d", n_items));
    repeat (n_items) begin
      serial_item   it = serial_item::type_id::create("it");
      serial_kind_e k_kind;
      int           r_bit;
      int unsigned  g_lo, g_hi, c_hi;
      int           g_bit;
      bit           l_level;
      // Scenario mix (exact weights via randcase):
      randcase
        w_frame: k_kind = SER_FRAME;
        w_reset: k_kind = SER_RESET;
        w_idle:  k_kind = SER_IDLE;
      endcase
      randcase                                  // by default 6% of frames are cut by a reset at bit 0..10
        w_uncut: r_bit = -1;
        w_cut:   r_bit = $urandom_range(0, 10);
      endcase
      randcase                                  // idle gap classes before the start bit
        w_gap_b2b:   begin g_lo = 0;  g_hi = 0;  end     //   back-to-back
        w_gap_tight: begin g_lo = 1;  g_hi = 2;  end     //   tight
        w_gap_med:   begin g_lo = 3;  g_hi = 12; end     //   medium
        w_gap_long:  begin g_lo = 13; g_hi = 40; end     //   long
      endcase
      randcase w_line_hi: l_level = 1; w_line_lo: l_level = 0; endcase   // idle high vs stuck-low / reset with line low
      randcase w_short: c_hi = 4; w_long: c_hi = 20; endcase
      // 2% of frames without a mid-frame reset carry a sub-cycle reset glitch in bit 0..10
      // (REQ-RST-01: never sampled, so the frame must still be received; TS-07c drives one
      // glitch per bit position, this mixes them into random traffic)
      g_bit = -1;
      // Frames: -2 lets the solver pick any glitch position 0..13 that is legal for the frame
      // it draws (11 idle cycle before, 12 line break after a bad stop bit, 13 WAIT_STOP after
      // a parity error, item c_glitch), so the outside-frame glitches also mix into random traffic.
      if (r_bit < 0) randcase w_noglitch: g_bit = -1; w_glitch: g_bit = (k_kind == SER_FRAME) ? -2 : $urandom_range(0, 10); endcase
      start_item(it);
      if (!it.randomize() with {
            kind == k_kind;
            reset_at_bit == r_bit;
            (g_bit == -2) -> glitch_at_bit inside {[0:13]};
            (g_bit != -2) -> glitch_at_bit == g_bit;
            idle_before inside {[g_lo:g_hi]};
            line_level == l_level;
            cycles inside {[1:c_hi]};
          })
        `uvm_fatal("RAND", "randomize failed")
      finish_item(it);
    end
    drain();
  endtask
endclass
