// wrr_if_sva.sv - black-box protocol assertions on the weighted_round_robin ports
// Port-level only, valid for any implementation of WRR-MAS-001. Reset-aware; every
// assertion has an antecedent cover (C_*). IDs are referenced from testplan.md.
`timescale 1ns/1ps
module wrr_if_sva #(parameter int N = 32, parameter int PRIORITY_W = 4, parameter int ID_BITS = $clog2(N)) (
  input logic                  clk,
  input logic                  rst,
  input logic [N-1:0]          req,
  input logic                  ack,
  input logic [PRIORITY_W-1:0] prio,
  input logic [ID_BITS-1:0]    prio_id,
  input logic                  prio_upt,
  input logic [N-1:0]          gnt_w,
  input logic [ID_BITS-1:0]    gnt_id
);
  // lowest set bit of req: the winner when the pointer is 0 and every credit is non-zero
  wire [N-1:0] req_lsb = req & (~req + 1'b1);

  // A_GNT_ONEHOT (REQ-GNT-01, MAS §7.2): at most one grant.
  A_GNT_ONEHOT: assert property (@(posedge clk) disable iff (rst) $onehot0(gnt_w))
    else $error("A_GNT_ONEHOT: gnt_w=%h", gnt_w);

  // A_GNT_ID (REQ-GNT-02, MAS §16.1 gnt_w[gnt_id]==1): encoded ID matches the one-hot grant.
  A_GNT_ID: assert property (@(posedge clk) disable iff (rst) gnt_w != 0 |-> gnt_w[gnt_id])
    else $error("A_GNT_ID: gnt_id=%0d gnt_w=%h", gnt_id, gnt_w);

  // A_GNT_REQ (REQ-GNT-03, MAS §6.3): only a requesting requestor can be granted.
  A_GNT_REQ: assert property (@(posedge clk) disable iff (rst) (gnt_w & ~req) == '0)
    else $error("A_GNT_REQ: grant %h to a non-requestor (req=%h)", gnt_w, req);

  // A_GNT_AFTER_REFILL (REQ-CRD-03, REQ-LAT-01, MAS §9.2/§16.1 progress): a cycle without a
  // grant replenishes every credit to prio+1 >= 1, so in the next cycle any request wins.
  A_GNT_AFTER_REFILL: assert property (@(posedge clk) disable iff (rst)
                                       gnt_w == '0 ##1 req != '0 |-> gnt_w != '0)
    else $error("A_GNT_AFTER_REFILL: requests %h not granted right after a refill", req);

  // A_HOLD_NO_ACK (REQ-CRD-02, MAS §6.2 credit only consumed "upon ack=1"): an unaccepted
  // grant does not change state, so with the same requests the same grant is shown again.
  A_HOLD_NO_ACK: assert property (@(posedge clk) disable iff (rst)
                                  gnt_w != '0 && !ack ##1 req == $past(req) |-> gnt_w == $past(gnt_w))
    else $error("A_HOLD_NO_ACK: grant moved from %h to %h without ack", $past(gnt_w), gnt_w);

  // A_RST_STATE (REQ-RST-01/02, MAS §10.3): after a synchronous reset the pointer is 0 and
  // every credit is 1, so the first grant goes to the lowest-numbered requestor.
  A_RST_STATE: assert property (@(posedge clk) rst ##1 !rst |-> gnt_w == req_lsb)
    else $error("A_RST_STATE: first grant after reset %h, expected %h", gnt_w, req_lsb);

  // A_PRIO_ID_RANGE (REQ-PRI-02, MAS §16.1): environment rule, no out-of-range writes.
  A_PRIO_ID_RANGE: assert property (@(posedge clk) disable iff (rst) prio_upt |-> prio_id < N)
    else $error("A_PRIO_ID_RANGE: prio_id=%0d", prio_id);

  // A_KNOWN (REQ-GNT-04): outputs never X/Z out of reset (meaningful on 4-state simulators).
  A_KNOWN: assert property (@(posedge clk) disable iff (rst) !$isunknown({gnt_w, gnt_id}))
    else $error("A_KNOWN: X/Z on grant outputs");

  C_GRANT:        cover property (@(posedge clk) disable iff (rst) gnt_w != 0 && ack);
  C_HOLD:         cover property (@(posedge clk) disable iff (rst) gnt_w != 0 && !ack ##1 req == $past(req));
  C_REFILL_REQ:   cover property (@(posedge clk) disable iff (rst) gnt_w == 0 && req != 0);
  C_AFTER_REFILL: cover property (@(posedge clk) disable iff (rst) gnt_w == 0 ##1 req != 0);
  C_RST_RELEASE:  cover property (@(posedge clk) rst ##1 !rst && req != 0);
  C_UPT_ACK:      cover property (@(posedge clk) disable iff (rst) prio_upt && ack && gnt_w != 0);
  C_MULTI_REQ:    cover property (@(posedge clk) disable iff (rst) $countones(req) > 1 && gnt_w != 0);
endmodule
