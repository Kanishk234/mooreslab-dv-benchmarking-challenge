// wrr_if.sv - pin interface for weighted_round_robin (WRR-MAS-001 §5)
//
// Timing contract (MAS §5 "Timing Description", §9.1, §10.2):
//   * Inputs are sampled on the rising edge of clk; reset is synchronous, active high.
//   * gnt_w/gnt_id are combinational from req and the current state ("valid during the
//     same cycle as their corresponding inputs", MAS §5, stage 0 in §9.1).
//   * ack accepts the grant shown in the same cycle; credits/pointer update at the edge.
//
// Driver timing: req/prio*/rst change 1 ns after the edge (drv_cb). The ack responder
// looks at the settled grant ACK_DLY_NS (wrr_pkg) after the edge and drives ack for that
// same cycle (a consumer can only accept a grant it has seen). The monitor reads the pins
// at the rising edge in the active region, before the DUT's NBA updates and >= 1 ns before
// any testbench drive, i.e. the values the DUT flops capture (equivalent to a #1step
// clocking input; mon_cb is kept but not used, see README "Simulator notes").
`timescale 1ns/1ps
interface wrr_if #(parameter int N = 32, parameter int PRIORITY_W = 4,
                   parameter int ID_BITS = $clog2(N)) (input logic clk);
  logic                  rst;
  logic [N-1:0]          req;
  logic                  ack;
  logic [PRIORITY_W-1:0] prio;
  logic [ID_BITS-1:0]    prio_id;
  logic                  prio_upt;
  logic [N-1:0]          gnt_w;
  logic [ID_BITS-1:0]    gnt_id;

  int unsigned cycle = 0;
  always @(posedge clk) cycle <= cycle + 1;

  // Pin-level reset-glitch detector (REQ-RST-02, MAS §10.2). rst_seen_hi is set by any rising
  // edge of rst and cleared at every clock edge. At a rising clk edge, rst_seen_hi && !rst
  // (read before the clearing NBA) means rst rose and fell inside the cycle that ends at this
  // edge, so no edge sampled it: a synchronous design must ignore it. The monitor samples
  // this as wrr_cycle_item.rst_glitch.
  bit rst_seen_hi = 1'b0;
  always @(posedge rst) rst_seen_hi = 1'b1;
  always @(posedge clk) rst_seen_hi <= 1'b0;
  function automatic bit glitch_now(); return rst_seen_hi && !rst; endfunction

  clocking drv_cb @(posedge clk);
    default input #1step output #1;
    output rst, req, prio, prio_id, prio_upt;
    input  gnt_w, gnt_id;
  endclocking

  clocking mon_cb @(posedge clk);
    default input #1step;
    input rst, req, ack, prio, prio_id, prio_upt, gnt_w, gnt_id, cycle;
  endclocking
endinterface
