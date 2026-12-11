// wrr_wb_cov.sv - white-box functional coverage bound into weighted_round_robin
// Bins the DUT's own state registers (pointer_r, prio_reg[N], credit_r[N]; MAS §14.1, §18.3),
// complementing the class-based model in cov/wrr_coverage.sv, which bins the observed pins
// against the predictor's model state. Kept apart from the white-box assertion checker (sva/wrr_wb_sva.sv) so the
// coverage model and the checks can be reused, enabled or replaced independently. Bound with
// `bind weighted_round_robin` at the end of the file; the RTL is unmodified.
//
// +SB_ONLY (scoreboard-alone mutation pass, never a sign-off run) turns this sampling off,
// as it does for the class-based model: an illegal_bins hit stops the simulation in the same
// cycle, which would otherwise preempt the scoreboard's own verdict.
`timescale 1ns/1ps
module wrr_wb_cov #(parameter int N = 32, parameter int PRIORITY_W = 4, parameter int CREDIT_W = 8,
                    parameter int ID_BITS = $clog2(N)) (
  input logic                  clk,
  input logic                  rst,
  input logic                  ack,
  input logic [PRIORITY_W-1:0] prio,
  input logic [ID_BITS-1:0]    prio_id,
  input logic                  prio_upt,
  input logic [N-1:0]          gnt_w,
  input logic [ID_BITS-1:0]    gnt_id,
  input logic [ID_BITS-1:0]    pointer_r,
  input logic [PRIORITY_W-1:0] prio_reg [N-1:0],
  input logic [CREDIT_W-1:0]   credit_r [N-1:0]
);
  localparam int CREDIT_MAX = 2 ** PRIORITY_W;
  localparam int PRIO_MAX   = 2 ** PRIORITY_W - 1;
  // mid credit (2 .. CREDIT_MAX-1) needs CREDIT_MAX >= 3; at PRIORITY_W = 1 (CREDIT_MAX = 2) the
  // bin holds the unreachable CREDIT_MAX + 1 and is excluded for that build (fcov_exclusions.txt)
  localparam int WB_MID_LO  = (PRIORITY_W > 1) ? 2 : CREDIT_MAX + 1;
  localparam int WB_MID_HI  = (PRIORITY_W > 1) ? CREDIT_MAX - 1 : CREDIT_MAX + 1;
  bit sb_only = $test$plusargs("SB_ONLY");

  // ------------------------------------------------------------------------------------
  // COV-WB: functional coverage of the DUT's own state registers (white-box, bound). The
  // class-based model (cov/wrr_coverage.sv) bins observed pins in the predictor's state; these
  // groups bin the RTL registers directly. Both sample at each rising edge out of reset, and
  // read the registers as they are during the cycle (credit_r / pointer_r update 2 ns after
  // the edge in this RTL, so the edge sees the pre-update value).
  //   cg_wb_state: pointer position, pointer and credit (requestors 0 and N-1) against what the
  //                cycle did to them, and pointer transitions (COV-WB-PTR, -MOVE, -XMOVE, -STEP)
  //   cg_wb_req:   every requestor's credit level and credit transition, and the weight class
  //                held in prio_reg, sampled once per requestor per cycle (COV-WB-REQ, -PRIO,
  //                -CSTEP, -CSTEPxW). A credit transition is classified against what the
  //                previous cycle did (accepted grant, refill, nothing), so only the three legal
  //                MAS §6.2 changes are bins; every other change, and any credit above
  //                CREDIT_MAX, is an illegal bin (same rules as WB_CREDIT_*, WB_REFILL).
  // ------------------------------------------------------------------------------------
  int unsigned        n_wb_state = 0, n_wb_req = 0;   // samples, printed on the FCOV-WB lines
  logic [ID_BITS-1:0] ptr_q;                          // pointer_r in the previous sampled cycle
  bit                 ptr_q_valid = 1'b0;             // previous cycle was out of reset
  logic [CREDIT_W-1:0] cred_q [N];                    // credit_r[i] in the previous sampled cycle
  logic [PRIORITY_W-1:0] prio_q [N];                  // prio_reg[i] in the previous sampled cycle
  logic [N-1:0]       gnt_q;                          // gnt_w, ack, gnt_id, prio_upt/id/prio of the
  logic               ack_q, upt_q;                   // previous sampled cycle: what caused the
  logic [ID_BITS-1:0] gid_q, pid_q;                   // credit change seen at this edge
  logic [PRIORITY_W-1:0] pval_q;
  // credit_r[k] transition, previous cycle -> this cycle, judged against what the previous cycle
  // did (MAS §6.2): 0 kept (no accepted grant to k, no refill), 1 spent (accepted grant to k:
  // -1), 2 refilled from zero, 3 reloaded while not zero (refill cycle: prio + 1, with the
  // AMB-08 same-cycle update rule of WB_REFILL), 4 any other change (illegal), 5 credit above
  // CREDIT_MAX (illegal, WB_CREDIT_MAX).
  function automatic int unsigned credit_step(int k, int unsigned c);
    int unsigned prev = cred_q[k];
    int unsigned refw = wrr_sva_pkg::refill_weight(upt_q, pid_q, pval_q, k, prio_q[k]);
    if (c > CREDIT_MAX)                         return 5;
    if (!ptr_q_valid)                           return 0;   // first cycle out of reset: no previous cycle
    // the expected value comes from the shared rule (wrr_sva_pkg::exp_next_credit, also used by
    // WB_CREDIT_DEC / WB_CREDIT_KEEP / WB_REFILL); this function only names the kind of step
    if (gnt_q != '0 && ack_q && int'(gid_q) == k && prev == 0) return 4;   // spent with no credit
    if (c != wrr_sva_pkg::exp_next_credit(prev, gnt_q != '0, ack_q && int'(gid_q) == k, refw)) return 4;
    if (gnt_q == '0)                            return (prev == 0) ? 2 : 3;
    if (ack_q && int'(gid_q) == k)              return 1;
    return 0;
  endfunction
  // pointer_r transition, previous cycle -> this cycle, judged against what the previous cycle
  // did (MAS §6.3, same rules and AMB switches as WB_PTR_ADVANCE / WB_PTR_HOLD / WB_PTR_REFILL):
  //   0 no grant (refill or idle): pointer held (+1 under the AMB-02 switch)
  //   1 grant not accepted: pointer held (moves to winner + 1 under the AMB-09 switch)
  //   2 accepted grant to the requestor at the pointer: pointer -> winner + 1
  //   3 accepted grant to a requestor after the pointer (the scan skipped others): -> winner + 1
  //   4 accepted grant to requestor N-1: pointer wraps to 0
  //   5 any move these rules do not explain (illegal)
  function automatic int unsigned ptr_step(logic [ID_BITS-1:0] prev, logic [ID_BITS-1:0] cur);
    // expected pointer from the shared rule (wrr_sva_pkg::exp_next_ptr, also used by
    // WB_PTR_ADVANCE / WB_PTR_HOLD / WB_PTR_REFILL); this function only names the kind of step
    if (int'(cur) != wrr_sva_pkg::exp_next_ptr(N, prev, gnt_q != '0, gid_q, ack_q)) return 5;
    if (gnt_q == '0)             return 0;
    if (!ack_q)                  return 1;
    if (int'(gid_q) == N - 1)    return 4;
    return (gid_q == prev) ? 2 : 3;
  endfunction

  covergroup wb_state_cg;
    option.per_instance = 1;
    option.name = "cg_wb_state";
    cp_pointer: coverpoint pointer_r iff (!rst) { bins ptr[] = {[0:N-1]}; }          // COV-WB-PTR: every pointer position
    cp_credit_first: coverpoint credit_r[0] iff (!rst) {
      bins zero = {0}; bins one = {1}; bins mid = {[WB_MID_LO:WB_MID_HI]}; bins at_max = {CREDIT_MAX};
    }
    cp_credit_last: coverpoint credit_r[N-1] iff (!rst) {
      bins zero = {0}; bins one = {1}; bins mid = {[WB_MID_LO:WB_MID_HI]}; bins at_max = {CREDIT_MAX};
    }
    cp_ptr_move: coverpoint {gnt_w != '0, ack} iff (!rst) {                          // COV-WB-MOVE
      bins refill = {2'b00, 2'b01};   // no grant: pointer held (AMB-02)
      bins hold   = {2'b10};          // unaccepted grant: pointer held (AMB-09)
      bins move   = {2'b11};          // accepted grant: pointer -> gnt_id + 1
    }
    // COV-WB-XMOVE: what the cycle does to the pointer, with the pointer at the first, an inner
    // and the last position, and with the wrap neighbours' credit at each level.
    cp_ptr_cls: coverpoint ((pointer_r == '0) ? 0 : (int'(pointer_r) == N-1) ? 2 : 1) iff (!rst) {
      bins first = {0}; bins inner = {1}; bins last = {2};
    }
    x_ptr_move:          cross cp_ptr_cls, cp_ptr_move;
    x_credit_first_move: cross cp_credit_first, cp_ptr_move;
    x_credit_last_move:  cross cp_credit_last, cp_ptr_move;
    // COV-WB-STEP: register transition of pointer_r between consecutive cycles out of reset,
    // classified by its cause in the previous cycle (ptr_step above); an unexplained move is an
    // illegal bin, so this coverpoint also checks the pointer rule independently of the SVA.
    cp_ptr_step: coverpoint ptr_step(ptr_q, pointer_r) iff (!rst && ptr_q_valid) {
      bins held_no_grant = {0}; bins held_unaccepted = {1}; bins past_winner_at_ptr = {2};
      bins past_winner_skipped = {3}; bins wrap_after_last = {4};
      illegal_bins unexplained_move = {5};
    }
  endgroup

  covergroup wb_req_cg with function sample(int unsigned id, int unsigned ccls, int unsigned pcls, int unsigned cstep);
    option.per_instance = 1;
    option.name = "cg_wb_req";
    // COV-WB-REQ: credit level of EVERY requestor (folded id*3 + level: 0 spent, 1 last credit,
    // 2 two or more), so no requestor's credit counter goes unobserved at any level.
    cp_req_credit: coverpoint id * 3 + ccls { bins req_lvl[] = {[0:3*N-1]}; }
    // COV-WB-PRIO: weight class held in prio_reg (0 zero, 1 low, 2 high, 3 max), all requestors
    cp_prio_cls: coverpoint pcls { bins zero = {0}; bins low = {1}; bins high = {2}; bins max = {3}; }
    // COV-WB-CSTEP: credit_r[i] transition between consecutive cycles out of reset (credit_step):
    // the legal changes are bins, a change the previous cycle did not cause is illegal.
    cp_credit_step: coverpoint cstep {
      bins keep             = {0};   // no accepted grant to i, no refill
      bins spend            = {1};   // accepted grant to i: credit - 1
      bins refill_from_zero = {2};   // refill cycle: 0 -> prio + 1
      bins reload_nonzero   = {3};   // refill cycle: unspent credit reloaded to prio + 1
      illegal_bins bad_change = {4}; // any other change (credit lost, gained, or refilled to the wrong value)
      illegal_bins over_max   = {5}; // credit above CREDIT_MAX = 2^PRIORITY_W
    }
    // COV-WB-CSTEPxW: every legal credit transition with every weight class, so keep, spend,
    // refill and reload are each seen at weight 0 (single credit), low, high and the maximum
    // weight. Folded (code = transition*4 + weight class) rather than a cross, so the illegal
    // transitions stay illegal cells on every tool (same rule as cov/wrr_coverage.sv header).
    cp_cstep_prio: coverpoint cstep * 4 + pcls {
      bins keep_w[]             = {[0:3]};
      bins spend_w[]            = {[4:7]};
      bins refill_from_zero_w[] = {[8:11]};
      bins reload_nonzero_w[]   = {[12:15]};
      illegal_bins bad          = {[16:23]};
    }
  endgroup

  wb_state_cg cg_wb = new();
  wb_req_cg   cg_wb_r = new();
  always @(posedge clk) begin
    if (!rst && !sb_only) begin
      n_wb_state++;
      cg_wb.sample();
      for (int k = 0; k < N; k++) begin
        // Assigned (not initialized) each iteration: a declaration initializer inside a
        // module's always block is static and would run only once, at time zero.
        int unsigned c, pv, st;
        c  = credit_r[k];
        st = credit_step(k, c);
        // weight class: the weight the transition was decided with (previous cycle's prio_reg,
        // or the same-cycle update a refill used); the current value on the first cycle
        pv = !ptr_q_valid ? int'(prio_reg[k]) :
             (gnt_q == '0) ? int'(wrr_sva_pkg::refill_weight(upt_q, pid_q, pval_q, k, prio_q[k])) : int'(prio_q[k]);
        cg_wb_r.sample(k, (c == 0) ? 0 : (c == 1) ? 1 : 2,
                       (pv == 0) ? 0 : (pv <= PRIO_MAX/2) ? 1 : (pv < PRIO_MAX) ? 2 : 3, st);
        n_wb_req++;
      end
    end
    ptr_q       <= pointer_r;
    ptr_q_valid <= !rst;
    for (int k = 0; k < N; k++) begin cred_q[k] <= credit_r[k]; prio_q[k] <= prio_reg[k]; end
    gnt_q <= gnt_w; ack_q <= ack; gid_q <= gnt_id; upt_q <= prio_upt; pid_q <= prio_id; pval_q <= prio;
  end
  final begin
    $display("FCOV-WB %m cg_wb_state samples=%0d pct=%0.1f", n_wb_state, cg_wb.get_inst_coverage());
    $display("FCOV-WB %m cg_wb_req samples=%0d pct=%0.1f", n_wb_req, cg_wb_r.get_inst_coverage());
  end
endmodule

bind weighted_round_robin wrr_wb_cov #(.N(N), .PRIORITY_W(PRIORITY_W), .CREDIT_W(CREDIT_W), .ID_BITS(ID_BITS)) u_wb_cov (
  .clk(clk), .rst(rst), .ack(ack), .prio(prio), .prio_id(prio_id), .prio_upt(prio_upt),
  .gnt_w(gnt_w), .gnt_id(gnt_id), .pointer_r(pointer_r), .prio_reg(prio_reg), .credit_r(credit_r)
);
