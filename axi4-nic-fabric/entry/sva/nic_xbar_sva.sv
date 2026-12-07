// nic_xbar_sva.sv - Tier-2 (white-box) checkers bound into the crossbar internals.
//
// These complement the port-level checks in nic_port_sva.sv: they point at the internal
// state that a port-level failure would come from, and they check the arbitration policy
// MAS §11 states ("per-manager round-robin arbitration") directly. They are bound by module
// name, so they attach to every instance in the shipped or the fixed RTL without editing it.
//
//   nic_arb_sva   -> every `arbiter` (AW/AR arbitration per manager, B/R per subordinate port)
//   nic_xaddr_sva -> every `axi_crossbar_addr` (per-port accept counter)
`timescale 1ns/1ps
`include "nic_sva_defs.svh"

// Round-robin arbiter with blocking acknowledge (ARB_BLOCK=1, ARB_BLOCK_ACK=1).
module nic_arb_sva #(parameter int PORTS = 4) (
  input logic clk, rst,
  input logic [PORTS-1:0] request, acknowledge, grant,
  input logic grant_valid,
  input logic [$clog2(PORTS)-1:0] grant_encoded
);
  default clocking cb @(posedge clk); endclocking
  default disable iff (rst);

  // A_ARB_ONEHOT0 | Intent: one grant at a time | Spec: MAS §11 (arbiter primitive) | How: $onehot0
  // every cycle | Fail: two sources share a channel | Cover: C_ARB_CONTEND
  A_ARB_ONEHOT0: assert property ($onehot0(grant))
    else `NIC_SVA_FAIL("A_ARB_ONEHOT0", $sformatf("grant=%b", $sampled(grant)))
  // A_ARB_VALID / A_ARB_ENC | Intent: grant_valid and the encoded index agree with the one-hot grant |
  // Spec: MAS §11 | How: grant_valid == |grant; grant[grant_encoded] when valid | Fail: mux selects a
  // non-granted source | Cover: AC_ARB_VALID
  A_ARB_VALID: assert property (grant_valid == (grant != 0))
    else `NIC_SVA_FAIL("A_ARB_VALID", $sformatf("grant_valid=%0b grant=%b", $sampled(grant_valid), $sampled(grant)))
  A_ARB_ENC: assert property (grant_valid |-> grant[grant_encoded])
    else `NIC_SVA_FAIL("A_ARB_ENC", $sformatf("grant=%b encoded=%0d", $sampled(grant), $sampled(grant_encoded)))
  AC_ARB_VALID: cover property (grant_valid);
  // A_ARB_HOLD | Intent: a grant is held until its transfer is acknowledged (no mid-burst switch) |
  // Spec: MAS §11, AXI A3.2.1 | How: granted && no acknowledge -> same grant next cycle | Fail: a
  // burst or held beat loses its channel | Cover: AC_ARB_HOLD
  A_ARB_HOLD: assert property (grant_valid && !(grant & acknowledge) |=> grant == $past(grant))
    else `NIC_SVA_FAIL("A_ARB_HOLD", $sformatf("grant moved from %b to %b before acknowledge", $past(grant), $sampled(grant)))
  AC_ARB_HOLD: cover property (grant_valid && !(grant & acknowledge) ##1 grant_valid);
  // A_ARB_NEW_REQ | Intent: a new grant goes to a requester | Spec: MAS §11 | How: grant changes to a
  // non-zero value -> that port requested in the previous cycle | Fail: phantom grant | Cover: AC_ARB_NEW
  A_ARB_NEW_REQ: assert property (grant != 0 && grant != $past(grant) |-> ($past(request) & grant) != 0)
    else `NIC_SVA_FAIL("A_ARB_NEW_REQ", $sformatf("granted %b, requests were %b", $sampled(grant), $past(request)))
  AC_ARB_NEW: cover property (grant != 0 && grant != $past(grant));

  // A_ARB_RR_BOUND (MAS §11, REQ-ARB-01): round robin is starvation free with a bounded wait.
  // While port i keeps requesting, at most PORTS-1 grants to other ports are acknowledged
  // before port i is granted.
  int unsigned waits [PORTS];
  always_ff @(posedge clk)
    if (rst) begin for (int i = 0; i < PORTS; i++) waits[i] <= 0; end
    else for (int i = 0; i < PORTS; i++)
      if (!request[i] || grant[i]) waits[i] <= 0;
      else if ((grant & acknowledge & ~(PORTS'(1) << i)) != 0) waits[i] <= waits[i] + 1;
  // A_ARB_RR_BOUND | Intent: round robin is starvation free | Spec: MAS §11, REQ-ARB-01, AMB-11 |
  // How: per requester, count acknowledged grants to others while it waits; must stay <= PORTS-1 |
  // Fail: starvation or a non-rotating priority | Cover: C_ARB_WAITED
  for (genvar i = 0; i < PORTS; i++) begin : g_rr
    A_ARB_RR_BOUND: assert property (waits[i] <= PORTS - 1)
      else `NIC_SVA_FAIL("A_ARB_RR_BOUND", $sformatf("port %0d waited through %0d grants to other ports", i, $sampled(waits[i])))
    C_ARB_WAITED: cover property (request[i] && waits[i] >= 1 ##1 grant[i]);   // served after contention
  end
  // C_ARB_CONTEND: two or more requesters at once (contention exercised).
  C_ARB_CONTEND: cover property ($countones(request | grant) >= 2);
  C_ARB_CONTEND3: cover property ($countones(request | grant) >= 3);
  // C_ARB_ALL: every port requesting in the same cycle (full contention, TS-07c).
  C_ARB_ALL: cover property ((request | grant) == {PORTS{1'b1}});
endmodule

// Per-port transaction accept counter of axi_crossbar_addr. Every started transaction
// (mapped or decode error) is counted, every completion uncounted.
module nic_xaddr_sva #(parameter int S_ACCEPT = 16, parameter int S = 0) (
  input logic clk, rst,
  input logic [31:0] cnt,
  input logic start, complete
);
  default clocking cb @(posedge clk); endclocking
  default disable iff (rst);
  // A_XB_CNT_UNDERFLOW | Intent: every completion matches a counted transaction | Spec: MAS §6
  // ("never hangs"), §8.3 | How: completion without a start -> counter non-zero | Fail: underflow
  // that blocks the port forever (BUG-003) | Cover: AC_XB_CPL
  A_XB_CNT_UNDERFLOW: assert property (complete && !start |-> cnt != 0)
    else `NIC_SVA_FAIL("A_XB_CNT_UNDERFLOW", $sformatf("[S%0d] completion with the accept counter at %0d", S, $sampled(cnt)))
  AC_XB_CPL: cover property (complete && !start);
  // A_XB_CNT_OVERFLOW | Intent: at most S_ACCEPT transactions in flight per port | Spec: MAS §8.3 |
  // How: counter <= S_ACCEPT every cycle | Fail: accept limit not enforced | Cover: C_XB_CNT_FULL
  A_XB_CNT_OVERFLOW: assert property (cnt <= S_ACCEPT)
    else `NIC_SVA_FAIL("A_XB_CNT_OVERFLOW", $sformatf("[S%0d] accept counter %0d > S_ACCEPT %0d", S, $sampled(cnt), S_ACCEPT))
  // C_XB_CNT_FULL: the accept limit was reached (back-pressure from the counter exercised).
  C_XB_CNT_FULL: cover property (cnt == S_ACCEPT);
  C_XB_CNT_BUSY: cover property (cnt >= 4);
endmodule

bind arbiter nic_arb_sva #(.PORTS(PORTS)) u_arb_sva (
  .clk(clk), .rst(rst), .request(request), .acknowledge(acknowledge), .grant(grant),
  .grant_valid(grant_valid), .grant_encoded(grant_encoded));

bind axi_crossbar_addr nic_xaddr_sva #(.S_ACCEPT(S_ACCEPT), .S(S)) u_xaddr_sva (
  .clk(clk), .rst(rst), .cnt(32'(trans_count_reg)), .start(trans_start), .complete(trans_complete));
