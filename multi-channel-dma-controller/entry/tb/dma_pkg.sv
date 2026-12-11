// dma_pkg.sv - testbench package for the multi-channel AXI4 DMA (top module `dma`).
// Configuration verified: 8 channels, 32-bit AXI address and data, ID width 4 (RTL defaults).
package dma_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"

`ifdef DMA_N_CH
  localparam int N_CH = `DMA_N_CH;     // variant build: DEFINES=+define+DMA_N_CH=<1..15>
`else
  localparam int N_CH = 8;             // RTL default
`endif

  // SVA failure count and cover hits live in the UVM-free package sva/dma_sva_pkg.sv
  // (dma_sva_pkg::sva_errors / sva_hits), so the checkers do not depend on this package.

  `include "dma_items.sv"
  `include "dma_mem_model.sv"
  `include "dma_env_cfg.sv"
  `include "dma_host_agent.sv"
  `include "dma_axi_slave.sv"
  `include "dma_predictor.sv"
  `include "dma_scoreboard.sv"
  `include "dma_coverage.sv"
  `include "dma_env.sv"
endpackage
