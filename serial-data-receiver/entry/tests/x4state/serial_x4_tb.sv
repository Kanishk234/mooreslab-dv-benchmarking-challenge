// serial_x4_tb.sv - TS-10: 4-state X/reset sign-off for REQ-OUT-03 (MAS §5.2, §10.2, §18.1)
//
// Why a separate bench: the UVM environment runs on Verilator, which is 2-state, so the
// A_KNOWN_DONE/A_KNOWN_DATA assertions can never fire there. This bench runs on Icarus Verilog (4-state,
// `iverilog -g2012`), which has no UVM. The authored X assertions run here unchanged:
// sva/serial_x_sva.sv (A_KNOWN_DONE, A_KNOWN_DATA, A_KNOWN_HOLD, A_KNOWN_PRE, A_KNOWN_IN, A_KNOWN_RST) is
// instantiated on the DUT ports below (Icarus has no bind), and scripts/run_x4.sh fails the run
// on any A_KNOWN_DONE / A_KNOWN_DATA / A_KNOWN_HOLD / A_KNOWN_PRE error and requires A_KNOWN_IN / A_KNOWN_RST
// to fire in the phase-2 X window. The bench's own checking is a separate module,
// serial_x4_checker (tests/x4state/serial_x4_checker.sv), the TS-10 scoreboard: X4_KNOWN
// (= A_KNOWN_DONE/DATA) and X4_RST_DONE (= A_RST_DONE) with ===, X4_MODEL (a pin-level reference
// model from the MAS, compared at every edge), X4_DATA / X4_TIME (the bytes this bench drove as
// valid, in order and 11 edges after their start bit), X4_ORACLES (both oracles count the same
// bytes) and X4_PRE_X (outputs really X before reset). This file only drives the stimulus and
// declares, through u_chk.expect_byte(), which frames it meant as valid.
//
// Stimulus (phase 2 is the SER_LATE_RST case of testplan §4.1):
//   Phase 1  power-up straight into reset: reset = 1 with the line X for 2 cycles, then the line
//            idle high for 1 cycle, reset released (every flop starts X, so the first edges
//            give the X4_PRE_X samples);
//            MAS §17 frames 0x4B, 0x62, 0x4B valid, 0x62 with a bad parity bit (no done), 0x33
//            with parity and stop both bad (no done), then 0x00 and 0xFF valid; a reset 4 cycles into a frame; then 0xA5 valid.
//   Phase 2  a frame starts, and 3 cycles into it reset and line go X for 5 cycles (state may be corrupted; the X rules are
//            disarmed and A_KNOWN_IN / A_KNOWN_RST must fire), then a real 2-cycle reset, then
//            0x4B and 0x3C valid: the receiver must be known and working again.
//   Phase 3  seeded random (+X4_SEED=<n>, default 1; +X4_N=<items>, default 60): each item is a
//            valid frame (random byte), a parity-error frame, a stop-error frame, a reset that
//            replaces frame bit k (k = 1..10, start bit sampled first; MAS §10.3 reset wins, no
//            done), or an X burst (reset and line X for 2..4 cycles, then a real 2-cycle
//            reset), followed by 1..3 idle-high cycles (never 0: the AMB-04 gap-0 arc is TS-06's,
//            not an X rule). scripts/run_x4.sh runs seeds 1..5. The expected list gets the byte
//            of every valid frame, so X4_DATA also checks the random part.
// Expected bytes: 4B 62 4B 00 FF A5 4B 3C, then the phase-3 valid bytes in order.
// Phase selection: +X4_PHASES=<mask> (bit 0 = phase 1 frames, bit 1 = phase 2, bit 2 = phase 3;
// default 7 = all). The power-up reset that opens phase 1 always runs, since every later phase
// starts from it and X4_PRE_X is measured there. Each selected phase ends with its own verdict
// line, "TS10 phase<n> PASSED|FAILED: bytes=<got>/<exp> done_cycles=<n> failures=<n>", built from
// the X4_* failures raised while it ran and the bytes it owed; phases that were not selected
// print "TS10 phase<n> SKIPPED". scripts/run_x4.sh runs all three phases on each seed and then
// each phase alone on seed 1, so a failure is attributed to one phase.
// Pass: no X4_* failure, at least one pre-reset X sample, and the expected byte list.
// The run prints "TS10 PASSED" or "TS10 FAILED" and calls $fatal on failure.
`timescale 1ns/1ps
module serial_x4_tb;
  logic       clk = 1'b0;
  logic       reset;
  logic       in;
  wire        done;
  wire  [7:0] out_byte;

  serial_dp dut (.clk(clk), .in(in), .reset(reset), .out_byte(out_byte), .done(done));
  // the authored X/Z assertions, the same source the UVM bench binds (sva/serial_x_sva.sv)
  serial_x_sva u_x_sva (.clk(clk), .reset(reset), .in(in), .done(done), .out_byte(out_byte));

  always #5 clk = ~clk;

  // The checking lives in serial_x4_checker (tests/x4state/serial_x4_checker.sv): the X rules,
  // the pin-level reference model (X4_MODEL) and the stimulus-intent byte list (X4_DATA/X4_TIME).
  // This module only drives the pins and tells the checker which frames it meant as valid.
  serial_x4_checker u_chk (.clk(clk), .reset(reset), .in(in), .done(done), .out_byte(out_byte));
  int unsigned last_start;          // edge index that samples the start bit of the last frame

  // ------------------------------------------------------------------ stimulus helpers
  task automatic tick(int n = 1); repeat (n) @(negedge clk); endtask

  // One frame: start 0, D0..D7 LSB first, parity, stop. good_par = 1 gives odd parity.
  task automatic frame(input logic [7:0] d, input bit good_par = 1, input bit stop = 1);
    logic p;
    p = ~(^d);                        // odd parity over D0..D7 and P (MAS §4.4)
    if (!good_par) p = ~p;
    in = 1'b0; last_start = u_chk.cyc; tick();
    for (int i = 0; i < 8; i++) begin in = d[i]; tick(); end
    in = p;    tick();
    in = stop; tick();
    in = 1'b1;
  endtask

  int unsigned phases = 7;         // +X4_PHASES mask (see the header)
  // A frame driven as valid: the checker owes its byte 11 edges after the start-bit edge.
  task automatic expect_byte(input logic [7:0] d);
    u_chk.expect_byte(d, last_start);
  endtask

  integer     seed = 1;            // phase 3 ($random(seed) is portable across 4-state simulators)
  int         n_rand = 60;
  int unsigned n_kind [5];         // phase-3 item mix: valid, parity err, stop err, reset in frame, X burst

  task automatic rand_item();
    int          kind = ($random(seed) & 32'h7fffffff) % 10;
    logic [7:0]  d    = $random(seed);
    int          k;
    if (kind <= 5) begin frame(d); expect_byte(d); n_kind[0]++; end
    else if (kind == 6) begin frame(d, 0); n_kind[1]++; end
    else if (kind == 7) begin frame(d, 1, 0); n_kind[2]++; end
    else if (kind == 8) begin
      // reset replaces frame bit k (1 = D0 .. 10 = stop bit): the frame is cancelled
      k = 1 + (($random(seed) & 32'h7fffffff) % 10);
      in = 1'b0; tick();
      for (int i = 1; i < k; i++) begin in = $random(seed); tick(); end
      reset = 1'b1; in = 1'b1; tick(1); reset = 1'b0;
      n_kind[3]++;
    end else begin
      // X burst: outputs may go X; the X rules are disarmed until the next real reset
      reset = 1'bx; in = 1'bx; tick(2 + (($random(seed) & 32'h7fffffff) % 3));
      reset = 1'b1; in = 1'b1; tick(2); reset = 1'b0;
      n_kind[4]++;
    end
    in = 1'b1; tick(1 + (($random(seed) & 32'h7fffffff) % 3));
  endtask

  initial begin
    void'($value$plusargs("X4_PHASES=%d", phases));
    // Phase 1: power-up straight into reset. Every flop starts X; the line is X during
    // reset. Any output flop that reset does not initialise stays X past reset (M9).
    reset = 1'b1; in = 1'bx; tick(2);
    in = 1'b1; tick(1);
    reset = 1'b0; tick(3);
    if (phases[0]) begin
    u_chk.phase_begin();
    // MAS §17 waveforms and data corners
    frame(8'h4B);             expect_byte(8'h4B); tick(2);
    frame(8'h62);             expect_byte(8'h62); tick(2);
    frame(8'h4B);             expect_byte(8'h4B); tick(2);
    frame(8'h62, 0);          tick(4);              // bad parity: no done (MAS §17 case 2)
    frame(8'h33, 0, 0); in = 1'b1; tick(4);         // parity and stop both bad: no done (out_both_err)
    frame(8'h00);             expect_byte(8'h00);
    frame(8'hFF);             expect_byte(8'hFF); tick(2);
    // reset in the middle of a frame, then one more byte
    in = 1'b0; tick(4); reset = 1'b1; in = 1'b1; tick(1); reset = 1'b0; tick(2);
    frame(8'hA5);             expect_byte(8'hA5); tick(4);
    u_chk.phase_end(1);
    end else $display("TS10 phase1 SKIPPED (power-up reset only)");
    if (phases[1]) begin
    u_chk.phase_begin();
    // Phase 2 (SER_LATE_RST): reset and line go X for 5 cycles in mid-run, which may
    // corrupt the state; then a real 2-cycle reset must bring the outputs back to known
    // values and the receiver back to a working state.
    in = 1'b0; tick(3);                              // a frame is in flight (start bit, D0, D1) ...
    reset = 1'bx; in = 1'bx; tick(5);                // ... when reset and line go X (rst_x_in_frame)
    reset = 1'b1; in = 1'b1; tick(2);
    reset = 1'b0; tick(3);
    frame(8'h4B);             expect_byte(8'h4B);
    frame(8'h3C);             expect_byte(8'h3C); tick(4);
    u_chk.phase_end(2);
    end else $display("TS10 phase2 SKIPPED");
    if (phases[2]) begin
    u_chk.phase_begin();
    // Phase 3: seeded random frames, errors, resets in a frame and X bursts.
    void'($value$plusargs("X4_SEED=%d", seed));
    void'($value$plusargs("X4_N=%d", n_rand));
    repeat (n_rand) rand_item();
    tick(4);
    $display("TS10 phase3: seed=%0d items=%0d valid=%0d parity_err=%0d stop_err=%0d reset_in_frame=%0d x_burst=%0d",
             seed, n_rand, n_kind[0], n_kind[1], n_kind[2], n_kind[3], n_kind[4]);
    u_chk.phase_end(3);
    end else $display("TS10 phase3 SKIPPED");

    u_chk.report();
    $finish;
  end
endmodule
