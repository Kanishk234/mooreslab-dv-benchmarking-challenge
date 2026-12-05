// wrr_seq_lib.sv - stimulus sequences. Each names the test-plan rows (TS-xx) it serves.

class wrr_base_seq extends uvm_sequence #(wrr_item);
  `uvm_object_utils(wrr_base_seq)
  function new(string name = "wrr_base_seq"); super.new(name); endfunction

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
  task set_prio(int unsigned id, int unsigned p); cyc('0, ACK_NONE, 1, 1, id, p); endtask
  task do_reset(int unsigned n = 1);              cyc('0, ACK_NONE, n, 0, 0, 0, 1);  endtask
  task drain();                                   cyc('0, ACK_NONE, 4);              endtask
endclass

// TS-01: the MAS §17 scenarios A, B, C, E, using requestors 0..3 (table convention:
// inputs sampled at the edge, grant shown after it; see testplan AMB-01).
class wrr_smoke_seq extends wrr_base_seq;
  `uvm_object_utils(wrr_smoke_seq)
  function new(string name = "wrr_smoke_seq"); super.new(name); endfunction
  task body();
    // Scenario A: prio #0..#2 = 4, credits 1 after reset, req = 0110.
    do_reset(1);
    set_prio(0, 4); set_prio(1, 4); set_prio(2, 4);
    cyc(4'b0110, ACK_NONE);       // #1 shown, not accepted -> held
    cyc(4'b0110, ACK_IF_GNT, 2);  // #1 accepted, then #2 accepted
    cyc(4'b0110, ACK_NONE);       // no eligible requestor -> refill (credits 5)
    cyc(4'b0110, ACK_IF_GNT, 10); // cycle restarts with #1, weighted 5:5
    // Scenario B: prio 2,2,2 ; req 0101 ; mid-stream update of #2 to 8.
    do_reset(1);
    set_prio(0, 2); set_prio(1, 2); set_prio(2, 2);
    cyc(4'b0101, ACK_NONE);
    cyc(4'b0101, ACK_NONE, 1, 1, 2, 8);
    cyc(4'b0101, ACK_IF_GNT, 12);
    // Scenario C: priority update during ack.
    do_reset(1);
    cyc(4'b0011, ACK_IF_GNT, 1, 1, 1, 6);
    cyc(4'b0011, ACK_IF_GNT, 12);
    // Scenario E: dynamic weight update under load.
    do_reset(1);
    set_prio(0, 2); set_prio(1, 8); set_prio(2, 1);
    cyc(4'b0111, ACK_NONE);
    cyc(4'b0111, ACK_IF_GNT, 1, 1, 0, 8);
    cyc(4'b0111, ACK_NONE,   1, 1, 1, 1);
    cyc(4'b0111, ACK_IF_GNT, 40);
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
    ids = '{N-2, N-1, 0, 1};
    foreach (ids[i]) r[ids[i]] = 1'b1;
    for (int v = 0; v < 2 ** PRIORITY_W; v++) begin
      do_reset(1);
      foreach (ids[i]) set_prio(ids[i], (v + i) % (2 ** PRIORITY_W));   // four different weights
      cyc(r, ACK_IF_GNT, 4 * (2 ** PRIORITY_W + 1) * 3);                 // ~3 full rounds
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
    do_reset(1);
    for (int i = 0; i < N; i++) set_prio(i, $urandom_range(0, 3));
    repeat (400) begin
      r = {$urandom, $urandom};
      cyc(r, ACK_RANDOM, $urandom_range(1, 4), 0, 0, 0, 0, 0, $urandom_range(10, 90));
    end
    // held grant, then the granted requestor withdraws (grant must move on, no credit lost)
    repeat (50) begin
      r = {$urandom, $urandom};
      cyc(r, ACK_NONE, 3);
      cyc(r & (r - 1), ACK_IF_GNT, 2);   // drop the lowest requestor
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
  function new(string name = "wrr_corner_seq"); super.new(name); endfunction
  task body();
    bit [N-1:0] r;
    do_reset(1);
    cyc('0, ACK_FORCE, 10);                        // ack while idle: no effect
    for (int i = 0; i < N; i++) begin r = '0; r[i] = 1; cyc(r, ACK_IF_GNT, 3); end
    r = '0; r[N-1] = 1; r[0] = 1;                  // wrap: N-1 then 0
    cyc(r, ACK_IF_GNT, 12);
    cyc('1, ACK_FORCE, 40);                        // all requesting, ack every cycle
    cyc('0, ACK_NONE, 20);                         // long idle
    r = '0; r[N/2] = 1;
    cyc(r, ACK_FORCE, 6);
    cyc(r, ACK_NONE, 6);                           // held forever while not accepted
    drain();
  endtask
endclass

// TS-08: constrained-random mix of everything above (seeded).
class wrr_random_seq extends wrr_base_seq;
  `uvm_object_utils(wrr_random_seq)
  int unsigned n_items = 3000;
  bit          with_glitches = 0;
  function new(string name = "wrr_random_seq"); super.new(name); endfunction
  task body();
    void'($value$plusargs("N_ITEMS=%d", n_items));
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
            cycles inside {[1:6]};
          })
        `uvm_fatal("RAND", "randomize failed")
      if (k_load == 3) it.req = {$urandom, $urandom};
      finish_item(it);
    end
    drain();
  endtask
endclass
