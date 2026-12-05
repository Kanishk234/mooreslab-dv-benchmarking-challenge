// br_sva.sv - black-box protocol and reset assertions on the bridge pins, plus
// antecedent covers. Instantiated in tb_top on the same nets the DUT uses.
//
// Sources: MAS §4.1 (reset), §6/§7.3/§7.4 (APB sequencing), §8.2 (corner cases),
// §11 recommended assertions, AMBA AXI (IHI0022) handshake rules, AMBA APB (IHI0024).
// All clocked properties are disabled while ARESETn is low, except the reset ones.
`timescale 1ns/1ps
module br_sva #(parameter int DW = 32) (
  input logic           clk,
  input logic           aresetn,
  // AXI4-Lite
  input logic [31:0]    awaddr,  input logic awvalid, input logic awready,
  input logic [DW-1:0]  wdata,   input logic [DW/8-1:0] wstrb, input logic wvalid, input logic wready,
  input logic [1:0]     bresp,   input logic bvalid,  input logic bready,
  input logic [31:0]    araddr,  input logic arvalid, input logic arready,
  input logic [DW-1:0]  rdata,   input logic [1:0] rresp, input logic rvalid, input logic rready,
  // APB3
  input logic [31:0]    paddr,   input logic psel, input logic penable, input logic pwrite,
  input logic [DW-1:0]  pwdata,  input logic [DW-1:0] prdata, input logic pready, input logic pslverr
);
  localparam int LSB = $clog2(DW / 8);

  default clocking cb @(posedge clk); endclocking

  // ---------------- Reset (MAS §4.1, §8.2) ----------------
  // While ARESETn is low: no READY, no VALID, no APB select (sampled at every edge).
  A_RST_OUTPUTS: assert property (@(posedge clk)
      !aresetn |-> !awready && !wready && !arready && !bvalid && !rvalid && !psel && !penable)
    else $error("A_RST_OUTPUTS: outputs not at reset values while ARESETn=0 (awready=%0b wready=%0b arready=%0b bvalid=%0b rvalid=%0b psel=%0b)",
                awready, wready, arready, bvalid, rvalid, psel);

  // Asynchronous assertion: 1 ns after ARESETn falls (no clock edge in between when it
  // falls mid-cycle) the outputs are already at their reset values.
  always @(negedge aresetn) begin
    #1;
    if (!aresetn && $time > 0)
      A_RST_ASYNC: assert (!awready && !wready && !arready && !bvalid && !rvalid && !psel && !penable)
        else $error("A_RST_ASYNC: 1 ns after ARESETn fell: awready=%0b wready=%0b arready=%0b bvalid=%0b rvalid=%0b psel=%0b penable=%0b",
                    awready, wready, arready, bvalid, rvalid, psel, penable);
  end

  // ---------------- APB master behaviour (MAS §6, §7.3, §11; APB §3) ----------------
  A_PENABLE_PSEL: assert property (disable iff (!aresetn) penable |-> psel)
    else $error("A_PENABLE_PSEL: PENABLE without PSEL");
  // SETUP lasts exactly one cycle and is followed by ACCESS with the same controls.
  A_SETUP_ACCESS: assert property (disable iff (!aresetn)
      psel && !penable |=> psel && penable && $stable(paddr) && $stable(pwrite) && (!pwrite || $stable(pwdata)))
    else $error("A_SETUP_ACCESS: SETUP not followed by ACCESS with stable PADDR/PWRITE/PWDATA");
  // Wait state: controls held; the only other exit is a timeout abort (PSEL and PENABLE drop).
  A_WAIT_HOLD: assert property (disable iff (!aresetn)
      psel && penable && !pready |=>
        (psel && penable && $stable(paddr) && $stable(pwrite) && (!pwrite || $stable(pwdata))) || (!psel && !penable))
    else $error("A_WAIT_HOLD: APB controls changed during a wait state");
  // The transfer ends when PREADY is sampled high (no transfer is extended past it).
  A_ACCESS_END: assert property (disable iff (!aresetn) psel && penable && pready |=> !penable)
    else $error("A_ACCESS_END: PENABLE still high after the completing ACCESS cycle");
  // PADDR is word aligned: the low log2(DW/8) bits are treated as 0 (MAS §5).
  A_PADDR_ALIGNED: assert property (disable iff (!aresetn) psel |-> paddr[LSB-1:0] == '0)
    else $error("A_PADDR_ALIGNED: PADDR=%h has non-zero low bits", paddr);
  // APB transfers only reach the APB window (MAS §9.1: control block is internal).
  A_PADDR_WINDOW: assert property (disable iff (!aresetn) psel |-> paddr[31:12] != '0)
    else $error("A_PADDR_WINDOW: PADDR=%h is inside the control block", paddr);

  // ---------------- AXI slave behaviour (AXI handshake rules, MAS §11) ----------------
  A_BVALID_HOLD: assert property (disable iff (!aresetn) bvalid && !bready |=> bvalid && $stable(bresp))
    else $error("A_BVALID_HOLD: BVALID/BRESP changed before BREADY");
  A_RVALID_HOLD: assert property (disable iff (!aresetn) rvalid && !rready |=> rvalid && $stable(rresp) && $stable(rdata))
    else $error("A_RVALID_HOLD: RVALID/RRESP/RDATA changed before RREADY");
  // Single outstanding transaction (MAS §2): one response at a time, no APB activity
  // while a response is pending, no new request accepted while busy.
  A_ONE_RESP: assert property (disable iff (!aresetn) !(bvalid && rvalid))
    else $error("A_ONE_RESP: BVALID and RVALID together");
  A_RESP_NO_APB: assert property (disable iff (!aresetn) (bvalid || rvalid) |-> !psel)
    else $error("A_RESP_NO_APB: APB select during an AXI response");
  A_READY_IDLE: assert property (disable iff (!aresetn) (awready || wready || arready) |-> !psel && !bvalid && !rvalid)
    else $error("A_READY_IDLE: request READY while a transaction is in progress");
  // Write-first arbitration (MAS §7.3, §7.4, §8.2): a read is not accepted (AR handshake) while a write
  // request is pending on AW or W.
  A_WRITE_FIRST: assert property (disable iff (!aresetn) arvalid && arready |-> !awvalid && !wvalid)
    else $error("A_WRITE_FIRST: ARREADY high while a write is pending (awvalid=%0b wvalid=%0b)", awvalid, wvalid);

  // Known values on DUT outputs (meaningful on 4-state simulators)
  A_KNOWN: assert property (disable iff (!aresetn)
      !$isunknown({awready, wready, arready, bvalid, rvalid, psel, penable}))
    else $error("A_KNOWN: X/Z on a control output");

  // ---------------- Testbench-side rules (AXI master, APB slave) ----------------
  // These check the stimulus, so a failing DUT check is never caused by an illegal driver.
  M_AWVALID_HOLD: assert property (disable iff (!aresetn) awvalid && !awready |=> awvalid && $stable(awaddr))
    else $error("M_AWVALID_HOLD: driver dropped AWVALID or changed AWADDR");
  M_WVALID_HOLD:  assert property (disable iff (!aresetn) wvalid && !wready |=> wvalid && $stable(wdata) && $stable(wstrb))
    else $error("M_WVALID_HOLD: driver dropped WVALID or changed WDATA/WSTRB");
  M_ARVALID_HOLD: assert property (disable iff (!aresetn) arvalid && !arready |=> arvalid && $stable(araddr))
    else $error("M_ARVALID_HOLD: driver dropped ARVALID or changed ARADDR");

  // ---------------- Covers (antecedents exercised) ----------------
  C_WAIT_STATE:   cover property (disable iff (!aresetn) psel && penable && !pready);
  C_LONG_WAIT:    cover property (disable iff (!aresetn) (psel && penable && !pready)[*8]);
  C_TIMEOUT_ABORT:cover property (disable iff (!aresetn) psel && penable && !pready ##1 !psel);
  C_PSLVERR:      cover property (disable iff (!aresetn) psel && penable && pready && pslverr);
  C_RMW:          cover property (disable iff (!aresetn) psel && penable && pready && !pwrite ##1 psel && !penable && pwrite);
  C_B_BACKPRESS:  cover property (disable iff (!aresetn) bvalid && !bready ##1 bvalid && !bready);
  C_R_BACKPRESS:  cover property (disable iff (!aresetn) rvalid && !rready ##1 rvalid && !rready);
  C_RACE:         cover property (disable iff (!aresetn) awvalid && wvalid && arvalid);
  C_AW_BEFORE_W:  cover property (disable iff (!aresetn) awvalid && awready && !wvalid);
  C_W_BEFORE_AW:  cover property (disable iff (!aresetn) wvalid && wready && !awvalid);
  C_DECERR:       cover property (disable iff (!aresetn) (bvalid && bresp == 2'b11) || (rvalid && rresp == 2'b11));
  C_UNALIGNED:    cover property (disable iff (!aresetn) (awvalid && awaddr[1:0] != 0) || (arvalid && araddr[1:0] != 0));
  C_RESET_IN_APB: cover property (psel ##1 !aresetn);
  C_RESET_IN_RESP:cover property ((bvalid || rvalid) ##1 !aresetn);
endmodule
