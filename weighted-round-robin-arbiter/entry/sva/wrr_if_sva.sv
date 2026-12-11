// wrr_if_sva.sv - black-box protocol assertions on the weighted_round_robin ports
// Port-level only, valid for any implementation of WRR-MAS-001. IDs are referenced from
// testplan.md §3.2.
//
// Reset style (MAS §5/§10.2: rst is synchronous and active high). No property uses
// `disable iff (rst)`. Each property instead puts the SAMPLED value of rst in its
// antecedent (`!rst && ...`). A disable iff would also abort an evaluation whose
// consequent cycle happens to have rst high, although the state update being checked was
// a normal one. With a sampled antecedent that cycle is still checked. Reset behaviour
// itself is checked by A_RST_STATE here and by WB_RST_* / WB_SYNC_RST in wrr_wb_sva.sv.
//
// Grant structure (A_GNT_ONEHOT, A_GNT_ID, A_GNT_REQ) is gated by init_done instead of
// !rst: it is checked in every cycle after the first reset edge, reset cycles included. The
// MAS (§5, §10.2) defines reset values but no output behaviour while rst is high, so these
// assertions check only properties that hold whether or not an implementation gates its
// grant during reset. C_GNT_IN_RST shows the reset-cycle case was exercised.
//
// Every assertion has at least one cover (C_*) on its antecedent, so a pass is never
// vacuous. Failure messages carry %m and the sampled values involved.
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
  // Largest refill value (prio_max + 1, MAS §6.2/§14.2).
  localparam int CREDIT_MAX = 2 ** PRIORITY_W;
  // Worst-case progressing cycles a requestor holding req waits (testplan.md §1.2). The
  // other N-1 requestors spend at most CREDIT_MAX credits each. Then comes one refill
  // cycle (MAS §6.2, §12.2 "credit refill: 2"). Then the pointer reaches the requestor
  // within N-1 grants (MAS §6.3, §14.2 "no starvation due to pointer advancement").
  localparam int STARVE_BOUND = (N - 1) * CREDIT_MAX + 1 + (N - 2)
                              + int'(wrr_sva_pkg::AMB02_PTR_ADV_ON_REFILL);   // = wrr_pkg::STARVE_BOUND, testplan §1.2

  // lowest set bit of req: the winner when the pointer is 0 and every credit is non-zero
  wire [N-1:0] req_lsb = req & (~req + 1'b1);

  // ------------------------------------------------------------------------------------
  // Port-level model state, built only from pins.
  //  credit_known[i] : requestor i provably has credit >= 1. Set by reset (credit 1) and
  //                    by a refill (credit prio+1 >= 1). Cleared when i receives an acked
  //                    grant, because its credit may then be 0.
  //  wait_q[i]       : progressing cycles (acked grant or refill) that requestor i has
  //                    waited with req[i] held and no acked grant.
  // ------------------------------------------------------------------------------------
  // init_done: a reset edge has been seen, so the state behind the grant is defined. Read
  // in properties as its sampled value: the first edge with rst = 1 is not checked (state
  // still unknown in that cycle), every later edge is, whatever rst is.
  logic init_done = 1'b0;
  always @(posedge clk) if (rst === 1'b1) init_done <= 1'b1;

  logic [N-1:0] credit_known = '1;
  int unsigned  wait_q [N];
  always @(posedge clk) begin
    if (rst || gnt_w == '0) credit_known <= '1;
    else if (ack)           credit_known <= credit_known & ~gnt_w;
    for (int i = 0; i < N; i++) begin
      if (rst || !req[i] || (gnt_w[i] && ack)) wait_q[i] <= 0;
      else if (gnt_w == '0 || ack)             wait_q[i] <= wait_q[i] + 1;
    end
  end

  // ---------------- Input X/Z checks (REQ-GNT-04 environment side). They fire on 4-state
  // simulators only; Verilator is 2-state, so locally they are structural (testplan.md §1.4).
  // A_KNOWN_RST
  //   Intent: rst is always 0/1, including during reset
  //   Spec:   MAS §5 rst; REQ-GNT-04
  //   How:    !$isunknown(rst) at every edge, no gating
  //   Fail:   X/Z on rst
  //   Cover:  C_RST_KNOWN_HI (the check sampled rst = 1, i.e. it ran during a real reset)
  A_KNOWN_RST: assert property (@(posedge clk) !$isunknown(rst))
    else begin wrr_sva_pkg::sva_fail(); $error("%m: A_KNOWN_RST: rst=%b", $sampled(rst)); end
  C_RST_KNOWN_HI: cover property (@(posedge clk) rst === 1'b1) wrr_sva_pkg::sva_hit("C_RST_KNOWN_HI");
  // A_KNOWN_IN
  //   Intent: requests and handshakes are known out of reset
  //   Spec:   MAS §5; REQ-GNT-04 (environment side)
  //   How:    sampled !rst -> !$isunknown({req,ack,prio_upt})
  //   Fail:   an X/Z input out of reset (4-state simulators only)
  //   Cover:  C_GRANT
  A_KNOWN_IN: assert property (@(posedge clk) !rst |-> !$isunknown({req, ack, prio_upt}))
    else begin wrr_sva_pkg::sva_fail(); $error("%m: A_KNOWN_IN: req=%h ack=%b prio_upt=%b", $sampled(req), $sampled(ack), $sampled(prio_upt)); end
  // A_KNOWN_UPT
  //   Intent: priority payload is known whenever its strobe is high
  //   Spec:   MAS §5, §6.1; REQ-GNT-04
  //   How:    !rst && prio_upt -> !$isunknown({prio_id,prio})
  //   Fail:   X/Z prio_id/prio on an update
  //   Cover:  C_UPT_KNOWN
  A_KNOWN_UPT: assert property (@(posedge clk) !rst && prio_upt |-> !$isunknown({prio_id, prio}))
    else begin wrr_sva_pkg::sva_fail(); $error("%m: A_KNOWN_UPT: prio_id=%h prio=%h", $sampled(prio_id), $sampled(prio)); end

  // ---------------- Output checks
  // A_KNOWN
  //   Intent: gnt_w is never X/Z out of reset; gnt_id is never X/Z while a grant is shown
  //   Spec:   MAS §5 timing; REQ-GNT-04; AMB-04 (gnt_id is a don't-care when gnt_w == 0)
  //   How:    !rst -> !$isunknown(gnt_w)                       (A_KNOWN)
  //           !rst && gnt_w != 0 -> !$isunknown(gnt_id)        (A_KNOWN_ID)
  //   Fail:   X/Z on gnt_w, or on gnt_id during a grant
  //   Cover:  C_GRANT (A_KNOWN_ID antecedent), C_NO_GRANT (gnt_id not checked)
  A_KNOWN: assert property (@(posedge clk) !rst |-> !$isunknown(gnt_w))
    else begin wrr_sva_pkg::sva_fail(); $error("%m: A_KNOWN: gnt_w=%h out of reset", $sampled(gnt_w)); end
  A_KNOWN_ID: assert property (@(posedge clk) !rst && gnt_w != '0 |-> !$isunknown(gnt_id))
    else begin wrr_sva_pkg::sva_fail(); $error("%m: A_KNOWN_ID: gnt_id=%h with gnt_w=%h", $sampled(gnt_id), $sampled(gnt_w)); end
  C_NO_GRANT: cover property (@(posedge clk) !rst && gnt_w == '0) wrr_sva_pkg::sva_hit("C_NO_GRANT");

  // A_GNT_ONEHOT
  //   Intent: at most one requestor is granted
  //   Spec:   MAS §5 "one-hot vector"; REQ-GNT-01
  //   How:    init_done -> $onehot0(gnt_w)   (reset cycles included)
  //   Fail:   two or more gnt_w bits set
  //   Cover:  C_GRANT, C_MULTI_REQ, C_GNT_IN_RST
  A_GNT_ONEHOT: assert property (@(posedge clk) init_done |-> $onehot0(gnt_w))
    else begin wrr_sva_pkg::sva_fail(); $error("%m: A_GNT_ONEHOT: gnt_w=%h", $sampled(gnt_w)); end

  // A_GNT_ID
  //   Intent: the encoded ID names the granted requestor
  //   Spec:   MAS §16.1 gnt_w[gnt_id]==1; REQ-GNT-02
  //   How:    init_done && gnt_w!=0 -> gnt_w[gnt_id]   (reset cycles included)
  //   Fail:   gnt_id points at a bit that is 0
  //   Cover:  C_GRANT, C_GNT_IN_RST
  A_GNT_ID: assert property (@(posedge clk) init_done && gnt_w != '0 |-> gnt_w[gnt_id])
    else begin wrr_sva_pkg::sva_fail(); $error("%m: A_GNT_ID: gnt_id=%0d gnt_w=%h", $sampled(gnt_id), $sampled(gnt_w)); end

  // A_GNT_REQ
  //   Intent: only a requesting requestor is granted
  //   Spec:   MAS §6.3; REQ-GNT-03
  //   How:    init_done -> (gnt_w & ~req) == 0   (reset cycles included)
  //   Fail:   a grant to a requestor whose req is 0
  //   Cover:  C_GNT_PARTIAL, C_GNT_IN_RST
  A_GNT_REQ: assert property (@(posedge clk) init_done |-> (gnt_w & ~req) == '0)
    else begin wrr_sva_pkg::sva_fail(); $error("%m: A_GNT_REQ: gnt_w=%h req=%h", $sampled(gnt_w), $sampled(req)); end

  // A_WORK_CONSERVE
  //   Intent: no grant-free cycle while a requestor is eligible (black-box form)
  //   Spec:   MAS §6.3, §12.1; REQ-RR-02
  //   How:    pin-level credit_known[i] = provably credit>=1 (set by reset/refill, cleared by an acked grant to i); !rst && (req & credit_known)!=0 -> gnt_w!=0
  //   Fail:   no grant although such a requestor requests
  //   Cover:  C_WORK_CONSERVE, C_NO_KNOWN_CRED
  A_WORK_CONSERVE: assert property (@(posedge clk) !rst && (req & credit_known) != '0 |-> gnt_w != '0)
    else begin wrr_sva_pkg::sva_fail(); $error("%m: A_WORK_CONSERVE: no grant although req=%h has credit (known mask %h)",
                $sampled(req), $sampled(credit_known)); end

  // A_GNT_AFTER_REFILL
  //   Intent: the cycle after a refill grants any request
  //   Spec:   MAS §6.2, §12.2 refill latency 2; REQ-CRD-03
  //   How:    !rst && gnt_w==0 ##1 !rst && req!=0 -> gnt_w!=0
  //   Fail:   no grant right after a refill
  //   Cover:  C_AFTER_REFILL, C_REFILL_REQ
  A_GNT_AFTER_REFILL: assert property (@(posedge clk) !rst && gnt_w == '0 ##1 !rst && req != '0 |-> gnt_w != '0)
    else begin wrr_sva_pkg::sva_fail(); $error("%m: A_GNT_AFTER_REFILL: req=%h not granted right after a refill", $sampled(req)); end

  // A_HOLD_NO_ACK
  //   Intent: an unaccepted grant is held
  //   Spec:   MAS §6.2 "upon ack=1" (credit and pointer change only on an accepted grant); REQ-CRD-02
  //   How:    !rst && grant && !ack ##1 !rst && the winner still requests && no request bit
  //           rose -> same gnt_w. Other requestors may withdraw: with pointer and credits
  //           unchanged, the winner is still the first eligible requestor from the pointer.
  //   Fail:   the grant moves without an ack
  //   Cover:  C_HOLD, C_HOLD_WITHDRAW (others withdrew during the hold), C_HOLD_RST
  //   AMB-09: under the override (pointer moves on an unaccepted grant) a held grant may move,
  //   so the property is switched off there; WB_PTR_HOLD and the predictor check the move.
  A_HOLD_NO_ACK: assert property (@(posedge clk) disable iff (wrr_sva_pkg::AMB09_PTR_ON_UNACKED)
                                  !rst && gnt_w != '0 && !ack ##1
                                  !rst && (req & $past(gnt_w)) != '0 && (req & ~$past(req)) == '0
                                  |-> gnt_w == $past(gnt_w))
    else begin wrr_sva_pkg::sva_fail(); $error("%m: A_HOLD_NO_ACK: grant moved from %h to %h without ack", $past(gnt_w), $sampled(gnt_w)); end

  // A_RST_STATE
  //   Intent: after reset the lowest-numbered requestor wins (pointer 0, credits 1)
  //   Spec:   MAS §10.3; REQ-RST-01
  //   How:    rst ##1 !rst -> gnt_w == lowest set bit of req
  //   Fail:   first post-reset grant to another requestor
  //   Cover:  C_RST_RELEASE, C_RST_UNDER_LOAD
  A_RST_STATE: assert property (@(posedge clk) rst ##1 !rst |-> gnt_w == req_lsb)
    else begin wrr_sva_pkg::sva_fail(); $error("%m: A_RST_STATE: first grant after reset %h, expected %h (req=%h)",
                $sampled(gnt_w), $sampled(req_lsb), $sampled(req)); end

  // A_PRIO_ID_RANGE (REQ-PRI-02, MAS §16.1): environment rule, no out-of-range writes. It is
  // generated only when N is not a power of two. With N == 2**ID_BITS every prio_id value
  // is in range, so the property could not fail and is replaced by a boundary cover.
  if (N != (1 << ID_BITS)) begin : g_prio_id_range
    // A_PRIO_ID_RANGE
    //   Intent: no out-of-range priority write (environment rule)
    //   Spec:   MAS §16.1; REQ-PRI-02
    //   How:    !rst && prio_upt -> prio_id < N; generated only when N != 2**ID_BITS
    //   Fail:   prio_id >= N
    //   Cover:  C_PRIO_ID_MAX (power-of-two N)
    A_PRIO_ID_RANGE: assert property (@(posedge clk) !rst && prio_upt |-> prio_id < N)
      else begin wrr_sva_pkg::sva_fail(); $error("%m: A_PRIO_ID_RANGE: prio_id=%0d N=%0d", $sampled(prio_id), N); end
  end else begin : g_prio_id_full
    C_PRIO_ID_MAX: cover property (@(posedge clk) !rst && prio_upt && prio_id == ID_BITS'(N - 1)) wrr_sva_pkg::sva_hit("C_PRIO_ID_MAX");
  end

  // ---------------- Per-requestor bounded liveness (REQ-LIVE-01, MAS §4.1 zero-starvation,
  // §14.2). Under any ack pattern, a requestor holding req waits at most STARVE_BOUND
  // progressing cycles. Hold cycles (grant shown, no ack) are not progress and are not
  // counted, because the environment may stall the arbiter indefinitely.
  for (genvar i = 0; i < N; i++) begin : g_live
    // A_LIVE
    //   Intent: requestor i is granted within STARVE_BOUND progressing cycles
    //   Spec:   MAS §4.1, §6.2, §6.3, §14.2; REQ-LIVE-01; bound derived in testplan §1.2
    //   How:    wait_q[i] counts acked-grant/refill cycles with req[i] held and no acked grant to i; !rst && req[i] -> wait_q[i] <= STARVE_BOUND
    //   Fail:   requestor i starved beyond the bound
    //   Cover:  C_LIVE_WAITED[i], C_GNT_IDX[i]
    A_LIVE: assert property (@(posedge clk) !rst && req[i] |-> wait_q[i] <= STARVE_BOUND)
      else begin wrr_sva_pkg::sva_fail(); $error("%m: A_LIVE[%0d]: waited %0d progressing cycles, bound %0d",
                  i, $sampled(wait_q[i]), STARVE_BOUND); end
    // antecedent covers: requestor i was granted after waiting, and was granted at all
    C_LIVE_WAITED: cover property (@(posedge clk) !rst && req[i] && gnt_w[i] && ack && wait_q[i] > 0) begin wrr_sva_pkg::sva_hit("C_LIVE_WAITED"); wrr_sva_pkg::sva_hit($sformatf("C_LIVE_WAITED[%0d]", i)); end
    C_GNT_IDX:     cover property (@(posedge clk) !rst && gnt_w[i] && ack) begin wrr_sva_pkg::sva_hit("C_GNT_IDX"); wrr_sva_pkg::sva_hit($sformatf("C_GNT_IDX[%0d]", i)); end
  end

  // ---------------- Antecedent covers (one or more per assertion above)
  C_GRANT:         cover property (@(posedge clk) !rst && gnt_w != '0 && ack) wrr_sva_pkg::sva_hit("C_GRANT");                  // A_GNT_ID/ONEHOT
  C_GNT_PARTIAL:   cover property (@(posedge clk) !rst && gnt_w != '0 && req != gnt_w) wrr_sva_pkg::sva_hit("C_GNT_PARTIAL");         // A_GNT_REQ with others waiting
  C_HOLD:          cover property (@(posedge clk) !rst && gnt_w != '0 && !ack ##1 !rst && req == $past(req)) wrr_sva_pkg::sva_hit("C_HOLD"); // A_HOLD_NO_ACK
  C_HOLD_WITHDRAW: cover property (@(posedge clk) !rst && gnt_w != '0 && !ack ##1 !rst && (req & $past(gnt_w)) != '0 &&
                                   (req & ~$past(req)) == '0 && req != $past(req)) wrr_sva_pkg::sva_hit("C_HOLD_WITHDRAW"); // relaxed antecedent
  C_HOLD_RST:      cover property (@(posedge clk) !rst && gnt_w != '0 && !ack ##1 rst) wrr_sva_pkg::sva_hit("C_HOLD_RST");         // reset arrives on a held grant
  C_REFILL_REQ:    cover property (@(posedge clk) !rst && gnt_w == '0 && req != '0) wrr_sva_pkg::sva_hit("C_REFILL_REQ");            // refill with requests waiting
  C_AFTER_REFILL:  cover property (@(posedge clk) !rst && gnt_w == '0 ##1 !rst && req != '0) wrr_sva_pkg::sva_hit("C_AFTER_REFILL");   // A_GNT_AFTER_REFILL
  C_WORK_CONSERVE: cover property (@(posedge clk) !rst && (req & credit_known) != '0 && $countones(req) > 1) wrr_sva_pkg::sva_hit("C_WORK_CONSERVE"); // A_WORK_CONSERVE
  C_NO_KNOWN_CRED: cover property (@(posedge clk) !rst && req != '0 && (req & credit_known) == '0) wrr_sva_pkg::sva_hit("C_NO_KNOWN_CRED");
  C_RST_RELEASE:   cover property (@(posedge clk) rst ##1 !rst && $countones(req) > 1) wrr_sva_pkg::sva_hit("C_RST_RELEASE");          // A_RST_STATE, non-trivial lsb
  // C_ACK_NO_GNT: ack with no grant shown (MAS §16.2 lists "illegal_ack" as an optional
  // integrator check). This environment's contract allows it (REQ-ACK-01: no effect beyond the
  // refill the no-grant cycle performs anyway), so it is a cover, not an assertion. Its effect
  // is checked by WB_REFILL / WB_PTR_HOLD (wrr_wb_sva.sv) and CHK-GNT-W, and TS-07 drives it.
  C_ACK_NO_GNT:    cover property (@(posedge clk) !rst && ack && gnt_w == '0) wrr_sva_pkg::sva_hit("C_ACK_NO_GNT");
  // A_ACK_NO_GNT: the same condition as an environment assertion, generated only under the
  // spec-owner switch WRR_ILLEGAL_ACK_ASSERT (wrr_sva_pkg), for an integration that makes
  // MAS §16.2 illegal_ack a rule. Off by default (REQ-ACK-01 allows ack without a grant).
  if (wrr_sva_pkg::ILLEGAL_ACK_ASSERT) begin : g_illegal_ack
    A_ACK_NO_GNT: assert property (@(posedge clk) !rst |-> !(ack && gnt_w == '0))
      else begin wrr_sva_pkg::sva_fail(); $error("%m: A_ACK_NO_GNT: ack with no grant shown (illegal_ack, MAS §16.2)"); end
  end
  C_GNT_IN_RST:    cover property (@(posedge clk) init_done && rst && gnt_w != '0) wrr_sva_pkg::sva_hit("C_GNT_IN_RST");           // grant structure checked in a reset cycle
  C_RST_UNDER_LOAD:cover property (@(posedge clk) !rst && gnt_w != '0 && ack ##1 rst) wrr_sva_pkg::sva_hit("C_RST_UNDER_LOAD");          // reset in a busy cycle
  C_UPT_ACK:       cover property (@(posedge clk) !rst && prio_upt && ack && gnt_w != '0) wrr_sva_pkg::sva_hit("C_UPT_ACK");      // MAS §17 C
  C_UPT_KNOWN:     cover property (@(posedge clk) !rst && prio_upt) wrr_sva_pkg::sva_hit("C_UPT_KNOWN");                            // A_KNOWN_UPT
  C_MULTI_REQ:     cover property (@(posedge clk) !rst && $countones(req) > 1 && gnt_w != '0) wrr_sva_pkg::sva_hit("C_MULTI_REQ");
  C_ALL_REQ:       cover property (@(posedge clk) !rst && req == '1 && gnt_w != '0 && ack) wrr_sva_pkg::sva_hit("C_ALL_REQ");
endmodule

// Self-binding: every instance of the RTL gets the port checker, connected to its own port
// names. Black-box only: no internal signal is referenced (internal state is wrr_wb_sva's job).
bind weighted_round_robin wrr_if_sva #(.N(N), .PRIORITY_W(PRIORITY_W), .ID_BITS(ID_BITS)) u_if_sva (
  .clk(clk), .rst(rst), .req(req), .ack(ack), .prio(prio), .prio_id(prio_id), .prio_upt(prio_upt),
  .gnt_w(gnt_w), .gnt_id(gnt_id)
);
