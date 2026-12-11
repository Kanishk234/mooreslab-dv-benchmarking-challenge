// dma_sva.sv - black-box assertions on the DMA's AXI4 master port and interrupt outputs
// (module dma_sva), on its APB3 register port (module dma_apb_sva) and white-box round-robin
// order checks bound into the arbiter (module dma_arb_sva).
// Sources: AMBA AXI4 handshake/burst rules, MAS §5-§10, §17.2, MAS addendum §23-§24 (in spec/dma_v2_mas.pdf, pages 12-15), APB3 §3.
// All clocked properties are disabled while reset is low, except the reset properties.
//
// Each property carries a doc block:
//   Intent  - the rule in one line
//   Spec    - where the rule comes from
//   How     - how the property observes it (signals, auxiliary state)
//   Fail    - what a failure means for the DUT
//   Cover   - the cover property that shows the antecedent occurs (non-vacuity)
// Failure messages print %m, the sampled operands and the expected value. Every failure also
// increments dma_sva_pkg::sva_errors, which the test adds to its UVM error count, so an SVA
// failure fails the test verdict as well as the simulator log.
`timescale 1ns/1ps
`define DMA_SVA_FAIL(ARGS) begin dma_sva_pkg::sva_errors++; $error ARGS; end

module dma_sva #(parameter int N_CH = 8, parameter int W_LIVE_MAX = 1024, parameter int R_LIVE_MAX = 2048,
                 parameter int B_LIVE_MAX = 64,
                 parameter int OUTS_MAX = 4) (    // MAS §15 MAX_OUTSTANDING_TXNS (RTL default 4)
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

  // ======================================================================================
  // Auxiliary state (checker-local; reset with rstn)
  // ======================================================================================
  // AWLEN FIFO: one entry per accepted AW whose W beats are not all accepted yet.
  localparam int AWQ_D = 32;
  logic [7:0]  awq [AWQ_D];
  int unsigned awq_wp, awq_rp, awq_n;   // write/read pointers, occupancy
  int unsigned w_beat;                  // W beats accepted for the burst at the head
  logic        aw_hs, w_hs, b_hs, ar_hs, r_hs;
  logic [7:0]  cur_awlen;               // AWLEN of the burst the next W beat belongs to
  logic [1:0]  awoq [AWQ_D];            // AWADDR[1:0] per queued burst (first-beat strobe rule)
  logic [1:0]  cur_awoff;               // AWADDR[1:0] of the burst the next W beat belongs to
  logic        have_aw;                 // an accepted (or same-cycle) AW exists for the next W beat
  int unsigned w_idle_cyc;              // consecutive cycles with W owed but WVALID low
  int unsigned r_bp_cyc;                // consecutive cycles with RVALID high and RREADY low
  int unsigned b_bp_cyc;                // consecutive cycles with BVALID high and BREADY low
  int unsigned wr_out;                  // AW accepted minus B accepted (write transactions outstanding)
  int unsigned rd_out;                  // AR accepted minus RLAST accepted (read transactions outstanding)

  assign aw_hs = awvalid && awready;
  assign w_hs  = wvalid && wready;
  assign b_hs  = bvalid && bready;
  assign ar_hs = arvalid && arready;
  assign r_hs  = rvalid && rready;
  assign have_aw   = (awq_n != 0) || aw_hs;
  assign cur_awlen = (awq_n != 0) ? awq[awq_rp] : awlen;
  assign cur_awoff = (awq_n != 0) ? awoq[awq_rp] : awaddr[1:0];

  always_ff @(posedge clk) begin
    if (!rstn) begin
      awq_wp <= 0; awq_rp <= 0; awq_n <= 0; w_beat <= 0;
      w_idle_cyc <= 0; r_bp_cyc <= 0; b_bp_cyc <= 0; wr_out <= 0; rd_out <= 0;
    end else begin
      automatic int unsigned n = awq_n;
      automatic int unsigned rp = awq_rp;
      if (aw_hs) begin awq[awq_wp] <= awlen; awoq[awq_wp] <= awaddr[1:0]; awq_wp <= (awq_wp + 1) % AWQ_D; n++; end
      if (w_hs) begin
        if (w_beat == cur_awlen) begin w_beat <= 0; rp = (rp + 1) % AWQ_D; if (n) n--; end
        else w_beat <= w_beat + 1;
      end
      awq_n <= n; awq_rp <= rp;
      w_idle_cyc <= (n != 0 && !wvalid) ? w_idle_cyc + 1 : 0;
      r_bp_cyc   <= (rvalid && !rready) ? r_bp_cyc + 1 : 0;
      b_bp_cyc   <= (bvalid && !bready) ? b_bp_cyc + 1 : 0;
      wr_out     <= wr_out + aw_hs - b_hs;
      rd_out     <= rd_out + ar_hs - (r_hs && rlast);
    end
  end

  // ======================================================================================
  // Outstanding-transaction limit (MAS §15 MAX_OUTSTANDING_TXNS, §6.4, §9.1 stage 2)
  // ======================================================================================
  // Intent : at most OUTS_MAX read transactions outstanding: a new AR is accepted only while
  //          fewer than OUTS_MAX earlier read bursts still owe their RLAST beat.
  // Spec   : MAS §15 ("Limit on concurrently outstanding transactions"), §6.4 / §9.1 (the read
  //          path issues bursts "respecting outstanding transaction limits").
  // How    : rd_out = AR handshakes - RLAST handshakes; at an AR handshake, rd_out (an RLAST in the
  //          same cycle frees its slot) must be below OUTS_MAX.
  // Fail   : a slave or interconnect sized for OUTS_MAX transactions is overrun (BUG-006: the
  //          shipped RTL limits beats, not bursts).                  Cover: C_OUTS_RD_AT_LIMIT
  A_OUTS_RD: assert property (disable iff (!rstn) ar_hs |-> rd_out - (r_hs && rlast) < OUTS_MAX)
    else `DMA_SVA_FAIL(("%m A_OUTS_RD: read transaction %0d accepted while %0d are outstanding (limit OUTS_MAX = %0d)",
                $sampled(rd_out) + 1, $sampled(rd_out), OUTS_MAX))
  // Intent : at most OUTS_MAX write transactions awaiting B.   Spec: MAS §15, addendum §24.2.
  // How    : wr_out = AW handshakes - B handshakes; at an AW handshake, wr_out (a B in the same
  //          cycle frees its slot) must be below OUTS_MAX.
  // Fail   : more write bursts in flight than the configured limit.  Cover: C_OUTS_WR_AT_LIMIT
  A_OUTS_WR: assert property (disable iff (!rstn) aw_hs |-> wr_out - b_hs < OUTS_MAX)
    else `DMA_SVA_FAIL(("%m A_OUTS_WR: write transaction %0d accepted while %0d await B (limit OUTS_MAX = %0d)",
                $sampled(wr_out) + 1, $sampled(wr_out), OUTS_MAX))
  // Antecedent / limit covers: the limit is reached on both paths, and a request is presented
  // while at the limit (it must wait).
  C_OUTS_RD_AT_LIMIT: cover property (disable iff (!rstn) rd_out == OUTS_MAX) dma_sva_pkg::sva_hit("C_OUTS_RD_AT_LIMIT");
  C_OUTS_WR_AT_LIMIT: cover property (disable iff (!rstn) wr_out == OUTS_MAX) dma_sva_pkg::sva_hit("C_OUTS_WR_AT_LIMIT");
  C_OUTS_RD_3:        cover property (disable iff (!rstn) ar_hs && rd_out == OUTS_MAX - 1) dma_sva_pkg::sva_hit("C_OUTS_RD_3");
  C_OUTS_WR_3:        cover property (disable iff (!rstn) aw_hs && wr_out == OUTS_MAX - 1) dma_sva_pkg::sva_hit("C_OUTS_WR_3");

  // ======================================================================================
  // Reset (MAS §10; AXI4 A3.1.2)
  // ======================================================================================
  // Intent : master VALIDs are low while reset is held.
  // Spec   : MAS §10, AXI4 A3.1.2.
  // How    : reset is synchronous, so outputs are required low from the second rising edge
  //          with rstn low ($past(!rstn)).
  // Fail   : DUT issues traffic during reset.          Cover: C_RST_HELD
  A_RST_VALID: assert property (@(posedge clk) !rstn && $past(!rstn) |-> !arvalid && !awvalid && !wvalid)
    else `DMA_SVA_FAIL(("%m A_RST_VALID: AXI VALID high while rstn=0 (ARVALID=%0b AWVALID=%0b WVALID=%0b, expected all 0)",
                $sampled(arvalid), $sampled(awvalid), $sampled(wvalid)))
  // Intent : interrupts are low while reset is held.
  // Spec   : MAS §10, §8.1.      How: as A_RST_VALID, on ch_irq / dma_irq.
  // Fail   : spurious interrupt during reset.          Cover: C_RST_HELD
  A_RST_IRQ: assert property (@(posedge clk) !rstn && $past(!rstn) |-> ch_irq == '0 && !dma_irq)
    else `DMA_SVA_FAIL(("%m A_RST_IRQ: interrupt high while rstn=0 (ch_irq=%b dma_irq=%0b, expected 0)", $sampled(ch_irq), $sampled(dma_irq)))

  // ======================================================================================
  // AXI4 master handshake rules (AXI4 A3.2.1)
  // ======================================================================================
  // Intent : AR payload stable and ARVALID held until ARREADY.
  // Spec   : AXI4 A3.2.1.        How: a cycle with ARVALID && !ARREADY implies ARVALID and $stable payload next cycle.
  // Fail   : read request changed or withdrawn.        Cover: C_AR_STALL
  A_AR_HOLD: assert property (disable iff (!rstn) arvalid && !arready |=> arvalid &&
      $stable(araddr) && $stable(arlen) && $stable(arsize) && $stable(arburst) && $stable(arid))
    else `DMA_SVA_FAIL(("%m A_AR_HOLD: AR changed before ARREADY (now ARVALID=%0b ARADDR=%08h ARLEN=%0d, was ARADDR=%08h ARLEN=%0d)",
                $sampled(arvalid), $sampled(araddr), $sampled(arlen), $past(araddr), $past(arlen)))
  // Intent : AW payload stable and AWVALID held until AWREADY.
  // Spec   : AXI4 A3.2.1.        How: as A_AR_HOLD on the AW channel.
  // Fail   : write request changed or withdrawn.       Cover: C_AW_STALL
  A_AW_HOLD: assert property (disable iff (!rstn) awvalid && !awready |=> awvalid &&
      $stable(awaddr) && $stable(awlen) && $stable(awsize) && $stable(awburst) && $stable(awid))
    else `DMA_SVA_FAIL(("%m A_AW_HOLD: AW changed before AWREADY (now AWVALID=%0b AWADDR=%08h AWLEN=%0d, was AWADDR=%08h AWLEN=%0d)",
                $sampled(awvalid), $sampled(awaddr), $sampled(awlen), $past(awaddr), $past(awlen)))
  // Intent : W payload stable and WVALID held until WREADY.
  // Spec   : AXI4 A3.2.1.        How: as A_AR_HOLD on WDATA/WSTRB/WLAST.
  // Fail   : write data changed or withdrawn.          Cover: C_W_STALL
  A_W_HOLD: assert property (disable iff (!rstn) wvalid && !wready |=> wvalid && $stable(wdata) && $stable(wstrb) && $stable(wlast))
    else `DMA_SVA_FAIL(("%m A_W_HOLD: W changed before WREADY (now WVALID=%0b WDATA=%08h WSTRB=%b WLAST=%0b, was WDATA=%08h WSTRB=%b)",
                $sampled(wvalid), $sampled(wdata), $sampled(wstrb), $sampled(wlast), $past(wdata), $past(wstrb)))

  // ======================================================================================
  // Write framing and liveness (AXI4 A3.4.1, A3.3.1; addendum §24)
  // ======================================================================================
  // Intent : WLAST is high on exactly the AWLEN+1-th beat of each burst.
  // Spec   : AXI4 A3.4.1, MAS §6.4.
  // How    : AWLEN of each accepted AW is pushed into a FIFO; w_beat counts accepted W beats of
  //          the head burst; on each W handshake WLAST must equal (w_beat == head AWLEN).
  // Fail   : burst framing broken; the slave would misplace beats or hang.   Cover: C_WLAST_HS, C_W_MULTI
  A_WLAST: assert property (disable iff (!rstn) w_hs && have_aw |-> wlast == (w_beat == cur_awlen))
    else `DMA_SVA_FAIL(("%m A_WLAST: W beat %0d of a %0d-beat burst has WLAST=%0b (expected %0b)",
                $sampled(w_beat), $sampled(cur_awlen) + 1, $sampled(wlast), ($sampled(w_beat) == $sampled(cur_awlen))))
  // Intent : no W beat is accepted without an accepted (or same-cycle) AW to own it.
  // Spec   : addendum §24.2 (the DMA issues each AW before its data).
  // How    : on a W handshake the AWLEN FIFO is non-empty or an AW handshake happens in the same cycle.
  // Fail   : orphan write data.                        Cover: C_W_HS
  A_W_HAS_AW: assert property (disable iff (!rstn) w_hs |-> have_aw)
    else `DMA_SVA_FAIL(("%m A_W_HAS_AW: W beat accepted with no outstanding AW (WDATA=%08h WLAST=%0b, AW FIFO=%0d)", $sampled(wdata), $sampled(wlast), $sampled(awq_n)))
  // Intent : bounded progress - once a write burst is accepted, the DMA presents its data within W_LIVE_MAX cycles.
  // Spec   : MAS §6.4, AXI4 A3.3.1.
  // How    : w_idle_cyc counts consecutive cycles with W beats owed (FIFO non-empty) and WVALID low.
  // Fail   : write path hang.                          Cover: C_W_OWED
  A_W_LIVE: assert property (disable iff (!rstn) w_idle_cyc < W_LIVE_MAX)
    else `DMA_SVA_FAIL(("%m A_W_LIVE: %0d W burst(s) owed but WVALID low for %0d cycles (limit %0d)", $sampled(awq_n), $sampled(w_idle_cyc), W_LIVE_MAX))
  // Intent : the DMA eventually accepts read data - buffer back-pressure is bounded.
  // Spec   : MAS §7.3, §9.3.     How: r_bp_cyc counts consecutive RVALID && !RREADY cycles.
  // Fail   : read path deadlock.                       Cover: C_RREADY_LOW
  // On a spec-correct engine RREADY is never low against RVALID (MAS §6.4/§9.3: reads are
  // issued only with buffer headroom for every beat), so C_RREADY_LOW stays at 0 on the
  // fixed RTL and this assertion is a deadlock guard for an engine that breaks that rule.
  A_R_LIVE: assert property (disable iff (!rstn) r_bp_cyc < R_LIVE_MAX)
    else `DMA_SVA_FAIL(("%m A_R_LIVE: RVALID high with RREADY low for %0d cycles (limit %0d)", $sampled(r_bp_cyc), R_LIVE_MAX))
  // Intent : the DMA accepts write responses within B_LIVE_MAX cycles.
  // Spec   : addendum §24.1.     How: b_bp_cyc counts consecutive BVALID && !BREADY cycles.
  // Fail   : B channel stalled by the master.          Cover: C_B_STALL (unreached if BREADY is always high)
  A_B_LIVE: assert property (disable iff (!rstn) b_bp_cyc < B_LIVE_MAX)
    else `DMA_SVA_FAIL(("%m A_B_LIVE: BVALID high with BREADY low for %0d cycles (limit %0d)", $sampled(b_bp_cyc), B_LIVE_MAX))

  // ======================================================================================
  // Burst legality (MAS §6.4, §17.2; AXI4 A3.4.1)
  // ======================================================================================
  // Intent : read bursts are INCR, AxSIZE = bus width, at most 16 beats.
  // Spec   : MAS §6.4, §17.2.    How: checked while ARVALID.
  // Fail   : illegal burst type, size or length.       Cover: C_AR_HS
  A_AR_INCR: assert property (disable iff (!rstn) arvalid |-> arburst == 2'b01 && arsize == 3'd2 && arlen < 8'd16)
    else `DMA_SVA_FAIL(("%m A_AR_INCR: ARBURST=%0d ARSIZE=%0d ARLEN=%0d (expected 1, 2, <=15)", $sampled(arburst), $sampled(arsize), $sampled(arlen)))
  // Intent : write bursts are INCR, AxSIZE = bus width, at most 16 beats.
  // Spec   : MAS §6.4, §17.2.    How: checked while AWVALID.
  // Fail   : illegal burst type, size or length.       Cover: C_AW_HS
  A_AW_INCR: assert property (disable iff (!rstn) awvalid |-> awburst == 2'b01 && awsize == 3'd2 && awlen < 8'd16)
    else `DMA_SVA_FAIL(("%m A_AW_INCR: AWBURST=%0d AWSIZE=%0d AWLEN=%0d (expected 1, 2, <=15)", $sampled(awburst), $sampled(awsize), $sampled(awlen)))
  // Intent : no read burst crosses a 4 KB boundary.
  // Spec   : AXI4 A3.4.1, MAS §6.4.   How: page offset + (ARLEN+1)*4 <= 4096 while ARVALID.
  // Fail   : burst straddles two pages.                Cover: C_AR_4K_END
  A_AR_4KB: assert property (disable iff (!rstn) arvalid |-> ({20'd0, araddr[11:0]} + ({24'd0, arlen} + 1) * 4) <= 4096)
    else `DMA_SVA_FAIL(("%m A_AR_4KB: read burst at %08h len %0d ends at page offset %0d (limit 4096)",
                $sampled(araddr), $sampled(arlen) + 1, {20'd0, araddr[11:0]} + ({24'd0, arlen} + 1) * 4))
  // Intent : no write burst crosses a 4 KB boundary.
  // Spec   : AXI4 A3.4.1, MAS §6.4.   How: as A_AR_4KB on AW.
  // Fail   : burst straddles two pages.                Cover: C_AW_4K_END
  A_AW_4KB: assert property (disable iff (!rstn) awvalid |-> ({20'd0, awaddr[11:0]} + ({24'd0, awlen} + 1) * 4) <= 4096)
    else `DMA_SVA_FAIL(("%m A_AW_4KB: write burst at %08h len %0d ends at page offset %0d (limit 4096)",
                $sampled(awaddr), $sampled(awlen) + 1, {20'd0, awaddr[11:0]} + ({24'd0, awlen} + 1) * 4))
  // Intent : the first write beat of a burst at an unaligned AWADDR strobes no byte below it.
  // Spec   : AXI4 A3.4.3 (unaligned transfers: the master signals the start bytes with WSTRB);
  //          MAS §5.1 "data strobe semantics follow AXI4 rules"; AMB-09 (SOURCE / DESTINATION may
  //          be unaligned: the MAS states no alignment requirement).
  // How    : first W beat of the burst at the head of the AW FIFO: WSTRB & ((1 << AWADDR[1:0]) - 1) == 0.
  // Fail   : a write strobes bytes before the destination (memory below DESTINATION overwritten,
  //          BUG-014).                                  Cover: C_AW_UNALIGNED, C_AR_UNALIGNED
  A_W_STRB_UNALIGNED: assert property (disable iff (!rstn) w_hs && have_aw && w_beat == 0 |-> (wstrb & ((4'b0001 << cur_awoff) - 4'b0001)) == 4'b0000)
    else `DMA_SVA_FAIL(("%m A_W_STRB_UNALIGNED: first beat of the burst at AWADDR offset %0d has WSTRB=%b (lanes below the address strobed)",
                $sampled(cur_awoff), $sampled(wstrb)))
  C_AW_UNALIGNED: cover property (disable iff (!rstn) aw_hs && awaddr[1:0] != 2'b00) dma_sva_pkg::sva_hit("C_AW_UNALIGNED");
  C_AR_UNALIGNED: cover property (disable iff (!rstn) ar_hs && araddr[1:0] != 2'b00) dma_sva_pkg::sva_hit("C_AR_UNALIGNED");
  // Intent : a transfer that ends at the top of the address space does not wrap to address 0.
  // Spec   : AXI4 A3.4.1 (an INCR burst must not cross 4 KB, so it cannot wrap the 32-bit space); AMB-09.
  // How    : ARVALID / AWVALID -> the burst's last byte stays at or below 0xFFFF_FFFF (33-bit sum).
  // Fail   : address arithmetic wrapped past 0xFFFF_FFFF.  Cover: C_TOP_OF_SPACE
  A_NO_ADDR_WRAP: assert property (disable iff (!rstn)
                    (arvalid |-> 33'({araddr[31:2], 2'b00}) + 33'(arlen) * 4 + 3 <= 33'h0_FFFF_FFFF) and
                    (awvalid |-> 33'({awaddr[31:2], 2'b00}) + 33'(awlen) * 4 + 3 <= 33'h0_FFFF_FFFF))
    else `DMA_SVA_FAIL(("%m A_NO_ADDR_WRAP: burst wraps the address space (ARADDR=%08h ARLEN=%0d AWADDR=%08h AWLEN=%0d)",
                $sampled(araddr), $sampled(arlen), $sampled(awaddr), $sampled(awlen)))
  C_TOP_OF_SPACE: cover property (disable iff (!rstn) (aw_hs && {awaddr[31:2], 2'b00} + 32'(awlen) * 4 == 32'hFFFF_FFFC) ||
                                                       (ar_hs && {araddr[31:2], 2'b00} + 32'(arlen) * 4 == 32'hFFFF_FFFC)) dma_sva_pkg::sva_hit("C_TOP_OF_SPACE");
  // Intent : one descriptor at a time - read and write IDs agree when both are presented.
  // Spec   : addendum §23.3.     How: ARID == AWID whenever ARVALID && AWVALID.
  // Fail   : two channels' bursts interleaved.         Cover: C_SAME_ID
  A_SAME_ID: assert property (disable iff (!rstn) arvalid && awvalid |-> arid == awid)
    else `DMA_SVA_FAIL(("%m A_SAME_ID: ARID=%0d AWID=%0d presented together (expected equal)", $sampled(arid), $sampled(awid)))
  // Intent : AXI IDs are channel indices.   Spec: addendum §23.3.   How: ARID < N_CH while ARVALID.
  // Fail   : ID outside the channel range.             Cover: C_AR_HS
  A_ID_RANGE_AR: assert property (disable iff (!rstn) arvalid |-> arid < N_CH)
    else `DMA_SVA_FAIL(("%m A_ID_RANGE_AR: ARID=%0d (channels 0..%0d)", $sampled(arid), N_CH - 1))
  // Intent : as A_ID_RANGE_AR for AWID.     Spec: addendum §23.3.   How: AWID < N_CH while AWVALID.
  // Fail   : ID outside the channel range.             Cover: C_AW_HS
  A_ID_RANGE_AW: assert property (disable iff (!rstn) awvalid |-> awid < N_CH)
    else `DMA_SVA_FAIL(("%m A_ID_RANGE_AW: AWID=%0d (channels 0..%0d)", $sampled(awid), N_CH - 1))

  // ======================================================================================
  // X checks (4-state simulators; Verilator is 2-state, see README)
  // ======================================================================================
  // Intent : control outputs never X/Z out of reset.  Spec: AXI4 A3.1.   How: $isunknown every cycle out of reset.
  // Fail   : undriven control output.                  Cover: C_RST_EXIT (checking starts at reset exit)
  A_KNOWN: assert property (disable iff (!rstn) !$isunknown({arvalid, awvalid, wvalid, bready, rready, ch_irq, dma_irq}))
    else `DMA_SVA_FAIL(("%m A_KNOWN: X/Z on a control output (AR/AW/W VALID=%b%b%b BREADY=%b RREADY=%b ch_irq=%b dma_irq=%b)",
                $sampled(arvalid), $sampled(awvalid), $sampled(wvalid), $sampled(bready), $sampled(rready), $sampled(ch_irq), $sampled(dma_irq)))
  // Intent : AR payload known while ARVALID.  Spec: AXI4 A3.1.   How: $isunknown on the payload.
  // Fail   : undriven address/control.                 Cover: C_AR_HS
  A_KNOWN_AR: assert property (disable iff (!rstn) arvalid |-> !$isunknown({araddr, arlen, arsize, arburst, arid}))
    else `DMA_SVA_FAIL(("%m A_KNOWN_AR: X/Z on AR payload while ARVALID (ARADDR=%h ARLEN=%h ARID=%h)", $sampled(araddr), $sampled(arlen), $sampled(arid)))
  // Intent : AW payload known while AWVALID.  Spec: AXI4 A3.1.   How: as A_KNOWN_AR.
  // Fail   : undriven address/control.                 Cover: C_AW_HS
  A_KNOWN_AW: assert property (disable iff (!rstn) awvalid |-> !$isunknown({awaddr, awlen, awsize, awburst, awid}))
    else `DMA_SVA_FAIL(("%m A_KNOWN_AW: X/Z on AW payload while AWVALID (AWADDR=%h AWLEN=%h AWID=%h)", $sampled(awaddr), $sampled(awlen), $sampled(awid)))
  // Intent : W payload known while WVALID.    Spec: AXI4 A3.1.   How: as A_KNOWN_AR.
  // Fail   : undriven write data.                      Cover: C_W_HS
  A_KNOWN_W: assert property (disable iff (!rstn) wvalid |-> !$isunknown({wdata, wstrb, wlast}))
    else `DMA_SVA_FAIL(("%m A_KNOWN_W: X/Z on W payload while WVALID (WDATA=%h WSTRB=%b WLAST=%b)", $sampled(wdata), $sampled(wstrb), $sampled(wlast)))

  // ======================================================================================
  // Covers (antecedent witnesses; every assertion above names its cover)
  // ======================================================================================
  C_RST_HELD: cover property (@(posedge clk) !rstn && $past(!rstn)) dma_sva_pkg::sva_hit("C_RST_HELD");
  C_RST_EXIT: cover property (@(posedge clk) !rstn ##1 rstn) dma_sva_pkg::sva_hit("C_RST_EXIT");
  C_AR_HS: cover property (disable iff (!rstn) ar_hs) dma_sva_pkg::sva_hit("C_AR_HS");
  C_AW_HS: cover property (disable iff (!rstn) aw_hs) dma_sva_pkg::sva_hit("C_AW_HS");
  C_W_HS: cover property (disable iff (!rstn) w_hs) dma_sva_pkg::sva_hit("C_W_HS");
  C_B_HS: cover property (disable iff (!rstn) b_hs) dma_sva_pkg::sva_hit("C_B_HS");
  C_R_HS: cover property (disable iff (!rstn) r_hs) dma_sva_pkg::sva_hit("C_R_HS");
  C_WLAST_HS: cover property (disable iff (!rstn) w_hs && wlast) dma_sva_pkg::sva_hit("C_WLAST_HS");
  C_W_MULTI: cover property (disable iff (!rstn) w_hs && wlast && w_beat != 0) dma_sva_pkg::sva_hit("C_W_MULTI");   // last beat of a multi-beat burst
  C_AR_STALL: cover property (disable iff (!rstn) arvalid && !arready ##1 arvalid) dma_sva_pkg::sva_hit("C_AR_STALL");
  C_AW_STALL: cover property (disable iff (!rstn) awvalid && !awready ##1 awvalid) dma_sva_pkg::sva_hit("C_AW_STALL");
  C_W_STALL: cover property (disable iff (!rstn) wvalid && !wready ##1 wvalid) dma_sva_pkg::sva_hit("C_W_STALL");
  C_W_OWED: cover property (disable iff (!rstn) awq_n != 0 && !wvalid) dma_sva_pkg::sva_hit("C_W_OWED");
  C_B_STALL: cover property (disable iff (!rstn) bvalid && !bready) dma_sva_pkg::sva_hit("C_B_STALL");
  C_RREADY_LOW: cover property (disable iff (!rstn) rvalid && !rready) dma_sva_pkg::sva_hit("C_RREADY_LOW");
  C_SAME_ID: cover property (disable iff (!rstn) arvalid && awvalid) dma_sva_pkg::sva_hit("C_SAME_ID");
  C_B_ERR: cover property (disable iff (!rstn) b_hs && bresp != 0) dma_sva_pkg::sva_hit("C_B_ERR");
  C_R_ERR: cover property (disable iff (!rstn) r_hs && rresp != 0) dma_sva_pkg::sva_hit("C_R_ERR");
  C_R_ERR_MID: cover property (disable iff (!rstn) r_hs && rresp != 0 && !rlast) dma_sva_pkg::sva_hit("C_R_ERR_MID");   // error before the last beat of a burst
  C_AR_4K_END: cover property (disable iff (!rstn) ar_hs && ({20'd0, araddr[11:0]} + ({24'd0, arlen} + 1) * 4) == 4096) dma_sva_pkg::sva_hit("C_AR_4K_END");
  C_AW_4K_END: cover property (disable iff (!rstn) aw_hs && ({20'd0, awaddr[11:0]} + ({24'd0, awlen} + 1) * 4) == 4096) dma_sva_pkg::sva_hit("C_AW_4K_END");
  C_AR_16: cover property (disable iff (!rstn) ar_hs && arlen == 8'd15) dma_sva_pkg::sva_hit("C_AR_16");
  C_AW_16: cover property (disable iff (!rstn) aw_hs && awlen == 8'd15) dma_sva_pkg::sva_hit("C_AW_16");
  C_AW_WHILE_B: cover property (disable iff (!rstn) aw_hs && wr_out != 0) dma_sva_pkg::sva_hit("C_AW_WHILE_B");
  C_WR_OUT_3: cover property (disable iff (!rstn) wr_out >= 3) dma_sva_pkg::sva_hit("C_WR_OUT_3");
  C_B_ERR_OUT2: cover property (disable iff (!rstn) b_hs && bresp != 0 && wr_out >= 2) dma_sva_pkg::sva_hit("C_B_ERR_OUT2");  // write error with >= 2 writes outstanding
  C_MULTI_IRQ: cover property (disable iff (!rstn) $countones(ch_irq) > 1) dma_sva_pkg::sva_hit("C_MULTI_IRQ");
  C_DMA_IRQ: cover property (disable iff (!rstn) dma_irq) dma_sva_pkg::sva_hit("C_DMA_IRQ");
endmodule

// APB3 protocol checks on the DUT's register port (MAS §5.2, AMBA APB3 IHI0024D §3).
// PSEL/PENABLE/PADDR sequencing rules check the testbench master (stimulus legality);
// PREADY/PRDATA rules check the DUT.
module dma_apb_sva #(parameter int READY_MAX = 16) (
  input logic clk, presetn, psel, penable, pwrite, pready,
  input logic [11:0] paddr, input logic [31:0] pwdata, input logic [31:0] prdata
);
  default clocking cb @(posedge clk); endclocking
  default disable iff (!presetn);

  logic setup, access, done;
  int unsigned wait_cyc;
  assign setup  = psel && !penable;
  assign access = psel && penable;
  assign done   = access && pready;
  always_ff @(posedge clk) if (!presetn) wait_cyc <= 0; else wait_cyc <= (access && !pready) ? wait_cyc + 1 : 0;

  // Intent : SETUP lasts one cycle and is followed by ACCESS.   Spec: APB3 §3.1 (state diagram).
  // How    : PSEL && !PENABLE implies PSEL && PENABLE at the next edge.
  // Fail   : master skipped ACCESS (TB bug).                    Cover: C_APB_SETUP
  A_APB_SETUP_ACCESS: assert property (setup |=> access)
    else `DMA_SVA_FAIL(("%m A_APB_SETUP_ACCESS: SETUP not followed by ACCESS (now PSEL=%0b PENABLE=%0b PADDR=%03h)", $sampled(psel), $sampled(penable), $sampled(paddr)))
  // Intent : PENABLE only together with PSEL.   Spec: APB3 §3.1.   How: PENABLE implies PSEL.
  // Fail   : malformed transfer (TB bug).                       Cover: C_APB_ACCESS
  A_APB_PENABLE_PSEL: assert property (penable |-> psel)
    else `DMA_SVA_FAIL(("%m A_APB_PENABLE_PSEL: PENABLE=%0b without PSEL=%0b (PADDR=%03h)", $sampled(penable), $sampled(psel), $sampled(paddr)))
  // Intent : address, direction and write data stable from SETUP into ACCESS and through wait states.
  // Spec   : APB3 §3.1, §3.2.   How: $stable across SETUP->ACCESS and ACCESS-with-wait cycles.
  // Fail   : transfer fields changed mid-transfer.              Cover: C_APB_SETUP
  A_APB_STABLE: assert property ((setup || (access && !pready)) |=> $stable(paddr) && $stable(pwrite) && (!pwrite || $stable(pwdata)))
    else `DMA_SVA_FAIL(("%m A_APB_STABLE: PADDR/PWRITE/PWDATA changed (PADDR %03h -> %03h, PWRITE %0b -> %0b)", $past(paddr), $sampled(paddr), $past(pwrite), $sampled(pwrite)))
  // Intent : a completed ACCESS is followed by IDLE or a new SETUP, never a second ACCESS.
  // Spec   : APB3 §3.1.          How: ACCESS && PREADY implies PENABLE low at the next edge.
  // Fail   : transfer repeated.                                 Cover: C_APB_DONE, C_APB_B2B
  A_APB_END: assert property (done |=> !penable)
    else `DMA_SVA_FAIL(("%m A_APB_END: PENABLE=%0b one cycle after the transfer at %03h completed", $sampled(penable), $past(paddr)))
  // Intent : the requester's control and write data are known whenever PSEL is high.
  // Spec   : APB3 §2.1 / §3.1 (PADDR, PWRITE valid from SETUP; PWDATA valid for a write).
  // How    : PSEL |-> PADDR, PWRITE known, and PWDATA known when PWRITE.
  // Fail   : X/Z address, direction or write data presented to the register file.   Cover: C_APB_ACCESS
  A_APB_CTRL_KNOWN: assert property (psel |-> !$isunknown({paddr, pwrite}) && (!pwrite || !$isunknown(pwdata)))
    else `DMA_SVA_FAIL(("%m A_APB_CTRL_KNOWN: PSEL with PADDR=%h PWRITE=%b PWDATA=%h", $sampled(paddr), $sampled(pwrite), $sampled(pwdata)))
  // Intent : ACCESS is entered only from SETUP (never IDLE -> ACCESS).
  // Spec   : APB3 §4.1 operating states (IDLE -> SETUP -> ACCESS).
  // How    : a cycle in ACCESS that is not a wait-state continuation follows a SETUP cycle:
  //          $rose(penable) |-> $past(setup).
  // Fail   : PENABLE rises without a SETUP cycle (the illegal IDLE -> ACCESS transition, also an
  //          illegal bin of dma_apb_phase_cg).                    Cover: C_APB_ACCESS
  A_APB_NO_ACCESS_WO_SETUP: assert property ($rose(penable) |-> $past(setup))
    else `DMA_SVA_FAIL(("%m A_APB_NO_ACCESS_WO_SETUP: PENABLE rose at %03h without a SETUP cycle (PSEL was %0b)", $sampled(paddr), $past(psel)))
  // Intent : DUT drives PREADY to a known value during ACCESS.   Spec: APB3 §3.3 (MAS §5.2 names the APB3 port).
  // How    : $isunknown(PREADY) in ACCESS.
  // Fail   : undriven handshake.                                Cover: C_APB_ACCESS
  A_APB_PREADY_KNOWN: assert property (access |-> !$isunknown(pready))
    else `DMA_SVA_FAIL(("%m A_APB_PREADY_KNOWN: PREADY=%b during ACCESS at %03h", $sampled(pready), $sampled(paddr)))
  // Intent : DUT drives PRDATA when a read completes.   Spec: APB3 §3.3 (MAS §5.2 names the APB3 port).
  // How    : $isunknown(PRDATA) on ACCESS && PREADY && !PWRITE.
  // Fail   : undriven read data.                                Cover: C_APB_RD
  A_APB_PRDATA_KNOWN: assert property (done && !pwrite |-> !$isunknown(prdata))
    else `DMA_SVA_FAIL(("%m A_APB_PRDATA_KNOWN: PRDATA=%h when a read completes at %03h", $sampled(prdata), $sampled(paddr)))
  // Intent : DUT answers within READY_MAX wait states.   Spec: DV decision (RTL-derived bound; the
  //          MAS gives no wait-state limit - the register block is zero-wait in the RTL).
  // How    : wait_cyc counts consecutive ACCESS cycles with PREADY low.
  // Fail   : register access hangs.                             Cover: C_APB_ACCESS
  A_APB_READY_BOUND: assert property (wait_cyc < READY_MAX)
    else `DMA_SVA_FAIL(("%m A_APB_READY_BOUND: PREADY low for %0d ACCESS cycles at %03h (limit %0d)", $sampled(wait_cyc), $sampled(paddr), READY_MAX))
  // Intent : no transfer while reset is held (TB master idles the bus).   Spec: APB3 §2.1.
  // How    : from the second edge with PRESETn low, PSEL and PENABLE are low.
  // Fail   : stimulus during reset (TB bug).                    Cover: C_APB_RST_HELD
  A_APB_RST: assert property (@(posedge clk) disable iff (1'b0) !presetn && $past(!presetn) |-> !psel && !penable)
    else `DMA_SVA_FAIL(("%m A_APB_RST: PSEL=%0b PENABLE=%0b during reset", $sampled(psel), $sampled(penable)))

  C_APB_SETUP: cover property (setup) dma_sva_pkg::sva_hit("C_APB_SETUP");
  C_APB_ACCESS: cover property (access) dma_sva_pkg::sva_hit("C_APB_ACCESS");
  C_APB_DONE: cover property (done) dma_sva_pkg::sva_hit("C_APB_DONE");
  C_APB_WR: cover property (done && pwrite) dma_sva_pkg::sva_hit("C_APB_WR");
  C_APB_RD: cover property (done && !pwrite) dma_sva_pkg::sva_hit("C_APB_RD");
  C_APB_B2B: cover property (done ##1 setup) dma_sva_pkg::sva_hit("C_APB_B2B");                 // back-to-back transfers, no IDLE between
  C_APB_B2B_WR_RD: cover property (done && pwrite ##1 setup ##1 done && !pwrite) dma_sva_pkg::sva_hit("C_APB_B2B_WR_RD");
  C_APB_STATUS_RD: cover property (done && !pwrite && paddr[11:8] != 4'hF && paddr[7:0] == 8'h10) dma_sva_pkg::sva_hit("C_APB_STATUS_RD");
  C_APB_RST_HELD: cover property (@(posedge clk) disable iff (1'b0) !presetn && $past(!presetn)) dma_sva_pkg::sva_hit("C_APB_RST_HELD");
  C_APB_RST_IN_ACCESS: cover property (@(posedge clk) disable iff (1'b0) access && !presetn) dma_sva_pkg::sva_hit("C_APB_RST_IN_ACCESS");   // reset hits an ACCESS cycle (TS-10)
  // Wait-state antecedent of A_APB_STABLE / A_APB_READY_BOUND. The register block answers with
  // zero wait states (RTL-derived: PREADY is tied high; MAS §5.2 only requires a bounded
  // response), so this cover is expected to stay at 0 hits on this DUT; it is listed so a DUT
  // that does insert wait states shows the antecedent firing (RTL-derived DV note, testplan §7).
  C_APB_WAIT: cover property (access && !pready) dma_sva_pkg::sva_hit("C_APB_WAIT");
endmodule
// Round-robin order checks inside the arbiter (white-box, bound to dma_rr_arbiter by tb_top).
// The descriptor queue (depth 8) only back-pressures the channels when it is full, so the
// black-box check CHK-ARB-WAIT sees unfair rotation only under saturation; these properties
// check every accepted grant.
// AMB-10 decision: classic round-robin, the priority pointer moves to the channel after the
// one just served (MAS §6.3 "fair service ... rotates only when a request is accepted",
// §14 "bounded wait"). Override +define+DMA_ARB_ROTATE_PLUS1 checks the alternative reading
// (pointer advances by one position per accept, whoever won).
module dma_arb_sva #(parameter int N = 8) (
  input logic clk, rstn, accept,
  input logic [N-1:0] req, grant
);
  default clocking cb @(posedge clk); endclocking
  default disable iff (!rstn);

  int unsigned last_acc;     // channel served by the last accepted grant (N-1 after reset: channel 0 first)
  int unsigned ptr_m;        // model pointer: first channel with priority
  always_ff @(posedge clk)
    if (!rstn) begin last_acc <= N - 1; ptr_m <= 0; end
    else if (accept) begin
      for (int i = 0; i < N; i++) if (grant[i]) last_acc <= i;
`ifdef DMA_ARB_ROTATE_PLUS1
      ptr_m <= (ptr_m + 1) % N;
`else
      for (int i = 0; i < N; i++) if (grant[i]) ptr_m <= (i + 1) % N;
`endif
    end

  function automatic logic [N-1:0] rr_pick(logic [N-1:0] r, int unsigned p);
    rr_pick = '0;
    for (int k = 0; k < N; k++) if (r[(p + k) % N]) begin rr_pick[(p + k) % N] = 1'b1; break; end
  endfunction

  logic [N-1:0] exp_grant;
  assign exp_grant = rr_pick(req, ptr_m);

  // Intent : an accepted grant goes to the first requesting channel after the one served last.
  // Spec   : MAS §6.3, §12.2, §14 (AMB-10 decision above).
  // How    : ptr_m = (last accepted channel + 1) mod N; exp_grant = first set bit of req from ptr_m.
  // Fail   : rotation wrong (e.g. pointer not moved past the winner, fixed priority): a channel can
  //          be served repeatedly while another one waits.          Cover: C_ARB_PASS, C_ARB_WRAP
  A_ARB_RR_ORDER: assert property (accept |-> grant == exp_grant)
    else `DMA_SVA_FAIL(("%m A_ARB_RR_ORDER: req=%b last served ch%0d -> grant=%b, expected %b", $sampled(req), $sampled(last_acc), $sampled(grant), $sampled(exp_grant)))
  // Intent : at most one grant, only to a requester.   Spec: MAS §6.3, §23.3 (one descriptor per grant).
  // How    : grant is one-hot or zero and a subset of req.    Fail: two descriptors pushed at once.
  // Cover  : C_ARB_CONTEND
  A_ARB_ONEHOT: assert property ($onehot0(grant) && (grant & ~req) == '0)
    else `DMA_SVA_FAIL(("%m A_ARB_ONEHOT: grant=%b req=%b", $sampled(grant), $sampled(req)))
  // Intent : work conserving - a request is always granted.   Spec: MAS §6.3, §7.1 step 2.
  // How    : req != 0 implies grant != 0 (the queue decides whether the grant is accepted).
  // Fail   : a channel can be starved by the arbiter itself.     Cover: C_ARB_CONTEND
  A_ARB_WORK_CONSERVING: assert property (req != '0 |-> grant != '0)
    else `DMA_SVA_FAIL(("%m A_ARB_WORK_CONSERVING: req=%b but no grant", $sampled(req)))

  // Non-vacuity of the rotation check: two or more channels requesting at an accept; an accept
  // where the winner is not the lowest requester (the pointer skipped lower channels); an accept
  // that wraps from a high channel to a lower one.
  C_ARB_CONTEND: cover property (accept && $countones(req) >= 2) dma_sva_pkg::sva_hit("C_ARB_CONTEND");
  C_ARB_PASS: cover property (accept && $countones(req) >= 2 && ((grant - 1'b1) & req) != '0) dma_sva_pkg::sva_hit("C_ARB_PASS");
  C_ARB_WRAP: cover property (accept && $countones(req) >= 2 && grant < (1 << last_acc)) dma_sva_pkg::sva_hit("C_ARB_WRAP");
endmodule

// Tier-2 (white-box) occupancy checker, bound into the data FIFO (dma_fifo) and the
// descriptor queue (dma_desc_queue) by tb_top. Both drop a push while full and ignore a pop
// while empty, so either event loses or invents data silently; neither may happen.
// Intent : no push into a full buffer, no pop from an empty one, occupancy within 0..DEPTH.
// Spec   : MAS §6.2 (descriptor queue decouples channel control; a full queue back-pressures
//          the arbiter, §7.3), §6.4 (read path respects buffer headroom), §7.2 (data buffer).
// How    : push && full, pop && empty and count > DEPTH on every edge out of reset.
// Fail   : BUG-005 on the shipped RTL (read beats written into a full data FIFO are dropped);
//          a descriptor pushed into a full queue would be lost.
// Cover  : C_BUF_FULL (the full state is reached), C_BUF_PUSH_POP (simultaneous push and pop).
module dma_occ_sva #(parameter int DEPTH = 8, parameter string NAME = "buffer") (
  input logic clk, rstn, push, pop, full, empty,
  input logic [$clog2(DEPTH+1)-1:0] count
);
  default clocking cb @(posedge clk); endclocking
  default disable iff (!rstn);
  // Occupancy checker for the data buffer (MAS §6.4) and the descriptor queue (MAS §6.2), bound
  // to each by type in tb_top.sv. NAME selects which in every message and cover label.

  // Intent : a push never meets a full store.  Spec: MAS §6.4 / §7.3 backpressure ("central data
  //          buffer ... with backpressure awareness"), §6.2 queue full holds the producer.
  // How    : push |-> !full.  Fail: an entry written into a full store is dropped (BUG-005).
  // Cover  : C_BUF_FULL (the store reaches full, so the antecedent's boundary is exercised).
  A_BUF_NO_OVERFLOW: assert property (push |-> !full)
    else `DMA_SVA_FAIL(("%m A_BUF_NO_OVERFLOW: push into the full %s (count=%0d of %0d): the entry is dropped", NAME, $sampled(count), DEPTH))
  // Intent : a pop never meets an empty store.  Spec: MAS §6.2 / §6.4 (consumer pops only valid data).
  // How    : pop |-> !empty.  Fail: stale or undefined data consumed.
  // Cover  : C_BUF_DRAIN (the last entry popped: the pop at count == 1 that empties the store).
  A_BUF_NO_UNDERFLOW: assert property (pop |-> !empty)
    else `DMA_SVA_FAIL(("%m A_BUF_NO_UNDERFLOW: pop from the empty %s", NAME))
  // Intent : the occupancy flags agree with the count, and the count with the depth.
  // Spec   : MAS §6.2 "exposes full/empty/occupancy".  How: count <= DEPTH, full == (count == DEPTH),
  //          empty == (count == 0) every cycle.  Fail: a flag out of step (producer or consumer misled).
  // Cover  : C_BUF_FULL, C_BUF_DRAIN.
  A_BUF_COUNT: assert property (count <= DEPTH && full == (count == DEPTH) && empty == (count == 0))
    else `DMA_SVA_FAIL(("%m A_BUF_COUNT: %s count=%0d full=%0b empty=%0b (depth %0d)", NAME, $sampled(count), $sampled(full), $sampled(empty), DEPTH))
  // Intent : the count moves by exactly push - pop.  Spec: MAS §6.2 / §6.4 occupancy.
  // How    : $past(count) + push - pop == count at every edge after reset.  Fail: an entry lost or
  //          duplicated without an overflow / underflow (a counter or pointer fault).
  // Cover  : C_BUF_PUSH_POP (push and pop in one cycle: count unchanged).
  A_BUF_COUNT_STEP: assert property (rstn && $past(rstn) |-> int'(count) == int'($past(count)) + int'($past(push && !full)) - int'($past(pop && !empty)))
    else `DMA_SVA_FAIL(("%m A_BUF_COUNT_STEP: %s count %0d -> %0d with push=%0b pop=%0b", NAME, $past(count), $sampled(count), $past(push), $past(pop)))
  // Intent : reset empties the store.  Spec: MAS §10 (reset drops everything in flight), §6.2 / §6.4.
  // How    : at the first edge after rstn is released (sampled low, then high): count == 0, empty,
  //          not full. Not disabled by reset (it checks the reset itself).
  // Fail   : entries survive reset (a stale descriptor or data word replayed after reset).
  // Cover  : C_BUF_RST_BUSY (reset while the store held entries, so the property has work to do).
  A_BUF_RST: assert property (@(posedge clk) disable iff (1'b0) !$past(rstn) && rstn |-> count == 0 && empty && !full)
    else `DMA_SVA_FAIL(("%m A_BUF_RST: %s after reset count=%0d empty=%0b full=%0b", NAME, $sampled(count), $sampled(empty), $sampled(full)))
  C_BUF_FULL: cover property (full) dma_sva_pkg::sva_hit({"C_BUF_FULL ", NAME});
  C_BUF_PUSH_POP: cover property (push && pop) dma_sva_pkg::sva_hit({"C_BUF_PUSH_POP ", NAME});
  C_BUF_DRAIN: cover property (pop && !push && count == 1) dma_sva_pkg::sva_hit({"C_BUF_DRAIN ", NAME});
  C_BUF_RST_BUSY: cover property (@(posedge clk) disable iff (1'b0) !rstn && $past(rstn) && $past(count) != 0) dma_sva_pkg::sva_hit({"C_BUF_RST_BUSY ", NAME});
endmodule
`undef DMA_SVA_FAIL
