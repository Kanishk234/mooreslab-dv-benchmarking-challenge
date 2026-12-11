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
// any testbench drive. The monitor samples through mon_cb (#1step inputs). CHK-MON-CB below
// compares every mon_cb sample with the pins at the same edge; it is also the reference from
// inside the interface that Verilator needs to build mon_cb's sampling logic (see README
// "Simulator notes"). +define+WRR_MON_PINS makes the monitor read the pins directly instead.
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
  // Low-going pulse inside an asserted reset: rst_seen_lo is set by any falling edge of rst and
  // cleared at every clock edge, so rst_seen_lo && rst at an edge means rst dropped and came
  // back inside the cycle ending at this edge (no edge saw it low; the reset must continue).
  // Sampled by the monitor as wrr_cycle_item.rst_lo_glitch.
  bit rst_seen_lo = 1'b0;
  always @(negedge rst) rst_seen_lo = 1'b1;
  always @(posedge clk) rst_seen_lo <= 1'b0;

  clocking drv_cb @(posedge clk);
    default input #1step output #1;
    output rst, req, prio, prio_id, prio_upt;
    input  gnt_w, gnt_id;
  endclocking

  clocking mon_cb @(posedge clk);
    default input #1step;
    input rst, req, ack, prio, prio_id, prio_upt, gnt_w, gnt_id, cycle, rst_seen_hi, rst_seen_lo;
  endclocking

  // CHK-MON-CB: every mon_cb (#1step) sample must equal the pin values the DUT flops captured at
  // the same rising edge. edge_pins latches those values with non-blocking assignments at the
  // edge (right-hand sides are read before any NBA update, so they are the pre-edge values; the
  // bench drives >= 1 ns later). The comparison runs at the falling edge, when both the latch
  // and the clocking block's held sample are stable, so it does not depend on where a simulator
  // schedules the clocking event relative to the edge's NBA updates. A mismatch means the
  // clocking block sampled something else (for example the all-zero samples Verilator 5.049
  // returns when no code in the interface scope refers to the clocking block; this check is that
  // reference).
  typedef struct packed {
    logic rst; logic [N-1:0] req; logic ack; logic [PRIORITY_W-1:0] prio;
    logic [ID_BITS-1:0] prio_id; logic prio_upt; logic [N-1:0] gnt_w; logic [ID_BITS-1:0] gnt_id;
    logic [31:0] cycle; logic rst_seen_hi; logic rst_seen_lo;
  } mon_vals_t;
  mon_vals_t edge_pins;
  bit        edge_seen = 1'b0;
  always @(posedge clk) begin
    edge_pins <= '{rst, req, ack, prio, prio_id, prio_upt, gnt_w, gnt_id, cycle, rst_seen_hi, rst_seen_lo};
    edge_seen <= 1'b1;
  end
  always @(negedge clk) if (edge_seen) begin
    mon_vals_t cb;
    cb = '{mon_cb.rst, mon_cb.req, mon_cb.ack, mon_cb.prio, mon_cb.prio_id, mon_cb.prio_upt,
           mon_cb.gnt_w, mon_cb.gnt_id, mon_cb.cycle, mon_cb.rst_seen_hi, mon_cb.rst_seen_lo};
    if (cb !== edge_pins) begin
      wrr_sva_pkg::sva_fail();
      $error("%m: CHK-MON-CB: mon_cb sample differs from the pins captured at the last rising edge (t=%0t: cb req=%h gnt_w=%h cycle=%0d, pins req=%h gnt_w=%h cycle=%0d)",
             $realtime, cb.req, cb.gnt_w, cb.cycle, edge_pins.req, edge_pins.gnt_w, edge_pins.cycle);
    end
  end

  // CHK-MON-RACE: #1step sampling (mon_cb) and the pin value at the edge agree only if no DUT
  // input changes in the time step of a rising edge. TIMING_OK (wrr_pkg) proves
  // the bench's own drive times satisfy this; this check enforces it at run time for every
  // input change, whoever makes it. #0 lets a same-step posedge update t_edge first.
  realtime t_edge = -1.0;
  always @(posedge clk) t_edge = $realtime;
  always @(rst or req or ack or prio or prio_id or prio_upt) begin
    #0;
    if ($realtime == t_edge && $realtime > 0) begin
      wrr_sva_pkg::sva_fail();
      $error("%m: CHK-MON-RACE: an input changed in the time step of a rising clk edge (t=%0t); direct pin sampling would race", $realtime);
    end
  end
endinterface
