// wrr_seq_lib.sv - stimulus sequences. Each names the test-plan rows (TS-xx) it serves.

class wrr_base_seq extends uvm_sequence #(wrr_item);
  `uvm_object_utils(wrr_base_seq)
  // Read-only view of the pins for reactive sequences (TS-04 withdraws the requestor that
  // is actually being granted). Sequences never drive through it.
  wrr_vif_t vif;
  function new(string name = "wrr_base_seq"); super.new(name); endfunction
  task pre_body();
    if (!uvm_config_db#(wrr_vif_t)::get(null, get_full_name(), "vif", vif))
      `uvm_fatal("NOVIF", "sequence: no virtual interface")
  endtask

  // One directed item (fields set explicitly).
  task cyc(bit [N-1:0] r, wrr_ack_mode_e am = ACK_IF_GNT, int unsigned n = 1,
           bit upt = 0, int unsigned id = 0, int unsigned p = 0, bit rst = 0, bit glitch = 0,
           int unsigned pct = 50);
    wrr_item it = wrr_item::type_id::create("it");
    start_item(it);
    it.req = r; it.ack_mode = am; it.cycles = n; it.ack_pct = pct;
    it.prio_upt = upt; it.prio_id = id[ID_BITS-1:0]; it.prio = p[PRIORITY_W-1:0];
    it.rst = rst; it.rst_glitch = glitch;
    finish_item(it);
  endtask

  // Write one priority without requests or acks (pure sideband cycle).
  // Note: with req = 0 the cycle is also a refill, so every credit becomes prio + 1.
  task set_prio(int unsigned id, int unsigned p); cyc('0, ACK_NONE, 1, 1, id, p); endtask
  // Write one priority while a grant to `holder` is shown and not accepted: no refill and no
  // credit change (MAS §6.2), so credits keep their reset value of 1 (MAS §17 premise).
  task set_prio_held(int unsigned id, int unsigned p, int unsigned holder = 3);
    bit [N-1:0] r = '0; r[holder] = 1'b1;
    cyc(r, ACK_NONE, 1, 1, id, p);
  endtask
  task do_reset(int unsigned n = 1);              cyc('0, ACK_NONE, n, 0, 0, 0, 1);  endtask
  task drain();                                   cyc('0, ACK_NONE, 4);              endtask
endclass

// TS-01: the MAS §17 scenarios A, B, C, D, E, using requestors 0..3 (table convention:
// inputs sampled at the edge, grant shown after it; see testplan AMB-01).
class wrr_smoke_seq extends wrr_base_seq;
  `uvm_object_utils(wrr_smoke_seq)
  // Scenario selection (failure locality, as in wrr_corner_seq). The five MAS §17 scenarios
  // are TS-01a..TS-01e (testplan §4); each starts with its own reset and a SCENARIO-BEGIN
  // marker in the log, so a failing check is attributed to the scenario that was running.
  // +SCENARIO=<A..E> runs one scenario; default "all" (regression). wrr_smoke_test scopes its
  // floors and CHK-COVER events to the selected scenario, so each one passes on its own.
  string scenario = "all";
  function new(string name = "wrr_smoke_seq"); super.new(name); endfunction
  // MAS §17 weights are written for PRIORITY_W = 4 (values up to 8). w() maps a table weight
  // to the configured width by saturating at 2^PW - 1: at PW >= 4 every table value is used
  // as written; at PW = 2 / 3 the order of the weights is kept (8 > 6 > 4 > 2 > 1 becomes
  // 3, 3, 3, 2, 1 at PW = 2) instead of truncating the high bits (8 would become 0). CHK-FAIR
  // and the predictor use the weights actually written, so the checks follow the mapping.
  function int unsigned w(int unsigned v); return (v > PRIO_MAX) ? PRIO_MAX : v; endfunction
  function bit sel(string nm, string ts);
    if (scenario != "all" && scenario != nm) return 0;
    `uvm_info("SCENARIO", $sformatf("SCENARIO-BEGIN %s (%s)", nm, ts), UVM_LOW)
    return 1;
  endfunction
  task body();
    void'($value$plusargs("SCENARIO=%s", scenario));
    // Scenario A: prio #0..#2 = 4, credits 1 after reset, req = 0110. The writes happen while
    // a grant to #3 is held, so no refill runs and every credit is still 1. #3 is never
    // accepted, so the pointer stays 0.
    if (sel("A", "TS-01a")) begin
      do_reset(1);
      set_prio_held(0, w(4)); set_prio_held(1, w(4)); set_prio_held(2, w(4));
      cyc(4'b0110, ACK_NONE);       // #1 shown, not accepted -> held
      cyc(4'b0110, ACK_IF_GNT, 2);  // #1 accepted, then #2 accepted
      cyc(4'b0110, ACK_NONE);       // #1 and #2 spent their single credit: no eligible requestor -> refill (credits 5)
      cyc(4'b0110, ACK_IF_GNT, 10); // cycle restarts with #1, weighted 5:5
    end
    // Scenario B: prio 2,2,2 ; req 0101 ; mid-stream update of #2 to 8.
    if (sel("B", "TS-01b")) begin
      do_reset(1);
      set_prio_held(0, w(2)); set_prio_held(1, w(2)); set_prio_held(2, w(2));   // credits stay 1
      cyc(4'b0101, ACK_NONE);
      cyc(4'b0101, ACK_NONE, 1, 1, 2, w(8));
      cyc(4'b0101, ACK_IF_GNT, 12);
    end
    // Scenario C: priority update during ack.
    if (sel("C", "TS-01c")) begin
      do_reset(1);
      cyc(4'b0011, ACK_IF_GNT, 1, 1, 1, w(6));
      cyc(4'b0011, ACK_IF_GNT, 12);
    end
    // Scenario D: weighted round robin, prio #0=2, #1=8, #2=1, req=111. The table's cycle 0
    // shows #1 winning first, which needs an established pointer of 1 (AMB-01). It is set up
    // here by one accepted grant to #0, which moves the pointer to 1. The table's later rows
    // (#0 granted while #1 still has credit) contradict MAS §6.3 and are not replayed
    // literally. Instead, two full rounds are run, and CHK-FAIR checks the weighted ratio
    // the scenario describes: 3 : 9 : 2 grants per round. The expected first grants are
    // #1 (pointer 1), then #2, then #0 (MAS §6.3 scan order). The scoreboard checks them
    // cycle by cycle.
    if (sel("D", "TS-01d")) begin
      do_reset(1);
      set_prio(0, w(2)); set_prio(1, w(8)); set_prio(2, w(1));
      cyc(4'b0001, ACK_IF_GNT);          // establish pointer = 1 (#0 spends one of its 3 credits)
      cyc(4'b0111, ACK_NONE);            // cycle 0 of the table: #1 wins, not yet accepted
      cyc(4'b0111, ACK_IF_GNT, 2 * 15);  // two weighted rounds: 2 + 9 + 2 grants, refill, then 3 + 9 + 2
    end
    // Scenario E: dynamic weight update under load.
    if (sel("E", "TS-01e")) begin
      do_reset(1);
      set_prio(0, w(2)); set_prio(1, w(8)); set_prio(2, w(1));
      cyc(4'b0111, ACK_NONE);
      cyc(4'b0111, ACK_IF_GNT, 1, 1, 0, w(8));
      cyc(4'b0111, ACK_NONE,   1, 1, 1, w(1));
      cyc(4'b0111, ACK_IF_GNT, 40);
    end
    drain();
  endtask
endclass

// TS-02: every priority value 0..2^PW-1 under saturated load on 4 requestors that
// straddle the wrap point (N-2, N-1, 0, 1). CHK-FAIR checks prio+1 grants per round.
class wrr_weight_sweep_seq extends wrr_base_seq;
  `uvm_object_utils(wrr_weight_sweep_seq)
  function new(string name = "wrr_weight_sweep_seq"); super.new(name); endfunction
  task body();
    bit [N-1:0] r = '0;
    int unsigned ids[4];
    // full rounds per weight setting: 3 when there are >= 8 settings, more at a narrow
    // PRIORITY_W (2 settings at PW = 1, 4 at PW = 2), so every configuration runs at least 24
    // setting-rounds and clears the same CHK-NONVACUOUS fairness floor (64 rounds)
    int unsigned rounds = (2 ** PRIORITY_W >= 8) ? 3 : 24 / (2 ** PRIORITY_W);
    ids = '{N-2, N-1, 0, 1};
    foreach (ids[i]) r[ids[i]] = 1'b1;
    for (int v = 0; v < 2 ** PRIORITY_W; v++) begin
      do_reset(1);
      foreach (ids[i]) set_prio(ids[i], (v + i) % (2 ** PRIORITY_W));   // four different weights
      cyc(r, ACK_IF_GNT, 4 * (2 ** PRIORITY_W + 1) * rounds);            // `rounds` full rounds
    end
    drain();
  endtask
endclass

// TS-03: all N requestors saturated with random weights, always accepted.
class wrr_saturate_seq extends wrr_base_seq;
  `uvm_object_utils(wrr_saturate_seq)
  int unsigned n_cycles = 3000;
  function new(string name = "wrr_saturate_seq"); super.new(name); endfunction
  task body();
    do_reset(1);
    for (int i = 0; i < N; i++) set_prio(i, $urandom_range(0, 2 ** PRIORITY_W - 1));
    cyc('1, ACK_IF_GNT, n_cycles);
    for (int i = 0; i < N; i++) set_prio(i, (i % 2) ? 2 ** PRIORITY_W - 1 : 0);  // extremes: 0 and max
    cyc('1, ACK_IF_GNT, n_cycles);
    drain();
  endtask
endclass

// TS-04: back-pressure. Random acceptance, request subsets that change while a grant
// is held, requests dropping out from under a held grant.
class wrr_backpressure_seq extends wrr_base_seq;
  `uvm_object_utils(wrr_backpressure_seq)
  function new(string name = "wrr_backpressure_seq"); super.new(name); endfunction
  task body();
    bit [N-1:0] r;
    int unsigned hold_lens[2] = '{6, 18};
    do_reset(1);
    for (int i = 0; i < N; i++) set_prio(i, $urandom_range(0, 3));
    repeat (400) begin
      r = {$urandom, $urandom};
      cyc(r, ACK_RANDOM, $urandom_range(1, 4), 0, 0, 0, 0, 0, $urandom_range(10, 90));
    end
    // Held grant, then the granted requestor withdraws. The grant must move on, and no
    // credit may be lost. The grantee is read from the pins at the end of the hold (vif is
    // read-only here), so the withdrawn requestor is the one actually being granted.
    repeat (50) begin
      bit [N-1:0] held;
      r = {$urandom, $urandom}; r[$urandom_range(0, N-1)] = 1'b1;
      cyc(r, ACK_NONE, 3);
      held = vif.gnt_w;                  // grant shown in the last hold cycle
      if (held == '0) continue;          // refill cycle: nothing is held
      cyc(r & ~held, ACK_NONE, 1);       // grantee withdraws: A_HOLD_NO_ACK antecedent is off, grant moves
      cyc(r & ~held, ACK_IF_GNT, 2);
      cyc(r, ACK_IF_GNT, 2);             // grantee returns with its credit intact (no ack was given)
    end
    // Long holds (COV-TMP-HOLD very_long): a grant shown for 16-24 cycles before it is accepted
    repeat (6) begin
      r = {$urandom, $urandom}; r[$urandom_range(0, N-1)] = 1'b1;
      cyc(r, ACK_NONE, $urandom_range(16, 24));
      cyc(r, ACK_IF_GNT, 1);
    end
    // Steady back-pressure (CHK-FAIR under stalls): every requestor requests in every cycle
    // and the consumer accepts about half of the grants, so whole rounds complete with random
    // stalls inside them. CHK-FAIR then checks prio+1 accepted grants per steady requestor per
    // round (the stalls must not cost or add a grant); the test requires >= 4 such checks.
    // 32*N cycles at 50 % acceptance give ~16*N grants, at least 4 rounds of <= 4*N grants.
    cyc('1, ACK_RANDOM, 32 * N, 0, 0, 0, 0, 0, 50);
    // Long (6 cycles) and very long (18 cycles) holds under every load class (COV-TMP-HOLDxLOAD
    // x_hold_load): one requestor, a few (2), all but one, all. The request set is constant
    // during the hold, so the grant stays on one requestor until it is accepted.
    for (int lc = 1; lc <= 4; lc++)
      foreach (hold_lens[h]) repeat (2) begin
        r = (lc == 4) ? '1 : (lc == 3) ? ~(N'(1) << $urandom_range(0, N-1)) : '0;
        if (lc == 1) r[$urandom_range(0, N-1)] = 1'b1;
        if (lc == 2) begin
          int unsigned a = $urandom_range(0, N-1);
          r[a] = 1'b1; r[(a + 1 + $urandom_range(0, N-2)) % N] = 1'b1;
        end
        cyc(r, ACK_NONE, hold_lens[h]);
        cyc(r, ACK_IF_GNT, 1);
      end
    drain();
  endtask
endclass

// TS-05: priority-update stress: updates every cycle, to the granted requestor, during
// refill cycles (the pending value must be used by the refill), with and without ack.
class wrr_prio_update_seq extends wrr_base_seq;
  `uvm_object_utils(wrr_prio_update_seq)
  function new(string name = "wrr_prio_update_seq"); super.new(name); endfunction
  task body();
    bit [N-1:0] r;
    do_reset(1);
    // sparse requests make refills frequent; update on every cycle
    repeat (1500) begin
      r = '0; r[$urandom_range(0, N-1)] = 1'b1; if ($urandom_range(0, 1)) r[$urandom_range(0, N-1)] = 1'b1;
      cyc(r, ($urandom_range(0, 3) == 0) ? ACK_NONE : ACK_IF_GNT, 1, 1,
          $urandom_range(0, N-1), $urandom_range(0, 2 ** PRIORITY_W - 1));
    end
    // update aimed at the requestor that is being granted (single requestor => it is the winner)
    for (int i = 0; i < N; i++) begin
      r = '0; r[i] = 1'b1;
      cyc(r, ACK_IF_GNT, 1, 1, i, $urandom_range(0, 2 ** PRIORITY_W - 1));
      cyc(r, ACK_IF_GNT, 3, 1, i, 2 ** PRIORITY_W - 1);
      cyc(r, ACK_IF_GNT, 20);
    end
    // update arriving exactly on a refill cycle for every value
    for (int v = 0; v < 2 ** PRIORITY_W; v++) begin
      do_reset(1);
      cyc(1, ACK_IF_GNT, 1);                 // consume #0's single credit
      cyc(1, ACK_IF_GNT, 1, 1, 0, v);        // refill cycle (no eligible) + update #0 := v
      cyc(1, ACK_IF_GNT, v + 3);             // exactly v+1 grants, then refill again
    end
    drain();
  endtask
endclass

// TS-06: reset. Synchronous reset at random points (with requests, acks and priority
// updates active in the reset cycle), back-to-back resets, and reset glitches that
// cover no clock edge (must be ignored by a synchronous reset, MAS §10.2).
class wrr_reset_seq extends wrr_base_seq;
  `uvm_object_utils(wrr_reset_seq)
  bit with_glitches = 1;
  function new(string name = "wrr_reset_seq"); super.new(name); endfunction
  task body();
    bit [N-1:0] r;
    do_reset(1);
    for (int i = 0; i < N; i++) set_prio(i, $urandom_range(0, 2 ** PRIORITY_W - 1));
    repeat (40) begin
      r = {$urandom, $urandom} | 1;
      cyc(r, ACK_IF_GNT, $urandom_range(1, 30));
      // reset with requests, ack and an update in the same cycle: update must be dropped
      cyc(r, ACK_FORCE, $urandom_range(1, 3), 1, $urandom_range(0, N-1), 9, 1);
      cyc(r, ACK_IF_GNT, $urandom_range(2, 10));   // A_RST_STATE: lowest requestor first
    end
    // COV-RST: reset arriving in each arbiter context (idle, accepted grant, held grant,
    // refill with requests), single- and multi-cycle, with a pending update and an ack.
    for (int k = 0; k < 4; k++) begin
      r = '0; r[0] = 1'b1; r[N-1] = 1'b1;
      // Refill context: start from reset so requestors 0 and N-1 both hold credit 1
      // (reset credit = 1, AMB-03). Grants #0 and #N-1 then empty them and the third cycle
      // is a refill with both still requesting, for any N and any earlier random weights.
      if (k == 3) do_reset(1);
      case (k)
        0: cyc('0, ACK_NONE, 2);                   // idle
        1: cyc(r, ACK_IF_GNT, 1);                  // grant accepted
        2: cyc(r, ACK_NONE, 2);                    // grant held
        default: cyc(r, ACK_IF_GNT, 3);            // two grants, then refill with requests (credits 1)
      endcase
      cyc(r, ACK_FORCE, (k % 2) ? 1 : 3, 1, N-1, 2 ** PRIORITY_W - 1, 1);   // reset + update + ack
      cyc(r, ACK_IF_GNT, 4);
      if (with_glitches) begin                     // same context, then a glitch
        case (k)
          0: cyc('0, ACK_NONE, 1, 0, 0, 0, 0, 1);
          1: cyc(r, ACK_IF_GNT, 1, 0, 0, 0, 0, 1);
          2: cyc(r, ACK_NONE, 1, 0, 0, 0, 0, 1);
          default: begin                         // grants #0, #N-1, refill, #0 above; then #N-1, then a refill cycle
            cyc(r, ACK_IF_GNT, 1);
            cyc(r, ACK_IF_GNT, 1, 0, 0, 0, 0, 1);
          end
        endcase
        cyc(r, ACK_IF_GNT, 4);
      end
    end
    // COV-RST low_pulse: the same four contexts, then a three-cycle reset whose second cycle
    // carries a low-going rst pulse between edges (rst stays high at every edge). A
    // synchronous reset must neither end nor restart; the predictor and the SVA see a plain
    // three-cycle reset.
    if (with_glitches) begin
      for (int k = 0; k < 4; k++) begin
        r = '0; r[0] = 1'b1; r[N-1] = 1'b1;
        if (k == 3) do_reset(1);
        case (k)
          0: cyc('0, ACK_NONE, 2);
          1: cyc(r, ACK_IF_GNT, 1);
          2: cyc(r, ACK_NONE, 2);
          default: cyc(r, ACK_IF_GNT, 3);
        endcase
        cyc(r, ACK_FORCE, 1, 0, 0, 0, 1);            // reset, first cycle
        cyc(r, ACK_FORCE, 1, 0, 0, 0, 1, 1);         // still in reset: low-going pulse between edges
        cyc(r, ACK_FORCE, 1, 0, 0, 0, 1);            // reset, third cycle
        cyc(r, ACK_IF_GNT, 4);
      end
    end
    if (with_glitches) begin
      repeat (20) begin
        r = {$urandom, $urandom} | 1;
        cyc(r, ACK_IF_GNT, $urandom_range(3, 12));
        cyc(r, ACK_IF_GNT, 1, 0, 0, 0, 0, 1);      // glitch strictly between edges
        cyc(r, ACK_IF_GNT, 6);
      end
    end
    drain();
  endtask
endclass

// TS-07: corners: ack with no grant (illegal_ack), no requests for long periods,
// single requestor at each index, pointer wrap from N-1 to 0, all requesting.
class wrr_corner_seq extends wrr_base_seq;
  `uvm_object_utils(wrr_corner_seq)
  // Scenario selection for failure locality. Every scenario starts with a CORNER-BEGIN
  // marker in the log, so a failure in the full run is attributed to its scenario.
  // +CORNER=<name> runs one scenario after the power-on reset. Names: idle_ack, single, wrap,
  // all_req, long_idle, held, load_classes. Default "all" (regression). wrr_corner_test scopes
  // its floors and CHK-COVER events to the selected scenario, so each one passes on its own.
  string corner = "all";
  function new(string name = "wrr_corner_seq"); super.new(name); endfunction
  function bit sel(string nm);
    if (corner != "all" && corner != nm) return 0;
    `uvm_info("CORNER", $sformatf("CORNER-BEGIN %s", nm), UVM_LOW)
    return 1;
  endfunction
  task body();
    bit [N-1:0] r;
    void'($value$plusargs("CORNER=%s", corner));
    do_reset(1);
    if (sel("idle_ack")) cyc('0, ACK_FORCE, 10);                       // ack while idle: no effect
    if (sel("single")) for (int i = 0; i < N; i++) begin r = '0; r[i] = 1; cyc(r, ACK_IF_GNT, 3); end
    if (sel("wrap")) begin
      r = '0; r[N/2] = 1; cyc(r, ACK_IF_GNT, 2);                     // park the pointer past N/2
      r = '0; r[0] = 1;   cyc(r, ACK_IF_GNT, 2);                     // scan wraps past N-1 to #0
      r = '0; r[N-1] = 1; r[0] = 1; cyc(r, ACK_IF_GNT, 12);          // pointer wrap: N-1 then 0
    end
    if (sel("all_req")) cyc('1, ACK_FORCE, 40);                        // all requesting, ack every cycle
    if (sel("long_idle")) cyc('0, ACK_NONE, 20);                       // long idle
    if (sel("held")) begin
      r = '0; r[N/2] = 1;
      cyc(r, ACK_FORCE, 6);
      cyc(r, ACK_NONE, 6);                                             // held forever while not accepted
    end
    // COV-CYC-LOADxEV: each load class (one, few, all-but-one, all) in each outcome:
    // held grant, accepted grants until the credits run out (refill with requests), reset.
    if (sel("load_classes")) for (int c = 0; c < 4; c++) begin
      case (c)
        0: begin r = '0; r[1] = 1'b1; end
        1: begin r = '0; r[0] = 1'b1; r[N-1] = 1'b1; end
        2: begin r = '1; r[N/2] = 1'b0; end
        default: r = '1;
      endcase
      cyc(r, ACK_NONE, 2);                         // grant_hold with this load
      cyc(r, ACK_IF_GNT, $countones(r) + 2);       // grants, then refill_req (all credits 1 after reset)
      cyc(r, ACK_IF_GNT, 1, 0, 0, 0, 1);           // reset with this load
    end
    drain();
  endtask
endclass

// TS-08: constrained-random mix of everything above (seeded).
class wrr_random_seq extends wrr_base_seq;
  `uvm_object_utils(wrr_random_seq)
  int unsigned n_items = 3000;
  bit          with_glitches = 0;
  // stream_salt != 0 reseeds this thread from (its seeded value XOR salt), so a test that
  // reuses this sequence (TS-08b) walks a different random trajectory from TS-08 at the same
  // +SEED, while each test stays reproducible from its seed.
  int unsigned stream_salt = 0;
  function new(string name = "wrr_random_seq"); super.new(name); endfunction
  task body();
    void'($value$plusargs("N_ITEMS=%d", n_items));
    if (stream_salt != 0) begin
      process pr = process::self();
      pr.srandom($urandom ^ stream_salt);
    end
    do_reset(1);
    repeat (n_items) begin
      wrr_item       it = wrr_item::type_id::create("it");
      wrr_ack_mode_e k_ack;
      bit            k_rst, k_glitch, k_upt;
      int unsigned   k_load;
      randcase 60: k_ack = ACK_IF_GNT; 25: k_ack = ACK_RANDOM; 10: k_ack = ACK_NONE; 5: k_ack = ACK_FORCE; endcase
      randcase 98: k_rst = 0; 2: k_rst = 1; endcase
      randcase 99: k_glitch = 0; 1: k_glitch = with_glitches; endcase
      randcase 70: k_upt = 0; 30: k_upt = 1; endcase
      randcase 10: k_load = 0; 30: k_load = 1; 40: k_load = 2; 20: k_load = 3; endcase
      start_item(it);
      if (!it.randomize() with {
            ack_mode == k_ack; rst == k_rst; rst_glitch == k_glitch; prio_upt == k_upt;
            k_load == 0 -> req == '0;
            k_load == 1 -> $countones(req) == 1;
            k_load == 2 -> $countones(req) inside {[2:4]};
            // k_load == 3: req is left to the solver unconstrained (dense, any pattern)
            cycles inside {[1:6]};
            // corner-weighted weight writes (TS-08): the extremes 0 and 2^PW - 1 and the end
            // requestors 0 and N - 1 each get a quarter / a tenth of the updates, the rest is uniform
            prio dist { 0 := 25, PRIO_MAX := 25, [1:((PRIO_MAX >= 2) ? PRIO_MAX - 1 : 1)] :/ 50 };   // PW = 1: 0 / 1 only
            prio_id dist { 0 := 10, (N - 1) := 10, [1:N - 2] :/ 80 };
          })
        `uvm_fatal("RAND", "randomize failed")
      finish_item(it);
    end
    drain();
  endtask
endclass

// TS-09: the tight worst-case wait (testplan §1.2), victim = requestor 0 and N-2, every weight at
// PRIO_MAX so every credit is CREDIT_MAX:
//   1. #0 spends all its credits alone                      -> pointer 1, #0 has no credit
//   2. all but #1 request: #2..#N-1 spend (N-2)*CREDIT_MAX credits while #0 waits
//   3. #1 joins and spends CREDIT_MAX credits               -> last winner #1, pointer 2
//   4. refill (pointer stays at 2, AMB-02)
//   5. #2..#N-1 are granted once each (N-2 grants), then #0.
// #0 waits (N-1)*CREDIT_MAX + 1 + (N-2) = STARVE_BOUND progressing cycles, which
// CHK-WORST-WAIT requires exactly. The second pass inserts 0..2 stalled (ack = 0) cycles
// before every progressing cycle: hold cycles are not progress and must not count.
class wrr_worst_wait_seq extends wrr_base_seq;
  `uvm_object_utils(wrr_worst_wait_seq)
  function new(string name = "wrr_worst_wait_seq"); super.new(name); endfunction
  // n progressing (acked or refill) cycles with request vector r, optionally with stalls
  task prog(bit [N-1:0] r, int unsigned n, bit stall);
    if (!stall) begin cyc(r, ACK_IF_GNT, n); return; end
    repeat (n) begin
      cyc(r, ACK_NONE, $urandom_range(0, 2));      // 0..2 stalled cycles (n = 0 drives nothing)
      cyc(r, ACK_IF_GNT, 1);
    end
  endtask
  // The scenario for victim v (requestor v + 1 plays #1's part, indices mod N). k < 0: the
  // full scenario (wait = STARVE_BOUND). k >= 0: after the refill only v and the k requestors
  // after v + 1 keep requesting, so v waits (N-1)*CREDIT_MAX + 1 + k cycles + the AMB-02 term:
  // longer than every other requestor's credits, shorter than the bound (COV-TMP-WAIT worst_case).
  task scenario(int unsigned v, bit stall, int k = -1);
    bit [N-1:0] vic = '0, nxt = '0, sub;
    vic[v] = 1'b1; nxt[(v + 1) % N] = 1'b1;
    do_reset(1);
    for (int i = 0; i < N; i++) set_prio(i, PRIO_MAX);     // idle refills: every credit = CREDIT_MAX
    drain();
    prog(vic, CREDIT_MAX, stall);                           // step 1: v spends alone
    prog(~nxt, (N - 2) * CREDIT_MAX, stall);                // step 2: all but v + 1 (v has no credit)
    if (k < 0) prog('1, CREDIT_MAX + 1 + (N - 2) + 1 + N, stall);   // steps 3-5, v's grant, margin
    else begin
      prog('1, CREDIT_MAX + 1, stall);                      // step 3 and the refill
      sub = vic;
      for (int j = 0; j < k; j++) sub[(v + 2 + j) % N] = 1'b1;
      prog(sub, k + 1 + N, stall);                          // k grants, then v
    end
    drain();
  endtask
  // Sub-scenarios TS-09a..TS-09d (testplan §4): each prints a SCENARIO-BEGIN marker, so a
  // failing check is attributed to the sub-scenario running at that cycle. +WORST=<a..d> runs
  // one alone; wrr_worst_wait_test then scopes its floors and CHK-COVER events to it.
  string worst = "all";
  function bit sel(string nm, string ts);
    if (worst != "all" && worst != nm) return 0;
    `uvm_info("SCENARIO", $sformatf("SCENARIO-BEGIN %s (%s)", nm, ts), UVM_LOW)
    return 1;
  endfunction
  task body();
    void'($value$plusargs("WORST=%s", worst));
    // victim 0 (low half) with and without stalls, then a high-half victim at the bound
    // (COV-WAIT-WHO at_bound x hi), then waits just short of the bound in each half
    if (sel("a", "TS-09a")) scenario(0, 0);
    if (sel("b", "TS-09b")) scenario(0, 1);
    if (sel("c", "TS-09c")) scenario(N - 2, 0);
    if (N >= 4 && sel("d", "TS-09d")) foreach (k_set[i]) begin
      scenario(0, 0, k_set[i]);
      scenario(N - 2, 0, k_set[i]);
    end
  endtask
  int k_set[2] = '{0, (N >= 4) ? N - 3 : 0};
endclass
