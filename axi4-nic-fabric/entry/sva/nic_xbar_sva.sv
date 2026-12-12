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

// ---------------------------------------------------------------------------------------------
// nic_xb_order_sva - manager-attributed response order at one crossbar subordinate interface
// (MAS §8.3, AXI A5.3, REQ-ORD-01). Bound once per interface and direction (axi_crossbar_wr /
// axi_crossbar_rd, s_ifaces[K]). A B carries no payload that tells two same-ID writes apart, so
// the port-level checkers cannot see which write a B answers; inside the crossbar the B / R
// arbiter's grant names the manager the response came from. The checker records every
// transaction the interface issues (ID, destination: the address decoder's a_select, or M_COUNT
// for a decode error answered by the crossbar's own DECERR responder; ARLEN for reads) in issue
// order, and at each response retires the oldest transaction of that ID at the granting
// destination. Same-ID transactions to different managers may complete in either order (AMB-04),
// so the order rule is per destination; the DECERR responder is part of the fabric, so a DECERR
// response must be the oldest outstanding transaction of its ID, and a manager's response must
// not overtake an older same-ID DECERR (AXI A5.3; BUG-009).
//   A_XB_B_ORDER / A_XB_R_ORDER | Intent: a response comes from a destination that has an
//   outstanding transaction of that ID, and retires the oldest one there; DECERR keeps full same-ID
//   order | Spec: MAS §8.3, AXI A5.3, AMB-04, BUG-009 | How: per-ID slots with issue sequence
//   numbers; at a B handshake (R beat) the grant must name the destination of an outstanding slot
//   of that ID; for the DECERR responder no older slot of the ID may exist, and for a manager no
//   older DECERR slot | Fail: a B / R from a manager the transaction never went to, a response with
//   nothing outstanding, a DECERR overtaking an older same-ID transaction or overtaken by one |
//   Cover: C_XB_B_BEHIND / C_XB_R_BEHIND (a younger same-ID transaction queued at the same
//   destination), C_XB_B_DECERR / C_XB_R_DECERR
//   A_XB_R_LEN | Intent: the oldest same-ID read at the granting destination gets exactly ARLEN+1
//   beats | Spec: AXI A3.4.1, MAS §8.3 | How: beat counter per ID and destination; RLAST exactly on
//   beat ARLEN | Fail: a burst cut short or run long, or beats of a younger same-ID read at that
//   manager returned first (lengths differ) | Cover: C_XB_R_BEHIND
module nic_xb_order_sva #(parameter int K = 0, parameter bit RD = 0, parameter int M_COUNT = 3,
                          parameter int IDW = 4, parameter int DEPTH = 24) (
  input logic clk, rst,
  input logic a_hs,                 // address decoder handed a mapped transaction to the manager mux
  input logic [3:0] a_sel,          // its manager
  input logic d_hs,                 // decode-error transaction handed to the crossbar's DECERR responder
  input logic [IDW-1:0] a_id,       // the transaction's ID (held at the interface input until accepted)
  input logic [7:0] a_len,          // ARLEN (reads)
  input logic r_hs, r_last,         // B handshake / R beat handshake, RLAST
  input logic [IDW-1:0] r_id,
  input logic [3:0] gnt             // B / R arbiter grant: manager index, M_COUNT = DECERR responder
);
  default clocking cb @(posedge clk); endclocking
  function automatic void hit(string k); nic_sva_cov_pkg::sva_hit_at(k, $sformatf("%m")); endfunction
  default disable iff (rst);
  localparam int NID = 1 << IDW;
  localparam logic [3:0] DEC = 4'(M_COUNT);
  bit          sv  [NID][DEPTH];
  logic [3:0]  sd  [NID][DEPTH];
  logic [7:0]  sl  [NID][DEPTH];
  int unsigned sq  [NID][DEPTH];
  int unsigned bt  [NID][4 + 1];     // beats returned so far for the head read at each destination
  int unsigned seq;
  wire push = a_hs || d_hs;
  wire [3:0] push_dst = d_hs ? DEC : a_sel;
  // Oldest outstanding slot of ID i at destination d (-1: none), and oldest of ID i anywhere.
  function automatic int oldest_at(logic [IDW-1:0] i, logic [3:0] d);
    int c = -1;
    for (int k = 0; k < DEPTH; k++) if (sv[i][k] && sd[i][k] == d && (c < 0 || sq[i][k] < sq[i][c])) c = k;
    return c;
  endfunction
  function automatic int oldest_any(logic [IDW-1:0] i, bit dec_only);
    int c = -1;
    for (int k = 0; k < DEPTH; k++) if (sv[i][k] && (!dec_only || sd[i][k] == DEC) && (c < 0 || sq[i][k] < sq[i][c])) c = k;
    return c;
  endfunction
  function automatic int n_out(logic [IDW-1:0] i, logic [3:0] d, bit any_d);
    int n = 0;
    for (int k = 0; k < DEPTH; k++) if (sv[i][k] && (any_d || sd[i][k] == d)) n++;
    return n;
  endfunction
  function automatic bit two_dest(logic [IDW-1:0] i);
    for (int k = 0; k < DEPTH; k++) for (int j = 0; j < DEPTH; j++)
      if (sv[i][k] && sv[i][j] && sd[i][k] != sd[i][j]) return 1;
    return 0;
  endfunction
  int h, h_any, h_dec;
  always_comb begin h = oldest_at(r_id, gnt); h_any = oldest_any(r_id, 1'b0); h_dec = oldest_any(r_id, 1'b1); end
  // The response is legal for the ordering rule: from a destination holding the ID, and
  // DECERR <-> same-ID order kept (no older slot for a DECERR, no older DECERR for a manager).
  wire ord_ok = h >= 0 && (gnt == DEC ? sq[r_id][h] == sq[r_id][h_any] : (h_dec < 0 || sq[r_id][h_dec] > sq[r_id][h]));
  wire retire = r_hs && h >= 0 && (!RD || r_last);
  always_ff @(posedge clk)
    if (rst) begin
      for (int i = 0; i < NID; i++) begin
        for (int k = 0; k < DEPTH; k++) sv[i][k] <= 1'b0;
        for (int d = 0; d <= 4; d++) bt[i][d] <= 0;
      end
      seq <= 0;
    end else begin
      if (r_hs && h >= 0) begin
        if (retire) begin sv[r_id][h] <= 1'b0; bt[r_id][gnt] <= 0; end
        else bt[r_id][gnt] <= bt[r_id][gnt] + 1;
      end
      if (push) begin
        int f = -1;
        for (int k = DEPTH - 1; k >= 0; k--) if (!sv[a_id][k] && !(retire && r_id == a_id && h == k)) f = k;
        if (f >= 0) begin sv[a_id][f] <= 1'b1; sd[a_id][f] <= push_dst; sl[a_id][f] <= a_len; sq[a_id][f] <= seq; end
        seq <= seq + 1;
      end
    end
  if (!RD) begin : g_b
    A_XB_B_ORDER: assert property (r_hs |-> ord_ok)
      else `NIC_SVA_FAIL("A_XB_B_ORDER", $sformatf("[xbar S%0d] B id %0h from %0s: %0s", K, $sampled(r_id),
                                                 $sampled(gnt) == DEC ? "the DECERR responder" : $sformatf("M%0d", $sampled(gnt)),
                                                 $sampled(h) < 0 ? "no write of that ID is outstanding there" : "an older same-ID write is still owed across the DECERR boundary"))
    C_XB_B_BEHIND: cover property (r_hs && h >= 0 && n_out(r_id, gnt, 1'b0) >= 2) hit("C_XB_B_BEHIND");
    C_XB_B_DECERR: cover property (r_hs && gnt == DEC) hit("C_XB_B_DECERR");
  end else begin : g_r
    A_XB_R_ORDER: assert property (r_hs |-> ord_ok)
      else `NIC_SVA_FAIL("A_XB_R_ORDER", $sformatf("[xbar S%0d] R beat id %0h from %0s: %0s", K, $sampled(r_id),
                                                 $sampled(gnt) == DEC ? "the DECERR responder" : $sformatf("M%0d", $sampled(gnt)),
                                                 $sampled(h) < 0 ? "no read of that ID is outstanding there" : "an older same-ID read is still owed across the DECERR boundary"))
    A_XB_R_LEN: assert property (r_hs && h >= 0 |-> r_last == (bt[r_id][gnt] == int'(sl[r_id][h])))
      else `NIC_SVA_FAIL("A_XB_R_LEN", $sformatf("[xbar S%0d] R id %0h from dest %0d: RLAST=%0b on beat %0d of the oldest read there (%0d beats)", K,
                                               $sampled(r_id), $sampled(gnt), $sampled(r_last), $sampled(bt[r_id][gnt]), int'($sampled(sl[r_id][h])) + 1))
    C_XB_R_BEHIND: cover property (r_hs && r_last && h >= 0 && n_out(r_id, gnt, 1'b0) >= 2) hit("C_XB_R_BEHIND");
    C_XB_R_DECERR: cover property (r_hs && r_last && gnt == DEC) hit("C_XB_R_DECERR");
  end
  // A_XB_ORD_DEPTH | Intent: the checker's own per-ID slot table never overflows, so A_XB_B_ORDER /
  // A_XB_R_ORDER / A_XB_R_LEN never judge with a transaction silently dropped from the table |
  // Spec: checker integrity (bounded by MAS §8.3: S_ACCEPT = 16 per port, well under DEPTH = 24) |
  // How: at every push (mapped or DECERR transaction handed on), fewer than DEPTH slots of that ID
  // are already in use | Fail: more same-ID transactions outstanding than the table holds - either
  // the fabric accepted beyond its limit (also A_XB_CNT_OVERFLOW) or the table leaks slots
  // (retire missed) | Cover: C_XB_ORD_PUSH (a push), C_XB_ORD_PUSH_DEEP (a push with >= 4 of that
  // ID already outstanding, the deepest the regression drives per ID)
  C_XB_ORD_PUSH:      cover property (push) hit("C_XB_ORD_PUSH");
  C_XB_ORD_PUSH_DEEP: cover property (push && n_out(a_id, 4'd0, 1'b1) >= 4) hit("C_XB_ORD_PUSH_DEEP");
  // A_XB_ID_ONE_DEST [RTL-derived: axi_crossbar_addr thread policy] | Intent: a mapped transaction
  // is handed to a manager only if every outstanding transaction of its ID went to that same
  // manager, so same-ID responses can only come from one manager and the order rule above never
  // needs cross-manager reordering | Spec: MAS §8.3 (same-ID order), AXI A5.3; the policy itself
  // is the crossbar's (axi_crossbar_addr: accept on thread_match_dest, or on a free thread when no
  // thread holds the ID) | How: at a mapped push (a_hs), no slot of that ID is outstanding at a
  // different manager (DECERR slots excluded: the DECERR order is A_XB_B_ORDER / A_XB_R_ORDER) |
  // Fail: an ID split across two managers (thread match lost) | Cover: C_XB_ID_NEWDEST (an ID moves
  // to a different manager once its earlier transactions have retired), C_XB_B_BEHIND /
  // C_XB_R_BEHIND (same manager, several outstanding)
  // (Same ID at two managers is therefore unreachable on this fabric: the former covers
  // C_XB_B_XDEST / C_XB_R_XDEST were replaced by this assertion.)
  function automatic bit other_mgr(logic [IDW-1:0] i, logic [3:0] d);
    for (int k = 0; k < DEPTH; k++) if (sv[i][k] && sd[i][k] != d && sd[i][k] != DEC) return 1;
    return 0;
  endfunction
  logic [3:0] last_dst [NID];
  bit         dst_seen [NID];
  always_ff @(posedge clk)
    if (rst) for (int i = 0; i < NID; i++) dst_seen[i] <= 1'b0;
    else if (a_hs) begin last_dst[a_id] <= a_sel; dst_seen[a_id] <= 1'b1; end
  A_XB_ID_ONE_DEST: assert property (a_hs |-> !other_mgr(a_id, a_sel))
    else `NIC_SVA_FAIL("A_XB_ID_ONE_DEST", $sformatf("[xbar S%0d] id %0h handed to M%0d while still outstanding at another manager", K, $sampled(a_id), $sampled(a_sel)))
  C_XB_ID_NEWDEST: cover property (a_hs && dst_seen[a_id] && last_dst[a_id] != a_sel) hit("C_XB_ID_NEWDEST");
  A_XB_ORD_DEPTH: assert property (push |-> n_out(a_id, 4'd0, 1'b1) < DEPTH)
    else `NIC_SVA_FAIL("A_XB_ORD_DEPTH", $sformatf("[xbar S%0d] checker table full: %0d transactions of id %0h outstanding", K, DEPTH, $sampled(a_id)))
endmodule

// nic_xb_idtag_sva - Tier 2, one instance per manager interface of each crossbar (write: AW,
// read: AR), bound into axi_crossbar_wr / axi_crossbar_rd.
//   A_XB_ID_TAG | Intent: the ID forwarded to a manager names the subordinate port whose request
//   was granted | Spec: MAS §10 (manager ID = {port index, subordinate ID}), §11 (one grant per
//   manager per handshake) | How: at the manager-side mux handshake (m_ifaces[N]
//   s_axi_a*valid_mux && s_axi_a*ready_mux), exactly one subordinate interface k handshakes with
//   manager N in that cycle (int_axi_a*valid[k*M_COUNT+N] && int_axi_a*ready[N*S_COUNT+k]), and the
//   forwarded ID is {zeros, k, that interface's own ID}; conversely, no subordinate handshakes with
//   manager N without the mux handshake. Observed on the crossbar's own per-port handshake wires,
//   not on the mux select, so a select / tag mismatch (ID tagged with one port, request taken
//   from another) fails | Fail: response routed back to the wrong port (B / R steering uses
//   ID[6:4]), lost or duplicated request | Cover: C_XB_ID_TAG_S0 .. C_XB_ID_TAG_S5 (a tagged
//   handshake from every subordinate port at this manager)
module nic_xb_idtag_sva #(parameter int N = 0, parameter int S_COUNT = 6, parameter int M_COUNT = 3,
                          parameter int SIDW = 4, parameter int MIDW = 7) (
  input logic clk, rst,
  input logic mux_hs,                              // manager-side mux handshake (AW or AR)
  input logic [MIDW-1:0] mux_id,                   // the ID forwarded with it
  input logic [S_COUNT*M_COUNT-1:0] s_valid,       // int_axi_a*valid
  input logic [M_COUNT*S_COUNT-1:0] s_ready,       // int_axi_a*ready
  input logic [S_COUNT*SIDW-1:0] s_id              // int_s_axi_a*id
);
  default clocking cb @(posedge clk); endclocking
  default disable iff (rst);
  function automatic void hit(string k); nic_sva_cov_pkg::sva_hit_at(k, $sformatf("%m")); endfunction
  localparam int CL = $clog2(S_COUNT);
  logic [S_COUNT-1:0] s_hs;
  always_comb for (int k = 0; k < S_COUNT; k++) s_hs[k] = s_valid[k*M_COUNT+N] && s_ready[N*S_COUNT+k];
  wire [CL-1:0]   tag  = mux_id[SIDW +: CL];
  wire [SIDW-1:0] low  = mux_id[SIDW-1:0];
  wire tag_ok = int'(tag) < S_COUNT && s_hs == (S_COUNT'(1) << tag) && low == s_id[int'(tag)*SIDW +: SIDW]
                && (MIDW == SIDW + CL || mux_id[MIDW-1:SIDW+CL] == '0);
  A_XB_ID_TAG: assert property ((mux_hs |-> tag_ok) and (s_hs != '0 |-> mux_hs))
    else `NIC_SVA_FAIL("A_XB_ID_TAG", $sformatf("[xbar M%0d] forwarded id %0h, subordinate handshakes %b (tag %0d)", N,
                                              $sampled(mux_id), $sampled(s_hs), $sampled(tag)))
  for (genvar k = 0; k < S_COUNT; k++) begin : g_cov
    C_XB_ID_TAG: cover property (mux_hs && tag == k) hit($sformatf("C_XB_ID_TAG_S%0d", k));
  end
endmodule
bind axi_crossbar_wr nic_xb_idtag_sva #(.N(0), .S_COUNT(S_COUNT), .M_COUNT(M_COUNT), .SIDW(S_ID_WIDTH), .MIDW(M_ID_WIDTH)) u_xb_awtag0_sva (.clk(clk), .rst(rst),
  .mux_hs(m_ifaces[0].s_axi_awvalid_mux && m_ifaces[0].s_axi_awready_mux), .mux_id(m_ifaces[0].s_axi_awid_mux),
  .s_valid(int_axi_awvalid), .s_ready(int_axi_awready), .s_id(int_s_axi_awid));
bind axi_crossbar_wr nic_xb_idtag_sva #(.N(1), .S_COUNT(S_COUNT), .M_COUNT(M_COUNT), .SIDW(S_ID_WIDTH), .MIDW(M_ID_WIDTH)) u_xb_awtag1_sva (.clk(clk), .rst(rst),
  .mux_hs(m_ifaces[1].s_axi_awvalid_mux && m_ifaces[1].s_axi_awready_mux), .mux_id(m_ifaces[1].s_axi_awid_mux),
  .s_valid(int_axi_awvalid), .s_ready(int_axi_awready), .s_id(int_s_axi_awid));
