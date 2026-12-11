// wrr_predictor.sv - cycle-accurate reference model written from WRR-MAS-001
//
// Per sampled edge, with the state as it was DURING the cycle:
//   1. Grant (MAS §6.3, §7.1 steps 1-3): scan i = ptr, ptr+1, ... (mod N) for the first
//      req[i] && credit[i] > 0. Found: gnt_w = onehot(i), gnt_id = i. Otherwise no grant.
//   2. Compare with the pins (done by the scoreboard on the published wrr_pred_item).
//   3. State update at the edge:
//        rst             -> prio = 0, credit = 1, ptr = 0         (MAS §10.2/§10.3, synchronous)
//        found && ack    -> credit[i]--, ptr = (i+1) % N          (MAS §6.2, §6.3)
//        found && !ack   -> nothing changes; the grant is held    (MAS §6.2 "only ... upon ack=1"; AMB-09)
//        !found          -> credit[j] = prio_cur[j] + 1 for all j (MAS §6.2, §7.1 step 4, §8.2 REPLENISH)
//        prio_upt        -> prio[prio_id] = prio                  (MAS §6.1)
//      prio_cur includes a priority update arriving in the same cycle (MAS §5: updates
//      "can be asserted simultaneously without functional hazard"; §11.1 "at any time").
//
// Resolved ambiguities (see testplan.md): AMB-02 pointer is unchanged on a refill
// cycle (§6.3 only defines the move on a match); AMB-03 a priority of 0 refills to 1;
// AMB-09 the pointer holds on an unaccepted grant (switch WRR_AMB09_PTR_ON_UNACKED moves it).
// Every switch lives in wrr_sva_pkg, so the model and the assertions change together.
class wrr_predictor extends uvm_subscriber #(wrr_cycle_item);
  `uvm_component_utils(wrr_predictor)
  uvm_analysis_port #(wrr_pred_item) ap;

  bit [PRIORITY_W-1:0] prio_m        [N];
  bit [CREDIT_W-1:0]   credit_m      [N];   // CREDIT_W from the package (WRR_CREDIT_W define)
  bit [PRIORITY_W-1:0] refill_prio_m [N];   // weight each credit was last refilled from (coverage)
  bit [ID_BITS-1:0]    ptr_m;
  // model_valid: the model state is defined only after the first edge that samples rst = 1
  // (MAS §10.2: the state is set by a synchronous reset; before it the DUT registers are X on a
  // 4-state simulator). Items published before then carry model_valid = 0 and the scoreboard
  // does not compare them (CHK-GNT-W / CHK-GNT-ID skipped, counted as n_prereset).
  bit                  model_valid = 1'b0;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap = new("ap", this);
    model_reset();
  endfunction

  function void model_reset();
    foreach (prio_m[i])   prio_m[i]   = '0;
    foreach (credit_m[i]) credit_m[i] = CREDIT_W'(1);
    foreach (refill_prio_m[i]) refill_prio_m[i] = '0;   // reset credit 1 = prio 0 + 1
    ptr_m = '0;
  endfunction

  function void write(wrr_cycle_item t);
    wrr_pred_item p = wrr_pred_item::type_id::create("p");
    int unsigned  idx;
    p.obs        = t;
    p.ptr_before = ptr_m;
    // The grant shown in the first sampled reset cycle comes from the state before any reset,
    // which the spec leaves undefined, so that cycle is not compared: the model becomes valid
    // from the cycle after the first rst = 1 edge (later reset cycles are compared as usual,
    // their pre-reset state being known).
    p.model_valid = model_valid;
    if (t.rst === 1'b1) model_valid = 1'b1;
    p.exp_found  = 0;
    // 0. Input legality (MAS §5). The model cannot predict from an unknown reset or an
    // unknown handshake, so the cycle is flagged here rather than read as 0. An unknown rst
    // also resynchronises the model to the reset state (the DUT state is undefined after it),
    // so a single X does not cascade into a CHK-GNT-* error on every later cycle.
    if ($isunknown(t.rst))
      `uvm_error("CHK-RST-X", $sformatf("rst is X/Z at cycle %0d: model state undefined, resynchronised to reset", t.cycle))
    else if (!t.rst && $isunknown({t.req, t.ack, t.prio_upt}))
      `uvm_error("CHK-IN-X", $sformatf("unknown input out of reset at cycle %0d: req=%h ack=%b prio_upt=%b", t.cycle, t.req, t.ack, t.prio_upt))
    // 1. combinational grant from the current state
    for (int k = 0; k < N; k++) begin
      idx = (ptr_m + k) % N;
      if (t.req[idx] && credit_m[idx] != 0) begin
        p.exp_found = 1;
        break;
      end
    end
    p.exp_gnt_w  = p.exp_found ? (N'(1) << idx) : '0;
    p.exp_gnt_id = p.exp_found ? idx[ID_BITS-1:0] : '0;
    if (p.exp_found) begin
      p.credit_of_winner = credit_m[idx];
      p.prio_of_winner   = prio_m[idx];
      p.upt_hits_winner  = t.prio_upt && (t.prio_id == idx);
    end
    p.refill = !t.rst && !p.exp_found;
    // Model-state snapshot (state during this cycle, before this edge's update). The predictor
    // never reads the DUT outputs. wrr_coverage takes its round-position context (pointer,
    // credits, refill weights, stored weights) from this snapshot, so the MAS update rules are
    // stated once, here, and not restated in the coverage model.
    foreach (credit_m[j]) begin
      p.credit_snap[j]      = credit_m[j];
      p.refill_prio_snap[j] = refill_prio_m[j];
      p.prio_snap[j]        = prio_m[j];
    end
    ap.write(p);

    // 3. state update at this edge
    if (t.rst !== 1'b0) begin   // 1 or X/Z (X/Z already reported as CHK-RST-X above)
      model_reset();
      return;
    end
    if (p.exp_found) begin
      if (t.ack) begin
        credit_m[idx]--;
        ptr_m = (idx + 1) % N;
      end else if (wrr_sva_pkg::AMB09_PTR_ON_UNACKED) begin
        ptr_m = (idx + 1) % N;             // AMB-09 override: pointer moves, credit kept
      end
    end else begin
      // Refill. Both spec-decision switches live in wrr_sva_pkg (testplan §1.1).
      foreach (credit_m[j]) begin
        refill_prio_m[j] = (wrr_sva_pkg::UPT_REFILL_USES_NEW && t.prio_upt && t.prio_id == j) ? t.prio : prio_m[j];
        credit_m[j]      = CREDIT_W'(refill_prio_m[j]) + CREDIT_W'(1);
      end
      if (wrr_sva_pkg::AMB02_PTR_ADV_ON_REFILL) ptr_m = (ptr_m + 1) % N;   // AMB-02 override
    end
    if (t.prio_upt) prio_m[t.prio_id] = t.prio;
  endfunction
endclass
