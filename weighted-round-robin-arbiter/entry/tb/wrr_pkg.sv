// wrr_pkg.sv - verification components for weighted_round_robin
// DUT parameters come from compile-time defines so one source serves every configuration
// (MAS §15: N power of two, 4..64; PRIORITY_W >= 2 recommended; CREDIT_W wide enough for
// the largest refill value 2^PRIORITY_W).
`timescale 1ns/1ps
`ifndef WRR_N
  `define WRR_N 32
`endif
`ifndef WRR_PRIORITY_W
  `define WRR_PRIORITY_W 4
`endif
`ifndef WRR_CREDIT_W
  `define WRR_CREDIT_W 8
`endif
package wrr_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"

  localparam int N          = `WRR_N;
  localparam int PRIORITY_W = `WRR_PRIORITY_W;
  localparam int ID_BITS    = $clog2(N);
  localparam int CREDIT_W   = `WRR_CREDIT_W;
  localparam int CREDIT_MAX = 2 ** PRIORITY_W;        // largest refill value, prio_max + 1 (MAS §6.2)
  localparam int PRIO_MAX   = 2 ** PRIORITY_W - 1;
  // Worst-case wait (progressing cycles) of a requestor that holds req high, derived in
  // testplan.md §1.2 from MAS §6.2/§6.3: (N-1) other requestors spend at most CREDIT_MAX
  // credits each, then one refill cycle, then at most N-1 grants before the pointer reaches it.
  localparam int STARVE_BOUND = (N - 1) * CREDIT_MAX + 1 + (N - 1);

  // SVA failure / cover-hit counters live in tb/wrr_sva_pkg.sv (UVM-free).

  `include "wrr_items.sv"
  `include "wrr_agent.sv"
  `include "wrr_predictor.sv"
  `include "wrr_env_cfg.sv"
  `include "wrr_scoreboard.sv"
  `include "wrr_coverage.sv"
  `include "wrr_env.sv"
endpackage
