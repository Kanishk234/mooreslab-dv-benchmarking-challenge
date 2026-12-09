// br_pkg.sv - testbench package for the AXI4-Lite to APB3 bridge (axi2apb_bridge).
// Data width: 32 by default (MAS §1); build with +define+BR_DW=64 for the 64-bit option.
`ifndef BR_DW
  `define BR_DW 32
`endif
package br_pkg;
  // Explicit time unit: the BFMs drive pins at fixed ns offsets (#1 after an edge), so the
  // package does not depend on a `timescale inherited from the compile order.
  timeunit 1ns;
  timeprecision 1ps;
  import uvm_pkg::*;
  `include "uvm_macros.svh"

  localparam int DW = `BR_DW;     // AXI_DATA_W = APB_DATA_W (MAS §10)
  localparam int SW = DW / 8;     // WSTRB width

  `include "br_items.sv"
  `include "br_env_cfg.sv"
  `include "br_axi_agent.sv"
  `include "br_apb_agent.sv"
  `include "br_reg_model.sv"
  `include "br_predictor.sv"
  `include "br_scoreboard.sv"
  `include "br_coverage.sv"
  `include "br_env.sv"
endpackage
