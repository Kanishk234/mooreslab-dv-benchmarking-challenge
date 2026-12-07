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
  logic       reset = 1'b1;   // active-high synchronous reset (TB -> DUT); held until the driver's power-on sequence
  logic       in    = 1'b1;   // serial line, idles high          (TB -> DUT); only the driver writes it after t0
  logic [7:0] out_byte;  // received byte, valid with done   (DUT -> TB)
  logic       done;      // one-cycle "valid byte" strobe     (DUT -> TB)

  // Free-running cycle counter shared by both monitors so the predictor and the
  // scoreboard can compare event times exactly (late / early done is an error).
  int unsigned cycle = 0;
  always @(posedge clk) cycle <= cycle + 1;

  clocking drv_cb @(posedge clk);
    default input #1step output #1;
    output reset, in;
  endclocking

  clocking mon_cb @(posedge clk);
    default input #1step;
    input reset, in, out_byte, done, cycle;
  endclocking

  modport drv_mp (clocking drv_cb, input clk);
  modport mon_mp (clocking mon_cb, input clk);
endinterface
