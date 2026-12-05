// wrr_scoreboard.sv - every-cycle grant comparison + independent fairness checker
//
//   CHK-GNT-W      gnt_w equals the spec model's one-hot grant (or 0) in every cycle
//   CHK-GNT-ID     gnt_id equals the model's winner whenever a grant is shown
//   CHK-FAIR       independent of the model: between two refill cycles, a requestor
//                  that requested and was acked continuously receives exactly
//                  prio+1 grants (MAS §14.2 "number of grants proportional to its
//                  priority weight"; credits = prio + 1). Checked on every refill.
//   CHK-STARVE     no requestor waits more than STARVE_LIMIT cycles with req held
//                  high while acks keep being given (MAS §4.1 zero-starvation)
//   CHK-NONVACUOUS at least cfg.min_grants acked grants were checked
class wrr_scoreboard extends uvm_subscriber #(wrr_pred_item);
  `uvm_component_utils(wrr_scoreboard)
  wrr_env_cfg cfg;

  int unsigned n_cycles, n_grants_acked, n_refills, n_mismatch, n_fair_checks;

  // fairness bookkeeping (per round = interval between refills)
  int unsigned        round_grants [N];
  bit                 round_steady [N];   // requested every cycle of the round, prio unchanged, no reset
  bit [PRIORITY_W-1:0] round_prio  [N];
  bit                 round_valid;
  int unsigned        wait_cycles  [N];

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void start_round(wrr_pred_item p);
    // Priorities for the new round are the values the refill used.
    foreach (round_grants[i]) begin
      round_grants[i] = 0;
      round_steady[i] = 1;
      round_prio[i]   = (p.obs.prio_upt && p.obs.prio_id == i) ? p.obs.prio : shadow_prio[i];
    end
    round_valid = 1;
  endfunction

  // A shadow of the priority registers built only from observed prio_upt/rst.
  bit [PRIORITY_W-1:0] shadow_prio [N];

  function void write(wrr_pred_item p);
    wrr_cycle_item t = p.obs;
    n_cycles++;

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
      if (t.gnt_w != 0 && !t.ack) foreach (round_steady[i]) round_steady[i] = 0; // back-pressure: skip this round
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
      end else wait_cycles[i] = 0;
    end

    if (t.prio_upt) shadow_prio[t.prio_id] = t.prio;
  endfunction

  function void check_phase(uvm_phase phase);
    if (n_grants_acked < cfg.min_grants)
      `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d acked grants checked, test requires >= %0d", n_grants_acked, cfg.min_grants))
    if (cfg.min_fair_checks && n_fair_checks < cfg.min_fair_checks)
      `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d fairness rounds checked, test requires >= %0d", n_fair_checks, cfg.min_fair_checks))
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SB", $sformatf("cycles=%0d acked_grants=%0d refills=%0d mismatches=%0d fairness_checks=%0d",
                              n_cycles, n_grants_acked, n_refills, n_mismatch, n_fair_checks), UVM_NONE)
  endfunction
endclass
