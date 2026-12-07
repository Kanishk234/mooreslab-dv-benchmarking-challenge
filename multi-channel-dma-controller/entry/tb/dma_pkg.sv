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

  // SVA failure count (incremented by sva/dma_sva.sv action blocks; added to the UVM verdict)
  int unsigned sva_errors = 0;
  // SVA cover hit counts per label (incremented by the cover action blocks; printed by the test
  // as "SVA-COVER <label> hits=<n>" so each log shows which antecedents occurred)
  int unsigned sva_hits[string];
  function automatic void sva_hit(string k); sva_hits[k]++; endfunction

  `include "dma_items.sv"
  `include "dma_env_cfg.sv"
  `include "dma_host_agent.sv"
  `include "dma_axi_slave.sv"
  `include "dma_predictor.sv"
  `include "dma_scoreboard.sv"
  `include "dma_coverage.sv"
  `include "dma_env.sv"
endpackage