bind axi_crossbar_wr nic_xb_idtag_sva #(.N(2), .S_COUNT(S_COUNT), .M_COUNT(M_COUNT), .SIDW(S_ID_WIDTH), .MIDW(M_ID_WIDTH)) u_xb_awtag2_sva (.clk(clk), .rst(rst),
  .mux_hs(m_ifaces[2].s_axi_awvalid_mux && m_ifaces[2].s_axi_awready_mux), .mux_id(m_ifaces[2].s_axi_awid_mux),
  .s_valid(int_axi_awvalid), .s_ready(int_axi_awready), .s_id(int_s_axi_awid));
bind axi_crossbar_rd nic_xb_idtag_sva #(.N(0), .S_COUNT(S_COUNT), .M_COUNT(M_COUNT), .SIDW(S_ID_WIDTH), .MIDW(M_ID_WIDTH)) u_xb_artag0_sva (.clk(clk), .rst(rst),
  .mux_hs(m_ifaces[0].s_axi_arvalid_mux && m_ifaces[0].s_axi_arready_mux), .mux_id(m_ifaces[0].s_axi_arid_mux),
  .s_valid(int_axi_arvalid), .s_ready(int_axi_arready), .s_id(int_s_axi_arid));
bind axi_crossbar_rd nic_xb_idtag_sva #(.N(1), .S_COUNT(S_COUNT), .M_COUNT(M_COUNT), .SIDW(S_ID_WIDTH), .MIDW(M_ID_WIDTH)) u_xb_artag1_sva (.clk(clk), .rst(rst),
  .mux_hs(m_ifaces[1].s_axi_arvalid_mux && m_ifaces[1].s_axi_arready_mux), .mux_id(m_ifaces[1].s_axi_arid_mux),
  .s_valid(int_axi_arvalid), .s_ready(int_axi_arready), .s_id(int_s_axi_arid));
