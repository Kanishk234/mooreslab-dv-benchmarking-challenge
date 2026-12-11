// wrr_sva_pkg.sv - SVA bookkeeping, deliberately free of UVM (no uvm_pkg import), so the
// checkers in sva/ can be reused in any bench (formal, another simulator flow) with only
// this file. Every assertion action block calls sva_fail() before $error; every cover
// property calls sva_hit("<label>") (per-requestor covers in generate loops record the
// aggregate label and LABEL[i]). wrr_base_test adds n_sva_fail to the UVM verdict and prints one
// "SVA-COVER <label> hits=<n>" line per cover, so antecedent non-vacuity is in every log.
`timescale 1ns/1ps
// Spec-decision switches (testplan.md §1.1). Each DV decision on an ambiguous MAS clause is
// one named constant here, read by the predictor, the assertions and the starvation bound,
// so a spec-owner override is one +define and nothing else is edited by hand.
//   WRR_AMB02_PTR_ADV_ON_REFILL (default 0, AMB-02): 1 = the pointer also advances by one on
//     a refill cycle (literal §7.1 step 5 / §14.2 reading). Changes the predictor's refill
//     branch, WB_PTR_HOLD / WB_PTR_REFILL, and STARVE_BOUND (+1, testplan §1.2 step 3).
//   WRR_UPT_REFILL_USES_NEW (default 1, REQ-PRI-02): 1 = a refill in the same cycle as a
//     prio_upt to requestor i refills i from the new value (MAS §5 "applied on the next
//     refill", §17 E). 0 = from the old value. Changes the predictor and WB_REFILL.
//   WRR_AMB09_PTR_ON_UNACKED (default 0, AMB-09): 1 = the pointer moves to (i+1) mod N on
//     every cycle that shows a grant to i, accepted or not (literal §6.3 "Pointer moves to
//     (i + 1) % N for next cycle" / §7.1 step 5). Credits still change only on ack (§6.2).
//     Changes the predictor's hold branch, WB_PTR_HOLD and A_HOLD_NO_ACK.
//   WRR_ILLEGAL_ACK_ASSERT (default 0, MAS §16.2 "illegal_ack", REQ-ACK-01): 1 = ack with no
//     grant shown is an environment-contract violation, asserted by A_ACK_NO_GNT (wrr_if_sva)
//     instead of only covered by C_ACK_NO_GNT. For an integrator whose spec owner makes
//     illegal_ack a rule; TS-07 drives ack without a grant on purpose, so TS-07 is excluded
//     from a regression built with the switch on.
`ifndef WRR_ILLEGAL_ACK_ASSERT
  `define WRR_ILLEGAL_ACK_ASSERT 0
`endif
`ifndef WRR_AMB09_PTR_ON_UNACKED
  `define WRR_AMB09_PTR_ON_UNACKED 0
`endif
`ifndef WRR_AMB02_PTR_ADV_ON_REFILL
  `define WRR_AMB02_PTR_ADV_ON_REFILL 0
`endif
`ifndef WRR_UPT_REFILL_USES_NEW
  `define WRR_UPT_REFILL_USES_NEW 1
`endif
package wrr_sva_pkg;
  localparam bit AMB02_PTR_ADV_ON_REFILL = `WRR_AMB02_PTR_ADV_ON_REFILL;
  localparam bit UPT_REFILL_USES_NEW     = `WRR_UPT_REFILL_USES_NEW;
  localparam bit AMB09_PTR_ON_UNACKED    = `WRR_AMB09_PTR_ON_UNACKED;
  localparam bit ILLEGAL_ACK_ASSERT      = `WRR_ILLEGAL_ACK_ASSERT;
  // The weight a refill of requestor k uses (MAS §6.2, AMB-08 / REQ-PRI-02): the value of a
  // prio_upt to k in the refill cycle itself under the default decision, else k's stored
  // weight. One definition shared by WB_REFILL (sva/wrr_wb_sva.sv) and the coverage models
  // (tb/wrr_predictor.sv, cov/wrr_wb_cov.sv credit_step), so they cannot drift apart.
  // The predictor (tb/wrr_predictor.sv) keeps its own statement of the rule on purpose: it is
  // the independent reference model the SVA and coverage are compared against.
  function automatic int unsigned refill_weight(bit upt, int unsigned upt_id, int unsigned upt_val,
                                                int unsigned k, int unsigned stored);
    return (UPT_REFILL_USES_NEW && upt && upt_id == k) ? upt_val : stored;
  endfunction
  // Expected pointer after one cycle (MAS §6.3; AMB-02 / AMB-09 switches): an accepted grant to
  // gid moves it to (gid + 1) mod N; an unaccepted grant holds it (moves it too under AMB-09); a
  // cycle with no grant (refill or idle) holds it (+1 under AMB-02). One definition shared by
  // WB_PTR_ADVANCE / WB_PTR_HOLD / WB_PTR_REFILL (sva/wrr_wb_sva.sv), the predictor
  // (cov/wrr_coverage.sv) and ptr_step (cov/wrr_wb_cov.sv).
  function automatic int unsigned exp_next_ptr(int unsigned n, int unsigned ptr, bit granted,
                                               int unsigned gid, bit ack);
    if (!granted)                    return AMB02_PTR_ADV_ON_REFILL ? (ptr + 1) % n : ptr;
    if (ack || AMB09_PTR_ON_UNACKED) return (gid + 1) % n;
    return ptr;
  endfunction
  // Expected credit of one requestor after one cycle (MAS §6.2): a cycle with no grant refills
  // it to refill_w + 1 (refill_w from refill_weight above); an accepted grant to this requestor
  // spends one; anything else keeps it. Shared by WB_CREDIT_DEC / WB_CREDIT_KEEP / WB_REFILL,
  // the predictor and credit_step.
  function automatic int unsigned exp_next_credit(int unsigned credit, bit granted, bit acked_to_k,
                                                  int unsigned refill_w);
    if (!granted)   return refill_w + 1;
    if (acked_to_k) return credit - 1;
    return credit;
  endfunction
  int unsigned n_sva_fail = 0;
  int unsigned sva_hits[string];
  function automatic void sva_fail(); n_sva_fail++; endfunction
  function automatic void sva_hit(string label);
    if (sva_hits.exists(label)) sva_hits[label]++; else sva_hits[label] = 1;
  endfunction
endpackage
