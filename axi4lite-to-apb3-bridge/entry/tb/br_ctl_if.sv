// br_ctl_if.sv - clock/reset control and a shared cycle counter.
//
// The AXI and APB pins use the bundle's own interfaces (axi4lite_if, apb3_if from
// rtl.vf), so the testbench and the DUT share one definition of every signal.
// This interface adds the reset the testbench drives (ARESETn = PRESETn, MAS §4.1)
// and a cycle counter that all monitors stamp their observations with.
//
// Cycle numbering: an observation sampled at rising edge k carries cycle k (the
// counter updates in the NBA region, so the active-region read at edge k sees k).
`timescale 1ns/1ps
interface br_ctl_if (input logic clk);
  logic        aresetn;
  int unsigned cycle = 0;
  always @(posedge clk) cycle <= cycle + 1;
endinterface
