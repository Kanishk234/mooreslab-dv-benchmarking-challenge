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
`ifndef WRR_AMB02_PTR_ADV_ON_REFILL
  `define WRR_AMB02_PTR_ADV_ON_REFILL 0
`endif
`ifndef WRR_UPT_REFILL_USES_NEW
  `define WRR_UPT_REFILL_USES_NEW 1
`endif
package wrr_sva_pkg;
  localparam bit AMB02_PTR_ADV_ON_REFILL = `WRR_AMB02_PTR_ADV_ON_REFILL;
  localparam bit UPT_REFILL_USES_NEW     = `WRR_UPT_REFILL_USES_NEW;
  int unsigned n_sva_fail = 0;
  int unsigned sva_hits[string];
  function automatic void sva_fail(); n_sva_fail++; endfunction
  function automatic void sva_hit(string label);
    if (sva_hits.exists(label)) sva_hits[label]++; else sva_hits[label] = 1;
  endfunction
endpackage
