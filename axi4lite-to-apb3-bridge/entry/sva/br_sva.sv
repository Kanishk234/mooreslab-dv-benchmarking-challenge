// br_sva.sv - black-box protocol, ordering, liveness and reset assertions on the bridge
// pins, each paired with a cover of its antecedent. Attached to every axi2apb_bridge
// instance by sva/br_sva_bind.sv (bind on the module type, ports connected to the DUT's
// own interface ports); no RTL internals are referenced.
//
// Sources: MAS §4.1 (reset), §6/§7.3/§7.4 (APB sequencing, timeout), §8.1 (responses),
// §8.2 (corner cases), §9.3/§9.4 (CTRL, TIMEOUT), §11 recommended assertions,
// AMBA AXI (IHI0022) A3.2 handshake / A3.3 channel dependencies, AMBA APB (IHI0024) §3.
//
// Every property is documented as:  Intent | Spec | Failure means | Antecedent cover,
// followed by a "How:" line stating what the property samples.
// Clocked properties are disabled while ARESETn is low, except the reset properties.
// Failure messages name the instance (%m) and print the sampled operands.
`timescale 1ns/1ps
module br_sva #(
  parameter int DW       = 32,
  // Upper bound on cycles an accepted request may wait for its response VALID while the
  // timeout is disabled. The APB responder inserts at most 255 wait states per transfer
  // unless the address selects a never-ready region, which the tests only use with
  // CTRL.TO_EN = 1; a partial write has two transfers: 2 x (255 + 3) + margin < 1024.
  // With TO_EN = 1 the bound follows the observed TO_CYCLES: 2 x (TO_CYCLES + 3) + margin.
  parameter int LIVE_MAX = 1024,
  // TO_EN = 0 lets a slave that never asserts PREADY hang the bridge legally (§9.3: "0 =
  // wait indefinitely"), so no liveness bound follows from the spec then. ENV_LIVE = 1 states
  // that THIS environment bounds the wait (the APB responder answers within 255 wait states
  // whenever TO_EN = 0), which enables A_RESP_LIVENESS_TO_OFF / A_REQ_ACCEPT_LIVENESS_TO_OFF.
  // Set ENV_LIVE = 0 for a slave that may legally never answer; in formal (BR_SVA_FORMAL) the
  // bounded checks are replaced by s_eventually properties under a PREADY fairness assumption.
  parameter bit ENV_LIVE = 1'b1,
  // Edges after ARESETn is released before the request READYs must be pre-asserted in IDLE:
  // the MAS §4.1 two-flop release synchronizer (the FSM leaves reset on the 2nd edge, READY
  // is driven from the 3rd sampled edge on).
  parameter int RST_SYNC = 2
) (
  input logic           clk,
  input logic           aresetn,
  input logic           presetn,   // APB reset as seen by the DUT's APB port (AMB-13)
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
`ifdef BR_SVA_UVM
  import uvm_pkg::*;
