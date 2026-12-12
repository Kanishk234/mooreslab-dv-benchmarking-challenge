// apb3_proto_sva.sv - interface-level APB3 protocol rules (ARM IHI 0024D chapter 3), for any
// requester / completer pair. Bound to every apb3_if instance by sva/br_sva_bind.sv, so it is
// reusable on any bench that uses that interface; it knows nothing about the bridge.
// Requester rules (A_*) and one completer rule (M_PSLVERR_QUIET, recommended practice only).
// Documentation format as in br_sva.sv: Intent | Spec | Failure | Cover, then How:.
// The antecedent covers (C_SETUP, C_ACCESS, C_ACCESS_DONE, C_WAIT_STATE) are in br_sva.sv.
`timescale 1ns/1ps
module apb3_proto_sva #(
  parameter int AW = 32,
  parameter int DW = 32,
  // IHI 0024D §3.4: PSLVERR "is only considered valid during the last cycle of an APB
  // transfer"; driving it LOW otherwise is recommended, not mandatory. QUIET_PSLVERR = 1
  // checks that recommendation on the completer. This environment binds 0: its responder
  // deliberately drives PSLVERR (and PRDATA, PREADY) noise outside the completing ACCESS
  // cycle, which the protocol allows, to prove the bridge samples PSLVERR only there
  // (REQ-APB-03, CHK-RESP, A_RESP_MAP). The rule is exercised by the quiet build
  // (+define+BR_APB_QUIET, scripts/run_quiet.sh, CI stage bridge:quiet): the responder then
  // keeps PSLVERR low outside the completing cycle and the bind sets QUIET_PSLVERR = 1.
  parameter bit QUIET_PSLVERR = 1'b1
) (
  input logic          clk,
  input logic          aresetn,      // PRESETn
  input logic [AW-1:0] paddr,  input logic psel, input logic penable, input logic pwrite,
  input logic [DW-1:0] pwdata, input logic [DW-1:0] prdata, input logic pready, input logic pslverr
);
  // Reporting follows br_sva: $error (counted by scripts/run.sh), UVM_ERROR "SVA" with
  // +define+BR_SVA_UVM, silent with +define+BR_SVA_MUTE (compile time only).
`ifdef BR_SVA_UVM
  import uvm_pkg::*;
`endif
  int unsigned n_fail;
  function automatic void fail(string msg);
    n_fail++;
`ifndef BR_SVA_MUTE
    $error("%s", msg);
`ifdef BR_SVA_UVM
    uvm_report_error("SVA", msg, UVM_NONE);
`endif
`endif
  endfunction
  default clocking cb @(posedge clk); endclocking

  // Intent: PENABLE only inside a selected transfer | Spec: §6, APB §3 | Failure: PENABLE driven while PSEL is low (an unselected ACCESS) |
  // Cover: C_ACCESS
  // How: PENABLE sampled high implies PSEL sampled high, every edge.
  A_PENABLE_PSEL: assert property (disable iff (!aresetn) penable |-> psel)
    else fail($sformatf("%m A_PENABLE_PSEL: PENABLE=1 with PSEL=0 (paddr=%h)", $sampled(paddr)));

  // Intent: ACCESS is always entered from a one-cycle SETUP | Spec: §6, APB §3.1 |
  // Failure: ACCESS without SETUP | Cover: C_ACCESS
  // How: on a PENABLE rise, the previous edge sampled PSEL=1, PENABLE=0.
  A_ACCESS_AFTER_SETUP: assert property (disable iff (!aresetn) $rose(penable) |-> $past(psel && !penable))
    else fail($sformatf("%m A_ACCESS_AFTER_SETUP: PENABLE rose without a SETUP cycle (past psel=%0b penable=%0b)",
                $past(psel), $past(penable)));

  // Intent: SETUP lasts one cycle, then ACCESS with the same controls | Spec: §6, §7.3, §11 |
  // Failure: SETUP longer than one cycle, or PADDR/PWRITE/PWDATA changed between SETUP and ACCESS |
  // Cover: C_SETUP
  // How: a SETUP edge is followed by an ACCESS edge with PADDR, PWRITE (and PWDATA on writes) unchanged.
  A_SETUP_ACCESS: assert property (disable iff (!aresetn)
      psel && !penable |=> psel && penable && $stable(paddr) && $stable(pwrite) && (!pwrite || $stable(pwdata)))
    else fail($sformatf("%m A_SETUP_ACCESS: SETUP not followed by ACCESS with stable controls (paddr %h->%h pwrite %0b->%0b)",
                $past(paddr), $sampled(paddr), $past(pwrite), $sampled(pwrite)));

  // Intent: the transfer ends in the cycle PREADY is sampled high | Spec: §6, APB §3 |
  // Failure: PENABLE still high on the edge after the completing (PREADY = 1) ACCESS cycle |
  // Cover: C_ACCESS_DONE
  // How: the edge after PREADY=1 in ACCESS samples PENABLE low.
  A_ACCESS_END: assert property (disable iff (!aresetn) psel && penable && pready |=> !penable)
    else fail($sformatf("%m A_ACCESS_END: PENABLE still high after the completing ACCESS cycle (paddr=%h)", $sampled(paddr)));

  // Intent: the completer drives PSLVERR low whenever it is not sampled (recommended) |
  // Spec: APB §3.4 | Failure: PSLVERR high outside the completing ACCESS cycle (legal, but
  // against the recommendation; only checked with QUIET_PSLVERR = 1) | Cover: C_WAIT_STATE
  // How: PSLVERR sampled high only together with PSEL, PENABLE and PREADY.
  generate if (QUIET_PSLVERR) begin : g_quiet
    M_PSLVERR_QUIET: assert property (disable iff (!aresetn) pslverr |-> psel && penable && pready)
      else fail($sformatf("%m M_PSLVERR_QUIET: PSLVERR=1 outside the completing ACCESS cycle (psel=%0b penable=%0b pready=%0b)",
                  $sampled(psel), $sampled(penable), $sampled(pready)));
  end endgenerate
endmodule
