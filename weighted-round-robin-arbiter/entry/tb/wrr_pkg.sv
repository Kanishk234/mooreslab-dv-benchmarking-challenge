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
`ifdef WRR_ID_BITS
  localparam int ID_BITS    = `WRR_ID_BITS;               // only for TS-11: CHK-PARAM must reject it
`else
  localparam int ID_BITS    = $clog2(N);
`endif
  localparam int CREDIT_W   = `WRR_CREDIT_W;
  localparam int CREDIT_MAX = 2 ** PRIORITY_W;        // largest refill value, prio_max + 1 (MAS §6.2)
  localparam int PRIO_MAX   = 2 ** PRIORITY_W - 1;
  // Worst-case wait (progressing cycles) of a requestor that holds req high, derived in
  // testplan.md §1.2 from MAS §6.2/§6.3: (N-1) other requestors spend at most CREDIT_MAX
  // credits each, then one refill cycle, then at most N-2 grants before the pointer reaches
  // it (the pointer sits just past the last pre-refill winner j != i, so only the N-2
  // requestors other than i and j can lie between). The bound is tight: TS-09 reaches it.
  // Under the AMB-02 override (pointer also advances on a refill) the post-refill scan starts
  // at j+2, so up to N-1 requestors can precede i: one cycle more.
  localparam int STARVE_BOUND = (N - 1) * CREDIT_MAX + 1 + (N - 2) + int'(wrr_sva_pkg::AMB02_PTR_ADV_ON_REFILL);

  // Bench timing (ns). The clock period and every driver delay come from here, so a
  // different period needs one edit. Constraint: drv_cb output skew (1 ns) < ACK_DLY_NS and
  // ACK_DLY_NS + GLITCH_NS < TCLK_NS, so no drive and no glitch pulse ever covers an edge
  // (checked at time 0 in tb_top: a package cannot hold an initial block).
  localparam int TCLK_NS    = 10;
  localparam int ACK_DLY_NS = 4;    // responder reads the settled combinational grant here
  localparam int GLITCH_NS  = 2;    // width of the between-edge reset pulse (TS-06, TS-08b)
  localparam bit TIMING_OK  = (1 < ACK_DLY_NS) && (ACK_DLY_NS + GLITCH_NS < TCLK_NS);

  // SVA failure / cover-hit counters live in tb/wrr_sva_pkg.sv (UVM-free).

  `include "wrr_items.sv"
  `include "wrr_agent.sv"
  `include "wrr_predictor.sv"
  `include "wrr_env_cfg.sv"
  `include "wrr_scoreboard.sv"
  `include "wrr_coverage.sv"
  `include "wrr_env.sv"
endpackage