`endif
  localparam int LSB = $clog2(DW / 8);

  // Every assertion failure is reported as a simulator error ($error, counted by
  // scripts/run.sh) and counted in n_fail. The checker is standalone by default (no package
  // dependency: usable in formal or in any bench). The UVM bench opts in with
  // +define+BR_SVA_UVM (scripts/build.sh), which also reports each failure as a UVM_ERROR
  // with ID "SVA", so it fails the UVM verdict in br_base_test::report_phase.
  // Messages start with the assertion scope (%m).
  // +define+BR_SVA_MUTE (compile time only, used by `SB_ONLY=1 scripts/mutate.sh` to show
  // which faults the scoreboard catches on its own) counts failures in n_fail but reports
  // nothing. There is no run-time switch: a normal build cannot silence an assertion.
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

  // Cover hit counts. Every cover property's pass action calls hit(); at the end of
  // simulation one "SVA-COVER <label> hits=<n>" line is printed per cover, 0 included, so the
  // logs show that every assertion antecedent was exercised (scripts/collect_evidence.sh
  // takes the maximum over all runs into results/evidence/sva_covers.txt).
  int unsigned cov_hits[string];
  function automatic void hit(string label);
    cov_hits[label]++;
  endfunction

  // =====================================================================================
  // Checker-local state (observed on the pins only)
  // =====================================================================================
  wire aw_hs = awvalid && awready;
  wire w_hs  = wvalid  && wready;
  wire ar_hs = arvalid && arready;
  wire b_hs  = bvalid  && bready;
  wire r_hs  = rvalid  && rready;

  // Handshake counters since the last reset: requests accepted and responses returned.
  int unsigned n_aw, n_w, n_ar, n_b, n_r;
  // Not-ready ACCESS cycles of the current APB transfer (PREADY = 0 with PENABLE = 1).
  int unsigned wcnt;
  // Cycles with an accepted, unanswered request and no response VALID.
  int unsigned stall_cnt;
  // Shadow of CTRL.TO_EN / TIMEOUT.TO_CYCLES, rebuilt from the AXI register writes the
  // bridge answered OKAY (MAS §9.3, §9.4; reset values §9.2). Used to tell a legal
  // timeout abort from a protocol violation. Exact at both widths: at DW = 64 the shadow
  // follows the AMB-11 interim layout (lanes 4-7 of an aligned word = register at offset + 4).
  bit          to_en_sh;
  bit [15:0]   to_sh;
  logic [31:0] aw_cap;  bit aw_have;
  logic [DW-1:0] w_cap; logic [DW/8-1:0] s_cap; bit w_have;

  wire [31:0] wr_out = ((n_aw < n_w) ? n_aw : n_w) - n_b;   // writes accepted, not answered
  wire [31:0] rd_out = n_ar - n_r;                           // reads accepted, not answered
  wire [31:0] live_lim = (to_en_sh && 2 * to_sh + 32 > LIVE_MAX) ? 2 * to_sh + 32 : LIVE_MAX;

  // Acceptance-order tracker (REQ-ORD-01): one entry per accepted request, in the order
  // the handshakes completed on the pins (write = the later of its AW and W handshakes;
  // a same-edge write and read push the write first, the write-first order of §8.2).
  // ord_q[0] is the oldest. 1 = write, 0 = read. Depth 4 is ample: a correct bridge never
  // holds more than one (§2), and a deeper queue is reported by A_RESP_ORDER as overflow.
  wire [31:0] wr_acc_old = (n_aw < n_w) ? n_aw : n_w;
  wire [31:0] wr_acc_new = ((n_aw + aw_hs) < (n_w + w_hs)) ? (n_aw + aw_hs) : (n_w + w_hs);
  wire        wr_acc_now = wr_acc_new > wr_acc_old;
  bit  [3:0]  ord_q;
  int unsigned ord_n;
  // Current-transaction tracker for the data-path and response-mapping checks (REQ-ADDR-01/02,
  // REQ-WR-01/02, REQ-RD-01, REQ-ERR-01..03): the accepted read address, the PRDATA of the last APB read leg, whether this
  // transaction has reached APB, and whether one of its legs ended in PSLVERR or a timeout
  // abort. Cleared when the next request is accepted. CTRL.ENABLE shadow (reset value 1,
  // §9.2) is rebuilt from OKAY register writes like the TO_EN shadow.
  logic [31:0]   ar_cap;
  logic [DW-1:0] rd_leg;
  bit            apb_seen, leg_err, en_sh;
  wire           cur_wr    = ord_q[0];
  wire [31:0]    cur_addr  = cur_wr ? aw_cap : ar_cap;
  wire           cur_csr   = cur_addr[31:12] == '0;
  wire [31:0]    cur_paddr = {cur_addr[31:LSB], {LSB{1'b0}}};
  wire           apb_done  = psel && penable && pready;
  function automatic logic [DW-1:0] merge_strb(logic [DW-1:0] old_w, logic [DW-1:0] new_w, logic [DW/8-1:0] st);
    logic [DW-1:0] r = old_w;
    for (int i = 0; i < DW/8; i++) if (st[i]) r[i*8 +: 8] = new_w[i*8 +: 8];
    return r;
  endfunction
  // Edges sampled with ARESETn high since the last reset (saturating): READY pre-assertion
  // is required once the release synchronizer has passed (RST_SYNC).
  int unsigned rst_age;
  // Pin-observed IDLE: out of reset, nothing accepted and unanswered, no half-captured write,
  // no response pending and no APB transfer (§7.3 IDLE: "Ready to accept a new AXI request").
  wire idle_pins = rst_age > RST_SYNC && ord_n == 0 && !aw_have && !w_have && !bvalid && !rvalid && !psel;
  // APB SETUP phases issued for the current transaction (REQ-WR-02, REQ-RD-01).
  int unsigned n_setup;
  // Cycles the oldest presented request VALID has waited without a handshake, per channel.
  int unsigned aw_wait, w_wait, ar_wait;
  // An ACCESS phase left without PREADY: the bridge abandoned the transfer.
  logic was_wait;     // the previous edge sampled a not-ready ACCESS cycle
  wire  abort_now = was_wait && !(psel && penable);

  always_ff @(posedge clk or negedge aresetn) begin
    if (!aresetn) begin
      n_aw <= 0; n_w <= 0; n_ar <= 0; n_b <= 0; n_r <= 0; wcnt <= 0; stall_cnt <= 0; was_wait <= 0;
      to_en_sh <= 1'b0; to_sh <= 16'h1000; aw_have <= 0; w_have <= 0;
      ord_q <= '0; ord_n <= 0;
      apb_seen <= 1'b0; leg_err <= 1'b0; en_sh <= 1'b1;
      rst_age <= 0; n_setup <= 0; aw_wait <= 0; w_wait <= 0; ar_wait <= 0;
    end else begin
      if (rst_age < 1000) rst_age <= rst_age + 1;
      aw_wait <= (awvalid && !awready) ? aw_wait + 1 : 0;
      w_wait  <= (wvalid  && !wready)  ? w_wait  + 1 : 0;
      ar_wait <= (arvalid && !arready) ? ar_wait + 1 : 0;
      if (wr_acc_now || ar_hs)   n_setup <= 0;
      else if (psel && !penable) n_setup <= n_setup + 1;
      begin : order_track
        bit [3:0]    q;
        int unsigned n;
        q = ord_q; n = ord_n;
        if ((b_hs || r_hs) && n > 0) begin q = q >> 1; n--; end           // retire the oldest
        if (wr_acc_now && n < 4) begin q[n] = 1'b1; n++; end
        if (ar_hs      && n < 4) begin q[n] = 1'b0; n++; end
        ord_q <= q; ord_n <= n;
      end
      n_aw <= n_aw + aw_hs;  n_w <= n_w + w_hs;  n_ar <= n_ar + ar_hs;
      n_b  <= n_b  + b_hs;   n_r <= n_r + r_hs;
      was_wait <= psel && penable && !pready;
      if (psel && !penable)                  wcnt <= 0;
      else if (psel && penable && !pready)   wcnt <= wcnt + 1;
      stall_cnt <= ((wr_out != 0 || rd_out != 0) && !bvalid && !rvalid) ? stall_cnt + 1 : 0;
      if (ar_hs) ar_cap <= araddr;
      if (wr_acc_now || ar_hs)           begin apb_seen <= 1'b0; leg_err <= 1'b0; end
      else begin
        if (psel && !penable)              apb_seen <= 1'b1;
        if ((apb_done && pslverr) || abort_now) leg_err <= 1'b1;
      end
      if (apb_done && !pwrite) rd_leg <= prdata;
      if (aw_hs) begin aw_cap <= awaddr; aw_have <= 1; end
      if (w_hs)  begin w_cap <= wdata; s_cap <= wstrb; w_have <= 1; end
      if (b_hs) begin
        aw_have <= 0; w_have <= 0;
        // Each 32-bit sub-word k of the data word writes the register at the aligned offset
        // + 4k (k = 0 at DW = 32; lanes 4-7 at DW = 64 carry offset + 4, AMB-11 interim layout).
        if (bresp == 2'b00 && aw_have && w_have && aw_cap[31:12] == '0)
          for (int k = 0; k < DW / 32; k++)
            case (({aw_cap[11:LSB], {LSB{1'b0}}}) + 12'(4 * k))
              12'h004: if (s_cap[4*k]) begin to_en_sh <= w_cap[32*k + 1]; en_sh <= w_cap[32*k]; end
              12'h008: begin
                if (s_cap[4*k])     to_sh[7:0]  <= w_cap[32*k +: 8];
                if (s_cap[4*k + 1]) to_sh[15:8] <= w_cap[32*k + 8 +: 8];
              end
              default: ;
            endcase
      end
    end
  end

  // =====================================================================================
  // Reset (MAS §4.1, §8.2)
  // =====================================================================================
  // Intent: no READY, VALID or APB select while ARESETn is low, and the APB payload outputs
  // at their reset values | Spec: §4.1 ("APB outputs: PSEL = 0, PENABLE = 0, PWRITE = 0,
  // PADDR = 0, PWDATA = 0"; READY and VALID 0) | Failure: BUG-001 class (READY during reset),
  // stale PADDR/PWDATA/PWRITE held through reset | Cover: C_RST_HELD
  // How: every edge with ARESETn low, all request READYs, response VALIDs, PSEL/PENABLE and
  // PWRITE sampled 0, PADDR and PWDATA sampled all-zero.
  A_RST_OUTPUTS: assert property (@(posedge clk)
      !aresetn |-> !awready && !wready && !arready && !bvalid && !rvalid && !psel && !penable &&
                   !pwrite && paddr == '0 && pwdata == '0)
    else fail($sformatf("%m A_RST_OUTPUTS: outputs not at reset values while ARESETn=0 (awready=%0b wready=%0b arready=%0b bvalid=%0b rvalid=%0b psel=%0b penable=%0b pwrite=%0b paddr=%h pwdata=%h)",
                $sampled(awready), $sampled(wready), $sampled(arready), $sampled(bvalid), $sampled(rvalid), $sampled(psel), $sampled(penable),
                $sampled(pwrite), $sampled(paddr), $sampled(pwdata)));

  // Intent: reset assertion is asynchronous - 1 ns after ARESETn falls (no clock edge in
  // between when it falls mid-cycle) the outputs are already at reset values |
  // Spec: §4.1, §8.2 | Failure: BUG-002 class | Cover: C_RESET_IN_APB, C_RESET_IN_RESP
  always @(negedge aresetn) begin
    #1;
    if (!aresetn && $time > 0)
      // How: immediate check 1 ns after each ARESETn fall, before any clock edge can act:
      // READY/VALID/PSEL/PENABLE/PWRITE 0 and PADDR/PWDATA 0 (§4.1 reset values).
  A_RST_ASYNC: assert (!awready && !wready && !arready && !bvalid && !rvalid && !psel && !penable &&
                       !pwrite && paddr == '0 && pwdata == '0)
        else fail($sformatf("%m A_RST_ASYNC: 1 ns after ARESETn fell: awready=%0b wready=%0b arready=%0b bvalid=%0b rvalid=%0b psel=%0b penable=%0b pwrite=%0b paddr=%h pwdata=%h",
                    awready, wready, arready, bvalid, rvalid, psel, penable, pwrite, paddr, pwdata));
  end

  // =====================================================================================
  // APB master behaviour (MAS §6, §7.3, §7.4, §11; APB §3)
  // =====================================================================================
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

  // Intent: during a wait state the controls are held. The only other exit is a timeout
  // abort, which is legal only while the observed CTRL.TO_EN is 1 | Spec: §6, §7.4, §9.3 |
  // Failure: controls changed in a wait state, or PSEL dropped with the timeout disabled |
  // Cover: C_WAIT_STATE, C_TIMEOUT_ABORT
  // How: after a not-ready ACCESS edge: still ACCESS with stable controls, or idle while the observed TO_EN shadow is 1.
  A_WAIT_HOLD: assert property (disable iff (!aresetn)
      psel && penable && !pready |=>
        (psel && penable && $stable(paddr) && $stable(pwrite) && (!pwrite || $stable(pwdata))) ||
        (!psel && !penable && to_en_sh))
    else fail($sformatf("%m A_WAIT_HOLD: wait state left illegally (psel=%0b penable=%0b paddr %h->%h to_en=%0b)",
                $sampled(psel), $sampled(penable), $past(paddr), $sampled(paddr), $sampled(to_en_sh)));

  // Intent: an abandoned transfer happens exactly when the timeout expires: TO_EN = 1 and
  // TO_CYCLES + 1 not-ready ACCESS cycles (AMB-03) | Spec: §7.4, §9.3, §9.4 |
  // Failure: early/late abort, or abort while disabled | Cover: C_TIMEOUT_ABORT
  // How: when ACCESS is left without PREADY, the not-ready count since SETUP equals the shadow TO_CYCLES + 1 and TO_EN is 1.
  A_ABORT_ONLY_ON_TIMEOUT: assert property (disable iff (!aresetn)
      abort_now |-> to_en_sh && wcnt == to_sh + 1)
    else fail($sformatf("%m A_ABORT_ONLY_ON_TIMEOUT: abort after %0d not-ready cycles, expected TO_EN=1 and %0d (to_en=%0b TO_CYCLES=%0d)",
                $sampled(wcnt), $sampled(to_sh) + 1, $sampled(to_en_sh), $sampled(to_sh)));

  // Intent: the abort is scheduled - with TO_EN = 1, an ACCESS phase still not ready in its
  // (TO_CYCLES + 1)-th not-ready cycle is abandoned at the end of that cycle, not later
  // (REQ-TO-01, AMB-03). A_ABORT_ONLY_ON_TIMEOUT rejects early or unwarranted aborts; this one
  // rejects a missing or late abort at the exact deadline cycle, instead of leaving it to the
  // A_RESP_LIVENESS bound | Spec: §7.4, §9.3, §9.4 | Failure: timeout never fires or fires late
  // (a never-ready slave hangs the bus) | Cover: C_ABORT_DEADLINE (exact antecedent), C_TIMEOUT_ABORT
  // How: on a not-ready ACCESS edge with the TO_EN shadow 1 and TO_CYCLES not-ready cycles
  // already counted, the next edge samples PSEL and PENABLE low.
  A_ABORT_DEADLINE: assert property (disable iff (!aresetn)
      psel && penable && !pready && to_en_sh && wcnt == to_sh |=> !psel && !penable)
    else fail($sformatf("%m A_ABORT_DEADLINE: ACCESS still active after %0d not-ready cycles with TO_EN=1, TO_CYCLES=%0d (abort due at the end of cycle %0d)",
                $past(wcnt) + 1, $past(to_sh), $past(to_sh) + 1));

  // Intent: responses return in acceptance order, one per accepted request (REQ-ORD-01) |
  // Spec: §2 (single outstanding), §8.2 (write-first: a write accepted with a read is
  // answered first) | Failure: response for the wrong transaction, response with nothing
  // accepted, or more requests accepted than a single-outstanding bridge can hold |
  // Cover: C_ORDER_WR_THEN_RD, C_ORDER_RD_THEN_WR, C_ORDER_SAME_EDGE
  // How: at each response VALID, the oldest entry of the pin-observed acceptance queue must
  // exist and be of the same direction (BVALID -> write, RVALID -> read); the queue never
  // holds more than 1 entry (single outstanding, §2; write-first, §8.2, forbids a same-edge
  // write and read acceptance, so no race can add a second).
  A_RESP_ORDER: assert property (disable iff (!aresetn)
      (!bvalid || (ord_n > 0 && ord_q[0] == 1'b1)) && (!rvalid || (ord_n > 0 && ord_q[0] == 1'b0)) && ord_n <= 1)
    else fail($sformatf("%m A_RESP_ORDER: bvalid=%0b rvalid=%0b but acceptance queue holds %0d entr%s, oldest=%s (queue=%b)",
                $sampled(bvalid), $sampled(rvalid), $sampled(ord_n), $sampled(ord_n) == 1 ? "y" : "ies",
                $sampled(ord_n) == 0 ? "none" : $sampled(ord_q[0]) ? "write" : "read", $sampled(ord_q)));

  // Intent: an abandoned transfer is answered with SLVERR | Spec: §7.4, §8.1 |
  // Failure: an aborted transfer answered OKAY, or not answered within 2 edges |
  // Cover: C_TIMEOUT_ABORT
  // How: within 2 edges of an abort, BVALID or RVALID is high with response SLVERR.
  A_ABORT_SLVERR: assert property (disable iff (!aresetn)
      abort_now |-> ##[0:2] ((bvalid && bresp == 2'b10) || (rvalid && rresp == 2'b10)))
    else fail($sformatf("%m A_ABORT_SLVERR: aborted APB transfer (paddr=%h pwrite=%0b) not answered with SLVERR within 2 edges (bvalid=%0b bresp=%0d rvalid=%0b rresp=%0d)",
                $past(paddr), $past(pwrite), $sampled(bvalid), $sampled(bresp), $sampled(rvalid), $sampled(rresp)));

  // Intent: the transfer ends in the cycle PREADY is sampled high | Spec: §6, APB §3 |
  // Failure: PENABLE still high on the edge after the completing (PREADY = 1) ACCESS cycle |
  // Cover: C_ACCESS_DONE
  // How: the edge after PREADY=1 in ACCESS samples PENABLE low.
  A_ACCESS_END: assert property (disable iff (!aresetn) psel && penable && pready |=> !penable)
    else fail($sformatf("%m A_ACCESS_END: PENABLE still high after the completing ACCESS cycle (paddr=%h)", $sampled(paddr)));

  // Intent: PADDR is word aligned (low log2(DW/8) bits 0) | Spec: §5 | Failure: BUG-004 |
  // Cover: C_UNALIGNED
  // How: while PSEL is high, PADDR[log2(DW/8)-1:0] is 0.
  A_PADDR_ALIGNED: assert property (disable iff (!aresetn) psel |-> paddr[LSB-1:0] == '0)
    else fail($sformatf("%m A_PADDR_ALIGNED: PADDR=%h has non-zero low bits", $sampled(paddr)));

  // Intent: the control block (0x000-0xFFF) never reaches APB | Spec: §9.1 | Failure: a control-block address (0x000-0xFFF) driven on PADDR |
  // Cover: C_SETUP
  // How: while PSEL is high, PADDR[31:12] is non-zero.
  A_PADDR_WINDOW: assert property (disable iff (!aresetn) psel |-> paddr[31:12] != '0)
    else fail($sformatf("%m A_PADDR_WINDOW: PADDR=%h is inside the control block", $sampled(paddr)));

  // =====================================================================================
  // Data path and response mapping (MAS §5, §5.1, §7.4, §8.1, §9.1)
  // =====================================================================================
  // Intent: every APB transfer addresses the accepted AXI address, word aligned | Spec: §5,
  // §9 | Failure: wrong or stale PADDR (BUG-004 class for the low bits) | Cover: C_SETUP_RD, C_SETUP_WR
  // How: at each SETUP edge of the single outstanding transaction, PADDR equals the captured
  // AW (write) or AR (read) address with the low log2(DW/8) bits cleared.
  A_PADDR_MAP: assert property (disable iff (!aresetn) psel && !penable && ord_n == 1 |-> paddr == cur_paddr)
    else fail($sformatf("%m A_PADDR_MAP: PADDR=%h, expected %h for the accepted %s at %h",
                $sampled(paddr), $sampled(cur_paddr), $sampled(cur_wr) ? "write" : "read", $sampled(cur_addr)));

  // Intent: a read is one APB read; a full-strobe write is one APB write; a partial write is
  // an APB read then an APB write | Spec: §5.1, §7.3 | Failure: wrong direction or a missing
  // read-modify-write leg | Cover: C_SETUP_RD, C_SETUP_WR, C_RMW
  // How: at a SETUP edge, a read transaction drives PWRITE=0; a full-strobe write drives
  // PWRITE=1; a partial write drives PWRITE=0 first (no APB transfer yet) and PWRITE=1 after.
  A_PWRITE_MAP: assert property (disable iff (!aresetn) psel && !penable && ord_n == 1 |->
      (!cur_wr && !pwrite) || (cur_wr && (&s_cap) && pwrite) || (cur_wr && !(&s_cap) && (pwrite == apb_seen)))
    else fail($sformatf("%m A_PWRITE_MAP: PWRITE=%0b for a %s (wstrb=%b, earlier APB leg=%0b)",
                $sampled(pwrite), $sampled(cur_wr) ? "write" : "read", $sampled(s_cap), $sampled(apb_seen)));

  // Intent: the APB write data is the AXI write data, merged per WSTRB with the PRDATA of the
  // read leg for a partial write | Spec: §5, §5.1 | Failure: corrupted or unmerged write data |
  // Cover: C_SETUP_WR, C_RMW
  // How: at a write SETUP edge, PWDATA equals WDATA (all strobes) or merge(read-leg PRDATA, WDATA, WSTRB).
  A_PWDATA_MAP: assert property (disable iff (!aresetn) psel && !penable && pwrite && ord_n == 1 && cur_wr |->
      pwdata == ((&s_cap) ? w_cap : merge_strb(rd_leg, w_cap, s_cap)))
    else fail($sformatf("%m A_PWDATA_MAP: PWDATA=%h, expected %h (wdata=%h wstrb=%b read leg=%h)",
                $sampled(pwdata), (&$sampled(s_cap)) ? $sampled(w_cap) : merge_strb($sampled(rd_leg), $sampled(w_cap), $sampled(s_cap)),
                $sampled(w_cap), $sampled(s_cap), $sampled(rd_leg)));

  // Intent: read data of an APB-window read is the PRDATA of its APB transfer | Spec: §5, §7.3 |
  // Failure: stale, shifted or register data returned for an APB read | Cover: C_R_APB_OK
  // How: while RVALID is high with OKAY for an APB-window read that reached APB, RDATA equals the captured PRDATA.
  A_RDATA_MAP: assert property (disable iff (!aresetn) rvalid && rresp == 2'b00 && ord_n == 1 && !cur_wr && !cur_csr |->
      apb_seen && rdata == rd_leg)
    else fail($sformatf("%m A_RDATA_MAP: RDATA=%h, expected PRDATA %h of the read at %h (APB transfer seen=%0b)",
                $sampled(rdata), $sampled(rd_leg), $sampled(ar_cap), $sampled(apb_seen)));

  // Intent: the response code follows the access class | Spec: §8.1, §9.1, §7.4 |
  // Failure: wrong BRESP/RRESP: a register access not OKAY or reaching APB; an APB-window
  // access with the bridge disabled not DECERR or reaching APB; an enabled APB access whose
  // legs all completed OKAY answered with an error, or one with a PSLVERR / timeout leg
  // answered OKAY | Cover: C_RESP_CSR, C_RESP_DEC, C_RESP_APB_OK, C_RESP_APB_ERR
  // How: at each response VALID for the single outstanding transaction: register address ->
  // OKAY and no APB transfer; window and ENABLE shadow 0 -> DECERR and no APB transfer;
  // window and ENABLE 1 -> APB transfer seen, SLVERR iff a leg ended in PSLVERR or an abort.
  wire [1:0] resp_now = bvalid ? bresp : rresp;
  wire       leg_err_now = leg_err || abort_now;
  A_RESP_MAP: assert property (disable iff (!aresetn) (bvalid || rvalid) && ord_n == 1 |->
      ( cur_csr && resp_now == 2'b00 && !apb_seen) ||
      (!cur_csr && !en_sh && resp_now == 2'b11 && !apb_seen) ||
      (!cur_csr &&  en_sh && apb_seen && resp_now == (leg_err_now ? 2'b10 : 2'b00)))
    else fail($sformatf("%m A_RESP_MAP: %s response %0d for %s at %h (enable=%0b, APB transfer seen=%0b, PSLVERR/timeout leg=%0b)",
                $sampled(bvalid) ? "write" : "read", $sampled(resp_now), $sampled(cur_csr) ? "a register access" : "an APB-window access",
                $sampled(cur_addr), $sampled(en_sh), $sampled(apb_seen), $sampled(leg_err_now)));

  // =====================================================================================
  // AXI slave behaviour (AXI A3.2, A3.3; MAS §2, §7.3, §8.1, §11)
  // =====================================================================================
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

  // Intent: a write response only after both its AW and W handshakes, never for a write
  // already answered (no orphan, no duplicate) | Spec: AXI A3.3.1 (BVALID after AWVALID/
  // AWREADY and WVALID/WREADY), §2 | Failure: a write response before both handshakes of its write (orphan or early B) |
  // Cover: C_B_HS, C_B_DEP
  // How: handshake counters since reset: while BVALID is high, AW and W counts both exceed the B count.
  A_B_AFTER_AW_W: assert property (disable iff (!aresetn) bvalid |-> (n_aw > n_b) && (n_w > n_b))
    else fail($sformatf("%m A_B_AFTER_AW_W: BVALID with AW handshakes=%0d W handshakes=%0d B handshakes=%0d",
                $sampled(n_aw), $sampled(n_w), $sampled(n_b)));
  // Intent: read data only after its AR handshake, never twice | Spec: AXI A3.3.1, §2 |
  // Failure: read data before its AR handshake, or a second R for one AR |
  // Cover: C_R_HS, C_R_DEP
  // How: while RVALID is high, the AR handshake count exceeds the R count.
  A_R_AFTER_AR: assert property (disable iff (!aresetn) rvalid |-> n_ar > n_r)
    else fail($sformatf("%m A_R_AFTER_AR: RVALID with AR handshakes=%0d R handshakes=%0d", $sampled(n_ar), $sampled(n_r)));
  // Intent: one response per accepted request (counts never overtake) | Spec: §2, AXI A3.3 |
  // Failure: duplicate response | Cover: C_B_HS, C_R_HS
  // How: the B count never exceeds the AW or W count.
  A_NO_DUP_B: assert property (disable iff (!aresetn) n_b <= n_aw && n_b <= n_w)
    else fail($sformatf("%m A_NO_DUP_B: %0d B responses for %0d AW / %0d W", $sampled(n_b), $sampled(n_aw), $sampled(n_w)));
  // How: the R count never exceeds the AR count.
  A_NO_DUP_R: assert property (disable iff (!aresetn) n_r <= n_ar)
    else fail($sformatf("%m A_NO_DUP_R: %0d R responses for %0d AR", $sampled(n_r), $sampled(n_ar)));

  // Intent: bounded liveness with the timeout enabled - an accepted request gets its response
  // VALID within the bound the timeout guarantees (two APB legs of at most TO_CYCLES + 1
  // not-ready cycles each, plus fixed overhead; never below LIVE_MAX) | Spec: §7.4 (every
  // transfer completes or times out), §9.3, §2 | Failure: hang although the timeout is armed |
  // Cover: C_LONG_SERVICE
  // How: counts consecutive edges with a request outstanding and no response VALID while the
  // observed CTRL.TO_EN shadow is 1; must stay below live_lim.
  A_RESP_LIVENESS: assert property (disable iff (!aresetn || !to_en_sh) stall_cnt < live_lim)
    else fail($sformatf("%m A_RESP_LIVENESS: %0d cycles with %0d write(s) / %0d read(s) outstanding and no response (TO_EN=1, TO_CYCLES=%0d)",
                $sampled(stall_cnt), $sampled(wr_out), $sampled(rd_out), $sampled(to_sh)));
  // Intent: the same bound with the timeout disabled, where only the environment bounds the
  // wait (ENV_LIVE, see the parameter) | Spec: §9.3 (TO_EN = 0 waits indefinitely), §2 |
  // Failure: hang although the APB responder answered within its bound | Cover: C_LONG_SERVICE
  // How: as A_RESP_LIVENESS, while the TO_EN shadow is 0; compiled only with ENV_LIVE = 1.
  if (ENV_LIVE) begin : g_live_to_off
    A_RESP_LIVENESS_TO_OFF: assert property (disable iff (!aresetn || to_en_sh) stall_cnt < LIVE_MAX)
      else fail($sformatf("%m A_RESP_LIVENESS_TO_OFF: %0d cycles with %0d write(s) / %0d read(s) outstanding and no response (TO_EN=0, environment bound %0d)",
                  $sampled(stall_cnt), $sampled(wr_out), $sampled(rd_out), LIVE_MAX));
  end
`ifdef BR_SVA_FORMAL
  // Formal form of the liveness rules, independent of any cycle bound: with a slave that
  // eventually answers every ACCESS (fairness assumption), every accepted request is
  // eventually answered, whatever TO_EN is.
  M_PREADY_FAIR:     assume property (disable iff (!aresetn) psel && penable |-> s_eventually pready);
  A_RESP_EVENTUALLY: assert property (disable iff (!aresetn) (wr_out != 0 || rd_out != 0) |-> s_eventually (bvalid || rvalid));