bind axi_crossbar_rd nic_xb_idtag_sva #(.N(2), .S_COUNT(S_COUNT), .M_COUNT(M_COUNT), .SIDW(S_ID_WIDTH), .MIDW(M_ID_WIDTH)) u_xb_artag2_sva (.clk(clk), .rst(rst),
  .mux_hs(m_ifaces[2].s_axi_arvalid_mux && m_ifaces[2].s_axi_arready_mux), .mux_id(m_ifaces[2].s_axi_arid_mux),
  .s_valid(int_axi_arvalid), .s_ready(int_axi_arready), .s_id(int_s_axi_arid));

// nic_wdrop_rst_sva - live reset check on the decode-error W-drop flag of every crossbar
// subordinate interface (axi_crossbar_wr s_ifaces[*].w_drop_reg).
//   A_XB_WDROP_RST | Intent: reset clears the W-drop flag | Spec: MAS §5.4 | How: rst at an edge
//   |=> every flag 0, checked through reset (disable iff (1'b0)) | Fail: a flag left set across reset
//   swallows the first W burst after it (BUG-006) | Cover: AC_XB_WDROP_SET, AC_XB_WDROP_RST_BUSY
module nic_wdrop_rst_sva #(parameter int S_COUNT = 6) (input logic clk, rst, input logic [S_COUNT-1:0] wdrop);
  function automatic void hit(string k); nic_sva_cov_pkg::sva_hit_at(k, $sformatf("%m")); endfunction
  A_XB_WDROP_RST: assert property (@(posedge clk) disable iff (1'b0) rst |=> wdrop == '0)
    else `NIC_SVA_FAIL("A_XB_WDROP_RST", $sformatf("W-drop flags after reset = %b", $sampled(wdrop)))
  AC_XB_WDROP_SET:      cover property (@(posedge clk) disable iff (rst) wdrop != '0) hit("AC_XB_WDROP_SET");
  AC_XB_WDROP_RST_BUSY: cover property (@(posedge clk) disable iff (1'b0) rst && wdrop != '0) hit("AC_XB_WDROP_RST_BUSY");
endmodule

// nic_adapter_rst_sva - live reset check on the up-sizer FSMs of ports 2/3/4 (axi_adapter_wr /
// axi_adapter_rd state_reg; STATE_IDLE = 0 in both).
//   A_ADP_RST | Intent: reset returns the adapter FSM to IDLE | Spec: MAS §5.4, §9 | How: rst at an
//   edge |=> state_reg == IDLE, checked through reset | Fail: an adapter resumes a half-converted
//   burst after reset | Cover: AC_ADP_RST_BUSY (reset while the FSM was in a data state)
module nic_adapter_rst_sva (input logic clk, rst, input logic [1:0] state);
  function automatic void hit(string k); nic_sva_cov_pkg::sva_hit_at(k, $sformatf("%m")); endfunction
  A_ADP_RST: assert property (@(posedge clk) disable iff (1'b0) rst |=> state == 2'd0)
    else `NIC_SVA_FAIL("A_ADP_RST", $sformatf("adapter FSM state %0d after reset (IDLE = 0)", $sampled(state)))
  AC_ADP_RST_BUSY: cover property (@(posedge clk) disable iff (1'b0) rst && state != 2'd0) hit("AC_ADP_RST_BUSY");
endmodule

bind axi_adapter_wr nic_adapter_rst_sva u_adp_rst_sva (.clk(clk), .rst(rst), .state(state_reg));
bind axi_adapter_rd nic_adapter_rst_sva u_adp_rst_sva (.clk(clk), .rst(rst), .state(state_reg));

// Per-interface binds (S_COUNT = 6 in this fabric, axi_nic_fabric_top.sv): the order checker reads the
// generate-scope signals of s_ifaces[k] directly, so it needs one bind per interface.
bind axi_crossbar_wr nic_wdrop_rst_sva #(.S_COUNT(S_COUNT)) u_wdrop_rst_sva (.clk(clk), .rst(rst), .wdrop({s_ifaces[5].w_drop_reg, s_ifaces[4].w_drop_reg, s_ifaces[3].w_drop_reg, s_ifaces[2].w_drop_reg, s_ifaces[1].w_drop_reg, s_ifaces[0].w_drop_reg}));
bind axi_crossbar_wr nic_xb_order_sva #(.K(0), .RD(0), .M_COUNT(M_COUNT), .IDW(S_ID_WIDTH)) u_xb_word0_sva (.clk(clk), .rst(rst),
  .a_hs(s_ifaces[0].m_axi_avalid && s_ifaces[0].m_axi_aready), .a_sel(4'(s_ifaces[0].a_select)),
  .d_hs(s_ifaces[0].m_rc_valid && s_ifaces[0].m_rc_ready && s_ifaces[0].m_rc_decerr), .a_id(int_s_axi_awid[0*S_ID_WIDTH +: S_ID_WIDTH]), .a_len(8'd0),
  .r_hs(s_ifaces[0].m_axi_bvalid_mux && s_ifaces[0].m_axi_bready_mux), .r_last(1'b1), .r_id(s_ifaces[0].m_axi_bid_mux), .gnt(4'(s_ifaces[0].b_grant_encoded)));
bind axi_crossbar_wr nic_xb_order_sva #(.K(1), .RD(0), .M_COUNT(M_COUNT), .IDW(S_ID_WIDTH)) u_xb_word1_sva (.clk(clk), .rst(rst),
  .a_hs(s_ifaces[1].m_axi_avalid && s_ifaces[1].m_axi_aready), .a_sel(4'(s_ifaces[1].a_select)),
  .d_hs(s_ifaces[1].m_rc_valid && s_ifaces[1].m_rc_ready && s_ifaces[1].m_rc_decerr), .a_id(int_s_axi_awid[1*S_ID_WIDTH +: S_ID_WIDTH]), .a_len(8'd0),
  .r_hs(s_ifaces[1].m_axi_bvalid_mux && s_ifaces[1].m_axi_bready_mux), .r_last(1'b1), .r_id(s_ifaces[1].m_axi_bid_mux), .gnt(4'(s_ifaces[1].b_grant_encoded)));
bind axi_crossbar_wr nic_xb_order_sva #(.K(2), .RD(0), .M_COUNT(M_COUNT), .IDW(S_ID_WIDTH)) u_xb_word2_sva (.clk(clk), .rst(rst),
  .a_hs(s_ifaces[2].m_axi_avalid && s_ifaces[2].m_axi_aready), .a_sel(4'(s_ifaces[2].a_select)),
  .d_hs(s_ifaces[2].m_rc_valid && s_ifaces[2].m_rc_ready && s_ifaces[2].m_rc_decerr), .a_id(int_s_axi_awid[2*S_ID_WIDTH +: S_ID_WIDTH]), .a_len(8'd0),
  .r_hs(s_ifaces[2].m_axi_bvalid_mux && s_ifaces[2].m_axi_bready_mux), .r_last(1'b1), .r_id(s_ifaces[2].m_axi_bid_mux), .gnt(4'(s_ifaces[2].b_grant_encoded)));
bind axi_crossbar_wr nic_xb_order_sva #(.K(3), .RD(0), .M_COUNT(M_COUNT), .IDW(S_ID_WIDTH)) u_xb_word3_sva (.clk(clk), .rst(rst),
  .a_hs(s_ifaces[3].m_axi_avalid && s_ifaces[3].m_axi_aready), .a_sel(4'(s_ifaces[3].a_select)),
  .d_hs(s_ifaces[3].m_rc_valid && s_ifaces[3].m_rc_ready && s_ifaces[3].m_rc_decerr), .a_id(int_s_axi_awid[3*S_ID_WIDTH +: S_ID_WIDTH]), .a_len(8'd0),
  .r_hs(s_ifaces[3].m_axi_bvalid_mux && s_ifaces[3].m_axi_bready_mux), .r_last(1'b1), .r_id(s_ifaces[3].m_axi_bid_mux), .gnt(4'(s_ifaces[3].b_grant_encoded)));
bind axi_crossbar_wr nic_xb_order_sva #(.K(4), .RD(0), .M_COUNT(M_COUNT), .IDW(S_ID_WIDTH)) u_xb_word4_sva (.clk(clk), .rst(rst),
  .a_hs(s_ifaces[4].m_axi_avalid && s_ifaces[4].m_axi_aready), .a_sel(4'(s_ifaces[4].a_select)),
  .d_hs(s_ifaces[4].m_rc_valid && s_ifaces[4].m_rc_ready && s_ifaces[4].m_rc_decerr), .a_id(int_s_axi_awid[4*S_ID_WIDTH +: S_ID_WIDTH]), .a_len(8'd0),
  .r_hs(s_ifaces[4].m_axi_bvalid_mux && s_ifaces[4].m_axi_bready_mux), .r_last(1'b1), .r_id(s_ifaces[4].m_axi_bid_mux), .gnt(4'(s_ifaces[4].b_grant_encoded)));
bind axi_crossbar_wr nic_xb_order_sva #(.K(5), .RD(0), .M_COUNT(M_COUNT), .IDW(S_ID_WIDTH)) u_xb_word5_sva (.clk(clk), .rst(rst),
  .a_hs(s_ifaces[5].m_axi_avalid && s_ifaces[5].m_axi_aready), .a_sel(4'(s_ifaces[5].a_select)),
  .d_hs(s_ifaces[5].m_rc_valid && s_ifaces[5].m_rc_ready && s_ifaces[5].m_rc_decerr), .a_id(int_s_axi_awid[5*S_ID_WIDTH +: S_ID_WIDTH]), .a_len(8'd0),
  .r_hs(s_ifaces[5].m_axi_bvalid_mux && s_ifaces[5].m_axi_bready_mux), .r_last(1'b1), .r_id(s_ifaces[5].m_axi_bid_mux), .gnt(4'(s_ifaces[5].b_grant_encoded)));
bind axi_crossbar_rd nic_xb_order_sva #(.K(0), .RD(1), .M_COUNT(M_COUNT), .IDW(S_ID_WIDTH)) u_xb_rord0_sva (.clk(clk), .rst(rst),
  .a_hs(s_ifaces[0].m_axi_avalid && s_ifaces[0].m_axi_aready), .a_sel(4'(s_ifaces[0].a_select)),
  .d_hs(s_ifaces[0].m_rc_valid && s_ifaces[0].m_rc_ready && s_ifaces[0].m_rc_decerr), .a_id(int_s_axi_arid[0*S_ID_WIDTH +: S_ID_WIDTH]), .a_len(int_s_axi_arlen[0*8 +: 8]),
  .r_hs(s_ifaces[0].m_axi_rvalid_mux && s_ifaces[0].m_axi_rready_mux), .r_last(s_ifaces[0].m_axi_rlast_mux), .r_id(s_ifaces[0].m_axi_rid_mux), .gnt(4'(s_ifaces[0].r_grant_encoded)));
bind axi_crossbar_rd nic_xb_order_sva #(.K(1), .RD(1), .M_COUNT(M_COUNT), .IDW(S_ID_WIDTH)) u_xb_rord1_sva (.clk(clk), .rst(rst),
  .a_hs(s_ifaces[1].m_axi_avalid && s_ifaces[1].m_axi_aready), .a_sel(4'(s_ifaces[1].a_select)),
  .d_hs(s_ifaces[1].m_rc_valid && s_ifaces[1].m_rc_ready && s_ifaces[1].m_rc_decerr), .a_id(int_s_axi_arid[1*S_ID_WIDTH +: S_ID_WIDTH]), .a_len(int_s_axi_arlen[1*8 +: 8]),
  .r_hs(s_ifaces[1].m_axi_rvalid_mux && s_ifaces[1].m_axi_rready_mux), .r_last(s_ifaces[1].m_axi_rlast_mux), .r_id(s_ifaces[1].m_axi_rid_mux), .gnt(4'(s_ifaces[1].r_grant_encoded)));
bind axi_crossbar_rd nic_xb_order_sva #(.K(2), .RD(1), .M_COUNT(M_COUNT), .IDW(S_ID_WIDTH)) u_xb_rord2_sva (.clk(clk), .rst(rst),
  .a_hs(s_ifaces[2].m_axi_avalid && s_ifaces[2].m_axi_aready), .a_sel(4'(s_ifaces[2].a_select)),
  .d_hs(s_ifaces[2].m_rc_valid && s_ifaces[2].m_rc_ready && s_ifaces[2].m_rc_decerr), .a_id(int_s_axi_arid[2*S_ID_WIDTH +: S_ID_WIDTH]), .a_len(int_s_axi_arlen[2*8 +: 8]),
  .r_hs(s_ifaces[2].m_axi_rvalid_mux && s_ifaces[2].m_axi_rready_mux), .r_last(s_ifaces[2].m_axi_rlast_mux), .r_id(s_ifaces[2].m_axi_rid_mux), .gnt(4'(s_ifaces[2].r_grant_encoded)));
bind axi_crossbar_rd nic_xb_order_sva #(.K(3), .RD(1), .M_COUNT(M_COUNT), .IDW(S_ID_WIDTH)) u_xb_rord3_sva (.clk(clk), .rst(rst),
  .a_hs(s_ifaces[3].m_axi_avalid && s_ifaces[3].m_axi_aready), .a_sel(4'(s_ifaces[3].a_select)),
  .d_hs(s_ifaces[3].m_rc_valid && s_ifaces[3].m_rc_ready && s_ifaces[3].m_rc_decerr), .a_id(int_s_axi_arid[3*S_ID_WIDTH +: S_ID_WIDTH]), .a_len(int_s_axi_arlen[3*8 +: 8]),
  .r_hs(s_ifaces[3].m_axi_rvalid_mux && s_ifaces[3].m_axi_rready_mux), .r_last(s_ifaces[3].m_axi_rlast_mux), .r_id(s_ifaces[3].m_axi_rid_mux), .gnt(4'(s_ifaces[3].r_grant_encoded)));
bind axi_crossbar_rd nic_xb_order_sva #(.K(4), .RD(1), .M_COUNT(M_COUNT), .IDW(S_ID_WIDTH)) u_xb_rord4_sva (.clk(clk), .rst(rst),
  .a_hs(s_ifaces[4].m_axi_avalid && s_ifaces[4].m_axi_aready), .a_sel(4'(s_ifaces[4].a_select)),
  .d_hs(s_ifaces[4].m_rc_valid && s_ifaces[4].m_rc_ready && s_ifaces[4].m_rc_decerr), .a_id(int_s_axi_arid[4*S_ID_WIDTH +: S_ID_WIDTH]), .a_len(int_s_axi_arlen[4*8 +: 8]),
  .r_hs(s_ifaces[4].m_axi_rvalid_mux && s_ifaces[4].m_axi_rready_mux), .r_last(s_ifaces[4].m_axi_rlast_mux), .r_id(s_ifaces[4].m_axi_rid_mux), .gnt(4'(s_ifaces[4].r_grant_encoded)));
bind axi_crossbar_rd nic_xb_order_sva #(.K(5), .RD(1), .M_COUNT(M_COUNT), .IDW(S_ID_WIDTH)) u_xb_rord5_sva (.clk(clk), .rst(rst),
  .a_hs(s_ifaces[5].m_axi_avalid && s_ifaces[5].m_axi_aready), .a_sel(4'(s_ifaces[5].a_select)),
  .d_hs(s_ifaces[5].m_rc_valid && s_ifaces[5].m_rc_ready && s_ifaces[5].m_rc_decerr), .a_id(int_s_axi_arid[5*S_ID_WIDTH +: S_ID_WIDTH]), .a_len(int_s_axi_arlen[5*8 +: 8]),
  .r_hs(s_ifaces[5].m_axi_rvalid_mux && s_ifaces[5].m_axi_rready_mux), .r_last(s_ifaces[5].m_axi_rlast_mux), .r_id(s_ifaces[5].m_axi_rid_mux), .gnt(4'(s_ifaces[5].r_grant_encoded)));
