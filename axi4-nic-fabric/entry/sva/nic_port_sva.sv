// nic_port_sva.sv - AXI4 protocol assertions on one fabric port, instantiated nine times.
//   MGR = 0: subordinate port. The fabric drives AWREADY/WREADY/ARREADY and B/R.
//   MGR = 1: manager port. The fabric drives AW/W/AR and BREADY/RREADY.
// Sources: AMBA AXI A3.2 (handshake), A3.4 (bursts), MAS §5.4 (reset), §8 (bursts), §10 (IDs).
// IDW: the port's ID width; manager-side IDs above bit 6 must be zero (§10).
`timescale 1ns/1ps
module nic_port_sva #(parameter bit MGR = 0, parameter int IDW = 4, parameter int PORT = 0) (nic_axi_if p);
  default clocking cb @(posedge p.clk); endclocking
  default disable iff (p.rst);

  if (!MGR) begin : g_sub
    // ---------- fabric outputs on a subordinate port ----------
    A_RST_BR: assert property (@(posedge p.clk) disable iff (1'b0) p.rst && $past(p.rst) |-> !p.bvalid && !p.rvalid)
      else $error("A_RST_BR[S%0d]: BVALID/RVALID high during reset (MAS §5.4)", PORT);
    A_B_HOLD: assert property (p.bvalid && !p.bready |=> p.bvalid && $stable(p.bid[IDW-1:0]) && $stable(p.bresp))
      else $error("A_B_HOLD[S%0d]: B changed before BREADY", PORT);
    A_R_HOLD: assert property (p.rvalid && !p.rready |=> p.rvalid && $stable(p.rid[IDW-1:0]) && $stable(p.rdata) && $stable(p.rresp) && $stable(p.rlast))
      else $error("A_R_HOLD[S%0d]: R changed before RREADY", PORT);
    A_KNOWN_S: assert property (!$isunknown({p.awready, p.wready, p.arready, p.bvalid, p.rvalid}))
      else $error("A_KNOWN_S[S%0d]: X on a handshake output", PORT);
    // AXI A3.3.1: BVALID may rise only after the AW handshake and the WLAST handshake of that
    // write. Counted per port: AW handshakes and completed W bursts seen so far, minus B handshakes.
    int unsigned n_aw, n_wl, n_b, n_ar, n_rl;
    always_ff @(posedge p.clk)
      if (p.rst) begin n_aw <= 0; n_wl <= 0; n_b <= 0; n_ar <= 0; n_rl <= 0; end
      else begin
        n_aw <= n_aw + (p.awvalid && p.awready);
        n_wl <= n_wl + (p.wvalid && p.wready && p.wlast);
        n_b  <= n_b  + (p.bvalid && p.bready);
        n_ar <= n_ar + (p.arvalid && p.arready);
        n_rl <= n_rl + (p.rvalid && p.rready && p.rlast);
      end
    A_B_AFTER_AW: assert property (p.bvalid |-> n_aw > n_b)
      else $error("A_B_AFTER_AW[S%0d]: BVALID with no accepted AW awaiting a response (AXI A3.3.1)", PORT);
    A_B_AFTER_WLAST: assert property (p.bvalid |-> n_wl > n_b)
      else $error("A_B_AFTER_WLAST[S%0d]: BVALID before the last W beat of its burst was accepted (AXI A3.3.1)", PORT);
    // AXI A3.3.1: RVALID only after the AR handshake of the read it answers.
    A_R_AFTER_AR: assert property (p.rvalid |-> n_ar > n_rl)
      else $error("A_R_AFTER_AR[S%0d]: RVALID with no accepted AR awaiting data (AXI A3.3.1)", PORT);
    // ---------- stimulus legality (initiator agent), AXI A3.2 / A3.4 ----------
    M_AW_HOLD: assert property (p.awvalid && !p.awready |=> p.awvalid && $stable(p.awaddr) && $stable(p.awlen) && $stable(p.awid[IDW-1:0]))
      else $error("M_AW_HOLD[S%0d]: stimulus dropped AW before AWREADY", PORT);
    M_W_HOLD: assert property (p.wvalid && !p.wready |=> p.wvalid && $stable(p.wdata) && $stable(p.wstrb) && $stable(p.wlast))
      else $error("M_W_HOLD[S%0d]: stimulus changed W before WREADY", PORT);
    M_AR_HOLD: assert property (p.arvalid && !p.arready |=> p.arvalid && $stable(p.araddr) && $stable(p.arlen) && $stable(p.arid[IDW-1:0]))
      else $error("M_AR_HOLD[S%0d]: stimulus dropped AR before ARREADY", PORT);
    // ---------- covers ----------
    C_B_STALL:  cover property (p.bvalid && !p.bready);
    C_R_STALL:  cover property (p.rvalid && !p.rready);
    C_DECERR_B: cover property (p.bvalid && p.bready && p.bresp == 2'b11);
    C_DECERR_R: cover property (p.rvalid && p.rready && p.rresp == 2'b11);
    C_SLVERR_R: cover property (p.rvalid && p.rready && p.rresp == 2'b10);
    C_AW_B2B:   cover property (p.awvalid && p.awready ##1 p.awvalid && p.awready);
    C_W_STALL:  cover property (p.wvalid && !p.wready);
  end else begin : g_mgr
    // ---------- fabric outputs on a manager port ----------
    A_RST_REQ: assert property (@(posedge p.clk) disable iff (1'b0) p.rst && $past(p.rst) |-> !p.awvalid && !p.wvalid && !p.arvalid)
      else $error("A_RST_REQ[M%0d]: AW/W/AR VALID high during reset (MAS §5.4)", PORT);
    A_AW_HOLD: assert property (p.awvalid && !p.awready |=> p.awvalid && $stable(p.awid[IDW-1:0]) && $stable(p.awaddr) && $stable(p.awlen)
                                && $stable(p.awsize) && $stable(p.awburst) && $stable(p.awlock) && $stable(p.awcache) && $stable(p.awprot) && $stable(p.awqos))
      else $error("A_AW_HOLD[M%0d]: AW changed before AWREADY", PORT);
    A_W_HOLD: assert property (p.wvalid && !p.wready |=> p.wvalid && $stable(p.wdata) && $stable(p.wstrb) && $stable(p.wlast))
      else $error("A_W_HOLD[M%0d]: W changed before WREADY", PORT);
    A_AR_HOLD: assert property (p.arvalid && !p.arready |=> p.arvalid && $stable(p.arid[IDW-1:0]) && $stable(p.araddr) && $stable(p.arlen)
                                && $stable(p.arsize) && $stable(p.arburst) && $stable(p.arlock) && $stable(p.arcache) && $stable(p.arprot) && $stable(p.arqos))
      else $error("A_AR_HOLD[M%0d]: AR changed before ARREADY", PORT);
    // AW and AR as separate properties: Verilator expands an `and` of two implications
    // into an exponentially large state machine.
    A_ID_EXT_AW: assert property (p.awvalid |-> p.awid[IDW-1:7] == 0 && p.awid[6:4] < 6)
      else $error("A_ID_EXT_AW[M%0d]: manager ID must be {zeros, port<6, id} (MAS §10): awid=%0h", PORT, p.awid);
    A_ID_EXT_AR: assert property (p.arvalid |-> p.arid[IDW-1:7] == 0 && p.arid[6:4] < 6)
      else $error("A_ID_EXT_AR[M%0d]: manager ID must be {zeros, port<6, id} (MAS §10): arid=%0h", PORT, p.arid);
    A_WRAP_LEN_AW: assert property (p.awvalid && p.awburst == 2'b10 |-> p.awlen inside {1, 3, 7, 15})
      else $error("A_WRAP_LEN_AW[M%0d]: WRAP burst with illegal length", PORT);
    A_WRAP_LEN_AR: assert property (p.arvalid && p.arburst == 2'b10 |-> p.arlen inside {1, 3, 7, 15})
      else $error("A_WRAP_LEN_AR[M%0d]: WRAP burst with illegal length", PORT);
    A_FIXED_LEN_AW: assert property (p.awvalid && p.awburst == 2'b00 |-> p.awlen < 16)
      else $error("A_FIXED_LEN_AW[M%0d]: FIXED burst longer than 16", PORT);
    A_FIXED_LEN_AR: assert property (p.arvalid && p.arburst == 2'b00 |-> p.arlen < 16)
      else $error("A_FIXED_LEN_AR[M%0d]: FIXED burst longer than 16", PORT);
    A_BURST_TYPE_AW: assert property (p.awvalid |-> p.awburst != 2'b11)
      else $error("A_BURST_TYPE_AW[M%0d]: reserved burst type", PORT);
    A_BURST_TYPE_AR: assert property (p.arvalid |-> p.arburst != 2'b11)
      else $error("A_BURST_TYPE_AR[M%0d]: reserved burst type", PORT);
    A_4KB_AW: assert property (p.awvalid && p.awburst == 2'b01 |-> ({28'd0, p.awaddr[11:0]} & ~((40'd1 << p.awsize) - 1)) + ((p.awlen + 40'd1) << p.awsize) <= 4096)
      else $error("A_4KB_AW[M%0d]: INCR burst crosses a 4 KB boundary", PORT);
    A_4KB_AR: assert property (p.arvalid && p.arburst == 2'b01 |-> ({28'd0, p.araddr[11:0]} & ~((40'd1 << p.arsize) - 1)) + ((p.arlen + 40'd1) << p.arsize) <= 4096)
      else $error("A_4KB_AR[M%0d]: INCR burst crosses a 4 KB boundary", PORT);
    A_IN_WINDOW_AW: assert property (p.awvalid |-> p.awaddr[39:38] == PORT)
      else $error("A_IN_WINDOW_AW[M%0d]: request outside this manager's address window (MAS §6): awaddr=%010h", PORT, p.awaddr);
    A_IN_WINDOW_AR: assert property (p.arvalid |-> p.araddr[39:38] == PORT)
      else $error("A_IN_WINDOW_AR[M%0d]: request outside this manager's address window (MAS §6): araddr=%010h", PORT, p.araddr);
    A_KNOWN_M: assert property (!$isunknown({p.awvalid, p.wvalid, p.arvalid, p.bready, p.rready}))
      else $error("A_KNOWN_M[M%0d]: X on a handshake output", PORT);
    // ---------- covers ----------
    C_AW_STALL: cover property (p.awvalid && !p.awready);
    C_W_STALL:  cover property (p.wvalid && !p.wready);
    C_WRAP:     cover property (p.arvalid && p.arready && p.arburst == 2'b10);
    C_FIXED:    cover property (p.awvalid && p.awready && p.awburst == 2'b00);
    C_LEN256:   cover property (p.awvalid && p.awready && p.awlen == 8'hFF);
    C_MULTI_SRC:cover property (p.arvalid && p.arready ##[1:4] p.arvalid && p.arready && p.arid[6:4] != $past(p.arid[6:4]));
  end
endmodule
