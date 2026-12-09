// wrr_scoreboard.sv - every-cycle grant comparison + independent fairness checker
//
//   CHK-GNT-X      gnt_w/gnt_id carry no X/Z out of reset (REQ-GNT-04). The monitor copies the
//                  pins into 4-state fields, so the check is live on 4-state simulators; on
//                  2-state Verilator it is structural (see testplan.md §1.4 X-injection plan).
//   CHK-GNT-W      gnt_w equals the spec model's one-hot grant (or 0) in every cycle
//   CHK-GNT-ID     gnt_id equals the model's winner whenever a grant is shown
//                  (both compares start at the first edge that samples rst = 1: before it the
//                  model has no defined state, p.model_valid = 0; those cycles are counted as
//                  prereset and reported, not compared)
//   CHK-FAIR       independent of the model: between two refill cycles, a requestor
//                  that requested and was acked continuously receives exactly
//                  prio+1 grants (MAS §14.2 "number of grants proportional to its
//                  priority weight"; credits = prio + 1). Checked on every refill.
//                  Held (unaccepted) grants do not exempt a round: a steady requestor stays
//                  eligible until its credits are spent, and credits change only on ack or
//                  refill (MAS §6.2), so it gets exactly prio+1 grants under any ack pattern.
//                  Only the requestor itself dropping req, a priority write to it, or a reset
//                  exempts it.
//   CHK-STARVE     no requestor waits more than STARVE_LIMIT cycles with req held
//                  high while acks keep being given (MAS §4.1 zero-starvation)
//   CHK-WORST-WAIT the longest wait observed equals cfg.expect_max_wait (directed TS-09, which
//                  builds the MAS worst case); the value is always reported
//   CHK-NONVACUOUS at least cfg.min_grants acked grants were checked
//   CHK-DRAIN      at end of test (every sequence ends with drain(): req = 0) no requestor is
//                  still waiting and no grant is still shown; the last item was observed
class wrr_scoreboard extends uvm_subscriber #(wrr_pred_item);
  `uvm_component_utils(wrr_scoreboard)
  wrr_env_cfg cfg;

  int unsigned n_cycles, n_grants_acked, n_refills, n_mismatch, n_fair_checks, n_x, n_prereset;

  // fairness bookkeeping (per round = interval between refills)
  int unsigned        round_grants [N];
  bit                 round_steady [N];   // requested every cycle of the round, prio unchanged, no reset
  bit [PRIORITY_W-1:0] round_prio  [N];
  bit                 round_valid;
  int unsigned        wait_cycles  [N];
  int unsigned        max_wait, max_wait_id;
  bit [N-1:0]         last_gnt_w;         // CHK-DRAIN: state of the last observed cycle
  bit                 last_rst;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void start_round(wrr_pred_item p);
    // Priorities for the new round are the values the refill used: a same-cycle update to i
    // counts only under the default AMB-08 decision (wrr_sva_pkg::UPT_REFILL_USES_NEW = 1);
    // with the switch at 0 the refill used the old weight, and so does the fairness check.
    foreach (round_grants[i]) begin
      round_grants[i] = 0;
      round_steady[i] = 1;
      round_prio[i]   = (wrr_sva_pkg::UPT_REFILL_USES_NEW && p.obs.prio_upt && p.obs.prio_id == i) ? p.obs.prio : shadow_prio[i];
    end
    round_valid = 1;
  endfunction

  // A shadow of the priority registers built only from observed prio_upt/rst.
  bit [PRIORITY_W-1:0] shadow_prio [N];

  function void write(wrr_pred_item p);
    wrr_cycle_item t = p.obs;
    n_cycles++;
    last_gnt_w = t.gnt_w; last_rst = t.rst;
    if (!p.model_valid) begin n_prereset++; return; end   // power-up, before the first reset

    // ---------------- CHK-GNT-X (outputs known out of reset; compares below assume 0/1)
    // gnt_id is checked only while a grant is shown (AMB-04, same rule as A_KNOWN_ID)
    if (!t.rst && ($isunknown(t.gnt_w) || (t.gnt_w != '0 && $isunknown(t.gnt_id)))) begin
      n_x++; n_mismatch++;
      `uvm_error("CHK-GNT-X", $sformatf("%s : X/Z on grant outputs out of reset", t.convert2string()))
    end else
    // ---------------- CHK-GNT-W / CHK-GNT-ID
    if (t.gnt_w !== p.exp_gnt_w) begin
      n_mismatch++;
      `uvm_error("CHK-GNT-W", $sformatf("%s : expected gnt_w=%h (ptr=%0d)", t.convert2string(), p.exp_gnt_w, p.ptr_before))
    end else if (p.exp_found && t.gnt_id !== p.exp_gnt_id) begin
      n_mismatch++;
      `uvm_error("CHK-GNT-ID", $sformatf("%s : expected gnt_id=%0d", t.convert2string(), p.exp_gnt_id))
    end
    if (p.exp_found && t.ack && !t.rst) n_grants_acked++;

    // ---------------- CHK-FAIR (uses only pins + shadow priorities)
    if (t.rst) begin
      round_valid = 0;
      foreach (shadow_prio[i]) shadow_prio[i] = '0;
      foreach (wait_cycles[i]) wait_cycles[i] = 0;
      return;
    end
    if (round_valid) begin
      foreach (round_steady[i]) if (!t.req[i] || (t.prio_upt && t.prio_id == i)) round_steady[i] = 0;
      if (t.gnt_w != 0 && t.ack) round_grants[t.gnt_id]++;
    end
    if (t.gnt_w == 0) begin   // refill edge: close the previous round, open a new one
      n_refills++;
      if (round_valid)
        foreach (round_grants[i])
          if (round_steady[i]) begin
            n_fair_checks++;
            if (round_grants[i] != round_prio[i] + 1)
              `uvm_error("CHK-FAIR", $sformatf("@%0d requestor %0d held req for a whole round with prio=%0d but got %0d grants (expected %0d)",
                                               t.cycle, i, round_prio[i], round_grants[i], round_prio[i] + 1))
          end
      start_round(p);
    end

    // ---------------- CHK-STARVE
    foreach (wait_cycles[i]) begin
      if (t.req[i] && !(t.gnt_w[i] && t.ack)) begin
        if (t.ack || t.gnt_w == 0) wait_cycles[i]++;     // count only cycles where the arbiter makes progress
        if (wait_cycles[i] == cfg.starve_limit)
          `uvm_error("CHK-STARVE", $sformatf("@%0d requestor %0d waited %0d progressing cycles without a grant",
                                             t.cycle, i, wait_cycles[i]))
      end else begin
        if (t.req[i] && wait_cycles[i] > max_wait) begin max_wait = wait_cycles[i]; max_wait_id = i; end
        wait_cycles[i] = 0;
      end
    end

    if (t.prio_upt) shadow_prio[t.prio_id] = t.prio;
  endfunction

  function void check_phase(uvm_phase phase);
    if (cfg.expect_max_wait && max_wait != cfg.expect_max_wait)
      `uvm_error("CHK-WORST-WAIT", $sformatf("longest wait %0d progressing cycles (requestor %0d), expected %0d (bound %0d)",
                                             max_wait, max_wait_id, cfg.expect_max_wait, STARVE_BOUND))
    if (n_grants_acked < cfg.min_grants)
      `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d acked grants checked, test requires >= %0d", n_grants_acked, cfg.min_grants))
    // CHK-DRAIN: nothing pending at end of test
    if (n_cycles == 0)
      `uvm_error("CHK-DRAIN", "no cycle was observed")
    else if (!last_rst) begin
      if (last_gnt_w != 0)
        `uvm_error("CHK-DRAIN", $sformatf("grant gnt_w=%h still shown at end of test (sequence did not drain)", last_gnt_w))
      foreach (wait_cycles[i]) if (wait_cycles[i] != 0)
        `uvm_error("CHK-DRAIN", $sformatf("requestor %0d still waiting at end of test (%0d progressing cycles)", i, wait_cycles[i]))
    end
    if (cfg.min_fair_checks && n_fair_checks < cfg.min_fair_checks)
      `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d fairness rounds checked, test requires >= %0d", n_fair_checks, cfg.min_fair_checks))
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SB", $sformatf("cycles=%0d prereset=%0d acked_grants=%0d refills=%0d mismatches=%0d x_errors=%0d fairness_checks=%0d max_wait=%0d(id %0d, bound %0d)",
                              n_cycles, n_prereset, n_grants_acked, n_refills, n_mismatch, n_x, n_fair_checks, max_wait, max_wait_id, STARVE_BOUND), UVM_NONE)
  endfunction
endclass
