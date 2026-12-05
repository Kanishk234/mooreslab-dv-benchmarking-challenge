// dma_sva.sv - black-box assertions on the DMA's AXI4 master and interrupt outputs.
// Sources: AMBA AXI4 handshake/burst rules (MAS §5.1, §6.4, §17.2), addendum §23-24,
// MAS §10 (reset). All clocked properties are disabled while rstn is low except the
// reset ones.
`timescale 1ns/1ps
module dma_sva #(parameter int N_CH = 8) (
  input logic        clk, rstn,
  input logic [3:0]  awid,  input logic [31:0] awaddr, input logic [7:0] awlen, input logic [2:0] awsize,
  input logic [1:0]  awburst, input logic awvalid, input logic awready,
  input logic [31:0] wdata, input logic [3:0] wstrb, input logic wlast, input logic wvalid, input logic wready,
  input logic [3:0]  bid,   input logic [1:0] bresp, input logic bvalid, input logic bready,
  input logic [3:0]  arid,  input logic [31:0] araddr, input logic [7:0] arlen, input logic [2:0] arsize,
  input logic [1:0]  arburst, input logic arvalid, input logic arready,
  input logic [3:0]  rid,   input logic [31:0] rdata, input logic [1:0] rresp, input logic rlast, input logic rvalid, input logic rready,
  input logic [N_CH-1:0] ch_irq, input logic dma_irq
);
  default clocking cb @(posedge clk); endclocking

  // ---------------- Reset (MAS §10; AXI: master VALIDs low during reset) ----------------
  // Reset is synchronous, so outputs are required low from the second rising edge with rstn low
  // (the first edge is the one that resets the state).
  A_RST_VALID: assert property (@(posedge clk) !rstn && $past(!rstn) |-> !arvalid && !awvalid && !wvalid)
    else $error("A_RST_VALID: AXI VALID high while rstn=0 (ar=%0b aw=%0b w=%0b)", arvalid, awvalid, wvalid);
  A_RST_IRQ: assert property (@(posedge clk) !rstn && $past(!rstn) |-> ch_irq == '0 && !dma_irq)
    else $error("A_RST_IRQ: interrupt high while rstn=0");

  // ---------------- AXI4 master handshake rules ----------------
  A_AR_HOLD: assert property (disable iff (!rstn) arvalid && !arready |=> arvalid &&
      $stable(araddr) && $stable(arlen) && $stable(arsize) && $stable(arburst) && $stable(arid))
    else $error("A_AR_HOLD: AR channel changed before ARREADY");
  A_AW_HOLD: assert property (disable iff (!rstn) awvalid && !awready |=> awvalid &&
      $stable(awaddr) && $stable(awlen) && $stable(awsize) && $stable(awburst) && $stable(awid))
    else $error("A_AW_HOLD: AW channel changed before AWREADY");
  A_W_HOLD: assert property (disable iff (!rstn) wvalid && !wready |=> wvalid && $stable(wdata) && $stable(wstrb) && $stable(wlast))
    else $error("A_W_HOLD: W channel changed before WREADY");

  // ---------------- Burst legality (MAS §6.4, §17.2; AXI4 INCR) ----------------
  A_AR_INCR: assert property (disable iff (!rstn) arvalid |-> arburst == 2'b01 && arsize == 3'd2)
    else $error("A_AR_INCR: ARBURST=%0d ARSIZE=%0d", arburst, arsize);
  A_AW_INCR: assert property (disable iff (!rstn) awvalid |-> awburst == 2'b01 && awsize == 3'd2)
    else $error("A_AW_INCR: AWBURST=%0d AWSIZE=%0d", awburst, awsize);
  A_AR_4KB: assert property (disable iff (!rstn) arvalid |-> ({20'd0, araddr[11:0]} + ({24'd0, arlen} + 1) * 4) <= 4096)
    else $error("A_AR_4KB: read burst at %08h len %0d crosses a 4 KB boundary", araddr, arlen);
  A_AW_4KB: assert property (disable iff (!rstn) awvalid |-> ({20'd0, awaddr[11:0]} + ({24'd0, awlen} + 1) * 4) <= 4096)
    else $error("A_AW_4KB: write burst at %08h len %0d crosses a 4 KB boundary", awaddr, awlen);
  A_AXI_ALIGNED: assert property (disable iff (!rstn) (arvalid |-> araddr[1:0] == 0) and (awvalid |-> awaddr[1:0] == 0))
    else $error("A_AXI_ALIGNED: unaligned burst address with word-aligned programming");
  // One descriptor at a time (addendum §23.3): read and write IDs agree when both are active.
  A_SAME_ID: assert property (disable iff (!rstn) arvalid && awvalid |-> arid == awid)
    else $error("A_SAME_ID: ARID=%0d AWID=%0d presented together", arid, awid);

  A_KNOWN: assert property (disable iff (!rstn) !$isunknown({arvalid, awvalid, wvalid, bready, rready, ch_irq, dma_irq}))
    else $error("A_KNOWN: X/Z on a DMA output");

  // ---------------- Covers ----------------
  C_AR_STALL:  cover property (disable iff (!rstn) arvalid && !arready ##1 arvalid);
  C_W_STALL:   cover property (disable iff (!rstn) wvalid && !wready ##1 wvalid);
  C_RREADY_LOW:cover property (disable iff (!rstn) rvalid && !rready);
  C_B_ERR:     cover property (disable iff (!rstn) bvalid && bready && bresp != 0);
  C_R_ERR:     cover property (disable iff (!rstn) rvalid && rready && rresp != 0);
  C_AR_4K_END: cover property (disable iff (!rstn) arvalid && arready && ({20'd0, araddr[11:0]} + ({24'd0, arlen} + 1) * 4) == 4096);
  C_AW_4K_END: cover property (disable iff (!rstn) awvalid && awready && ({20'd0, awaddr[11:0]} + ({24'd0, awlen} + 1) * 4) == 4096);
  C_AW_WHILE_B:cover property (disable iff (!rstn) awvalid && awready && !bvalid ##[1:8] awvalid && awready);
  C_MULTI_IRQ: cover property (disable iff (!rstn) $countones(ch_irq) > 1);
  C_DMA_IRQ:   cover property (disable iff (!rstn) dma_irq);
endmodule
