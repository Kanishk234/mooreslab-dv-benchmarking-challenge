// dma_pkg.sv - testbench package for the multi-channel AXI4 DMA (top module `dma`).
// Configuration verified: 8 channels, 32-bit AXI address and data, ID width 4 (RTL defaults).
package dma_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"

  localparam int N_CH = 8;

  `include "dma_items.sv"
  `include "dma_env_cfg.sv"
  `include "dma_host_agent.sv"
  `include "dma_axi_slave.sv"
  `include "dma_predictor.sv"
  `include "dma_scoreboard.sv"
  `include "dma_coverage.sv"
  `include "dma_env.sv"
endpackage
