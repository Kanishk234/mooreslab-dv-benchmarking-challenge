// serial_x4_tb.sv - TS-10: 4-state X/reset sign-off for REQ-OUT-03 (MAS §5.2, §10.2, §18.1)
//
// Why a separate bench: the UVM environment runs on Verilator, which is 2-state, so the
// A_KNOWN_DONE/A_KNOWN_DATA assertions can never fire there. This bench runs on Icarus Verilog (4-state,
// `iverilog -g2012`), which has no UVM. The authored X assertions run here unchanged:
// sva/serial_x_sva.sv (A_KNOWN_DONE, A_KNOWN_DATA, A_KNOWN_HOLD, A_KNOWN_IN, A_KNOWN_RST) is
// instantiated on the DUT ports below (Icarus has no bind), and scripts/run_x4.sh fails the run
// on any A_KNOWN_DONE / A_KNOWN_DATA / A_KNOWN_HOLD error and requires A_KNOWN_IN / A_KNOWN_RST
// to fire in the phase-2 X window. The bench also keeps its own clocked immediate checks,
// as a second implementation of the same rules:
//   X4_KNOWN    (= A_KNOWN_DONE, A_KNOWN_DATA) after the first sampled reset, done is 0/1 at
//                               every clock edge (including the cycle after reset), and
//                               out_byte is 0/1 whenever done = 1 (AMB-05: out_byte is only
//                               defined with done)
//   X4_RST_DONE (= A_RST_DONE)  reset sampled high |=> done == 0 (checked with ===)
//   X4_DATA     (= CHK-SB-DATA) the §17 frames give exactly the expected bytes, in order
//   X4_TIME     (= CHK-SB-MISSING/UNEXPECTED exact cycle, REQ-TIM-01) each expected byte's done
//                               is sampled on the 11th rising edge after the edge that sampled
//                               its start bit (MAS §5.4/§9.2/§17: done in the cycle after the
//                               stop bit); the edge index is counted from time 0
//   X4_PRE_X    (non-vacuity)   before the first reset the outputs really are X, so the
//                               test proves that reset, not power-up luck, makes them known
//
// Stimulus (phase 2 is the SER_LATE_RST case of testplan §4.1):
//   Phase 1  power-up straight into reset: reset = 1 with the line X for 2 cycles, then the line
//            idle high for 1 cycle, reset released (every flop starts X, so the first edges
//            give the X4_PRE_X samples);
//            MAS §17 frames 0x4B, 0x62, 0x4B valid, 0x62 with a bad parity bit (no done), then
//            0x00 and 0xFF valid; a reset 4 cycles into a frame; then 0xA5 valid.
//   Phase 2  reset and line X for 5 cycles in mid-run (state may be corrupted; the X rules are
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

  // ------------------------------------------------------------------ checkers
  int unsigned n_err = 0, n_pre_x = 0, n_checked = 0;
  bit          seen_rst = 1'b0;
  logic        rst_q    = 1'b0;     // reset as sampled at the previous edge
  logic [7:0]  got [$];             // bytes observed on done
  int unsigned exp_cyc [$], got_cyc [$];   // X4_TIME: edge index of each expected / observed done
  int unsigned cyc = 0;                    // rising edges so far; read at a negedge = index of the next edge
  int unsigned last_start;                 // edge index that samples the start bit of the last frame
  always @(posedge clk) cyc <= cyc + 1;
  localparam int unsigned DONE_AFTER_START = 11;   // start sampled at edge S, done sampled at edge S+11

  always @(posedge clk) begin
    // Values read here are the pre-edge (sampled) values, like $sampled in SVA.
    if (!seen_rst) begin
      if ((^{done, out_byte}) === 1'bx) n_pre_x++;          // XOR-reduce is X if any bit is X/Z
    end else begin
      n_checked++;
      if ((^done) === 1'bx || (done === 1'b1 && (^out_byte) === 1'bx)) begin   // A_KNOWN_DONE/DATA; Icarus 12 $isunknown is unreliable
        n_err++;
        $display("%0t %m: X4_KNOWN FAILED: done=%b out_byte=%b after reset", $time, done, out_byte);
      end
      if (rst_q === 1'b1 && done !== 1'b0) begin
        n_err++;
        $display("%0t %m: X4_RST_DONE FAILED: done=%b in the cycle after reset", $time, done);
      end
      if (done === 1'b1) begin got.push_back(out_byte); got_cyc.push_back(cyc); end
    end
    // A_KNOWN_DONE/DATA applies once a real reset has been sampled. An unknown reset line re-arms it
    // (phase 2): the outputs may legitimately go X until the next real reset.
    if (reset === 1'b1)      seen_rst <= 1'b1;
    else if (reset !== 1'b0) seen_rst <= 1'b0;
    rst_q <= reset;
  end

  // ------------------------------------------------------------------ stimulus helpers
  task automatic tick(int n = 1); repeat (n) @(negedge clk); endtask

  // One frame: start 0, D0..D7 LSB first, parity, stop. good_par = 1 gives odd parity.
  task automatic frame(input logic [7:0] d, input bit good_par = 1, input bit stop = 1);
    logic p;
    p = ~(^d);                        // odd parity over D0..D7 and P (MAS §4.4)
    if (!good_par) p = ~p;
    in = 1'b0; last_start = cyc; tick();
    for (int i = 0; i < 8; i++) begin in = d[i]; tick(); end
    in = p;    tick();
    in = stop; tick();
    in = 1'b1;
  endtask

  logic [7:0] exp [$];
  task automatic expect_byte(input logic [7:0] d);
    exp.push_back(d);
    exp_cyc.push_back(last_start + DONE_AFTER_START);
  endtask
  // Per-phase verdict: failures and bytes owed / seen while phase <ph> ran (see the header).
  int unsigned phases = 7;         // +X4_PHASES mask
  int unsigned ph_err0, ph_exp0, ph_got0;
  task automatic phase_begin();
    ph_err0 = n_err; ph_exp0 = exp.size(); ph_got0 = got.size();
  endtask
  task automatic phase_end(input int ph);
    int unsigned ne = exp.size() - ph_exp0, ng = got.size() - ph_got0, f, nt = 0;
    if (ng != ne) begin
      n_err++;
      $display("%m: X4_DATA FAILED in phase %0d: %0d bytes observed, %0d expected", ph, ng, ne);
    end else for (int i = 0; i < ne; i++) begin
      if (got[ph_got0 + i] !== exp[ph_exp0 + i]) begin
        n_err++;
        $display("%m: X4_DATA FAILED in phase %0d: byte %0d = %02h, expected %02h", ph, i, got[ph_got0 + i], exp[ph_exp0 + i]);
      end else if (got_cyc[ph_got0 + i] != exp_cyc[ph_exp0 + i]) begin
        n_err++;
        $display("%m: X4_TIME FAILED in phase %0d: byte %0d (%02h) done at edge %0d, expected edge %0d (%0d edges after its start bit)",
                 ph, i, exp[ph_exp0 + i], got_cyc[ph_got0 + i], exp_cyc[ph_exp0 + i], DONE_AFTER_START);
      end else nt++;
    end
    f = n_err - ph_err0;
    $display("TS10 phase%0d %s: bytes=%0d/%0d done_cycles=%0d failures=%0d", ph, (f == 0) ? "PASSED" : "FAILED", ng, ne, nt, f);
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
    phase_begin();
    // MAS §17 waveforms and data corners
    frame(8'h4B);             expect_byte(8'h4B); tick(2);
    frame(8'h62);             expect_byte(8'h62); tick(2);
    frame(8'h4B);             expect_byte(8'h4B); tick(2);
    frame(8'h62, 0);          tick(4);              // bad parity: no done (MAS §17 case 2)
    frame(8'h00);             expect_byte(8'h00);
    frame(8'hFF);             expect_byte(8'hFF); tick(2);
    // reset in the middle of a frame, then one more byte
    in = 1'b0; tick(4); reset = 1'b1; in = 1'b1; tick(1); reset = 1'b0; tick(2);
    frame(8'hA5);             expect_byte(8'hA5); tick(4);
    phase_end(1);
    end else $display("TS10 phase1 SKIPPED (power-up reset only)");
    if (phases[1]) begin
    phase_begin();
    // Phase 2 (SER_LATE_RST): reset and line go X for 5 cycles in mid-run, which may
    // corrupt the state; then a real 2-cycle reset must bring the outputs back to known
    // values and the receiver back to a working state.
    reset = 1'bx; in = 1'bx; tick(5);
    reset = 1'b1; in = 1'b1; tick(2);
    reset = 1'b0; tick(3);
    frame(8'h4B);             expect_byte(8'h4B);
    frame(8'h3C);             expect_byte(8'h3C); tick(4);
    phase_end(2);
    end else $display("TS10 phase2 SKIPPED");
    if (phases[2]) begin
    phase_begin();
    // Phase 3: seeded random frames, errors, resets in a frame and X bursts.
    void'($value$plusargs("X4_SEED=%d", seed));
    void'($value$plusargs("X4_N=%d", n_rand));
    repeat (n_rand) rand_item();
    tick(4);
    $display("TS10 phase3: seed=%0d items=%0d valid=%0d parity_err=%0d stop_err=%0d reset_in_frame=%0d x_burst=%0d",
             seed, n_rand, n_kind[0], n_kind[1], n_kind[2], n_kind[3], n_kind[4]);
    phase_end(3);
    end else $display("TS10 phase3 SKIPPED");

    // ---------------------------------------------------------------- verdict
    if (got.size() != exp.size()) begin
      n_err++;
      $display("%m: X4_DATA FAILED: %0d bytes observed, %0d expected", got.size(), exp.size());
    end else foreach (exp[i]) if (got[i] !== exp[i]) begin
      n_err++;
      $display("%m: X4_DATA FAILED: byte %0d = %02h, expected %02h", i, got[i], exp[i]);
    end
    // X4_TIME: the i-th observed done on the cycle the i-th expected byte owes (only meaningful
    // when the byte lists line up; a count mismatch is already an X4_DATA failure).
    if (got_cyc.size() == exp_cyc.size()) foreach (exp_cyc[i]) if (got_cyc[i] != exp_cyc[i]) begin
      n_err++;
      $display("%m: X4_TIME FAILED: byte %0d (%02h) done at edge %0d, expected edge %0d (%0d edges after its start bit)",
               i, exp[i], got_cyc[i], exp_cyc[i], DONE_AFTER_START);
    end
    if (n_pre_x == 0) begin
      n_err++;
      $display("%m: X4_PRE_X FAILED: outputs were never X before reset (test would be vacuous)");
    end
    $display("TS10 summary: pre-reset X samples=%0d, checked edges=%0d, bytes=%0d/%0d, done cycles checked=%0d, failures=%0d",
             n_pre_x, n_checked, got.size(), exp.size(), (got_cyc.size() == exp_cyc.size()) ? exp_cyc.size() : 0, n_err);
    if (n_err == 0) $display("TS10 PASSED");
    else begin $display("TS10 FAILED"); $fatal(1, "TS-10 failed"); end
    $finish;
  end
endmodule
