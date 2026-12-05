// nic_ctl_if.sv - clock and synchronous active-high reset shared by all nine ports.
`timescale 1ns/1ps
`default_nettype wire   // the bundled RTL leaves `default_nettype none in effect
interface nic_ctl_if (input logic clk);
  logic        rst;
  int unsigned cycle = 0;
  always @(posedge clk) cycle <= cycle + 1;
endinterface
