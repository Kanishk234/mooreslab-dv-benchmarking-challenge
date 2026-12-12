// nic_port_sva.sv - AXI4 protocol assertions on one fabric port, instantiated nine times.
//   MGR = 0: subordinate port. The fabric drives AWREADY/WREADY/ARREADY and B/R (A_*);
//            the initiator agent drives AW/W/AR (stimulus legality, M_*).
//   MGR = 1: manager port. The fabric drives AW/W/AR and BREADY/RREADY (A_*);
//            the responder agent drives B/R (M_*).
// Sources: AMBA AXI (IHI0022) A3.2 handshake, A3.3 channel dependencies, A3.4 bursts,
// A5.3 interleaving, A7.2 exclusive access; MAS §5.4 reset, §6 address map, §8 bursts,
// §10 IDs. Property names (A_/M_/C_) are referenced from testplan.md.
//
// Conventions
// - Every assertion has a doc line: Intent / Spec / How / Fail / Cover. "Cover" names the
//   cover property that proves the assertion's antecedent was exercised (AC_<name>), so a
//   vacuous pass is visible in the cover report.
// - Failures go through `NIC_SVA_FAIL (sva/nic_sva_defs.svh): $error with the assertion name,
//   the instance path and the sampled values (recorded in nic_sva_cov_pkg; the UVM base test reports each as a UVM_ERROR).
//   The checker needs no UVM: cover hits go to the UVM-free nic_sva_cov_pkg.
// - All properties are disabled while rst is high (synchronous reset, MAS §5.4) except the
//   reset properties themselves. Every bookkeeping counter is cleared by rst.
//
// Parameters: IDW the port's ID width (manager-side IDs above bit 6 must be zero, §10);
// MAXSIZE log2 of the port's data bytes; LIVE_MAX the bound for the response liveness
// checks (cycles a response may stay due without any progress on that channel); ONE_OUT = 1
// on the width-adapted subordinate ports 2/3/4, which MAS §8.3 limits to one outstanding write
// and one outstanding read.
`timescale 1ns/1ps
`include "nic_sva_defs.svh"
module nic_port_sva #(parameter bit MGR = 0, parameter int IDW = 4, parameter int PORT = 0,
                      parameter int MAXSIZE = 6, parameter int LIVE_MAX = 30000, parameter bit ONE_OUT = 0) (nic_axi_if p);
  default clocking cb @(posedge p.clk); endclocking
  default disable iff (p.rst);
  // Cover hits are recorded per label and per instance (S<PORT> subordinate side, M<PORT> manager side).
  localparam string INST = MGR ? $sformatf("M%0d", PORT) : $sformatf("S%0d", PORT);
  function automatic void hit(string k); nic_sva_cov_pkg::sva_hit_at(k, INST); endfunction

  wire aw_hs = p.awvalid && p.awready;
  wire w_hs  = p.wvalid  && p.wready;
  wire b_hs  = p.bvalid  && p.bready;
  wire ar_hs = p.arvalid && p.arready;
  wire r_hs  = p.rvalid  && p.rready;
  wire aw_st = p.awvalid && !p.awready;
  wire w_st  = p.wvalid  && !p.wready;
  wire b_st  = p.bvalid  && !p.bready;
  wire ar_st = p.arvalid && !p.arready;
  wire r_st  = p.rvalid  && !p.rready;

  // WSTRB expanded to a bit mask over WDATA (X checks on strobed bytes only).
  function automatic logic [511:0] strb_bits(logic [63:0] s);
    for (int k = 0; k < 64; k++) strb_bits[k*8 +: 8] = {8{s[k]}};
  endfunction
  // Byte lanes (of a 64-byte bus) that beat n of a burst may strobe (AXI A3.4.1 beat addressing):
  // from the beat's first valid byte to the end of its AxSIZE-aligned block.
  function automatic logic [63:0] lane_mask(logic [39:0] a, logic [7:0] len, logic [2:0] sz, logic [1:0] bu, int unsigned n);
    longint unsigned nb = longint'(1) << sz;
    longint unsigned al = (longint'(a) / nb) * nb;
    longint unsigned an, lo, hi;
    if (bu == 2'b00 || n == 0) an = longint'(a);
    else if (bu == 2'b10) begin
      longint unsigned span = nb * (longint'(len) + 1);
      longint unsigned lower = (longint'(a) / span) * span;
      an = al + n * nb;
      if (an >= lower + span) an -= span;
    end else an = al + n * nb;
    lo = an % 64;
    hi = ((an / nb) * nb + nb - 1) % 64;
    lane_mask = '0;
    for (longint unsigned k = lo; k <= hi; k++) lane_mask[k] = 1'b1;
  endfunction

  // ---------------------------------------------------------------- covers on every channel
  // C_<ch>_HS: a handshake happened; C_<ch>_STALL: VALID waited at least one cycle for READY.
  // The stall covers are also the antecedent covers of the *_HOLD assertions.
  C_AW_HS:    cover property (aw_hs) hit("C_AW_HS");
  C_W_HS:     cover property (w_hs) hit("C_W_HS");
  // C_W_STREAM: a burst's first W beat presented in the cycle right after the previous WLAST was
  // taken (back-to-back bursts, no idle cycle: the fabric's W path at full rate).
  C_W_STREAM: cover property (w_hs && p.wlast ##1 p.wvalid) hit("C_W_STREAM");
  C_B_HS:     cover property (b_hs) hit("C_B_HS");
  C_AR_HS:    cover property (ar_hs) hit("C_AR_HS");
  C_R_HS:     cover property (r_hs) hit("C_R_HS");
  C_AW_STALL: cover property (aw_st) hit("C_AW_STALL");
  C_W_STALL:  cover property (w_st) hit("C_W_STALL");
  C_B_STALL:  cover property (b_st) hit("C_B_STALL");
  C_AR_STALL: cover property (ar_st) hit("C_AR_STALL");
  C_R_STALL:  cover property (r_st) hit("C_R_STALL");
  // C_RST_HELD: reset held for at least two edges and then released (MAS §5.4).
  C_RST_HELD: cover property (@(posedge p.clk) disable iff (1'b0) !p.rst && $past(p.rst) && $past(p.rst, 2)) hit("C_RST_HELD");
  // C_<ch>_VFIRST (MAS §8.1 "the fabric never waits on READY to assert VALID", AXI A3.2.1): VALID
  // rose while READY was low. On the channels the fabric drives (B/R on a subordinate port, AW/W/AR
  // on a manager port) these show the fabric raised VALID without waiting for READY; the agents'
  // READY-after-VALID mode (cfg.rdy_after_valid, TS-07b/TS-09) holds every READY low until VALID
  // has been seen, so a fabric that waited on READY would hang and fail A_B_LIVE / A_R_LIVE /
  // A_MB_LIVE / A_MR_LIVE and CHK-DRAIN.
  C_AW_VFIRST: cover property (p.awvalid && !$past(p.awvalid) && !p.awready) hit(MGR ? "C_AW_VFIRST_FABRIC" : "C_AW_VFIRST");
  C_W_VFIRST:  cover property (p.wvalid  && !$past(p.wvalid)  && !p.wready)  hit(MGR ? "C_W_VFIRST_FABRIC"  : "C_W_VFIRST");
  C_AR_VFIRST: cover property (p.arvalid && !$past(p.arvalid) && !p.arready) hit(MGR ? "C_AR_VFIRST_FABRIC" : "C_AR_VFIRST");
  C_B_VFIRST:  cover property (p.bvalid  && !$past(p.bvalid)  && !p.bready)  hit(MGR ? "C_B_VFIRST" : "C_B_VFIRST_FABRIC");
  C_R_VFIRST:  cover property (p.rvalid  && !$past(p.rvalid)  && !p.rready)  hit(MGR ? "C_R_VFIRST" : "C_R_VFIRST_FABRIC");

  // Per-burst W/R totals shared by both sides.
  int unsigned n_aw, n_wl, n_b, n_ar, n_rl;
  logic        w_mid;                    // a W burst has started and not finished
  always_ff @(posedge p.clk)
    if (p.rst) begin n_aw <= 0; n_wl <= 0; n_b <= 0; n_ar <= 0; n_rl <= 0; w_mid <= 0; end
    else begin
      n_aw <= n_aw + aw_hs;
      n_wl <= n_wl + (w_hs && p.wlast);
      n_b  <= n_b  + b_hs;
      n_ar <= n_ar + ar_hs;
      n_rl <= n_rl + (r_hs && p.rlast);
      if (w_hs) w_mid <= !p.wlast;
    end
  // C_W_BEFORE_AW: the first W beat of a burst accepted before that burst's AW (AXI A3.3.1, AMB-07).
  C_W_BEFORE_AW: cover property (w_hs && !w_mid && !aw_hs && n_aw <= n_wl) hit("C_W_BEFORE_AW");
  C_W_WITH_AW:   cover property (w_hs && !w_mid && aw_hs && n_aw == n_wl) hit("C_W_WITH_AW");

  if (!MGR) begin : g_sub
    // ================================================================ subordinate port
    // Per-ID bookkeeping (4-bit IDs). W bursts carry no ID: W burst k belongs to AW k (AXI4
    // has no write interleaving), so each AW's ID is queued in AW order and a write becomes
    // data-complete for its ID at its WLAST handshake.
    localparam int QD = 64;
    logic [3:0]  awid_q [QD];                 // ID of AW #k, k = n_aw mod QD
    // ARLEN of outstanding reads, per ID, in slots: same-ID reads to different managers may
    // complete out of order (MAS §8.3), so a burst is matched by length, not by queue position.
    localparam int NS = 16;
    logic        sl_v   [16][NS];
    logic [7:0]  sl_len [16][NS];
    // Same-ID ordering per manager (MAS §8.3, REQ-ORD-01): each outstanding read / write slot also
    // holds the manager its address decodes to (AxADDR[39:38]; 3 = unmapped, answered by the
    // fabric) and its per-ID issue number, so a response can be required to close the OLDEST
    // outstanding transaction of its ID at one manager (A_R_ORDER; writes: see the note at AC_B_ORDER).
    logic [1:0]  sl_mgr [16][NS];
    int unsigned sl_seq [16][NS];
    logic        ws_v   [16][NS];
    logic [1:0]  ws_mgr [16][NS];
    int unsigned ws_seq [16][NS];
    int unsigned ws_age [16][NS];             // cycles each outstanding write slot has been open
    int unsigned sl_age [16][NS];             // cycles each outstanding read slot has been open
    int unsigned wdone_id [16], nb_id [16];   // data-complete writes / B handshakes, per ID
    int unsigned nar_id [16], nrl_id [16];    // AR handshakes / last R beats, per ID
    int unsigned rbeat_id [16];               // beats returned so far in the current burst, per ID
    int unsigned naw_id [16];                 // AW handshakes, per ID
    // Outstanding exclusive accesses per ID (AXI A7.2). +1 at an exclusive AW/AR; -1 at an EXOKAY
    // response of that ID; and after every response the count is clamped to the number of
    // accesses of that ID still outstanding, so a refused exclusive (answered OKAY / SLVERR /
    // DECERR) retires its credit as soon as nothing else of that ID could still be it. A later
    // EXOKAY for a normal access of that ID then fails A_EXOKAY_B / A_EXOKAY_R.
    int unsigned xw_out [16], xr_out [16];
    logic [3:0]  last_rid;
    logic        r_mid;
    wire  [3:0]  bid = p.bid[3:0], rid = p.rid[3:0], awid = p.awid[3:0], arid = p.arid[3:0];
    wire  [3:0]  wl_id = awid_q[n_wl % QD];   // ID of the write whose W burst is current
    wire         r_known = nar_id[rid] > nrl_id[rid];
    // some outstanding read of ID i has ARLEN == n / the longest outstanding ARLEN of ID i
    function automatic bit len_match(logic [3:0] i, int unsigned n);
      for (int k = 0; k < NS; k++) if (sl_v[i][k] && sl_len[i][k] == n) return 1;
      return 0;
    endfunction
    function automatic int unsigned max_len(logic [3:0] i);
      int unsigned m = 0;
      for (int k = 0; k < NS; k++) if (sl_v[i][k] && sl_len[i][k] > m) m = sl_len[i][k];
      return m;
    endfunction
    function automatic int free_slot(logic [3:0] i);
      for (int k = 0; k < NS; k++) if (!sl_v[i][k]) return k;
      return 0;
    endfunction
    // Oldest outstanding read slot of ID i at manager m (-1: none).
    function automatic int r_head(logic [3:0] i, int m);
      int h = -1;
      for (int k = 0; k < NS; k++)
        if (sl_v[i][k] && int'(sl_mgr[i][k]) == m && (h < 0 || sl_seq[i][k] < sl_seq[i][h])) h = k;
      return h;
    endfunction
    // The read a burst of n+1 beats closes: the oldest of the per-manager heads of ID i whose
    // ARLEN is n (-1: no manager's oldest read has that length, i.e. a same-ID, same-manager
    // read completed ahead of an older one, or the length matches nothing).
    function automatic int r_close(logic [3:0] i, int unsigned n);
      int c = -1;
      for (int m = 0; m < 4; m++) begin
        int h = r_head(i, m);
        if (h >= 0 && sl_len[i][h] == n && (c < 0 || sl_seq[i][h] < sl_seq[i][c])) c = h;
      end
      return c;
    endfunction
    function automatic int match_slot(logic [3:0] i, int unsigned n);
      int c = r_close(i, n);
      if (c >= 0) return c;
      for (int k = 0; k < NS; k++) if (sl_v[i][k] && sl_len[i][k] == n) return k;
      return 0;
    endfunction
    // Writes: the per-manager head of ID i that is data-complete (its per-ID AW number is below
    // the count of data-complete writes of ID i; W data completes in AW order), oldest first.
    function automatic int w_head(logic [3:0] i, int m);
      int h = -1;
      for (int k = 0; k < NS; k++)
        if (ws_v[i][k] && int'(ws_mgr[i][k]) == m && (h < 0 || ws_seq[i][k] < ws_seq[i][h])) h = k;
      return h;
    endfunction
    function automatic int b_close(logic [3:0] i);
      int c = -1;
      for (int m = 0; m < 4; m++) begin
        int h = w_head(i, m);
        if (h >= 0 && ws_seq[i][h] < wdone_id[i] && (c < 0 || ws_seq[i][h] < ws_seq[i][c])) c = h;
      end
      return c;
    endfunction
    function automatic int free_wslot(logic [3:0] i);
      for (int k = 0; k < NS; k++) if (!ws_v[i][k]) return k;
      return 0;
    endfunction
    // Two outstanding transactions of one ID at different managers / at one manager (covers).
    function automatic bit two_mgrs(logic [3:0] i);
      int n = 0;
      for (int m = 0; m < 4; m++) if (r_head(i, m) >= 0) n++;
      return n >= 2;
    endfunction
    function automatic bit two_same_mgr(logic [3:0] i);
      for (int m = 0; m < 4; m++) begin
        int n = 0;
        for (int k = 0; k < NS; k++) if (sl_v[i][k] && int'(sl_mgr[i][k]) == m) n++;
        if (n >= 2) return 1;
      end
      return 0;
    endfunction
    always_ff @(posedge p.clk)
      if (p.rst) begin
        for (int i = 0; i < 16; i++) begin
          for (int k = 0; k < NS; k++) begin sl_v[i][k] <= 0; ws_v[i][k] <= 0; sl_age[i][k] <= 0; ws_age[i][k] <= 0; end
          wdone_id[i] <= 0; nb_id[i] <= 0; nar_id[i] <= 0; nrl_id[i] <= 0;
          rbeat_id[i] <= 0; naw_id[i] <= 0; xw_out[i] <= 0; xr_out[i] <= 0;
        end
        r_mid <= 0; last_rid <= 0;
      end else begin
        if (aw_hs) awid_q[n_aw % QD] <= awid;
        // per-transaction age: a slot counts from the cycle after its AW / AR handshake until
        // the handshake that closes it (B, or the last R beat); a free slot holds 0
        for (int i = 0; i < 16; i++)
          for (int k = 0; k < NS; k++) begin
            ws_age[i][k] <= ws_v[i][k] ? ws_age[i][k] + 1 : 0;
            sl_age[i][k] <= sl_v[i][k] ? sl_age[i][k] + 1 : 0;
          end
        for (int i = 0; i < 16; i++) begin
          // a W burst completes for its AW: already accepted (n_aw > n_wl), accepted in this
          // cycle, or accepted later (the AW then finds its data already complete)
          wdone_id[i] <= wdone_id[i]
                         + ((w_hs && p.wlast && n_aw > n_wl && wl_id == i) ? 1 : 0)
                         + ((w_hs && p.wlast && n_aw == n_wl && aw_hs && awid == i) ? 1 : 0)
                         + ((aw_hs && n_wl > n_aw && awid == i) ? 1 : 0);
          nb_id[i]   <= nb_id[i]   + ((b_hs && bid == i) ? 1 : 0);
          nar_id[i]  <= nar_id[i]  + ((ar_hs && arid == i) ? 1 : 0);
          nrl_id[i]  <= nrl_id[i]  + ((r_hs && p.rlast && rid == i) ? 1 : 0);
          naw_id[i]  <= naw_id[i]  + ((aw_hs && awid == i) ? 1 : 0);
          begin
            int wo, xo, ro, xr;
            wo = int'(naw_id[i]) + ((aw_hs && awid == i) ? 1 : 0) - int'(nb_id[i]) - ((b_hs && bid == i) ? 1 : 0);
            xo = int'(xw_out[i]) + ((aw_hs && p.awlock && awid == i) ? 1 : 0)
                 - ((b_hs && bid == i && p.bresp == 2'b01 && xw_out[i] != 0) ? 1 : 0);
            xw_out[i] <= (xo > wo) ? wo : xo;
            ro = int'(nar_id[i]) + ((ar_hs && arid == i) ? 1 : 0) - int'(nrl_id[i]) - ((r_hs && p.rlast && rid == i) ? 1 : 0);
            xr = int'(xr_out[i]) + ((ar_hs && p.arlock && arid == i) ? 1 : 0)
                 - ((r_hs && p.rlast && rid == i && p.rresp == 2'b01 && xr_out[i] != 0) ? 1 : 0);
            xr_out[i] <= (xr > ro) ? ro : xr;
          end
        end
        if (r_hs && p.rlast) sl_v[rid][match_slot(rid, rbeat_id[rid])] <= 0;
        if (ar_hs) begin
          sl_v[arid][free_slot(arid)] <= 1; sl_len[arid][free_slot(arid)] <= p.arlen;
          sl_mgr[arid][free_slot(arid)] <= p.araddr[39:38]; sl_seq[arid][free_slot(arid)] <= nar_id[arid];
        end
        if (b_hs && b_close(bid) >= 0) ws_v[bid][b_close(bid)] <= 0;
        if (aw_hs) begin
          ws_v[awid][free_wslot(awid)] <= 1; ws_mgr[awid][free_wslot(awid)] <= p.awaddr[39:38];
          ws_seq[awid][free_wslot(awid)] <= naw_id[awid];
        end
        if (r_hs) begin
          if (p.rlast) rbeat_id[rid] <= 0;
          else rbeat_id[rid] <= rbeat_id[rid] + 1;
          last_rid <= rid; r_mid <= !p.rlast;
        end
      end

    // ---------- reset ----------
    // A_RST_BR | Intent: no response while reset is held | Spec: MAS §5.4 | How: rst high at this
    // and the previous edge -> BVALID=RVALID=0 | Fail: a response presented during reset | Cover: AC_RST_BR
    A_RST_BR: assert property (@(posedge p.clk) disable iff (1'b0) p.rst && $past(p.rst) |-> !p.bvalid && !p.rvalid)
      else `NIC_SVA_FAIL("A_RST_BR", $sformatf("[S%0d] BVALID=%0b RVALID=%0b during reset", PORT, $sampled(p.bvalid), $sampled(p.rvalid)))
    AC_RST_BR: cover property (@(posedge p.clk) disable iff (1'b0) p.rst && $past(p.rst)) hit("AC_RST_BR");

    // ---------- handshake stability ----------
    // A_B_HOLD | Intent: B stays valid and stable until accepted | Spec: AXI A3.2.1 | How: BVALID &&
    // !BREADY -> next cycle BVALID with the same BID/BRESP | Fail: B dropped or changed | Cover: C_B_STALL
    A_B_HOLD: assert property (b_st |=> p.bvalid && $stable(bid) && $stable(p.bresp))
      else `NIC_SVA_FAIL("A_B_HOLD", $sformatf("[S%0d] B changed before BREADY: bid=%0h bresp=%0d", PORT, $sampled(bid), $sampled(p.bresp)))
    // A_R_HOLD | Intent: R stays valid and stable until accepted | Spec: AXI A3.2.1 | How: RVALID &&
    // !RREADY -> next cycle same RID/RDATA/RRESP/RLAST | Fail: R dropped or changed | Cover: C_R_STALL
    A_R_HOLD: assert property (r_st |=> p.rvalid && $stable(rid) && $stable(p.rdata) && $stable(p.rresp) && $stable(p.rlast))
      else `NIC_SVA_FAIL("A_R_HOLD", $sformatf("[S%0d] R changed before RREADY: rid=%0h rlast=%0b", PORT, $sampled(rid), $sampled(p.rlast)))

    // ---------- X checks ----------
    // A_KNOWN_S | Intent: handshake outputs never X | Spec: AXI A3.2 | How: every cycle out of reset |
    // Fail: X on READY/VALID | Cover: C_B_HS
    A_KNOWN_S: assert property (!$isunknown({p.awready, p.wready, p.arready, p.bvalid, p.rvalid}))
      else `NIC_SVA_FAIL("A_KNOWN_S", $sformatf("[S%0d] X on a handshake output: awready=%b wready=%b arready=%b bvalid=%b rvalid=%b", PORT,
                                              $sampled(p.awready), $sampled(p.wready), $sampled(p.arready), $sampled(p.bvalid), $sampled(p.rvalid)))
    // A_X_B / A_X_R | Intent: response payload defined while VALID | Spec: AXI A3.2 | How: VALID ->
    // payload not X (R data limited to the port width) | Fail: X payload | Cover: AC_X_B / AC_X_R
    A_X_B: assert property (p.bvalid |-> !$isunknown({bid, p.bresp}))
      else `NIC_SVA_FAIL("A_X_B", $sformatf("[S%0d] X on BID/BRESP while BVALID: bid=%b bresp=%b", PORT, $sampled(bid), $sampled(p.bresp)))
    AC_X_B: cover property (p.bvalid) hit("AC_X_B");
    A_X_R: assert property (p.rvalid |-> !$isunknown({rid, p.rresp, p.rlast, p.rdata[(8 << MAXSIZE) - 1:0]}))
      else `NIC_SVA_FAIL("A_X_R", $sformatf("[S%0d] X on R payload while RVALID: rid=%b rresp=%b rlast=%b rdata=%h", PORT, $sampled(rid), $sampled(p.rresp),
                                          $sampled(p.rlast), $sampled(p.rdata[(8 << MAXSIZE) - 1:0])))
    AC_X_R: cover property (p.rvalid) hit("AC_X_R");

    // ---------- channel dependencies ----------
    // A_B_AFTER_AW | Intent: B only for an accepted write | Spec: AXI A3.3.1 | How: BVALID -> AW
    // handshakes > B handshakes (port totals) | Fail: B before AWREADY (BUG-004) | Cover: AC_X_B
    A_B_AFTER_AW: assert property (p.bvalid |-> n_aw > n_b)
      else `NIC_SVA_FAIL("A_B_AFTER_AW", $sformatf("[S%0d] BVALID with no accepted AW awaiting a response: aw=%0d b=%0d", PORT, $sampled(n_aw), $sampled(n_b)))
    // A_B_AFTER_WLAST | Intent: B only after the write's last data beat | Spec: AXI A3.3.1 | How:
    // BVALID -> WLAST handshakes > B handshakes | Fail: B before WLAST (BUG-004) | Cover: AC_X_B
    A_B_AFTER_WLAST: assert property (p.bvalid |-> n_wl > n_b)
      else `NIC_SVA_FAIL("A_B_AFTER_WLAST", $sformatf("[S%0d] BVALID before the last W beat of its burst: wlast=%0d b=%0d", PORT, $sampled(n_wl), $sampled(n_b)))
    // A_B_ID_ELIG | Intent: B carries the ID of a data-complete write | Spec: AXI A3.3.1, MAS §10 |
    // How: per ID, data-complete writes > Bs | Fail: B with a wrong or unused ID | Cover: AC_X_B
    A_B_ID_ELIG: assert property (p.bvalid |-> wdone_id[bid] > nb_id[bid])
      else `NIC_SVA_FAIL("A_B_ID_ELIG", $sformatf("[S%0d] BVALID for id %0h with no data-complete write of that ID: done=%0d b=%0d",
                                                PORT, $sampled(bid), $sampled(wdone_id[bid]), $sampled(nb_id[bid])))
    // A_R_AFTER_AR | Intent: R only for an accepted read | Spec: AXI A3.3.1 | How: RVALID -> AR
    // handshakes > last-beat handshakes | Fail: R with nothing outstanding | Cover: AC_X_R
    A_R_AFTER_AR: assert property (p.rvalid |-> n_ar > n_rl)
      else `NIC_SVA_FAIL("A_R_AFTER_AR", $sformatf("[S%0d] RVALID with no accepted AR awaiting data: ar=%0d rlast=%0d", PORT, $sampled(n_ar), $sampled(n_rl)))
    // A_R_ID_ELIG | Intent: R carries the ID of an outstanding read | Spec: AXI A3.3.1, MAS §10 |
    // How: per ID, ARs > completed bursts | Fail: R misrouted / wrong ID | Cover: AC_X_R
    A_R_ID_ELIG: assert property (p.rvalid |-> r_known)
      else `NIC_SVA_FAIL("A_R_ID_ELIG", $sformatf("[S%0d] RVALID for id %0h with no outstanding read of that ID", PORT, $sampled(rid)))
    // A_RLAST_FRAME | Intent: RLAST closes a burst of exactly ARLEN+1 beats of an outstanding read of
    // that ID, and no burst runs past the longest one outstanding | Spec: AXI A3.4.1, A5.3, MAS §8.3 |
    // How: per-ID ARLEN slots + per-ID beat counter (other IDs may interleave; same-ID reads to
    // different managers may complete out of order) | Fail: early, late or missing RLAST | Cover: AC_RLAST_FRAME
    A_RLAST_FRAME: assert property (p.rvalid && r_known |-> (p.rlast ? len_match(rid, rbeat_id[rid]) : rbeat_id[rid] < max_len(rid)))
      else `NIC_SVA_FAIL("A_RLAST_FRAME", $sformatf("[S%0d] id %0h RLAST=%0b on beat %0d; longest outstanding burst %0d beats", PORT, $sampled(rid),
                                                  $sampled(p.rlast), $sampled(rbeat_id[rid]), max_len($sampled(rid)) + 1))
    AC_RLAST_FRAME: cover property (r_hs && r_known && p.rlast && rbeat_id[rid] > 0) hit("AC_RLAST_FRAME");
    // A_R_ORDER | Intent: same-ID reads to the same manager complete in issue order | Spec: MAS
    // §8.3, AXI A5.3, REQ-ORD-01 | How: at RLAST the closed burst (ARLEN = beats - 1) must be the
    // oldest outstanding read of that ID at some manager (per-{ID, AxADDR[39:38]} issue order);
    // reads of one ID to different managers may still complete in either order | Fail: a younger
    // same-ID read to the same manager answered first, or a burst length no head read has |
    // Cover: AC_R_ORDER (a same-ID, same-manager pair outstanding), AC_R_XMGR (one ID at two managers)
    A_R_ORDER: assert property (r_hs && p.rlast && r_known |-> r_close(rid, rbeat_id[rid]) >= 0)
      else `NIC_SVA_FAIL("A_R_ORDER", $sformatf("[S%0d] id %0h RLAST after %0d beats closes no manager's oldest outstanding read of that ID",
                                              PORT, $sampled(rid), $sampled(rbeat_id[rid]) + 1))
    AC_R_ORDER: cover property (r_hs && p.rlast && r_known && two_same_mgr(rid)) hit("AC_R_ORDER");
    AC_R_XMGR:  cover property (r_hs && p.rlast && r_known && two_mgrs(rid)) hit("AC_R_XMGR");
    // Same-ID write order (REQ-ORD-01) is NOT asserted here: a B carries no payload (no length, no
    // data) that tells two same-ID writes apart, so at the port any data-complete write of the ID
    // could be the one answered and a port-level order property would be vacuous. It is checked
    // where the B arbiter names the manager the B came from: A_XB_B_ORDER (sva/nic_xbar_sva.sv,
    // nic_xb_order_sva), and end to end by the scoreboard (CHK-ORDER). A_B_ID_ELIG above keeps the
    // port-level part that is decidable: a B only for an ID with a data-complete write.
    // AC_B_ORDER: a B handshake while two or more writes of its ID are outstanding at the port.
    AC_B_ORDER: cover property (b_hs && naw_id[bid] - nb_id[bid] >= 2) hit("AC_B_ORDER");
    // A_EXOKAY_B | Intent: EXOKAY only answers an exclusive write | Spec: AXI A7.2 (fabric passes it
    // through, never invents it) | How: per ID, an outstanding exclusive write (xw_out: retired by
    // its response, refused ones included) | Fail: EXOKAY for a normal write, also after a refused
    // exclusive of the same ID | Cover: C_EXOKAY_B, C_XW_REFUSED_RETIRED
    A_EXOKAY_B: assert property (p.bvalid && p.bresp == 2'b01 |-> xw_out[bid] != 0)
      else `NIC_SVA_FAIL("A_EXOKAY_B", $sformatf("[S%0d] EXOKAY on B for id %0h with no outstanding exclusive write (exclusive=%0d, writes outstanding=%0d)",
                                               PORT, $sampled(bid), $sampled(xw_out[bid]), $sampled(naw_id[bid]) - $sampled(nb_id[bid])))
    // A_EXOKAY_R | Intent / Spec as A_EXOKAY_B, read side | How: per ID, an outstanding exclusive
    // read (xr_out, retired at its last beat) | Fail: EXOKAY for a normal read | Cover: C_EXOKAY_R
    A_EXOKAY_R: assert property (p.rvalid && p.rresp == 2'b01 |-> xr_out[rid] != 0)
      else `NIC_SVA_FAIL("A_EXOKAY_R", $sformatf("[S%0d] EXOKAY on R for id %0h with no outstanding exclusive read (exclusive=%0d, reads outstanding=%0d)",
                                               PORT, $sampled(rid), $sampled(xr_out[rid]), $sampled(nar_id[rid]) - $sampled(nrl_id[rid])))
    // C_XW_REFUSED_RETIRED: a refused exclusive write (OKAY) retired the last exclusive credit of its ID.
    C_XW_REFUSED_RETIRED: cover property (b_hs && p.bresp == 2'b00 && xw_out[bid] != 0 && naw_id[bid] - nb_id[bid] == 1) hit("C_XW_REFUSED_RETIRED");

    // ---------- outstanding limit of the width-adapted ports (ONE_OUT) ----------
    // MAS §8.3: ports 2/3/4 "are limited to one outstanding write and one outstanding read at a
    // time by the adapter FSM (AW held until BRESP, AR held until RLAST)". At the port this means
    // a new AW is accepted only after the previous write's B handshake, and a new AR only after
    // the previous read's RLAST handshake (BUG-011: the shipped up-sizer re-opens AWREADY in the
    // cycle it raises BVALID, and ARREADY once the last beat enters its R output buffer).
    if (ONE_OUT) begin : g_one_out
      // A_ONE_WR_OUT | Intent: one outstanding write | Spec: MAS §8.3, §12.2 | How: at an AW
      // handshake every earlier write on the port has had its B handshake (n_aw == n_b) | Fail: a
      // second write accepted while the first still waits for, or still presents, its response |
      // Cover: C_ONE_WR_HELD, C_ONE_WR_BPEND
      A_ONE_WR_OUT: assert property (aw_hs |-> n_aw == n_b)
        else `NIC_SVA_FAIL("A_ONE_WR_OUT", $sformatf("[S%0d] AW accepted with %0d writes outstanding (BVALID=%0b)", PORT, $sampled(n_aw) - $sampled(n_b), $sampled(p.bvalid)))
      // A_ONE_RD_OUT | Intent: one outstanding read | Spec: MAS §8.3, §12.2 | How: at an AR
      // handshake every earlier read on the port has had its RLAST handshake (n_ar == n_rl) |
      // Fail: a second read accepted while the first's data, including a buffered last beat, is
      // still owed | Cover: C_ONE_RD_HELD, C_ONE_RD_RPEND
      A_ONE_RD_OUT: assert property (ar_hs |-> n_ar == n_rl)
        else `NIC_SVA_FAIL("A_ONE_RD_OUT", $sformatf("[S%0d] AR accepted with %0d reads outstanding (RVALID=%0b)", PORT, $sampled(n_ar) - $sampled(n_rl), $sampled(p.rvalid)))
      // C_ONE_*_HELD: a second request presented while one is outstanding and held off (the limit
      // applied back-pressure). C_ONE_WR_BPEND / C_ONE_RD_RPEND: the exact BUG-011 window - a second
      // request presented while the previous response is presented but not yet accepted (BVALID
      // and !BREADY; RVALID && RLAST and !RREADY); the fabric must keep AWREADY / ARREADY low.
      C_ONE_WR_HELD: cover property (aw_st && n_aw > n_b && !p.bvalid) hit("C_ONE_WR_HELD");
      C_ONE_RD_HELD: cover property (ar_st && n_ar > n_rl && !p.rvalid) hit("C_ONE_RD_HELD");
      C_ONE_WR_BPEND: cover property (p.awvalid && p.bvalid && !p.bready && n_aw == n_b + 1) hit("C_ONE_WR_BPEND");
      C_ONE_RD_RPEND: cover property (p.arvalid && p.rvalid && p.rlast && !p.rready && n_ar == n_rl + 1) hit("C_ONE_RD_RPEND");
    end

    // ---------- bounded liveness ----------
    int unsigned b_wait, r_wait;
    always_ff @(posedge p.clk)
      if (p.rst) begin b_wait <= 0; r_wait <= 0; end
      else begin
        b_wait <= (b_hs || n_wl <= n_b || n_aw <= n_b) ? 0 : b_wait + 1;
        r_wait <= (r_hs || n_ar <= n_rl) ? 0 : r_wait + 1;
      end
    // A_B_LIVE | Intent: a due write response makes progress | Spec: MAS §6 "never hangs", §8.3 |
    // How: cycles with a data-complete write unanswered and no B handshake < LIVE_MAX | Fail: hang
    // (BUG-003 class) | Cover: AC_B_LIVE
    A_B_LIVE: assert property (b_wait < LIVE_MAX)
      else `NIC_SVA_FAIL("A_B_LIVE", $sformatf("[S%0d] a write response has been due for %0d cycles", PORT, $sampled(b_wait)))
    AC_B_LIVE: cover property (b_wait >= 16) hit("AC_B_LIVE");
    // A_R_LIVE | as A_B_LIVE for reads | How: cycles with an unfinished read and no R handshake <
    // LIVE_MAX | Fail: hang | Cover: AC_R_LIVE
    A_R_LIVE: assert property (r_wait < LIVE_MAX)
      else `NIC_SVA_FAIL("A_R_LIVE", $sformatf("[S%0d] read data has been due for %0d cycles", PORT, $sampled(r_wait)))
    AC_R_LIVE: cover property (r_wait >= 16) hit("AC_R_LIVE");
    // A_WR_AGE / A_RD_AGE | Intent: every accepted transaction completes - no single write or read
    // is starved while other traffic (other IDs, other managers) keeps the port busy | Spec: MAS §6
    // "never hangs", §8.3, AXI A3.3 (every AW / AR gets its B / last R) | How: one age counter per
    // outstanding per-ID slot (ws_* / sl_* tables above: the slot is opened at the AW / AR handshake
    // and closed by the B / last R beat that retires it), every slot's age < LIVE_MAX. A_B_LIVE /
    // A_R_LIVE reset on any response, so they alone cannot see one transaction overtaken forever |
    // Fail: a transaction never answered while younger ones are (lost response, starved ID) |
    // Cover: AC_WR_AGE / AC_RD_AGE (some transaction outstanding >= 64 cycles)
    function automatic int unsigned oldest(input bit rd);
      int unsigned m = 0;
      for (int i = 0; i < 16; i++) for (int k = 0; k < NS; k++)
        if ((rd ? sl_v[i][k] : ws_v[i][k]) && (rd ? sl_age[i][k] : ws_age[i][k]) > m) m = rd ? sl_age[i][k] : ws_age[i][k];
      return m;
    endfunction
    wire [31:0] wr_age = oldest(1'b0), rd_age = oldest(1'b1);
    A_WR_AGE: assert property (wr_age < LIVE_MAX)
      else `NIC_SVA_FAIL("A_WR_AGE", $sformatf("[S%0d] a write has been outstanding for %0d cycles", PORT, $sampled(wr_age)))
    A_RD_AGE: assert property (rd_age < LIVE_MAX)
      else `NIC_SVA_FAIL("A_RD_AGE", $sformatf("[S%0d] a read has been outstanding for %0d cycles", PORT, $sampled(rd_age)))
    AC_WR_AGE: cover property (wr_age >= 64) hit("AC_WR_AGE");
    AC_RD_AGE: cover property (rd_age >= 64) hit("AC_RD_AGE");
    // A_AW_ACC_LIVE / A_AR_ACC_LIVE / A_W_ACC_LIVE | Intent: the fabric eventually accepts a
    // request or data beat the initiator presents | Spec: MAS §6 "never hangs", §8.1, §8.3 (accept
    // limits only delay acceptance) | How: consecutive cycles with VALID high and READY low <
    // LIVE_MAX on AW, AR and W | Fail: AWREADY / ARREADY / WREADY never rises (fabric deadlock,
    // lost accept credit, BUG-003 class) | Cover: AC_AW_ACC_LIVE / AC_AR_ACC_LIVE / AC_W_ACC_LIVE
    int unsigned aw_wait, ar_wait, w_wait;
    always_ff @(posedge p.clk)
      if (p.rst) begin aw_wait <= 0; ar_wait <= 0; w_wait <= 0; end
      else begin
        aw_wait <= aw_st ? aw_wait + 1 : 0;
        ar_wait <= ar_st ? ar_wait + 1 : 0;
        w_wait  <= w_st  ? w_wait  + 1 : 0;
      end
    A_AW_ACC_LIVE: assert property (aw_wait < LIVE_MAX)
      else `NIC_SVA_FAIL("A_AW_ACC_LIVE", $sformatf("[S%0d] AWVALID has waited %0d cycles for AWREADY (awid=%0h awaddr=%h)", PORT, $sampled(aw_wait), $sampled(awid), $sampled(p.awaddr)))
    A_AR_ACC_LIVE: assert property (ar_wait < LIVE_MAX)
      else `NIC_SVA_FAIL("A_AR_ACC_LIVE", $sformatf("[S%0d] ARVALID has waited %0d cycles for ARREADY (arid=%0h araddr=%h)", PORT, $sampled(ar_wait), $sampled(arid), $sampled(p.araddr)))
    A_W_ACC_LIVE: assert property (w_wait < LIVE_MAX)
      else `NIC_SVA_FAIL("A_W_ACC_LIVE", $sformatf("[S%0d] WVALID has waited %0d cycles for WREADY (wlast=%0b)", PORT, $sampled(w_wait), $sampled(p.wlast)))
    AC_AW_ACC_LIVE: cover property (aw_wait >= 4) hit("AC_AW_ACC_LIVE");
    AC_AR_ACC_LIVE: cover property (ar_wait >= 4) hit("AC_AR_ACC_LIVE");
    AC_W_ACC_LIVE:  cover property (w_wait >= 4)  hit("AC_W_ACC_LIVE");

    // ---------- stimulus legality (initiator agent) ----------
    // M_AW_HOLD / M_W_HOLD / M_AR_HOLD | Intent: the initiator obeys AXI A3.2.1 | How: VALID &&
    // !READY -> all payload stable next cycle | Fail: testbench bug | Cover: C_AW_STALL / C_W_STALL / C_AR_STALL
    M_AW_HOLD: assert property (aw_st |=> p.awvalid && $stable(p.awaddr) && $stable(p.awlen) && $stable(awid)
                                && $stable(p.awsize) && $stable(p.awburst) && $stable(p.awlock) && $stable(p.awcache) && $stable(p.awprot) && $stable(p.awqos))
      else `NIC_SVA_FAIL("M_AW_HOLD", $sformatf("[S%0d] stimulus changed AW before AWREADY: awaddr=%010h", PORT, $sampled(p.awaddr)))
    M_W_HOLD: assert property (w_st |=> p.wvalid && $stable(p.wdata) && $stable(p.wstrb) && $stable(p.wlast))
      else `NIC_SVA_FAIL("M_W_HOLD", $sformatf("[S%0d] stimulus changed W before WREADY: wvalid %0b->%0b wlast %0b->%0b wstrb %h->%h", PORT, $past(p.wvalid), $sampled(p.wvalid), $past(p.wlast), $sampled(p.wlast), $past(p.wstrb), $sampled(p.wstrb)))
    M_AR_HOLD: assert property (ar_st |=> p.arvalid && $stable(p.araddr) && $stable(p.arlen) && $stable(arid)
                                && $stable(p.arsize) && $stable(p.arburst) && $stable(p.arlock) && $stable(p.arcache) && $stable(p.arprot) && $stable(p.arqos))
      else `NIC_SVA_FAIL("M_AR_HOLD", $sformatf("[S%0d] stimulus changed AR before ARREADY: araddr=%010h", PORT, $sampled(p.araddr)))
    // M_SIZE_AW / M_SIZE_AR | Intent: AxSIZE within the port width | Spec: AXI A3.4.1 | How: VALID ->
    // AxSIZE <= MAXSIZE | Fail: testbench bug | Cover: AC_SIZE_FULL
    M_SIZE_AW: assert property (p.awvalid |-> p.awsize <= MAXSIZE)
      else `NIC_SVA_FAIL("M_SIZE_AW", $sformatf("[S%0d] AWSIZE=%0d wider than the port", PORT, $sampled(p.awsize)))
    M_SIZE_AR: assert property (p.arvalid |-> p.arsize <= MAXSIZE)
      else `NIC_SVA_FAIL("M_SIZE_AR", $sformatf("[S%0d] ARSIZE=%0d wider than the port", PORT, $sampled(p.arsize)))
    AC_SIZE_FULL: cover property (aw_hs && p.awsize == MAXSIZE) hit("AC_SIZE_FULL");
    // M_WRAP_ALIGN_AW / _AR | Intent: WRAP starts AxSIZE-aligned | Spec: AXI A3.4.1 | How: VALID &&
    // WRAP -> low address bits zero | Fail: testbench bug | Cover: AC_WRAP_AW / AC_WRAP_AR
    M_WRAP_ALIGN_AW: assert property (p.awvalid && p.awburst == 2'b10 |-> (p.awaddr & ((40'd1 << p.awsize) - 1)) == 0)
      else `NIC_SVA_FAIL("M_WRAP_ALIGN_AW", $sformatf("[S%0d] unaligned WRAP awaddr=%010h", PORT, $sampled(p.awaddr)))
    M_WRAP_ALIGN_AR: assert property (p.arvalid && p.arburst == 2'b10 |-> (p.araddr & ((40'd1 << p.arsize) - 1)) == 0)
      else `NIC_SVA_FAIL("M_WRAP_ALIGN_AR", $sformatf("[S%0d] unaligned WRAP araddr=%010h", PORT, $sampled(p.araddr)))
    AC_WRAP_AW: cover property (aw_hs && p.awburst == 2'b10) hit("AC_WRAP_AW");
    AC_WRAP_AR: cover property (ar_hs && p.arburst == 2'b10) hit("AC_WRAP_AR");
    // M_X_AW / M_X_AR / M_X_W | Intent: stimulus payload defined while VALID | Spec: AXI A3.2 | How:
    // VALID -> payload not X | Fail: testbench bug | Cover: C_AW_HS / C_AR_HS / C_W_HS
    M_X_AW: assert property (p.awvalid |-> !$isunknown({awid, p.awaddr, p.awlen, p.awsize, p.awburst, p.awlock, p.awcache, p.awprot, p.awqos}))
      else `NIC_SVA_FAIL("M_X_AW", $sformatf("[S%0d] X on AW payload: awid=%b awaddr=%h awlen=%b awsize=%b awburst=%b", PORT, $sampled(awid), $sampled(p.awaddr),
                                           $sampled(p.awlen), $sampled(p.awsize), $sampled(p.awburst)))
    M_X_AR: assert property (p.arvalid |-> !$isunknown({arid, p.araddr, p.arlen, p.arsize, p.arburst, p.arlock, p.arcache, p.arprot, p.arqos}))
      else `NIC_SVA_FAIL("M_X_AR", $sformatf("[S%0d] X on AR payload: arid=%b araddr=%h arlen=%b arsize=%b arburst=%b", PORT, $sampled(arid), $sampled(p.araddr),
                                           $sampled(p.arlen), $sampled(p.arsize), $sampled(p.arburst)))
    M_X_W: assert property (p.wvalid |-> !$isunknown({p.wstrb, p.wlast}) && !$isunknown(p.wdata & strb_bits(p.wstrb)))
      else `NIC_SVA_FAIL("M_X_W", $sformatf("[S%0d] X on W payload (WDATA checked on strobed bytes): wstrb=%h wlast=%b wdata=%h", PORT,
                                          $sampled(p.wstrb), $sampled(p.wlast), $sampled(p.wdata)))

    // ---------- scenario covers ----------
    C_DECERR_B:  cover property (b_hs && p.bresp == 2'b11) hit("C_DECERR_B");
    C_DECERR_R:  cover property (r_hs && p.rresp == 2'b11) hit("C_DECERR_R");
    C_SLVERR_B:  cover property (b_hs && p.bresp == 2'b10) hit("C_SLVERR_B");
    C_SLVERR_R:  cover property (r_hs && p.rresp == 2'b10) hit("C_SLVERR_R");
    C_EXOKAY_B:  cover property (b_hs && p.bresp == 2'b01) hit("C_EXOKAY_B");
    C_EXOKAY_R:  cover property (r_hs && p.rresp == 2'b01) hit("C_EXOKAY_R");
    // C_AW_B2B: two AWs accepted close together on one subordinate port (within 8 cycles).
    // Back-to-back (##1) is unreachable by design: axi_crossbar_addr sees an address in
    // STATE_IDLE, holds it in STATE_DECODE until the manager side and the W path take it, and only
    // then raises s_axi_aready for one cycle, so consecutive AW handshakes are >= 3 cycles apart
    // (more while the target arbiter or the previous W burst holds the decode stage).
    C_AW_B2B:    cover property (aw_hs ##1 (!aw_hs) [*0:6] ##1 aw_hs) hit("C_AW_B2B");
    // C_AW_GAP_<n>: cycles between consecutive AW handshakes on this port (n = 1..8, 9 = 9 or
    // more), so the evidence shows the fastest AW rate the regression reached.
    int unsigned aw_gap = 0;
    bit          aw_seen = 1'b0;
    always @(posedge p.clk)
      if (p.rst) begin aw_gap <= 0; aw_seen <= 1'b0; end
      else if (aw_hs) begin
        if (aw_seen) hit($sformatf("C_AW_GAP_%0d", (aw_gap + 1 > 9) ? 9 : aw_gap + 1));
        aw_gap <= 0; aw_seen <= 1'b1;
      end else if (aw_seen) aw_gap <= aw_gap + 1;
    C_R_ILV:     cover property (r_hs && r_mid && rid != last_rid) hit("C_R_ILV");                                    // R beats of two IDs interleaved
    C_RST_W_MID: cover property (@(posedge p.clk) disable iff (1'b0) p.rst && !$past(p.rst) && w_mid) hit("C_RST_W_MID"); // reset lands mid W burst
  end else begin : g_mgr
    // ================================================================ manager port
    // WLAST framing: the AWLEN of every forwarded AW is queued in AW order; W burst k belongs to
    // AW k. The crossbar may forward W beats before their AW (AXI A3.3.1), so a burst that
    // completes first queues its beat count and is compared when the AW arrives.
    localparam int QD = 256;
    logic [7:0]  awlen_q [QD];
    logic [39:0] awaddr_q [QD];               // AWADDR / AWSIZE / AWBURST of forwarded AW k (WSTRB lanes)
    logic [2:0]  awsize_q [QD];
    logic [1:0]  awburst_q [QD];
    logic [7:0]  wlen_q  [QD];
    int unsigned wbeat;                      // beats of the current W burst so far
    wire  [7:0]  exp_len  = awlen_q[n_wl % QD];
    wire         aw_known = n_aw > n_wl;     // the current W burst's AW has been forwarded
    logic [6:0]  last_rid;
    logic        r_mid;
    always_ff @(posedge p.clk)
      if (p.rst) begin wbeat <= 0; r_mid <= 0; last_rid <= 0; end
      else begin
        if (aw_hs) begin
          awlen_q[n_aw % QD] <= p.awlen; awaddr_q[n_aw % QD] <= p.awaddr;
          awsize_q[n_aw % QD] <= p.awsize; awburst_q[n_aw % QD] <= p.awburst;
        end
        if (w_hs) begin
          if (p.wlast) begin wlen_q[n_wl % QD] <= 8'(wbeat); wbeat <= 0; end
          else wbeat <= wbeat + 1;
        end
        if (r_hs) begin last_rid <= p.rid[6:0]; r_mid <= !p.rlast; end
      end

    // ---------- reset ----------
    // A_RST_REQ | Intent: no request while reset is held | Spec: MAS §5.4 | How: rst high at this and
    // the previous edge -> AW/W/AR VALID low | Fail: request during reset | Cover: AC_RST_REQ
    A_RST_REQ: assert property (@(posedge p.clk) disable iff (1'b0) p.rst && $past(p.rst) |-> !p.awvalid && !p.wvalid && !p.arvalid)
      else `NIC_SVA_FAIL("A_RST_REQ", $sformatf("[M%0d] VALID during reset: aw=%0b w=%0b ar=%0b", PORT, $sampled(p.awvalid), $sampled(p.wvalid), $sampled(p.arvalid)))
    AC_RST_REQ: cover property (@(posedge p.clk) disable iff (1'b0) p.rst && $past(p.rst)) hit("AC_RST_REQ");

    // ---------- handshake stability ----------
    // A_AW_HOLD / A_W_HOLD / A_AR_HOLD | Intent: forwarded requests stay valid and stable until
    // accepted | Spec: AXI A3.2.1 | How: VALID && !READY -> all payload stable next cycle | Fail:
    // request dropped or changed under back-pressure | Cover: C_AW_STALL / C_W_STALL / C_AR_STALL
    A_AW_HOLD: assert property (aw_st |=> p.awvalid && $stable(p.awid[IDW-1:0]) && $stable(p.awaddr) && $stable(p.awlen)
                                && $stable(p.awsize) && $stable(p.awburst) && $stable(p.awlock) && $stable(p.awcache) && $stable(p.awprot) && $stable(p.awqos))
      else `NIC_SVA_FAIL("A_AW_HOLD", $sformatf("[M%0d] AW changed before AWREADY: awaddr=%010h", PORT, $sampled(p.awaddr)))
    A_W_HOLD: assert property (w_st |=> p.wvalid && $stable(p.wdata) && $stable(p.wstrb) && $stable(p.wlast))
      else `NIC_SVA_FAIL("A_W_HOLD", $sformatf("[M%0d] W changed before WREADY: wlast=%0b", PORT, $sampled(p.wlast)))
    A_AR_HOLD: assert property (ar_st |=> p.arvalid && $stable(p.arid[IDW-1:0]) && $stable(p.araddr) && $stable(p.arlen)
                                && $stable(p.arsize) && $stable(p.arburst) && $stable(p.arlock) && $stable(p.arcache) && $stable(p.arprot) && $stable(p.arqos))
      else `NIC_SVA_FAIL("A_AR_HOLD", $sformatf("[M%0d] AR changed before ARREADY: araddr=%010h", PORT, $sampled(p.araddr)))

    // ---------- forwarded request legality (AW and AR as separate properties: Verilator expands
    // an `and` of two implications into an exponentially large state machine) ----------
    // A_ID_EXT_AW / _AR | Intent: manager ID is {zeros, port<6, id} | Spec: MAS §10 | How: VALID ->
    // upper bits zero and port field < 6 | Fail: bad ID extension | Cover: C_AW_HS / C_AR_HS
    A_ID_EXT_AW: assert property (p.awvalid |-> p.awid[IDW-1:7] == 0 && p.awid[6:4] < 6)
      else `NIC_SVA_FAIL("A_ID_EXT_AW", $sformatf("[M%0d] awid=%0h is not {zeros, port<6, id}", PORT, $sampled(p.awid)))
    A_ID_EXT_AR: assert property (p.arvalid |-> p.arid[IDW-1:7] == 0 && p.arid[6:4] < 6)
      else `NIC_SVA_FAIL("A_ID_EXT_AR", $sformatf("[M%0d] arid=%0h is not {zeros, port<6, id}", PORT, $sampled(p.arid)))
    // A_WRAP_LEN_AW / _AR | Intent: WRAP length 2/4/8/16 | Spec: AXI A3.4.1 | How: VALID && WRAP ->
    // AxLEN in {1,3,7,15} | Fail: illegal WRAP | Cover: AC_WRAP_AW / AC_WRAP_AR
    A_WRAP_LEN_AW: assert property (p.awvalid && p.awburst == 2'b10 |-> p.awlen inside {1, 3, 7, 15})
      else `NIC_SVA_FAIL("A_WRAP_LEN_AW", $sformatf("[M%0d] WRAP burst with AWLEN=%0d", PORT, $sampled(p.awlen)))
    A_WRAP_LEN_AR: assert property (p.arvalid && p.arburst == 2'b10 |-> p.arlen inside {1, 3, 7, 15})
      else `NIC_SVA_FAIL("A_WRAP_LEN_AR", $sformatf("[M%0d] WRAP burst with ARLEN=%0d", PORT, $sampled(p.arlen)))
    AC_WRAP_AW: cover property (aw_hs && p.awburst == 2'b10) hit("AC_WRAP_AW");
    AC_WRAP_AR: cover property (ar_hs && p.arburst == 2'b10) hit("AC_WRAP_AR");
    // A_FIXED_LEN_AW / _AR | Intent: FIXED at most 16 beats | Spec: AXI A3.4.1 | How: VALID && FIXED
    // -> AxLEN < 16 | Fail: illegal FIXED | Cover: AC_FIXED_AW / AC_FIXED_AR
    A_FIXED_LEN_AW: assert property (p.awvalid && p.awburst == 2'b00 |-> p.awlen < 16)
      else `NIC_SVA_FAIL("A_FIXED_LEN_AW", $sformatf("[M%0d] FIXED burst AWLEN=%0d", PORT, $sampled(p.awlen)))
    A_FIXED_LEN_AR: assert property (p.arvalid && p.arburst == 2'b00 |-> p.arlen < 16)
      else `NIC_SVA_FAIL("A_FIXED_LEN_AR", $sformatf("[M%0d] FIXED burst ARLEN=%0d", PORT, $sampled(p.arlen)))
    AC_FIXED_AW: cover property (aw_hs && p.awburst == 2'b00) hit("AC_FIXED_AW");
    AC_FIXED_AR: cover property (ar_hs && p.arburst == 2'b00) hit("AC_FIXED_AR");
    // A_BURST_TYPE_AW / _AR | Intent: no reserved burst type | Spec: AXI A3.4.1 | How: VALID ->
    // AxBURST != 3 | Fail: reserved encoding | Cover: C_AW_HS / C_AR_HS
    A_BURST_TYPE_AW: assert property (p.awvalid |-> p.awburst != 2'b11)
      else `NIC_SVA_FAIL("A_BURST_TYPE_AW", $sformatf("[M%0d] reserved AWBURST=%b (awid=%0h awaddr=%010h)", PORT, $sampled(p.awburst), $sampled(p.awid[IDW-1:0]), $sampled(p.awaddr)))
    A_BURST_TYPE_AR: assert property (p.arvalid |-> p.arburst != 2'b11)
      else `NIC_SVA_FAIL("A_BURST_TYPE_AR", $sformatf("[M%0d] reserved ARBURST=%b (arid=%0h araddr=%010h)", PORT, $sampled(p.arburst), $sampled(p.arid[IDW-1:0]), $sampled(p.araddr)))
    // A_CACHE_RSVD_AW / _AR | Intent: no reserved AxCACHE encoding is forwarded | Spec: AXI A4.4
    // (AxCACHE[1] = 0 with [3:2] != 0 is reserved), MAS §8 pass-through | How: VALID -> !(!C[1] &&
    // C[3:2] != 0) | Fail: the fabric altered AxCACHE into a reserved value | Cover: AC_CACHE_NONMOD
    A_CACHE_RSVD_AW: assert property (p.awvalid |-> p.awcache[1] || p.awcache[3:2] == 2'b00)
      else `NIC_SVA_FAIL("A_CACHE_RSVD_AW", $sformatf("[M%0d] reserved AWCACHE=%b (awaddr=%010h)", PORT, $sampled(p.awcache), $sampled(p.awaddr)))
    A_CACHE_RSVD_AR: assert property (p.arvalid |-> p.arcache[1] || p.arcache[3:2] == 2'b00)
      else `NIC_SVA_FAIL("A_CACHE_RSVD_AR", $sformatf("[M%0d] reserved ARCACHE=%b (araddr=%010h)", PORT, $sampled(p.arcache), $sampled(p.araddr)))
    AC_CACHE_NONMOD: cover property ((p.awvalid && !p.awcache[1]) || (p.arvalid && !p.arcache[1])) hit("AC_CACHE_NONMOD");
    // A_EXCL_SHAPE_AW / _AR | Intent: a forwarded exclusive keeps a legal shape | Spec: AXI A7.2.4
    // (<= 16 beats, power-of-two total of at most 128 bytes, address aligned to the total), MAS §8 |
    // How: VALID && AxLOCK -> shape rule on AxLEN/AxSIZE/AxADDR as seen at the manager | Fail: an
    // exclusive merged or split into an illegal shape | Cover: AC_EXCL_FWD
    function automatic bit excl_shape(logic [39:0] a, logic [7:0] len, logic [2:0] sz);
      int unsigned bytes = (int'(len) + 1) << sz;
      return len < 16 && bytes <= 128 && (bytes & (bytes - 1)) == 0 && (a % bytes) == 0;
    endfunction
    A_EXCL_SHAPE_AW: assert property (p.awvalid && p.awlock |-> excl_shape(p.awaddr, p.awlen, p.awsize))
      else `NIC_SVA_FAIL("A_EXCL_SHAPE_AW", $sformatf("[M%0d] exclusive write with illegal shape: awaddr=%010h awlen=%0d awsize=%0d", PORT,
                                                    $sampled(p.awaddr), $sampled(p.awlen), $sampled(p.awsize)))
    A_EXCL_SHAPE_AR: assert property (p.arvalid && p.arlock |-> excl_shape(p.araddr, p.arlen, p.arsize))
      else `NIC_SVA_FAIL("A_EXCL_SHAPE_AR", $sformatf("[M%0d] exclusive read with illegal shape: araddr=%010h arlen=%0d arsize=%0d", PORT,
                                                    $sampled(p.araddr), $sampled(p.arlen), $sampled(p.arsize)))
    AC_EXCL_FWD: cover property ((p.awvalid && p.awlock) || (p.arvalid && p.arlock)) hit("AC_EXCL_FWD");
    // A_SIZE_AW / _AR | Intent: AxSIZE at most 64 bytes | Spec: AXI A3.4.1 (512-bit bus) | How: VALID
    // -> AxSIZE <= 6 | Fail: oversize beat | Cover: AC_SIZE64
    A_SIZE_AW: assert property (p.awvalid |-> p.awsize <= 6)
      else `NIC_SVA_FAIL("A_SIZE_AW", $sformatf("[M%0d] AWSIZE=%0d exceeds 64 bytes", PORT, $sampled(p.awsize)))
    A_SIZE_AR: assert property (p.arvalid |-> p.arsize <= 6)
      else `NIC_SVA_FAIL("A_SIZE_AR", $sformatf("[M%0d] ARSIZE=%0d exceeds 64 bytes", PORT, $sampled(p.arsize)))
    AC_SIZE64: cover property (ar_hs && p.arsize == 6) hit("AC_SIZE64");
    // A_WRAP_ALIGN_AW / _AR | Intent: WRAP starts AxSIZE-aligned | Spec: AXI A3.4.1 | How: VALID &&
    // WRAP -> low address bits zero | Fail: unaligned WRAP | Cover: AC_WRAP_AW / AC_WRAP_AR
    A_WRAP_ALIGN_AW: assert property (p.awvalid && p.awburst == 2'b10 |-> (p.awaddr & ((40'd1 << p.awsize) - 1)) == 0)
      else `NIC_SVA_FAIL("A_WRAP_ALIGN_AW", $sformatf("[M%0d] unaligned WRAP awaddr=%010h size=%0d", PORT, $sampled(p.awaddr), $sampled(p.awsize)))
    A_WRAP_ALIGN_AR: assert property (p.arvalid && p.arburst == 2'b10 |-> (p.araddr & ((40'd1 << p.arsize) - 1)) == 0)
      else `NIC_SVA_FAIL("A_WRAP_ALIGN_AR", $sformatf("[M%0d] unaligned WRAP araddr=%010h size=%0d", PORT, $sampled(p.araddr), $sampled(p.arsize)))
    // A_4KB_AW / _AR | Intent: INCR never crosses 4 KB | Spec: AXI A3.4.1 | How: VALID && INCR ->
    // aligned start offset + bytes <= 4096 | Fail: crossing burst | Cover: AC_4KB_END
    A_4KB_AW: assert property (p.awvalid && p.awburst == 2'b01 |-> ({28'd0, p.awaddr[11:0]} & ~((40'd1 << p.awsize) - 1)) + ((p.awlen + 40'd1) << p.awsize) <= 4096)
      else `NIC_SVA_FAIL("A_4KB_AW", $sformatf("[M%0d] INCR crosses 4 KB: awaddr=%010h len=%0d size=%0d", PORT, $sampled(p.awaddr), $sampled(p.awlen), $sampled(p.awsize)))
    A_4KB_AR: assert property (p.arvalid && p.arburst == 2'b01 |-> ({28'd0, p.araddr[11:0]} & ~((40'd1 << p.arsize) - 1)) + ((p.arlen + 40'd1) << p.arsize) <= 4096)
      else `NIC_SVA_FAIL("A_4KB_AR", $sformatf("[M%0d] INCR crosses 4 KB: araddr=%010h len=%0d size=%0d", PORT, $sampled(p.araddr), $sampled(p.arlen), $sampled(p.arsize)))
    AC_4KB_END: cover property (ar_hs && p.arburst == 2'b01 && ({28'd0, p.araddr[11:0]} & ~((40'd1 << p.arsize) - 1)) + ((p.arlen + 40'd1) << p.arsize) == 4096) hit("AC_4KB_END");
    // A_IN_WINDOW_AW / _AR | Intent: a manager only sees its own window | Spec: MAS §6 | How: VALID
    // -> addr[39:38] == manager index | Fail: misroute | Cover: C_AW_HS / C_AR_HS
    A_IN_WINDOW_AW: assert property (p.awvalid |-> p.awaddr[39:38] == PORT)
      else `NIC_SVA_FAIL("A_IN_WINDOW_AW", $sformatf("[M%0d] awaddr=%010h outside this window", PORT, $sampled(p.awaddr)))
    A_IN_WINDOW_AR: assert property (p.arvalid |-> p.araddr[39:38] == PORT)
      else `NIC_SVA_FAIL("A_IN_WINDOW_AR", $sformatf("[M%0d] araddr=%010h outside this window", PORT, $sampled(p.araddr)))

    // ---------- WLAST framing ----------
    // A_WLAST_FRAME | Intent: WLAST exactly on beat AWLEN | Spec: AXI A3.4.1 | How: AWLEN queue in AW
    // order + beat counter; checked while the burst's AW is known | Fail: early/late/missing WLAST |
    // Cover: AC_WLAST_FRAME
    A_WLAST_FRAME: assert property (p.wvalid && aw_known |-> p.wlast == (wbeat == exp_len))
      else `NIC_SVA_FAIL("A_WLAST_FRAME", $sformatf("[M%0d] WLAST=%0b on beat %0d of a %0d-beat burst", PORT, $sampled(p.wlast), $sampled(wbeat), $sampled(exp_len) + 1))
    AC_WLAST_FRAME: cover property (w_hs && aw_known && p.wlast && wbeat > 0) hit("AC_WLAST_FRAME");
    // A_WLEN_EARLY | Intent: a W burst sent before its AW had AWLEN+1 beats | Spec: AXI A3.3.1, A3.4.1 |
    // How: compare the queued beat count when the AW arrives | Fail: wrong early burst length | Cover: AC_WLEN_EARLY
    A_WLEN_EARLY: assert property (aw_hs && n_wl > n_aw |-> wlen_q[n_aw % QD] == p.awlen)
      else `NIC_SVA_FAIL("A_WLEN_EARLY", $sformatf("[M%0d] early W burst had %0d beats, AWLEN=%0d", PORT, $sampled(wlen_q[n_aw % QD]) + 1, $sampled(p.awlen)))
    AC_WLEN_EARLY: cover property (aw_hs && n_wl > n_aw) hit("AC_WLEN_EARLY");
    // A_WBEAT_OVF | Intent: a burst in progress when its AW arrives has not exceeded AWLEN | Spec: AXI
    // A3.4.1 | How: at the AW handshake, beats so far <= AWLEN | Fail: too many beats | Cover: AC_WBEAT_OVF
    A_WBEAT_OVF: assert property (aw_hs && n_wl == n_aw && w_mid |-> wbeat <= p.awlen)
      else `NIC_SVA_FAIL("A_WBEAT_OVF", $sformatf("[M%0d] %0d W beats already sent for AWLEN=%0d", PORT, $sampled(wbeat), $sampled(p.awlen)))
    AC_WBEAT_OVF: cover property (aw_hs && n_wl == n_aw && w_mid) hit("AC_WBEAT_OVF");

    // ---------- WSTRB byte lanes ----------
    // A_WSTRB_LANE_W | Intent: a forwarded W beat strobes only the byte lanes its beat address may
    // write | Spec: AXI A3.4.3 (WSTRB), A3.4.1 (beat addressing); MAS §9 (the up-sizer steers
    // narrow data into the 512-bit lanes of the beat address) | How: lane mask from the queued
    // AWADDR/AWSIZE/AWBURST/AWLEN of the burst and the beat index (first beat of an unaligned INCR
    // from the start byte, WRAP wraps at the burst boundary, FIXED repeats beat 0); checked while
    // the burst's AW is known | Fail: data steered to the wrong lanes or strobes outside the beat
    // (BUG-001 / BUG-007 class) | Cover: AC_WSTRB_NARROW, AC_WSTRB_UNALIGNED
    wire [63:0] w_lanes = lane_mask(awaddr_q[n_wl % QD], awlen_q[n_wl % QD], awsize_q[n_wl % QD], awburst_q[n_wl % QD], wbeat);
    A_WSTRB_LANE_W: assert property (p.wvalid && aw_known |-> (p.wstrb & ~w_lanes) == 64'd0)
      else `NIC_SVA_FAIL("A_WSTRB_LANE_W", $sformatf("[M%0d] beat %0d of awaddr=%010h size=%0d burst=%0d: wstrb=%016h has lanes outside %016h", PORT,
                                                   $sampled(wbeat), $sampled(awaddr_q[n_wl % QD]), $sampled(awsize_q[n_wl % QD]),
                                                   $sampled(awburst_q[n_wl % QD]), $sampled(p.wstrb), $sampled(w_lanes)))
    AC_WSTRB_NARROW:    cover property (w_hs && aw_known && awsize_q[n_wl % QD] < 6 && p.wstrb != 0) hit("AC_WSTRB_NARROW");
    AC_WSTRB_UNALIGNED: cover property (w_hs && aw_known && wbeat == 0 && (awaddr_q[n_wl % QD] & ((40'd1 << awsize_q[n_wl % QD]) - 1)) != 0)
                          hit("AC_WSTRB_UNALIGNED");

    // ---------- response liveness on the manager side ----------
    // A_MB_LIVE / A_MR_LIVE | Intent: the fabric accepts a target's B / R within a bound | Spec: MAS
    // §6 "never hangs", §8.1 | How: consecutive cycles with BVALID (RVALID) high and BREADY (RREADY)
    // low < LIVE_MAX | Fail: the fabric stops taking responses (e.g. waits for a READY that the
    // READY-after-VALID initiators only raise after VALID) | Cover: AC_MB_STALL / AC_MR_STALL
    int unsigned mb_wait, mr_wait;
    always_ff @(posedge p.clk)
      if (p.rst) begin mb_wait <= 0; mr_wait <= 0; end
      else begin mb_wait <= b_st ? mb_wait + 1 : 0; mr_wait <= r_st ? mr_wait + 1 : 0; end
    A_MB_LIVE: assert property (mb_wait < LIVE_MAX)
      else `NIC_SVA_FAIL("A_MB_LIVE", $sformatf("[M%0d] BVALID has waited %0d cycles for BREADY", PORT, $sampled(mb_wait)))
    A_MR_LIVE: assert property (mr_wait < LIVE_MAX)
      else `NIC_SVA_FAIL("A_MR_LIVE", $sformatf("[M%0d] RVALID has waited %0d cycles for RREADY", PORT, $sampled(mr_wait)))
    AC_MB_STALL: cover property (mb_wait >= 4) hit("AC_MB_STALL");
    AC_MR_STALL: cover property (mr_wait >= 4) hit("AC_MR_STALL");

    // ---------- X checks ----------
    // A_KNOWN_M | Intent: handshake outputs never X | Spec: AXI A3.2 | How: every cycle out of reset |
    // Fail: X on VALID/READY | Cover: C_AW_HS
    A_KNOWN_M: assert property (!$isunknown({p.awvalid, p.wvalid, p.arvalid, p.bready, p.rready}))
      else `NIC_SVA_FAIL("A_KNOWN_M", $sformatf("[M%0d] X on a handshake output: awvalid=%b wvalid=%b arvalid=%b bready=%b rready=%b", PORT,
                                              $sampled(p.awvalid), $sampled(p.wvalid), $sampled(p.arvalid), $sampled(p.bready), $sampled(p.rready)))
    // A_X_AW / A_X_AR / A_X_W | Intent: forwarded payload defined while VALID | Spec: AXI A3.2 | How:
    // VALID -> payload not X | Fail: X payload | Cover: C_AW_HS / C_AR_HS / C_W_HS
    A_X_AW: assert property (p.awvalid |-> !$isunknown({p.awid[IDW-1:0], p.awaddr, p.awlen, p.awsize, p.awburst, p.awlock, p.awcache, p.awprot, p.awqos}))
      else `NIC_SVA_FAIL("A_X_AW", $sformatf("[M%0d] X on AW payload: awid=%b awaddr=%h awlen=%b awsize=%b awburst=%b", PORT, $sampled(p.awid[IDW-1:0]),
                                           $sampled(p.awaddr), $sampled(p.awlen), $sampled(p.awsize), $sampled(p.awburst)))
    A_X_AR: assert property (p.arvalid |-> !$isunknown({p.arid[IDW-1:0], p.araddr, p.arlen, p.arsize, p.arburst, p.arlock, p.arcache, p.arprot, p.arqos}))
      else `NIC_SVA_FAIL("A_X_AR", $sformatf("[M%0d] X on AR payload: arid=%b araddr=%h arlen=%b arsize=%b arburst=%b", PORT, $sampled(p.arid[IDW-1:0]),
                                           $sampled(p.araddr), $sampled(p.arlen), $sampled(p.arsize), $sampled(p.arburst)))
    // WDATA is checked on the strobed bytes only (unstrobed lanes are don't-care, AXI A3.4.3);
    // the X checks bite on a 4-state simulator (Verilator is 2-state, see README).
    A_X_W: assert property (p.wvalid |-> !$isunknown({p.wstrb, p.wlast}) && !$isunknown(p.wdata & strb_bits(p.wstrb)))
      else `NIC_SVA_FAIL("A_X_W", $sformatf("[M%0d] X on W payload (WDATA checked on strobed bytes): wstrb=%h wlast=%b wdata=%h", PORT,
                                          $sampled(p.wstrb), $sampled(p.wlast), $sampled(p.wdata)))

    // ---------- stimulus legality (responder agent) ----------
    // M_B_HOLD / M_R_HOLD | Intent: the responder obeys AXI A3.2.1 | How: VALID && !READY -> payload
    // stable | Fail: testbench bug | Cover: C_B_STALL / C_R_STALL
    M_B_HOLD: assert property (b_st |=> p.bvalid && $stable(p.bid[IDW-1:0]) && $stable(p.bresp))
      else `NIC_SVA_FAIL("M_B_HOLD", $sformatf("[M%0d] responder changed B before BREADY: bvalid %0b->%0b bid %0h->%0h bresp %0d->%0d", PORT, $past(p.bvalid), $sampled(p.bvalid), $past(p.bid[IDW-1:0]), $sampled(p.bid[IDW-1:0]), $past(p.bresp), $sampled(p.bresp)))
    M_R_HOLD: assert property (r_st |=> p.rvalid && $stable(p.rid[IDW-1:0]) && $stable(p.rdata) && $stable(p.rresp) && $stable(p.rlast))
      else `NIC_SVA_FAIL("M_R_HOLD", $sformatf("[M%0d] responder changed R before RREADY: rvalid %0b->%0b rid %0h->%0h rresp %0d->%0d rlast %0b->%0b", PORT, $past(p.rvalid), $sampled(p.rvalid), $past(p.rid[IDW-1:0]), $sampled(p.rid[IDW-1:0]), $past(p.rresp), $sampled(p.rresp), $past(p.rlast), $sampled(p.rlast)))
    // M_B_AFTER_WLAST / M_R_AFTER_AR | Intent: the responder obeys AXI A3.3.1 | How: as A_B_AFTER_* on
    // port totals | Fail: testbench bug | Cover: C_B_HS / C_R_HS
    M_B_AFTER_WLAST: assert property (p.bvalid |-> n_wl > n_b && n_aw > n_b)
      else `NIC_SVA_FAIL("M_B_AFTER_WLAST", $sformatf("[M%0d] responder BVALID before AW and WLAST: aw=%0d wl=%0d b=%0d", PORT, $sampled(n_aw), $sampled(n_wl), $sampled(n_b)))
    M_R_AFTER_AR: assert property (p.rvalid |-> n_ar > n_rl)
      else `NIC_SVA_FAIL("M_R_AFTER_AR", $sformatf("[M%0d] responder RVALID with no outstanding read: rid=%0h ar=%0d rlast=%0d", PORT, $sampled(p.rid[IDW-1:0]), $sampled(n_ar), $sampled(n_rl)))

    // ---------- scenario covers ----------
    C_LEN256:    cover property (aw_hs && p.awlen == 8'hFF) hit("C_LEN256");
    C_EXCL_AW:   cover property (aw_hs && p.awlock) hit("C_EXCL_AW");
    C_EXCL_AR:   cover property (ar_hs && p.arlock) hit("C_EXCL_AR");
    C_EXOKAY_B:  cover property (b_hs && p.bresp == 2'b01) hit("C_EXOKAY_B");
    C_EXOKAY_R:  cover property (r_hs && p.rresp == 2'b01) hit("C_EXOKAY_R");
    C_TDECERR_B: cover property (b_hs && p.bresp == 2'b11) hit("C_TDECERR_B");           // target-generated DECERR
    C_TDECERR_R: cover property (r_hs && p.rresp == 2'b11) hit("C_TDECERR_R");
    C_R_ILV:     cover property (r_hs && r_mid && p.rid[6:0] != last_rid) hit("C_R_ILV");
    // C_RSP_ID_UPPER: a B / R handshake whose ID has non-zero bits above bit 6 (m_id_upper_noise):
    // the fabric must still route it on the low 7 bits (checked by the scoreboard's response match
    // and the subordinate-side A_B_ID_ELIG / A_R_ORDER).
    C_RSP_ID_UPPER: cover property ((b_hs && p.bid[IDW-1:7] != 0) || (r_hs && p.rid[IDW-1:7] != 0)) hit("C_RSP_ID_UPPER");
    C_MULTI_SRC: cover property (ar_hs ##[1:4] ar_hs && p.arid[6:4] != $past(p.arid[6:4])) hit("C_MULTI_SRC");
  end
endmodule
