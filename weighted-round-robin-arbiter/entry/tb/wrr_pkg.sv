// wrr_pkg.sv - verification components for weighted_round_robin
// DUT parameters come from compile-time defines so one source serves every configuration
// (MAS §15: N power of two, 4..64; PRIORITY_W; CREDIT_W fixed at 8 here).
`timescale 1ns/1ps
`ifndef WRR_N
  `define WRR_N 32
`endif
`ifndef WRR_PRIORITY_W
  `define WRR_PRIORITY_W 4
`endif
package wrr_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"

  localparam int N          = `WRR_N;
  localparam int PRIORITY_W = `WRR_PRIORITY_W;
  localparam int ID_BITS    = $clog2(N);

  `include "wrr_items.sv"
  `include "wrr_agent.sv"
  `include "wrr_predictor.sv"
  `include "wrr_env_cfg.sv"
  `include "wrr_scoreboard.sv"
  `include "wrr_coverage.sv"
  `include "wrr_env.sv"
endpackage
