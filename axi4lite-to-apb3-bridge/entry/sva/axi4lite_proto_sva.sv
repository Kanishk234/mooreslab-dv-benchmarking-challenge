// axi4lite_proto_sva.sv - interface-level AXI4-Lite handshake rules (ARM IHI 0022B chapter 3:
// once VALID is asserted it stays asserted, with its payload stable, until the handshake),
// for both sides of the link: the subordinate's response channels (A_*) and the manager's
// request channels (M_*). Bound to every axi4lite_if instance by sva/br_sva_bind.sv, so it is
// reusable on any bench that uses that interface; it knows nothing about the bridge.
// Documentation format as in br_sva.sv: Intent | Spec | Failure | Cover, then How:.
// The antecedent covers (C_*_STALL, C_*_BACKPRESS) are in br_sva.sv.
`timescale 1ns/1ps
module axi4lite_proto_sva #(
  parameter int AW = 32,
  parameter int DW = 32
) (
  input logic            clk,
  input logic            aresetn,
  input logic [AW-1:0]   awaddr, input logic awvalid, input logic awready,
  input logic [DW-1:0]   wdata,  input logic [DW/8-1:0] wstrb, input logic wvalid, input logic wready,
  input logic [1:0]      bresp,  input logic bvalid,  input logic bready,
  input logic [AW-1:0]   araddr, input logic arvalid, input logic arready,
  input logic [DW-1:0]   rdata,  input logic [1:0] rresp, input logic rvalid, input logic rready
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

  // Intent: response held until READY | Spec: AXI A3.2.1, §11 | Failure: BVALID dropped or BRESP changed before BREADY |
  // Cover: C_B_BACKPRESS / C_R_BACKPRESS
  // How: BVALID with BREADY low is followed by BVALID with unchanged BRESP.
  A_BVALID_HOLD: assert property (disable iff (!aresetn) bvalid && !bready |=> bvalid && $stable(bresp))
    else fail($sformatf("%m A_BVALID_HOLD: BVALID/BRESP changed before BREADY (bvalid=%0b bresp %0d->%0d)",
                $sampled(bvalid), $past(bresp), $sampled(bresp)));
  // How: RVALID with RREADY low is followed by RVALID with unchanged RRESP/RDATA.
  A_RVALID_HOLD: assert property (disable iff (!aresetn) rvalid && !rready |=> rvalid && $stable(rresp) && $stable(rdata))
    else fail($sformatf("%m A_RVALID_HOLD: RVALID/RRESP/RDATA changed before RREADY (rvalid=%0b rresp %0d->%0d)",
                $sampled(rvalid), $past(rresp), $sampled(rresp)));

  // Intent: the AXI master driver holds AWVALID and AWADDR until AWREADY | Spec: AXI A3.2.1 |
  // Failure: testbench driver bug (not a DUT bug) | Cover: C_AW_STALL
  // How: AWVALID with AWREADY low is followed by AWVALID with AWADDR unchanged.
  M_AWVALID_HOLD: assert property (disable iff (!aresetn) awvalid && !awready |=> awvalid && $stable(awaddr))
    else fail($sformatf("%m M_AWVALID_HOLD: driver dropped AWVALID or changed AWADDR (awvalid=%0b awaddr %h->%h)",
                $sampled(awvalid), $past(awaddr), $sampled(awaddr)));
  // Intent: the driver holds WVALID, WDATA and WSTRB until WREADY | Spec: AXI A3.2.1 |
  // Failure: testbench driver bug | Cover: C_W_STALL
  // How: WVALID with WREADY low is followed by WVALID with WDATA/WSTRB unchanged.
  M_WVALID_HOLD:  assert property (disable iff (!aresetn) wvalid && !wready |=> wvalid && $stable(wdata) && $stable(wstrb))
    else fail($sformatf("%m M_WVALID_HOLD: driver dropped WVALID or changed WDATA/WSTRB (wvalid=%0b wdata %h->%h wstrb %b->%b)",
                $sampled(wvalid), $past(wdata), $sampled(wdata), $past(wstrb), $sampled(wstrb)));
  // Intent: the driver holds ARVALID and ARADDR until ARREADY | Spec: AXI A3.2.1 |
  // Failure: testbench driver bug | Cover: C_AR_STALL
  // How: ARVALID with ARREADY low is followed by ARVALID with ARADDR unchanged.
  M_ARVALID_HOLD: assert property (disable iff (!aresetn) arvalid && !arready |=> arvalid && $stable(araddr))
    else fail($sformatf("%m M_ARVALID_HOLD: driver dropped ARVALID or changed ARADDR (arvalid=%0b araddr %h->%h)",
                $sampled(arvalid), $past(araddr), $sampled(araddr)));
endmodule
