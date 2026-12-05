// dma_ctl_if.sv - clock/reset, external start inputs, interrupt outputs, cycle counter.
// The AXI4 and APB pins use the bundle's own AXI4_if / APB_if (from rtl.vf).
// Cycle numbering: an observation sampled at rising edge k carries cycle k.
`timescale 1ns/1ps
interface dma_ctl_if #(parameter int N_CH = 8) (input logic clk);
  logic            rstn;
  logic [N_CH-1:0] ch_sync;
  logic [N_CH-1:0] ch_irq;
  logic            dma_irq;
  int unsigned     cycle = 0;
  always @(posedge clk) cycle <= cycle + 1;
endinterface