`endif

  // Intent: AXI4-Lite has no exclusive access, so EXOKAY is never returned | Spec: §8.1,
  // AXI B1.1 | Failure: EXOKAY returned on B or R |
  // Cover: C_B_HS, C_R_HS
  // How: BRESP is never 2'b01 while BVALID is high.
  A_NO_EXOKAY_B: assert property (disable iff (!aresetn) bvalid |-> bresp != 2'b01)
    else fail($sformatf("%m A_NO_EXOKAY_B: BRESP=%0d (EXOKAY) with bvalid=%0b", $sampled(bresp), $sampled(bvalid)));
  // How: RRESP is never 2'b01 while RVALID is high.
  A_NO_EXOKAY_R: assert property (disable iff (!aresetn) rvalid |-> rresp != 2'b01)
    else fail($sformatf("%m A_NO_EXOKAY_R: RRESP=%0d (EXOKAY) with rvalid=%0b rdata=%h", $sampled(rresp), $sampled(rvalid), $sampled(rdata)));

  // Intent: single outstanding transaction - one response at a time, no APB activity while
  // a response is pending, no new request READY while busy | Spec: §2, §7.3, §11 |
  // Failure: BVALID and RVALID together, or APB activity while a response is pending |
  // Cover: C_B_HS, C_R_HS, C_AW_STALL, C_AR_STALL
  // How: BVALID and RVALID never sampled high together.
  A_ONE_RESP: assert property (disable iff (!aresetn) !(bvalid && rvalid))
    else fail($sformatf("%m A_ONE_RESP: BVALID and RVALID together (bresp=%0d rresp=%0d, %0d write(s) / %0d read(s) outstanding)",
                $sampled(bresp), $sampled(rresp), $sampled(wr_out), $sampled(rd_out)));
  // How: PSEL low whenever a response VALID is high.
  A_RESP_NO_APB: assert property (disable iff (!aresetn) (bvalid || rvalid) |-> !psel)
    else fail($sformatf("%m A_RESP_NO_APB: PSEL=1 (paddr=%h) during an AXI response", $sampled(paddr)));
  // How: any request READY implies no PSEL and no response VALID.
  A_READY_IDLE: assert property (disable iff (!aresetn) (awready || wready || arready) |-> !psel && !bvalid && !rvalid)
    else fail($sformatf("%m A_READY_IDLE: request READY (aw=%0b w=%0b ar=%0b) while busy (psel=%0b bvalid=%0b rvalid=%0b)",
                $sampled(awready), $sampled(wready), $sampled(arready), $sampled(psel), $sampled(bvalid), $sampled(rvalid)));

  // Intent: single outstanding request - no request handshake while an accepted request is
  // unanswered (REQ-ORD-03) | Spec: §2 "Requests are accepted only when the bridge is idle",
  // §11 "new request accepted only after the previous response is accepted" |
  // Failure: BUG-003 (write side: AW/W accepted while a read is captured) |
  // Cover: C_WR_WAITS_FOR_RD, C_RD_WAITS_FOR_WR, C_ACCEPT_AFTER_RESP
  // How: an AW (W) handshake needs no outstanding read, no unanswered write and no earlier
  // AW (W) of the same write still unanswered; an AR handshake needs nothing outstanding and
  // no half-captured write.
  A_ACCEPT_IDLE: assert property (disable iff (!aresetn)
      ((aw_hs || w_hs) |-> rd_out == 0 && wr_out == 0 && !(aw_hs && aw_have) && !(w_hs && w_have)) and
      (ar_hs |-> rd_out == 0 && wr_out == 0 && !aw_have && !w_have))
    else fail($sformatf("%m A_ACCEPT_IDLE: handshake aw=%0b w=%0b ar=%0b while busy (reads outstanding=%0d, writes outstanding=%0d, aw_have=%0b w_have=%0b)",
                $sampled(aw_hs), $sampled(w_hs), $sampled(ar_hs), $sampled(rd_out), $sampled(wr_out), $sampled(aw_have), $sampled(w_have)));

  // Intent: write-first arbitration - no AR handshake while a write is pending on AW or W |
  // Spec: §7.3, §7.4, §8.2 | Failure: BUG-003 | Cover: C_AR_HS, C_RACE, C_AR_WAITS_FOR_WRITE
  // How: an AR handshake edge samples AWVALID and WVALID low.
  A_WRITE_FIRST: assert property (disable iff (!aresetn) ar_hs |-> !awvalid && !wvalid)
    else fail($sformatf("%m A_WRITE_FIRST: AR handshake while a write is pending (awvalid=%0b wvalid=%0b araddr=%h)",
                $sampled(awvalid), $sampled(wvalid), $sampled(araddr)));

  // Intent: READY pre-assertion in IDLE - the bridge waits for a request with AWREADY and
  // WREADY already high, independent of AWVALID/WVALID, and ARREADY high unless a write is
  // presented in the same cycle (write-first) (REQ-AXI-07) | Spec: Fig. 2a ("AWREADY/WREADY
  // are pre-asserted before the master drives VALID"), Fig. 3a ("ARREADY is pre-asserted and
  // blocked while a write is pending"), §7.3 IDLE, §7.4 IDLE row, §8.2 | Failure: READY
  // that waits for VALID (an extra cycle per request, breaks the §10 4-cycle throughput),
  // READY missing after reset release, ARREADY high with a write presented (BUG-003) |
  // Cover: C_IDLE_READY_NOVALID, C_IDLE_READY_WR, C_IDLE_READY_RD
  // How: on every pin-observed IDLE edge (RST_SYNC edges after release, nothing accepted or
  // half-captured, no response VALID, no PSEL): AWREADY = WREADY = 1 and
  // ARREADY = !(AWVALID || WVALID).
  A_READY_PREASSERT: assert property (disable iff (!aresetn)
      idle_pins |-> awready && wready && (arready == !(awvalid || wvalid)))
    else fail($sformatf("%m A_READY_PREASSERT: IDLE with awready=%0b wready=%0b arready=%0b (awvalid=%0b wvalid=%0b arvalid=%0b), expected 1/1/%0b",
                $sampled(awready), $sampled(wready), $sampled(arready), $sampled(awvalid), $sampled(wvalid), $sampled(arvalid),
                !($sampled(awvalid) || $sampled(wvalid))));

  // Intent: partial write acceptance - after only AW (only W) of a write is captured, the
  // other write channel keeps its READY high, the captured channel's READY is low and AR is
  // held off until the write completes (REQ-AXI-08) | Spec: §7.3 IDLE ("latches AW and W
  // independently ... deasserting that channel's READY as each is accepted"), §7.4 IDLE rows
  // ("deassert AWREADY; keep WREADY asserted" and the converse), §8.2 | Failure: the second
  // half of a staggered write never accepted, a channel accepted twice, a read slipped in
  // between AW and W | Cover: C_AW_ONLY_HELD, C_W_ONLY_HELD
  // How: while aw_have && !w_have (w_have && !aw_have) with nothing outstanding: WREADY
  // (AWREADY) = 1, AWREADY (WREADY) = 0, ARREADY = 0.
  A_PARTIAL_READY: assert property (disable iff (!aresetn)
      ((aw_have && !w_have && ord_n == 0) |-> wready && !awready && !arready) and
      ((w_have && !aw_have && ord_n == 0) |-> awready && !wready && !arready))
    else fail($sformatf("%m A_PARTIAL_READY: %s captured alone, awready=%0b wready=%0b arready=%0b",
                $sampled(aw_have) ? "AW" : "W", $sampled(awready), $sampled(wready), $sampled(arready)));

  // Intent: acceptance liveness - a presented request is accepted within a bound: at most one
  // transaction ahead of it plus the write-first hold-off (REQ-AXI-07) | Spec: §7.3, §7.4,
  // §8.2, §11 ("READY asserted only when able to accept", "new request accepted only after the
  // previous response is accepted") | Failure: a channel starved or deadlocked in IDLE |
  // Cover: C_AW_STALL, C_W_STALL, C_AR_STALL, C_AR_WAITS_FOR_WRITE
  // How: consecutive edges with VALID high and READY low, per channel, stay below
  // 2 x live_lim + 64 (one transaction in service, one write-first winner, margin).
  // Gated like A_RESP_LIVENESS: checked while TO_EN = 1 (spec bound), and while TO_EN = 0 only
  // when ENV_LIVE states that the environment bounds the APB wait.
  A_REQ_ACCEPT_LIVENESS: assert property (disable iff (!aresetn || (!to_en_sh && !ENV_LIVE))
      aw_wait < 2 * live_lim + 64 && w_wait < 2 * live_lim + 64 && ar_wait < 2 * live_lim + 64)
    else fail($sformatf("%m A_REQ_ACCEPT_LIVENESS: request VALID not accepted (AW waited %0d, W %0d, AR %0d edges; bound %0d)",
                $sampled(aw_wait), $sampled(w_wait), $sampled(ar_wait), 2 * $sampled(live_lim) + 64));

  // Intent: APB transfers per transaction - a read or full-strobe write is one APB transfer, a
  // partial write at most two (read leg, write leg), a register access none, and no leg is
  // issued after a leg of the same transaction ended in PSLVERR or a timeout abort (no RMW
  // write-back after an errored read leg) (REQ-WR-02, REQ-ERR-01, REQ-ERR-03) | Spec: §5.1,
  // §7.3, §7.4 (APB_RD_ACCESS: PSLVERR or timeout in the read phase -> RETURN_RESP), §9.1 |
  // Failure: duplicate or extra APB transfer (a side-effecting peripheral is accessed twice),
  // write-back of merged data after a failed read | Cover: C_RMW, C_RMW_RD_ERR, C_SETUP
  // How: at each SETUP edge of the single outstanding transaction, the SETUPs already issued
  // for it are fewer than its allowed count, and no earlier leg of it failed.
  A_APB_XFER_COUNT: assert property (disable iff (!aresetn)
      psel && !penable && ord_n == 1 |->
        !cur_csr && !leg_err && n_setup < ((cur_wr && !(&s_cap)) ? 2 : 1))
    else fail($sformatf("%m A_APB_XFER_COUNT: APB SETUP #%0d (paddr=%h pwrite=%0b) for a %s at %h (wstrb=%b, earlier leg failed=%0b)",
                $sampled(n_setup) + 1, $sampled(paddr), $sampled(pwrite), $sampled(cur_csr) ? "register access" : $sampled(cur_wr) ? "write" : "read",
                $sampled(cur_addr), $sampled(s_cap), $sampled(leg_err)));

  // Intent: no APB transfer without an accepted AXI request - every SETUP and ACCESS cycle
  // belongs to the single accepted, unanswered transaction (control-block accesses, DECERR
  // accesses and idle cycles produce no APB activity) (REQ-AXI-03, REQ-ADDR-01) | Spec: §2
  // (single outstanding), §7.3 (APB phases entered only from CAPTURE_AXI), §9.1 | Failure:
  // spurious APB transfer while idle, an extra transfer after the response, a transfer
  // during a register access | Cover: C_SETUP, C_APB_NEEDS_REQ
  // How: PSEL sampled high implies exactly one pin-observed accepted, unanswered request
  // (ord_n == 1; the acceptance-order tracker above, rebuilt from the AXI handshakes).
  A_APB_NEEDS_REQ: assert property (disable iff (!aresetn) psel |-> ord_n == 1)
    else fail($sformatf("%m A_APB_NEEDS_REQ: PSEL=1 (paddr=%h pwrite=%0b penable=%0b) with %0d accepted unanswered request(s)",
                $sampled(paddr), $sampled(pwrite), $sampled(penable), $sampled(ord_n)));

  // Latency anchors (REQ-PERF-01/02, MAS §10, §7.4): the acceptance edge of a request (the
  // later of AW/W for a write, AR for a read) with its decoded address, and the completing
  // ACCESS of the last APB leg of the current transaction (a read or full write has one leg;
  // a partial write ends after its write leg, or after its read leg if that leg failed).
  wire        acc_now    = wr_acc_now || ar_hs;
  wire [31:0] acc_addr   = wr_acc_now ? (aw_hs ? awaddr : aw_cap) : araddr;
  wire        acc_win    = acc_addr[31:12] != '0;
  wire        final_done = apb_done && ord_n == 1 && (pslverr || !(cur_wr && !(&s_cap)) || n_setup >= 2);

  // Intent: exact start-of-service latency - an APB-window request accepted while the bridge
  // is enabled reaches APB SETUP two edges after acceptance (CAPTURE_AXI, then APB_SETUP) |
  // Spec: §10 ("4 cycles: CAPTURE_AXI, APB_SETUP, APB_ACCESS, RETURN_RESP"), §7.4 | Failure:
  // extra cycle before APB (throughput loss), SETUP too early (payload not yet captured) |
  // Cover: C_SETUP_LATENCY
  // How: on the acceptance edge of a window address with the ENABLE shadow 1 and nothing
  // else outstanding, PSEL = 1 and PENABLE = 0 are sampled exactly two edges later.
  A_SETUP_LATENCY: assert property (disable iff (!aresetn)
      acc_now && acc_win && en_sh && ord_n == 0 |-> ##2 (psel && !penable))
    else fail($sformatf("%m A_SETUP_LATENCY: request at %h accepted while enabled; expected APB SETUP 2 edges later, got psel=%0b penable=%0b",
                $past(acc_addr, 2), $sampled(psel), $sampled(penable)));

  // Intent: exact DECERR latency - a window request accepted while disabled is answered in
  // the cycle after CAPTURE_AXI, with no APB phase (REQ-PERF-02) | Spec: §7.4 (CAPTURE_AXI ->
  // RETURN_RESP on decode error), §8.1, §9.3 | Failure: late or missing DECERR response |
  // Cover: C_DECERR_LATENCY
  // How: on the acceptance edge of a window address with the ENABLE shadow 0, BVALID or
  // RVALID is sampled high exactly two edges later (A_RESP_MAP checks the code is DECERR).
  A_DECERR_LATENCY: assert property (disable iff (!aresetn)
      acc_now && acc_win && !en_sh && ord_n == 0 |-> ##2 (bvalid || rvalid))
    else fail($sformatf("%m A_DECERR_LATENCY: disabled-window request at %h; expected the response 2 edges after acceptance, got bvalid=%0b rvalid=%0b",
                $past(acc_addr, 2), $sampled(bvalid), $sampled(rvalid)));

  // Intent: exact end-of-service latency - the response VALID follows the last APB leg on the
  // next edge (RETURN_RESP), whether the leg completed with PREADY or was abandoned by the
  // timeout; B/R back-pressure delays only the handshake, never VALID (REQ-PERF-01, REQ-TO-01) |
  // Spec: §10, §7.4 (APB_ACCESS / APB_WR_ACCESS -> RETURN_RESP) | Failure: response a cycle
  // late or early, a response before the RMW write leg | Cover: C_FINAL_LEG, C_TIMEOUT_ABORT
  // How: after the completing ACCESS of the transaction's last leg, BVALID or RVALID is
  // sampled high on the next edge; on the edge that observes a timeout abort (was_wait and
  // ACCESS gone) the response VALID is already high.
  A_RESP_LATENCY: assert property (disable iff (!aresetn)
      (final_done |=> (bvalid || rvalid)) and (abort_now && ord_n == 1 |-> (bvalid || rvalid)))
    else fail($sformatf("%m A_RESP_LATENCY: no response VALID on the edge after the last APB leg of the %s at %h (bvalid=%0b rvalid=%0b, legs=%0d, abort=%0b)",
                $sampled(cur_wr) ? "write" : "read", $sampled(cur_addr), $sampled(bvalid), $sampled(rvalid), $sampled(n_setup), $sampled(abort_now)));

  // Intent: no X/Z on control outputs or on VALID-qualified payload (4-state simulators; the
  // same rules run as procedural checks on Icarus in TS-11, tests/x4/br_x4_tb.sv) |
  // Spec: §11 | Failure: X or Z on a control output, or on payload qualified by its VALID |
  // Cover: C_B_HS, C_R_HS, C_SETUP
  // How: no X/Z on the control outputs, every edge out of reset.
  A_KNOWN: assert property (disable iff (!aresetn)
      !$isunknown({awready, wready, arready, bvalid, rvalid, psel, penable}))
    else fail($sformatf("%m A_KNOWN: X/Z on a control output (awready=%b wready=%b arready=%b bvalid=%b rvalid=%b psel=%b penable=%b)",
                $sampled(awready), $sampled(wready), $sampled(arready), $sampled(bvalid), $sampled(rvalid), $sampled(psel), $sampled(penable)));
  // How: no X/Z on BRESP, RRESP/RDATA, PADDR/PWRITE/PWDATA while their qualifier is high.
  A_KNOWN_PAYLOAD: assert property (disable iff (!aresetn)
      (!bvalid || !$isunknown(bresp)) && (!rvalid || !$isunknown({rresp, rdata})) &&
      (!psel || !$isunknown({paddr, pwrite, penable})) && (!(psel && pwrite) || !$isunknown(pwdata)))
    else fail($sformatf("%m A_KNOWN_PAYLOAD: X/Z on a VALID-qualified payload (bvalid=%b bresp=%b rvalid=%b rresp=%b rdata=%h psel=%b paddr=%h pwrite=%b pwdata=%h)",
                $sampled(bvalid), $sampled(bresp), $sampled(rvalid), $sampled(rresp), $sampled(rdata), $sampled(psel), $sampled(paddr), $sampled(pwrite), $sampled(pwdata)));

  // =====================================================================================
  // Testbench-side rules (AXI master, APB slave): a failing DUT check is never caused by
  // an illegal driver.
  // =====================================================================================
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
  // Intent: the AXI master driver presents known payload with every VALID, and known VALID /
  // READY controls (4-state simulators; under 2-state Verilator X cannot occur) | Spec: AXI
  // A3.1 (payload valid while VALID is high) | Failure: testbench driver bug that would make a
  // DUT check depend on X | Cover: C_AW_HS, C_W_HS, C_AR_HS
  // How: AWADDR (WDATA/WSTRB, ARADDR) not X/Z while AWVALID (WVALID, ARVALID) is high; the
  // VALIDs, BREADY and RREADY not X/Z, every edge out of reset.
  M_AXI_KNOWN: assert property (disable iff (!aresetn)
      !$isunknown({awvalid, wvalid, arvalid, bready, rready}) &&
      (!awvalid || !$isunknown(awaddr)) && (!wvalid || !$isunknown({wdata, wstrb})) && (!arvalid || !$isunknown(araddr)))
    else fail($sformatf("%m M_AXI_KNOWN: X/Z from the AXI master (awvalid=%b awaddr=%h wvalid=%b wdata=%h wstrb=%b arvalid=%b araddr=%h bready=%b rready=%b)",
                $sampled(awvalid), $sampled(awaddr), $sampled(wvalid), $sampled(wdata), $sampled(wstrb), $sampled(arvalid), $sampled(araddr),
                $sampled(bready), $sampled(rready)));
  // Intent: the driver drives no VALID while reset is asserted | Spec: AXI A3.1.2 |
  // Failure: testbench driver bug | Cover: C_RST_HELD
  // How: every edge with ARESETn low samples AWVALID, WVALID and ARVALID low.
  M_NO_VALID_IN_RESET: assert property (@(posedge clk) !aresetn |-> !awvalid && !wvalid && !arvalid)
    else fail($sformatf("%m M_NO_VALID_IN_RESET: driver VALID high during reset (aw=%0b w=%0b ar=%0b)",
                $sampled(awvalid), $sampled(wvalid), $sampled(arvalid)));
  // Intent: single clock and reset domain: PRESETn follows ARESETn identically (MAS §4.1:
  // "PRESETn follows ARESETn identically"). The MAS port table lists PCLK / PRESETn as bridge
  // outputs while the RTL takes them as inputs of the APB interface (AMB-13), so the equality
  // is checked on the pins whatever drives them | Spec: §4.1, §4.3 | Failure: APB side reset
  // out of step with the AXI side (APB peripherals reset at a different time) | Cover: C_RESET_IN_APB
  // How: at every rising edge, and at every change of either reset, PRESETn equals ARESETn.
  A_APB_RESET_EQ: assert property (@(posedge clk) presetn == aresetn)
    else fail($sformatf("%m A_APB_RESET_EQ: PRESETn=%b differs from ARESETn=%b", $sampled(presetn), $sampled(aresetn)));
  always @(presetn or aresetn) #0
    if (presetn !== aresetn) fail($sformatf("%m A_APB_RESET_EQ: PRESETn=%b differs from ARESETn=%b between edges", presetn, aresetn));

  // Intent: the APB responder (testbench counterparty) drives known PREADY in every ACCESS
  // cycle, and known PRDATA / PSLVERR in the completing cycle | Spec: APB IHI0024 §3.1, §3.4
  // (PRDATA, PSLVERR valid only in the last cycle of the transfer) | Failure: testbench
  // responder bug that would make a DUT check depend on X | Cover: C_ACCESS, C_ACCESS_DONE
  // How: in ACCESS, PREADY is not X/Z; when PREADY is 1, PSLVERR and (on a read) PRDATA are not X/Z.
  // (Fires on a 4-state simulator; under 2-state Verilator X cannot occur.)
  M_APB_KNOWN: assert property (disable iff (!aresetn)
      psel && penable |-> !$isunknown(pready) && (!pready || (!$isunknown(pslverr) && (pwrite || !$isunknown(prdata)))))
    else fail($sformatf("%m M_APB_KNOWN: X/Z from the APB responder in ACCESS (pready=%b pslverr=%b prdata=%h pwrite=%b)",
                $sampled(pready), $sampled(pslverr), $sampled(prdata), $sampled(pwrite)));

  // =====================================================================================
  // Covers: every assertion antecedent and the corners named in testplan §7
  // =====================================================================================
  // handshakes and stalls
  C_AW_HS:        cover property (disable iff (!aresetn) aw_hs) hit("C_AW_HS");
  C_W_HS:         cover property (disable iff (!aresetn) w_hs) hit("C_W_HS");
  C_AR_HS:        cover property (disable iff (!aresetn) ar_hs) hit("C_AR_HS");
  C_B_HS:         cover property (disable iff (!aresetn) b_hs) hit("C_B_HS");
  C_R_HS:         cover property (disable iff (!aresetn) r_hs) hit("C_R_HS");
  C_AW_STALL:     cover property (disable iff (!aresetn) awvalid && !awready ##1 awvalid) hit("C_AW_STALL");
  C_W_STALL:      cover property (disable iff (!aresetn) wvalid && !wready ##1 wvalid) hit("C_W_STALL");
  C_AR_STALL:     cover property (disable iff (!aresetn) arvalid && !arready ##1 arvalid) hit("C_AR_STALL");
  C_AR_WAITS_FOR_WRITE: cover property (disable iff (!aresetn) arvalid && !arready && (awvalid || wvalid)) hit("C_AR_WAITS_FOR_WRITE");
  C_B_BACKPRESS:  cover property (disable iff (!aresetn) bvalid && !bready ##1 bvalid && !bready) hit("C_B_BACKPRESS");
  C_R_BACKPRESS:  cover property (disable iff (!aresetn) rvalid && !rready ##1 rvalid && !rready) hit("C_R_BACKPRESS");
  C_B_DEP:        cover property (disable iff (!aresetn) $rose(bvalid) && wr_out == 1) hit("C_B_DEP");
  C_R_DEP:        cover property (disable iff (!aresetn) $rose(rvalid) && rd_out == 1) hit("C_R_DEP");
  // APB phases
  C_SETUP:        cover property (disable iff (!aresetn) psel && !penable) hit("C_SETUP");
  C_ACCESS:       cover property (disable iff (!aresetn) $rose(penable)) hit("C_ACCESS");
  C_ACCESS_DONE:  cover property (disable iff (!aresetn) psel && penable && pready) hit("C_ACCESS_DONE");
  C_WAIT_STATE:   cover property (disable iff (!aresetn) psel && penable && !pready) hit("C_WAIT_STATE");
  C_LONG_WAIT:    cover property (disable iff (!aresetn) (psel && penable && !pready)[*8]) hit("C_LONG_WAIT");
  C_TIMEOUT_ABORT:cover property (disable iff (!aresetn) abort_now) hit("C_TIMEOUT_ABORT");
  // exact antecedent of A_ABORT_DEADLINE: the (TO_CYCLES + 1)-th not-ready ACCESS cycle, TO_EN = 1
  C_ABORT_DEADLINE: cover property (disable iff (!aresetn) psel && penable && !pready && to_en_sh && wcnt == to_sh) hit("C_ABORT_DEADLINE");
  C_PSLVERR:      cover property (disable iff (!aresetn) psel && penable && pready && pslverr) hit("C_PSLVERR");
  C_RMW:          cover property (disable iff (!aresetn) psel && penable && pready && !pwrite ##1 psel && !penable && pwrite) hit("C_RMW");
  C_LONG_SERVICE: cover property (disable iff (!aresetn) stall_cnt == 200) hit("C_LONG_SERVICE");
  // ordering and addressing
  C_RACE:         cover property (disable iff (!aresetn) awvalid && wvalid && arvalid) hit("C_RACE");
  C_AW_BEFORE_W:  cover property (disable iff (!aresetn) aw_hs && !wvalid) hit("C_AW_BEFORE_W");
  C_W_BEFORE_AW:  cover property (disable iff (!aresetn) w_hs && !awvalid) hit("C_W_BEFORE_AW");
  C_DECERR:       cover property (disable iff (!aresetn) (bvalid && bresp == 2'b11) || (rvalid && rresp == 2'b11)) hit("C_DECERR");
  C_UNALIGNED:    cover property (disable iff (!aresetn) (awvalid && awaddr[LSB-1:0] != 0) || (arvalid && araddr[LSB-1:0] != 0)) hit("C_UNALIGNED");   // any offset inside the data word, at either width
  C_TO_EN_SHADOW: cover property (disable iff (!aresetn) to_en_sh && psel && !penable) hit("C_TO_EN_SHADOW");
  // response order (A_RESP_ORDER antecedents)
  C_ORDER_WR_THEN_RD: cover property (disable iff (!aresetn) b_hs ##[1:20] ar_hs) hit("C_ORDER_WR_THEN_RD");
  C_ORDER_RD_THEN_WR: cover property (disable iff (!aresetn) r_hs ##[1:20] wr_acc_now) hit("C_ORDER_RD_THEN_WR");
  C_ORDER_SAME_EDGE:  cover property (disable iff (!aresetn) awvalid && wvalid && arvalid ##[1:40] b_hs ##[1:40] r_hs) hit("C_ORDER_SAME_EDGE");
  // data path and response mapping (A_PADDR_MAP .. A_RESP_MAP antecedents)
  C_SETUP_RD:     cover property (disable iff (!aresetn) psel && !penable && ord_n == 1 && !cur_wr) hit("C_SETUP_RD");
  C_SETUP_WR:     cover property (disable iff (!aresetn) psel && !penable && ord_n == 1 && cur_wr && pwrite) hit("C_SETUP_WR");
  C_R_APB_OK:     cover property (disable iff (!aresetn) rvalid && rresp == 2'b00 && ord_n == 1 && !cur_csr) hit("C_R_APB_OK");
  C_RESP_CSR:     cover property (disable iff (!aresetn) (bvalid || rvalid) && ord_n == 1 && cur_csr) hit("C_RESP_CSR");
  C_RESP_DEC:     cover property (disable iff (!aresetn) (bvalid || rvalid) && ord_n == 1 && !cur_csr && resp_now == 2'b11) hit("C_RESP_DEC");
  C_RESP_APB_OK:  cover property (disable iff (!aresetn) (bvalid || rvalid) && ord_n == 1 && apb_seen && resp_now == 2'b00) hit("C_RESP_APB_OK");
  C_RESP_APB_ERR: cover property (disable iff (!aresetn) (bvalid || rvalid) && ord_n == 1 && apb_seen && resp_now == 2'b10) hit("C_RESP_APB_ERR");
  // single outstanding (A_ACCEPT_IDLE antecedents)
  C_WR_WAITS_FOR_RD:   cover property (disable iff (!aresetn) awvalid && rd_out != 0) hit("C_WR_WAITS_FOR_RD");
  C_RD_WAITS_FOR_WR:   cover property (disable iff (!aresetn) arvalid && (wr_out != 0 || aw_have || w_have)) hit("C_RD_WAITS_FOR_WR");
  C_ACCEPT_AFTER_RESP: cover property (disable iff (!aresetn) (b_hs || r_hs) ##[1:4] (aw_hs || w_hs || ar_hs)) hit("C_ACCEPT_AFTER_RESP");
  // READY pre-assertion and partial acceptance (A_READY_PREASSERT, A_PARTIAL_READY antecedents)
  C_IDLE_READY_NOVALID: cover property (disable iff (!aresetn) idle_pins && !awvalid && !wvalid && !arvalid) hit("C_IDLE_READY_NOVALID");
  C_IDLE_READY_WR:      cover property (disable iff (!aresetn) idle_pins && (awvalid || wvalid)) hit("C_IDLE_READY_WR");
  C_IDLE_READY_RD:      cover property (disable iff (!aresetn) idle_pins && arvalid && !awvalid && !wvalid) hit("C_IDLE_READY_RD");
  C_AW_ONLY_HELD:       cover property (disable iff (!aresetn) aw_have && !w_have && ord_n == 0) hit("C_AW_ONLY_HELD");
  C_W_ONLY_HELD:        cover property (disable iff (!aresetn) w_have && !aw_have && ord_n == 0) hit("C_W_ONLY_HELD");
  // A_APB_XFER_COUNT: a partial write whose read leg failed is answered without a write leg
  C_RMW_RD_ERR:         cover property (disable iff (!aresetn) ord_n == 1 && cur_wr && !(&s_cap) && leg_err && bvalid) hit("C_RMW_RD_ERR");
  // A_APB_NEEDS_REQ, A_SETUP_LATENCY, A_DECERR_LATENCY, A_RESP_LATENCY antecedents
  C_APB_NEEDS_REQ:      cover property (disable iff (!aresetn) psel && !penable && ord_n == 1) hit("C_APB_NEEDS_REQ");
  C_SETUP_LATENCY:      cover property (disable iff (!aresetn) acc_now && acc_win && en_sh && ord_n == 0) hit("C_SETUP_LATENCY");
  C_DECERR_LATENCY:     cover property (disable iff (!aresetn) acc_now && acc_win && !en_sh && ord_n == 0) hit("C_DECERR_LATENCY");
  C_FINAL_LEG:          cover property (disable iff (!aresetn) final_done) hit("C_FINAL_LEG");
  // reset
  C_RST_HELD:     cover property (!aresetn ##1 !aresetn) hit("C_RST_HELD");
  C_RESET_IN_APB: cover property (psel ##1 !aresetn) hit("C_RESET_IN_APB");
  C_RESET_IN_RESP:cover property ((bvalid || rvalid) ##1 !aresetn) hit("C_RESET_IN_RESP");
  initial begin
    cov_hits["C_AW_HS"] = 0;
    cov_hits["C_W_HS"] = 0;
    cov_hits["C_AR_HS"] = 0;
    cov_hits["C_B_HS"] = 0;
    cov_hits["C_R_HS"] = 0;
    cov_hits["C_AW_STALL"] = 0;
    cov_hits["C_W_STALL"] = 0;
    cov_hits["C_AR_STALL"] = 0;
    cov_hits["C_AR_WAITS_FOR_WRITE"] = 0;
    cov_hits["C_B_BACKPRESS"] = 0;
    cov_hits["C_R_BACKPRESS"] = 0;
    cov_hits["C_B_DEP"] = 0;
    cov_hits["C_R_DEP"] = 0;
    cov_hits["C_SETUP"] = 0;
    cov_hits["C_ACCESS"] = 0;
    cov_hits["C_ACCESS_DONE"] = 0;
    cov_hits["C_WAIT_STATE"] = 0;
    cov_hits["C_LONG_WAIT"] = 0;
    cov_hits["C_TIMEOUT_ABORT"] = 0;
    cov_hits["C_PSLVERR"] = 0;
    cov_hits["C_RMW"] = 0;
    cov_hits["C_LONG_SERVICE"] = 0;
    cov_hits["C_RACE"] = 0;
    cov_hits["C_AW_BEFORE_W"] = 0;
    cov_hits["C_W_BEFORE_AW"] = 0;
    cov_hits["C_DECERR"] = 0;
    cov_hits["C_UNALIGNED"] = 0;
    cov_hits["C_TO_EN_SHADOW"] = 0;
    cov_hits["C_ORDER_WR_THEN_RD"] = 0;
    cov_hits["C_ORDER_RD_THEN_WR"] = 0;
    cov_hits["C_ORDER_SAME_EDGE"] = 0;
    cov_hits["C_SETUP_RD"] = 0;
    cov_hits["C_SETUP_WR"] = 0;
    cov_hits["C_R_APB_OK"] = 0;
    cov_hits["C_RESP_CSR"] = 0;
    cov_hits["C_RESP_DEC"] = 0;
    cov_hits["C_RESP_APB_OK"] = 0;
    cov_hits["C_RESP_APB_ERR"] = 0;
    cov_hits["C_WR_WAITS_FOR_RD"] = 0;
    cov_hits["C_RD_WAITS_FOR_WR"] = 0;
    cov_hits["C_ACCEPT_AFTER_RESP"] = 0;
    cov_hits["C_IDLE_READY_NOVALID"] = 0;
    cov_hits["C_IDLE_READY_WR"] = 0;
    cov_hits["C_IDLE_READY_RD"] = 0;
    cov_hits["C_AW_ONLY_HELD"] = 0;
    cov_hits["C_W_ONLY_HELD"] = 0;
    cov_hits["C_RMW_RD_ERR"] = 0;
    cov_hits["C_APB_NEEDS_REQ"] = 0;
    cov_hits["C_SETUP_LATENCY"] = 0;
    cov_hits["C_DECERR_LATENCY"] = 0;
    cov_hits["C_FINAL_LEG"] = 0;
    cov_hits["C_RST_HELD"] = 0;
    cov_hits["C_RESET_IN_APB"] = 0;
    cov_hits["C_RESET_IN_RESP"] = 0;
  end
  final foreach (cov_hits[k]) $display("SVA-COVER %s hits=%0d", k, cov_hits[k]);
endmodule
