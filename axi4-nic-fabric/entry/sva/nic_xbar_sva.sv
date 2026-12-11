// nic_xbar_sva.sv - Tier-2 (white-box) checkers bound into the crossbar internals.
//
// These complement the port-level checks in nic_port_sva.sv: they point at the internal
// state that a port-level failure would come from, and they check the arbitration policy
// MAS §11 states ("per-manager round-robin arbitration") directly. They are bound by module
// name, so they attach to every instance in the shipped or the fixed RTL without editing it.
//
//   nic_arb_sva   -> every `arbiter` (AW/AR arbitration per manager, B/R per subordinate port)
//   nic_xaddr_sva -> every `axi_crossbar_addr` (per-port accept counter and its ID-thread counters)
// Every checker also has live reset assertions (disable iff (1'b0)): one cycle after an edge that
// samples rst high, the grant / counters must be back at their reset value (MAS §5.4), so a
// stale grant or counter surviving reset is caught where it lives.
`timescale 1ns/1ps
`include "nic_sva_defs.svh"

// Round-robin arbiter, ARB_BLOCK=1. BLOCK_ACK (the arbiter's ARB_BLOCK_ACK, passed by the bind):
//   1: a grant is held until it is acknowledged (AW/AR/W/B arbiters);
//   0: a grant is held while the granted port keeps requesting (subordinate-port R arbiter of
//      the reference RTL, [FIX BUG-010]).
// rel = the granted port gives the grant up at this edge; free = the arbiter may choose.
// RR / BLOCK / LSB_HIGH: the arbiter's ARB_TYPE_ROUND_ROBIN, ARB_BLOCK and ARB_LSB_HIGH_PRIORITY,
// passed by the bind. The rotation checks (A_ARB_RR_BOUND, A_ARB_RR_ORDER) model a blocking
// round-robin arbiter whose rotation starts at the lowest index after the last grant
// (ARB_LSB_HIGH_PRIORITY = 1); they are generated only for that configuration (every arbiter of
// this fabric, axi_crossbar_rd.v / axi_crossbar_wr.v), and any other configuration is reported at
// elaboration instead of being checked against the wrong model.
module nic_arb_sva #(parameter int PORTS = 4, parameter bit BLOCK_ACK = 1,
                     parameter bit RR = 1, parameter bit BLOCK = 1, parameter bit LSB_HIGH = 1) (
  input logic clk, rst,
  input logic [PORTS-1:0] request, acknowledge, grant,
  input logic grant_valid,
  input logic [$clog2(PORTS)-1:0] grant_encoded
);
  default clocking cb @(posedge clk); endclocking
  // Cover hits per label and per bound instance (%m of this checker).
  function automatic void hit(string k); nic_sva_cov_pkg::sva_hit_at(k, $sformatf("%m")); endfunction
  default disable iff (rst);
  wire [PORTS-1:0] rel  = BLOCK_ACK ? (grant & acknowledge) : (grant & ~request);
  wire             held = grant_valid && rel == '0;     // the grant must stay at the next edge

  // A_ARB_ONEHOT0 | Intent: one grant at a time | Spec: MAS §11 (arbiter primitive) | How: $onehot0
  // every cycle | Fail: two sources share a channel | Cover: C_ARB_CONTEND
  // A_ARB_RST | Intent: reset clears the grant | Spec: MAS §5.4 (synchronous reset) | How: rst at an
  // edge |=> grant == 0, grant_valid == 0 (checked through reset) | Fail: a stale grant survives
  // reset and steers the first post-reset beat | Cover: AC_ARB_RST, AC_ARB_RST_BUSY
  A_ARB_RST: assert property (@(posedge clk) disable iff (1'b0) rst |=> grant == '0 && !grant_valid)
    else `NIC_SVA_FAIL("A_ARB_RST", $sformatf("after reset grant=%b grant_valid=%0b", $sampled(grant), $sampled(grant_valid)))
  AC_ARB_RST:      cover property (@(posedge clk) disable iff (1'b0) rst) hit("AC_ARB_RST");
  AC_ARB_RST_BUSY: cover property (@(posedge clk) disable iff (1'b0) rst && grant_valid) hit("AC_ARB_RST_BUSY");   // reset hit a held grant

  A_ARB_ONEHOT0: assert property ($onehot0(grant))
    else `NIC_SVA_FAIL("A_ARB_ONEHOT0", $sformatf("grant=%b", $sampled(grant)))
  // A_ARB_VALID / A_ARB_ENC | Intent: grant_valid and the encoded index agree with the one-hot grant |
  // Spec: MAS §11 | How: grant_valid == |grant; grant[grant_encoded] when valid | Fail: mux selects a
  // non-granted source | Cover: AC_ARB_VALID
  A_ARB_VALID: assert property (grant_valid == (grant != 0))
    else `NIC_SVA_FAIL("A_ARB_VALID", $sformatf("grant_valid=%0b grant=%b", $sampled(grant_valid), $sampled(grant)))
  A_ARB_ENC: assert property (grant_valid |-> grant[grant_encoded])
    else `NIC_SVA_FAIL("A_ARB_ENC", $sformatf("grant=%b encoded=%0d", $sampled(grant), $sampled(grant_encoded)))
  AC_ARB_VALID: cover property (grant_valid) hit("AC_ARB_VALID");
  // A_ARB_HOLD | Intent: a grant is held until it is released (acknowledged, or with BLOCK_ACK = 0
  // the port stops requesting): no switch under a beat or burst | Spec: MAS §11, AXI A3.2.1 | How:
  // held -> same grant next cycle | Fail: a burst or held beat loses its channel | Cover: AC_ARB_HOLD
  A_ARB_HOLD: assert property (held |=> grant == $past(grant))
    else `NIC_SVA_FAIL("A_ARB_HOLD", $sformatf("grant moved from %b to %b before it was released", $past(grant), $sampled(grant)))
  AC_ARB_HOLD: cover property (held ##1 grant_valid) hit("AC_ARB_HOLD");
  // A_ARB_NEW_REQ | Intent: a new grant goes to a requester | Spec: MAS §11 | How: grant changes to a
  // non-zero value -> that port requested in the previous cycle | Fail: phantom grant | Cover: AC_ARB_NEW
  A_ARB_NEW_REQ: assert property (grant != 0 && grant != $past(grant) |-> ($past(request) & grant) != 0)
    else `NIC_SVA_FAIL("A_ARB_NEW_REQ", $sformatf("granted %b, requests were %b", $sampled(grant), $past(request)))
  AC_ARB_NEW: cover property (grant != 0 && grant != $past(grant)) hit("AC_ARB_NEW");

  if (!(RR && BLOCK && LSB_HIGH)) begin : g_no_rr
    initial $warning("%m: arbiter is not blocking round-robin with LSB-first rotation (RR=%0b BLOCK=%0b LSB_HIGH=%0b): A_ARB_RR_BOUND / A_ARB_RR_ORDER not generated",
                     RR, BLOCK, LSB_HIGH);
  end else begin : g_rr_model
  // A_ARB_RR_BOUND (MAS §11, REQ-ARB-01): round robin is starvation free with a bounded wait.
  // While port i keeps requesting, at most PORTS-1 grants to other ports are acknowledged
  // before port i is granted.
  int unsigned waits [PORTS];
  always_ff @(posedge clk)
    if (rst) begin for (int i = 0; i < PORTS; i++) waits[i] <= 0; end
    else for (int i = 0; i < PORTS; i++)
      if (!request[i] || grant[i]) waits[i] <= 0;
      else if ((rel & ~(PORTS'(1) << i)) != 0) waits[i] <= waits[i] + 1;
  // A_ARB_RR_BOUND | Intent: round robin is starvation free | Spec: MAS §11, REQ-ARB-01, AMB-11 |
  // How: per requester, count grants to others released while it waits; must stay <= PORTS-1 |
  // Fail: starvation or a non-rotating priority | Cover: C_ARB_WAITED
  for (genvar i = 0; i < PORTS; i++) begin : g_rr
    A_ARB_RR_BOUND: assert property (waits[i] <= PORTS - 1)
      else `NIC_SVA_FAIL("A_ARB_RR_BOUND", $sformatf("port %0d waited through %0d grants to other ports", i, $sampled(waits[i])))
    C_ARB_WAITED: cover property (request[i] && waits[i] >= 1 ##1 grant[i]) hit("C_ARB_WAITED");   // served after contention
  end
  // A_ARB_RR_ORDER (MAS §11 "round-robin", REQ-ARB-01, AMB-11): the exact rotation. Whenever
  // the arbiter is free to choose at an edge (no grant held, or the held grant is acknowledged)
  // and someone requests, the next grant goes to the first requester after the most recently
  // granted port in cyclic order (port 0 first after reset). A_ARB_RR_BOUND only bounds the
  // wait; this property also fails for a fixed-priority or a skewed rotation whose wait
  // happens to stay inside the bound (mutant M5).
  // A_ARB_RR_ORDER | Intent: grants rotate in round-robin order | Spec: MAS §11, REQ-ARB-01 |
  // How: free && request != 0 |=> grant == first requester after last granted (cyclic) |
  // Fail: fixed priority, skipped or repeated port | Cover: C_ARB_RR_PASS (a lower-index port
  // requested but the rotation correctly chose a higher one)
  logic [$clog2(PORTS)-1:0] last_reg;          // most recent non-zero grant before this cycle
  logic [$clog2(PORTS)-1:0] last_now;          // ... including this cycle's grant
  always_ff @(posedge clk)
    if (rst) last_reg <= $clog2(PORTS)'(PORTS - 1);
    else if (grant_valid) last_reg <= grant_encoded;
  assign last_now = grant_valid ? grant_encoded : last_reg;
  function automatic logic [PORTS-1:0] rr_pick(logic [PORTS-1:0] req, int last);
    for (int k = 1; k <= PORTS; k++) if (req[(last + k) % PORTS]) return PORTS'(1) << ((last + k) % PORTS);
    return '0;
  endfunction
  wire arb_free = !held;
  A_ARB_RR_ORDER: assert property (arb_free && request != 0 |=> grant == rr_pick($past(request), int'($past(last_now))))
    else `NIC_SVA_FAIL("A_ARB_RR_ORDER", $sformatf("requests %b after port %0d: expected grant %b, got %b",
                       $past(request), $past(last_now), rr_pick($past(request), int'($past(last_now))), $sampled(grant)))
  C_ARB_RR_PASS: cover property (arb_free && $countones(request) >= 2 &&
                                 (request & ((PORTS'(1) << (int'(last_now) + 1)) - 1)) != 0 &&
                                 (request & ~((PORTS'(1) << (int'(last_now) + 1)) - 1)) != 0) hit("C_ARB_RR_PASS");
  end
  // C_ARB_CONTEND: two or more requesters at once (contention exercised).
  C_ARB_CONTEND: cover property ($countones(request | grant) >= 2) hit("C_ARB_CONTEND");
  C_ARB_CONTEND3: cover property ($countones(request | grant) >= 3) hit("C_ARB_CONTEND3");
  // C_ARB_ALL: every port requesting in the same cycle (full contention, TS-07c).
  C_ARB_ALL: cover property ((request | grant) == {PORTS{1'b1}}) hit("C_ARB_ALL");
endmodule

// Per-port transaction accept counter of axi_crossbar_addr. Every started transaction
// (mapped or decode error) is counted, every completion uncounted. The transactions in flight
// are also split over the ID threads (thread_count_reg[n], S_INT_THREADS = 2 here: a thread
// holds one ID and one destination), so the thread counters must sum to the accept counter.
module nic_xaddr_sva #(parameter int S_ACCEPT = 16, parameter int S = 0, parameter int THREADS = 2) (
  input logic clk, rst,
  input logic [31:0] cnt,
  input logic [31:0] thr0, thr1,           // thread_count_reg[0], [1] (thr1 tied 0 if THREADS == 1)
  input logic start, complete,
  input logic booked_start, booked_cpl     // |thread_trans_start / |thread_trans_complete
);
  default clocking cb @(posedge clk); endclocking
  // Cover hits per label and per bound instance (%m of this checker).
  function automatic void hit(string k); nic_sva_cov_pkg::sva_hit_at(k, $sformatf("%m")); endfunction
  default disable iff (rst);
  // A_XB_RST | Intent: reset empties the accept and thread counters | Spec: MAS §5.4 | How: rst at an
  // edge |=> cnt == 0 and every thread count == 0 (checked through reset) | Fail: a stale count
  // survives reset (the port would block early or underflow later) | Cover: AC_XB_RST, AC_XB_RST_BUSY
  A_XB_RST: assert property (@(posedge clk) disable iff (1'b0) rst |=> cnt == 0 && thr0 == 0 && thr1 == 0)
    else `NIC_SVA_FAIL("A_XB_RST", $sformatf("[S%0d] after reset cnt=%0d threads=%0d/%0d", S, $sampled(cnt), $sampled(thr0), $sampled(thr1)))
  AC_XB_RST:      cover property (@(posedge clk) disable iff (1'b0) rst) hit("AC_XB_RST");
  AC_XB_RST_BUSY: cover property (@(posedge clk) disable iff (1'b0) rst && cnt != 0) hit("AC_XB_RST_BUSY");   // reset with transactions in flight
  // A_XB_THR_SUM | Intent: the ID threads never hold more transactions than the port accepted |
  // Spec: MAS §8.3 (2 ID threads per port; same ID to the same manager in order) | How: thr0 + thr1
  // <= cnt every cycle. Not equality: a decode-error transaction accepted while both threads hold
  // other IDs is counted by the accept counter only (axi_crossbar_addr books a thread only if one
  // matches or is free; observed in TS-06/TS-08, cover AC_XB_THR_UNBOOKED) | Fail: a thread counter
  // that is not decremented on completion, or counts a start the port never made | Cover:
  // AC_XB_THR_BOTH, AC_XB_THR_UNBOOKED
  A_XB_THR_SUM: assert property (thr0 + thr1 <= cnt)
    else `NIC_SVA_FAIL("A_XB_THR_SUM", $sformatf("[S%0d] thread counts %0d + %0d exceed the accept counter %0d", S, $sampled(thr0), $sampled(thr1), $sampled(cnt)))
  AC_XB_THR_UNBOOKED: cover property (thr0 + thr1 < cnt) hit("AC_XB_THR_UNBOOKED");
  // A_XB_THR_EQ | Intent: every accepted transaction is accounted for exactly once, in a thread or
  // as an unbooked (decode-error) start | Spec: MAS §8.3 | How: unbooked = starts that booked no
  // thread minus completions that matched no thread; thr0 + thr1 + unbooked == cnt every cycle
  // (equality, so a missed thread booking or a lost decrement is caught, not only an excess) |
  // Fail: a start or completion lost by both the thread counters and the unbooked count | Cover:
  // AC_XB_THR_UNBOOKED (unbooked > 0)
  int unsigned unbooked;
  always_ff @(posedge clk)
    if (rst) unbooked <= 0;
    else unbooked <= unbooked + ((start && !booked_start) ? 1 : 0) - ((complete && !booked_cpl && unbooked != 0) ? 1 : 0);
  A_XB_THR_EQ: assert property (thr0 + thr1 + unbooked == cnt)
    else `NIC_SVA_FAIL("A_XB_THR_EQ", $sformatf("[S%0d] threads %0d + %0d + unbooked %0d != accept counter %0d", S, $sampled(thr0), $sampled(thr1),
                                              $sampled(unbooked), $sampled(cnt)))
  // A_XB_THR_OVF | Intent: no thread counter under- or overflows | Spec: MAS §8.3 | How: each thread
  // count <= S_ACCEPT (a decrement below 0 wraps above S_ACCEPT) | Fail: thread counter wrap |
  // Cover: AC_XB_THR_BOTH
  A_XB_THR_OVF: assert property (thr0 <= S_ACCEPT && thr1 <= S_ACCEPT)
    else `NIC_SVA_FAIL("A_XB_THR_OVF", $sformatf("[S%0d] thread counts %0d/%0d outside 0..%0d", S, $sampled(thr0), $sampled(thr1), S_ACCEPT))
  AC_XB_THR_BOTH: cover property (thr0 != 0 && thr1 != 0) hit("AC_XB_THR_BOTH");    // both ID threads in use
  // A_XB_CNT_UNDERFLOW | Intent: every completion matches a counted transaction | Spec: MAS §6
  // ("never hangs"), §8.3 | How: completion without a start -> counter non-zero | Fail: underflow
  // that blocks the port forever (BUG-003) | Cover: AC_XB_CPL
  A_XB_CNT_UNDERFLOW: assert property (complete && !start |-> cnt != 0)
    else `NIC_SVA_FAIL("A_XB_CNT_UNDERFLOW", $sformatf("[S%0d] completion with the accept counter at %0d", S, $sampled(cnt)))
  AC_XB_CPL: cover property (complete && !start) hit("AC_XB_CPL");
  // A_XB_CNT_OVERFLOW | Intent: at most S_ACCEPT transactions in flight per port | Spec: MAS §8.3 |
  // How: counter <= S_ACCEPT every cycle | Fail: accept limit not enforced | Cover: C_XB_CNT_FULL
  A_XB_CNT_OVERFLOW: assert property (cnt <= S_ACCEPT)
    else `NIC_SVA_FAIL("A_XB_CNT_OVERFLOW", $sformatf("[S%0d] accept counter %0d > S_ACCEPT %0d", S, $sampled(cnt), S_ACCEPT))
  // C_XB_CNT_FULL: the S_ACCEPT = 16 limit itself. Not reachable in this configuration (README
  // "Reachability", testplan AMB-13): a port's in-flight transactions are held by at most
  // S_THREADS = 2 ID threads, each bound to one destination, and each manager issues at most
  // M_ISSUE = 4, so cnt <= 2 x 4 = 8 for mapped traffic. Kept as a cover so the evidence shows it.
  // C_XB_CNT_EFF_LIMIT: the effective limit reached, cnt == S_THREADS x M_ISSUE = 8 (TS-05c).
  C_XB_CNT_FULL: cover property (cnt == S_ACCEPT) hit("C_XB_CNT_FULL");
  C_XB_CNT_EFF_LIMIT: cover property (cnt >= 8) hit("C_XB_CNT_EFF_LIMIT");
  C_XB_CNT_BUSY: cover property (cnt >= 4) hit("C_XB_CNT_BUSY");
  // Counter depth reached: one SVA-COVER label per level (C_XB_CNT_LVL_<n>, counted when a start
  // takes the counter to n), so the evidence shows how deep each port's accept counter went and
  // how far that is from the S_ACCEPT limit that C_XB_CNT_FULL targets.
  always @(posedge clk) if (!rst && start && !complete)
    hit($sformatf("C_XB_CNT_LVL_%02d", cnt + 1));
endmodule

bind arbiter nic_arb_sva #(.PORTS(PORTS), .BLOCK_ACK(ARB_BLOCK_ACK), .RR(ARB_TYPE_ROUND_ROBIN), .BLOCK(ARB_BLOCK),
                          .LSB_HIGH(ARB_LSB_HIGH_PRIORITY)) u_arb_sva (
  .clk(clk), .rst(rst), .request(request), .acknowledge(acknowledge), .grant(grant),
  .grant_valid(grant_valid), .grant_encoded(grant_encoded));

bind axi_crossbar_addr nic_xaddr_sva #(.S_ACCEPT(S_ACCEPT), .S(S), .THREADS(S_INT_THREADS)) u_xaddr_sva (
  .clk(clk), .rst(rst), .cnt(32'(trans_count_reg)),
  .thr0(32'(thread_count_reg[0])), .thr1((S_INT_THREADS > 1) ? 32'(thread_count_reg[S_INT_THREADS > 1 ? 1 : 0]) : 32'd0),
  .start(trans_start), .complete(trans_complete),
  .booked_start(|thread_trans_start), .booked_cpl(|thread_trans_complete));
