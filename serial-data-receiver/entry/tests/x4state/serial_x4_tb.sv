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
// Expected bytes: 4B 62 4B 00 FF A5 4B 3C.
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
      if (done === 1'b1) got.push_back(out_byte);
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
    in = 1'b0; tick();
    for (int i = 0; i < 8; i++) begin in = d[i]; tick(); end
    in = p;    tick();
    in = stop; tick();
    in = 1'b1;
  endtask

  logic [7:0] exp [$];

  initial begin
    // Phase 1: power-up straight into reset. Every flop starts X; the line is X during
    // reset. Any output flop that reset does not initialise stays X past reset (M9).
    reset = 1'b1; in = 1'bx; tick(2);
    in = 1'b1; tick(1);
    reset = 1'b0; tick(3);
    // MAS §17 waveforms and data corners
    frame(8'h4B);             exp.push_back(8'h4B); tick(2);
    frame(8'h62);             exp.push_back(8'h62); tick(2);
    frame(8'h4B);             exp.push_back(8'h4B); tick(2);
    frame(8'h62, 0);          tick(4);              // bad parity: no done (MAS §17 case 2)
    frame(8'h00);             exp.push_back(8'h00);
    frame(8'hFF);             exp.push_back(8'hFF); tick(2);
    // reset in the middle of a frame, then one more byte
    in = 1'b0; tick(4); reset = 1'b1; in = 1'b1; tick(1); reset = 1'b0; tick(2);
    frame(8'hA5);             exp.push_back(8'hA5); tick(4);
    // Phase 2 (SER_LATE_RST): reset and line go X for 5 cycles in mid-run, which may
    // corrupt the state; then a real 2-cycle reset must bring the outputs back to known
    // values and the receiver back to a working state.
    reset = 1'bx; in = 1'bx; tick(5);
    reset = 1'b1; in = 1'b1; tick(2);
    reset = 1'b0; tick(3);
    frame(8'h4B);             exp.push_back(8'h4B);
    frame(8'h3C);             exp.push_back(8'h3C); tick(4);

    // ---------------------------------------------------------------- verdict
    if (got.size() != exp.size()) begin
      n_err++;
      $display("%m: X4_DATA FAILED: %0d bytes observed, %0d expected", got.size(), exp.size());
    end else foreach (exp[i]) if (got[i] !== exp[i]) begin
      n_err++;
      $display("%m: X4_DATA FAILED: byte %0d = %02h, expected %02h", i, got[i], exp[i]);
    end
    if (n_pre_x == 0) begin
      n_err++;
      $display("%m: X4_PRE_X FAILED: outputs were never X before reset (test would be vacuous)");
    end
    $display("TS10 summary: pre-reset X samples=%0d, checked edges=%0d, bytes=%0d/%0d, failures=%0d",
             n_pre_x, n_checked, got.size(), exp.size(), n_err);
    if (n_err == 0) $display("TS10 PASSED");
    else begin $display("TS10 FAILED"); $fatal(1, "TS-10 failed"); end
    $finish;
  end
endmodule
