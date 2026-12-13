// serial_if.sv - pin interface for serial_dp (MAS-SERIAL-RX-001 §5.2)
//
// Timing contract used by the whole testbench (MAS §5.4, §10):
//   * Single clock, everything sampled on the rising edge of clk.
//   * `reset` is active-high and synchronous: the DUT acts on it at a rising edge.
//   * One serial bit per clock: the DUT samples `in` once per rising edge.
//
// The driver changes reset/in 1ns AFTER a rising edge (drv_cb output skew), so the
// value is stable for the whole cycle and is captured by the DUT at the NEXT edge.
// Monitors sample in the preponed region (#1step) of the same edge the DUT uses, so
// they see exactly the values the DUT's flops capture, and done/out_byte as they were
// during the cycle that ends at that edge.
`timescale 1ns/1ps
interface serial_if (input logic clk);
  logic       reset = 1'b1;   // active-high synchronous reset (TB -> DUT); held until the reset agent's power-on sequence (tb/serial_rst_driver.sv)
  logic       in    = 1'b1;   // serial line, idles high          (TB -> DUT); only the driver writes it after t0
  logic [7:0] out_byte;  // received byte, valid with done   (DUT -> TB)
  logic       done;      // one-cycle "valid byte" strobe     (DUT -> TB)

  // Free-running cycle counter shared by both monitors so the predictor and the
  // scoreboard can compare event times exactly (late / early done is an error).
  int unsigned cycle = 0;
  always @(posedge clk) cycle <= cycle + 1;

  // Sub-cycle reset pulse detector (MAS §10.2: a reset pulse that covers no clock edge must not
  // reset the receiver). Set by any rising edge of reset between two clock edges, cleared after
  // each edge has been sampled. The input monitor reads it through mon_cb: rst_hi_seen = 1 with
  // reset = 0 at the same edge means reset went high and came back low inside the cycle (a
  // reset that is really asserted is still high at the edge, so it is not counted). This lets
  // the passive side observe glitches on the pins instead of relying on the driver's record.
  logic rst_hi_seen = 1'b0;
  always @(posedge reset) rst_hi_seen = 1'b1;
  always @(posedge clk)   rst_hi_seen <= 1'b0;

  // Output skew of drv_cb, in ns (the `timescale unit). The driver's off-edge reset glitch
  // (serial_driver::drive_cycle_glitch) keeps clear of it by reading this parameter.
  localparam realtime DRV_SKEW_NS = 1.0;
  clocking drv_cb @(posedge clk);
    default input #1step output #(DRV_SKEW_NS);
    output reset, in;
  endclocking

  clocking mon_cb @(posedge clk);
    default input #1step;
    input reset, in, out_byte, done, cycle, rst_hi_seen;
  endclocking

  modport drv_mp (clocking drv_cb, input clk);
  modport mon_mp (clocking mon_cb, input clk);
endinterface
