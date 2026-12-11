// wrr_wb_sva.sv - white-box assertions bound into weighted_round_robin
// Uses the debug-visible state listed in MAS §14.1 and §18.3 (pointer_r, prio_reg[N],
// credit_r[N]). Bound with `bind weighted_round_robin` at the end of the file, so the RTL
// is unmodified.
//
// Reset style: as in wrr_if_sva.sv, no `disable iff (rst)`. Next-state properties take the
// sampled !rst in their antecedent. The update they check happens at that same edge, so a
// reset in the following cycle cannot affect it, and those cycles stay checked. Reset
// values are checked by WB_RST_*. WB_SYNC_RST checks the synchronous-reset contract
// itself (MAS §5, §10.2) while rst is high or pulsing.
//
// WB_ELIGIBLE and WB_FIRST_ELIGIBLE_RST also cover reset cycles after the first reset edge
// (init_done): a grant shown while rst is high must still go to a requestor with credit, the
// first eligible one from the pointer. They do not require a grant during reset, which the
// MAS leaves open.
//
// Each assertion has an antecedent cover (WC_*). The per-requestor ones are inside g_req,
// so coverage is reported per index. Failure messages carry %m and sampled values.
`timescale 1ns/1ps
module wrr_wb_sva #(parameter int N = 32, parameter int PRIORITY_W = 4, parameter int CREDIT_W = 8,
                    parameter int ID_BITS = $clog2(N)) (
  input logic                  clk,
  input logic                  rst,
  input logic [N-1:0]          req,
  input logic                  ack,
  input logic [PRIORITY_W-1:0] prio,
  input logic [ID_BITS-1:0]    prio_id,
  input logic                  prio_upt,
  input logic [N-1:0]          gnt_w,
  input logic [ID_BITS-1:0]    gnt_id,
  input logic [ID_BITS-1:0]    pointer_r,
  // Same descending ranges as the RTL declarations, so element i maps to element i.
  input logic [PRIORITY_W-1:0] prio_reg [N-1:0],
  input logic [CREDIT_W-1:0]   credit_r [N-1:0]
);
  localparam int CREDIT_MAX = 2 ** PRIORITY_W;
  localparam int PRIO_MAX   = 2 ** PRIORITY_W - 1;

  // ------------------------------------------------------------------------------------
  // Reference selection (MAS §6.3): scan from pointer_r for the first (req && credit != 0).
  // It is computed from the DUT's own state registers, so it checks the arbitration
  // function independently of how the next state is derived.
  // ------------------------------------------------------------------------------------
  logic init_done = 1'b0;   // a reset edge has been seen (see wrr_if_sva.sv)
  always @(posedge clk) if (rst === 1'b1) init_done <= 1'b1;

  logic               ref_found;
  logic [ID_BITS-1:0] ref_id;
  logic [N-1:0]       eligible;
  always_comb begin
    ref_found = 1'b0;
    ref_id    = '0;
    for (int i = 0; i < N; i++) eligible[i] = req[i] && (credit_r[i] != '0);
    for (int k = 0; k < N; k++) begin
      int unsigned idx;
      idx = (int'(pointer_r) + k) % N;
      if (!ref_found && eligible[idx]) begin
        ref_found = 1'b1;
        ref_id    = ID_BITS'(idx);
      end
    end
  end

  // WB_FIRST_ELIGIBLE
  //   Intent: the grant goes to the first eligible requestor from the pointer
  //   Spec:   MAS §6.3; REQ-RR-03, REQ-GNT-03
  //   How:    reference scan of (req && credit_r!=0) from pointer_r; !rst && ref_found -> gnt_id == ref_id
  //   Fail:   wrong winner, or no winner while one is eligible
  //   Cover:  WC_FIRST_ELIG_SCAN, WC_FIRST_ELIG_WRAP, WC_SKIPPED[i]
  WB_FIRST_ELIGIBLE: assert property (@(posedge clk) !rst && ref_found |-> gnt_w != '0 && gnt_id == ref_id)
    else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_FIRST_ELIGIBLE: exp gnt_id=%0d act gnt_w=%h gnt_id=%0d (pointer_r=%0d eligible=%h)",
                $sampled(ref_id), $sampled(gnt_w), $sampled(gnt_id), $sampled(pointer_r), $sampled(eligible)); end

  // WB_FIRST_ELIGIBLE_RST
  //   Intent: a grant shown during reset (after the first reset edge) is still the first eligible
  //   Spec:   MAS §6.3 selection rule; §5/§10.2 leave the reset-cycle output open, so a grant is not required
  //   How:    init_done && rst && gnt_w!=0 -> ref_found && gnt_id == ref_id
  //   Fail:   a reset-cycle grant to a requestor that is not the first eligible one
  //   Cover:  WC_GNT_IN_RST
  WB_FIRST_ELIGIBLE_RST: assert property (@(posedge clk) init_done && rst && gnt_w != '0 |-> ref_found && gnt_id == ref_id)
    else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_FIRST_ELIGIBLE_RST: exp gnt_id=%0d (found=%0b) act gnt_w=%h gnt_id=%0d (pointer_r=%0d eligible=%h)",
                $sampled(ref_id), $sampled(ref_found), $sampled(gnt_w), $sampled(gnt_id), $sampled(pointer_r), $sampled(eligible)); end
  WC_GNT_IN_RST: cover property (@(posedge clk) init_done && rst && gnt_w != '0) wrr_sva_pkg::sva_hit("WC_GNT_IN_RST");

  // WB_NO_GRANT_IDLE
  //   Intent: a grant-free cycle happens only when nobody is eligible
  //   Spec:   MAS §6.3, §8 REPLENISH; REQ-RR-02
  //   How:    !rst && gnt_w==0 -> eligible==0
  //   Fail:   refill while a requestor is eligible
  //   Cover:  WC_NO_ELIG_REQ, WC_REFILL_IDLE
  WB_NO_GRANT_IDLE: assert property (@(posedge clk) !rst && gnt_w == '0 |-> eligible == '0)
    else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_NO_GRANT_IDLE: no grant while eligible=%h (pointer_r=%0d)",
                $sampled(eligible), $sampled(pointer_r)); end

  // WB_PTR_RANGE (MAS §16.1 pointer_r < N). It is generated only when N is not a power of
  // two. Otherwise pointer_r is exactly ID_BITS wide, so the property could not fail and a
  // boundary cover takes its place. Waiver (testplan §3.2): every legal N is a power of two
  // (MAS §15), so this assertion is compiled out in every regression configuration; the wrap
  // it guards is checked by WB_PTR_ADVANCE ((gnt_id + 1) mod N, including N-1 -> 0) and
  // CHK-PARAM rejects the parameter sets where pointer_r could exceed N-1 (TS-11 neg_id4).
  if (N != (1 << ID_BITS)) begin : g_ptr_range
    // WB_PTR_RANGE
    //   Intent: pointer stays below N
    //   Spec:   MAS §16.1
    //   How:    !rst -> pointer_r < N; generated only when N != 2**ID_BITS
    //   Fail:   pointer_r >= N
    //   Cover:  WC_PTR_MAX (power-of-two N)
    WB_PTR_RANGE: assert property (@(posedge clk) !rst |-> pointer_r < N)
      else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_PTR_RANGE: pointer_r=%0d N=%0d", $sampled(pointer_r), N); end
  end else begin : g_ptr_full
    WC_PTR_MAX: cover property (@(posedge clk) !rst && pointer_r == ID_BITS'(N - 1)) wrr_sva_pkg::sva_hit("WC_PTR_MAX");
  end

  // WB_PTR_ADVANCE
  //   Intent: an acked grant to i moves the pointer to (i+1) mod N
  //   Spec:   MAS §6.3; REQ-RR-01
  //   How:    !rst && grant && ack |=> pointer_r == past(gnt_id)+1 mod N
  //   Fail:   wrong pointer after an acked grant
  //   Cover:  WC_GNT_ACK[i], WC_PTR_WRAP
  WB_PTR_ADVANCE: assert property (@(posedge clk) !rst && gnt_w != '0 && ack |=> int'(pointer_r) == wrr_sva_pkg::exp_next_ptr(N, $past(pointer_r), 1'b1, $past(gnt_id), 1'b1))
    else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_PTR_ADVANCE: exp pointer_r=%0d act=%0d", ($past(gnt_id) + 1) % N, $sampled(pointer_r)); end

  // WB_PTR_HOLD
  //   Intent: without an acked grant the pointer does not move (hold cycles; refill cycles too
  //           under the default AMB-02 decision)
  //   Spec:   MAS §6.2/§6.3; REQ-CRD-02; AMB-02 (switch wrr_sva_pkg::AMB02_PTR_ADV_ON_REFILL)
  //   How:    !rst && grant && !ack |=> pointer_r == past(pointer_r)   (hold)
  //           !rst && no grant      |=> pointer_r == past(pointer_r) [+1 mod N if the AMB-02 switch is set]   (refill, WB_PTR_REFILL)
  //   Fail:   pointer moved on a hold cycle, or wrong pointer after a refill
  //   Cover:  WC_GNT_HOLD[i], WC_NO_ELIG_REQ
  //   AMB-09 (switch wrr_sva_pkg::AMB09_PTR_ON_UNACKED): under the override the pointer moves
  //   to past(gnt_id)+1 on an unaccepted grant as well, and that is what is checked instead.
  WB_PTR_HOLD: assert property (@(posedge clk) !rst && gnt_w != '0 && !ack |=>
                                int'(pointer_r) == wrr_sva_pkg::exp_next_ptr(N, $past(pointer_r), 1'b1, $past(gnt_id), 1'b0))
    else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_PTR_HOLD: pointer %0d -> %0d on an unaccepted grant (AMB-09 switch = %0b)",
                $past(pointer_r), $sampled(pointer_r), wrr_sva_pkg::AMB09_PTR_ON_UNACKED); end
  WB_PTR_REFILL: assert property (@(posedge clk) !rst && gnt_w == '0 |=>
                                  int'(pointer_r) == wrr_sva_pkg::exp_next_ptr(N, $past(pointer_r), 1'b0, 0, 1'b0))
    else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_PTR_REFILL: pointer %0d -> %0d across a refill (AMB-02 switch = %0b)",
                $past(pointer_r), $sampled(pointer_r), wrr_sva_pkg::AMB02_PTR_ADV_ON_REFILL); end

  // WB_RST_PTR
  //   Intent: pointer is 0 after a sampled reset
  //   Spec:   MAS §10.3; REQ-RST-01
  //   How:    rst |=> pointer_r == 0
  //   Fail:   non-zero pointer after reset
  //   Cover:  WC_RST_PTR_BUSY
  WB_RST_PTR: assert property (@(posedge clk) rst |=> pointer_r == '0)
    else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_RST_PTR: exp 0 act pointer_r=%0d", $sampled(pointer_r)); end

  // ------------------------------------------------------------------------------------
  // WB_SYNC_RST (REQ-RST-02, MAS §5 "active-high synchronous reset", §18.1 "always_ff @
  // (posedge clk)"): a change of rst between clock edges must not change any state. When rst
  // changes away from a rising clk edge, the block below runs in the active region. The
  // RTL's own reaction, if any, lands in the NBA region, so this block still reads the
  // pre-change state and snapshots it. 1 ps later the state must be unchanged. An
  // asynchronous reset (BUG-001) or a reset glitch that covers no edge both fail here. The
  // check stays live while rst is high: there is no disable iff and no !rst gate.
  // ------------------------------------------------------------------------------------
  // The RTL's intra-assignment delay on credit_r / pointer_r (`<= #2`, weighted_round_robin.sv
  // lines 169 and 173): the settle point of WB_SYNC_RST_CYC. Formal WB_SYNC_RST_F (formal/) is
  // the sign-off proof of REQ-RST-02; these two simulation forms run in every test.
  localparam int         RTL_UPD_DLY_NS = 2;
  realtime               t_last_edge = -1.0;
  int unsigned           n_rst_midcycle = 0;      // WC_RST_MIDCYCLE antecedent counter
  always @(posedge clk) t_last_edge = $realtime;
  always @(rst) begin
    // #0 first: if clk rises in this same time step, its always block (t_last_edge) runs
    // before the comparison below, so an edge-aligned rst change is never mistaken for a
    // mid-cycle one. #0 resumes in the inactive region, still before the NBA region, so
    // the snapshot below is still the pre-update state.
    #0;
    if ($realtime != t_last_edge && $realtime > 0 && !$isunknown({rst, pointer_r})) begin
      logic [ID_BITS-1:0]    pre_ptr;
      logic [CREDIT_W-1:0]   pre_credit [N];
      logic [PRIORITY_W-1:0] pre_prio   [N];
      bit                    busy, same;
      pre_ptr = pointer_r;
      busy    = (pointer_r != '0);
      for (int i = 0; i < N; i++) begin
        pre_credit[i] = credit_r[i]; pre_prio[i] = prio_reg[i];
        busy |= (credit_r[i] != CREDIT_W'(1)) || (prio_reg[i] != '0);
      end
      if (busy) n_rst_midcycle++;
      #1ps;
      same = (pointer_r == pre_ptr);
      for (int i = 0; i < N; i++) same &= (credit_r[i] == pre_credit[i]) && (prio_reg[i] == pre_prio[i]);
      // WB_SYNC_RST
      //   Intent: state changes only at rising clock edges, also while rst moves
      //   Spec:   MAS §5 synchronous reset, §10.2, §18.1; REQ-RST-02
      //   How:    on a rst change away from a clk edge, snapshot state (pre-NBA) and require it unchanged 1 ps later; live during reset
      //   Fail:   asynchronous reset or glitch sensitivity (BUG-001)
      //   Cover:  WC_RST_MIDCYCLE
      WB_SYNC_RST: assert (same)
        else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_SYNC_RST: rst=%b changed between clock edges and the state changed (pointer_r %0d -> %0d)",
                    rst, pre_ptr, pointer_r); end
      // Second observation, to the next rising edge (forked, so a later rst change in the same
      // cycle, e.g. the falling edge of a glitch, is still checked by the 1 ps form above).
      // The reference point is the state once the previous edge's update has settled: the RTL
      // writes credit_r / pointer_r with a #RTL_UPD_DLY_NS intra-assignment delay, so a rst
      // change at edge + 1 ns precedes that legitimate update. From the later of (rst change,
      // settle point) to the next rising edge nothing may change; it is compared in the active
      // region of that edge, before the edge's own update lands.
      fork begin
        logic [ID_BITS-1:0]    e_ptr;
        logic [CREDIT_W-1:0]   e_credit [N];
        logic [PRIORITY_W-1:0] e_prio   [N];
        bit                    same2;
        realtime               t_settle = t_last_edge + RTL_UPD_DLY_NS * 1ns + 1ps;
        if ($realtime < t_settle) #(t_settle - $realtime);
        e_ptr = pointer_r;
        for (int i = 0; i < N; i++) begin e_credit[i] = credit_r[i]; e_prio[i] = prio_reg[i]; end
        @(posedge clk);
        same2 = (pointer_r == e_ptr);
        for (int i = 0; i < N; i++) same2 &= (credit_r[i] == e_credit[i]) && (prio_reg[i] == e_prio[i]);
        // WB_SYNC_RST_CYC
        //   Intent: after a mid-cycle rst change the state stays put until the next rising edge
        //   Spec:   MAS §5 synchronous reset, §10.2, §18.1; REQ-RST-02
        //   How:    snapshot at max(rst change, previous edge + RTL_UPD_DLY_NS + 1 ps); compare at the next posedge (pre-NBA)
        //   Fail:   a state change between clock edges that the 1 ps form missed (delayed reaction to rst)
        //   Cover:  WC_RST_MIDCYCLE
        WB_SYNC_RST_CYC: assert (same2)
          else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_SYNC_RST_CYC: state changed between a mid-cycle rst change and the next clock edge (pointer_r %0d -> %0d)",
                      e_ptr, pointer_r); end
      end join_none
    end
  end
  // Scheduling assumptions of WB_SYNC_RST (simulation form): the RTL updates state only from
  // its clocked block, whose results land in the NBA region (or after the RTL's own #2
  // intra-assignment delay, i.e. at edge + 2 ns). The bench moves rst only at edge + 1 ns
  // (driver) or inside [edge + ACK_DLY_NS, edge + ACK_DLY_NS + GLITCH_NS] (glitches), and
  // TIMING_OK (wrr_pkg) guarantees those windows sit strictly inside the cycle, so a state
  // change seen 1 ps after a rst change can only be caused by rst.
  //
  // WB_SYNC_RST_F: the same rule without a sampling window, proven formally. The checker
  // formal/wrr_sync_rst_chk.sv (bound into the DUT by formal/wrr_sync_rst_f.sv) asserts on
  // yosys's $global_clock that the state never changes in a step without a rising clk edge;
  // scripts/formal.sh proves it with SymbiYosys (k-induction, N = 4) on the fixed RTL and gets
  // a counterexample on the shipped RTL (BUG-001). Evidence: results/evidence/formal.txt.
  // Antecedent of WB_SYNC_RST: rst changed mid-cycle while the state was not already the
  // reset state, so an asynchronous reset would visibly change it.
  WC_RST_MIDCYCLE: cover property (@(posedge clk) n_rst_midcycle != $past(n_rst_midcycle)) wrr_sva_pkg::sva_hit("WC_RST_MIDCYCLE");

  for (genvar i = 0; i < N; i++) begin : g_req
    // WB_RST_VALUES
    //   Intent: prio 0 and credit 1 after a sampled reset
    //   Spec:   MAS §10.3; REQ-RST-01
    //   How:    rst |=> prio_reg[i]==0 && credit_r[i]==1
    //   Fail:   wrong reset value for requestor i
    //   Cover:  WC_RST_BUSY[i]
    WB_RST_VALUES: assert property (@(posedge clk) rst |=> prio_reg[i] == '0 && credit_r[i] == CREDIT_W'(1))
      else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_RST_VALUES[%0d]: exp prio=0 credit=1 act prio=%0d credit=%0d",
                  i, $sampled(prio_reg[i]), $sampled(credit_r[i])); end

    // WB_ELIGIBLE
    //   Intent: the winner has credit
    //   Spec:   MAS §6.3; REQ-GNT-03
    //   How:    init_done && gnt_w[i] -> credit_r[i] != 0   (reset cycles included)
    //   Fail:   grant with zero credit
    //   Cover:  WC_GNT_ACK[i], WC_GNT_IN_RST
    WB_ELIGIBLE: assert property (@(posedge clk) init_done && gnt_w[i] |-> credit_r[i] != '0)
      else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_ELIGIBLE[%0d]: granted with credit=%0d", i, $sampled(credit_r[i])); end

    // WB_CREDIT_DEC
    //   Intent: an acked grant consumes exactly one credit
    //   Spec:   MAS §6.2; REQ-CRD-01
    //   How:    !rst && gnt_w[i] && ack |=> credit_r[i] == past-1
    //   Fail:   credit unchanged or changed by more than one
    //   Cover:  WC_GNT_ACK[i], WC_LAST_CRED[i]
    WB_CREDIT_DEC: assert property (@(posedge clk) !rst && gnt_w[i] && ack |=> int'(credit_r[i]) == wrr_sva_pkg::exp_next_credit($past(credit_r[i]), 1'b1, 1'b1, 0))
      else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_CREDIT_DEC[%0d]: exp %0d act %0d", i, $past(credit_r[i]) - 1, $sampled(credit_r[i])); end

    // WB_CREDIT_KEEP
    //   Intent: non-winners keep their credit outside refills
    //   Spec:   MAS §6.2; REQ-CRD-02
    //   How:    !rst && gnt_w!=0 && !(gnt_w[i] && ack) |=> credit_r[i] == past
    //   Fail:   credit of a non-winner (or unaccepted winner) changed
    //   Cover:  WC_GNT_HOLD[i]
    WB_CREDIT_KEEP: assert property (@(posedge clk) !rst && gnt_w != '0 && !(gnt_w[i] && ack) |=> int'(credit_r[i]) == wrr_sva_pkg::exp_next_credit($past(credit_r[i]), 1'b1, 1'b0, 0))
      else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_CREDIT_KEEP[%0d]: exp %0d act %0d", i, $past(credit_r[i]), $sampled(credit_r[i])); end

    // WB_REFILL
    //   Intent: a refill sets credit to prio+1, using a same-cycle update
    //   Spec:   MAS §5, §6.2, §14.2; REQ-CRD-03, REQ-PRI-02
    //   How:    !rst && gnt_w==0 |=> credit_r[i] == (pending prio or prio_reg[i]) + 1
    //   Fail:   wrong refill value or stale priority
    //   Cover:  WC_REFILL_UPT[i], WC_NO_ELIG_REQ
    WB_REFILL: assert property (@(posedge clk) !rst && gnt_w == '0 |=>
                                int'(credit_r[i]) == wrr_sva_pkg::exp_next_credit(0, 1'b0, 1'b0,
                                    wrr_sva_pkg::refill_weight($past(prio_upt), $past(prio_id), $past(prio), i, $past(prio_reg[i]))))
      else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_REFILL[%0d]: exp %0d act %0d", i,
                  wrr_sva_pkg::refill_weight($past(prio_upt), $past(prio_id), $past(prio), i, $past(prio_reg[i])) + 1, $sampled(credit_r[i])); end

    // WB_PRIO_WRITE
    //   Intent: an update lands in prio_reg[prio_id] only
    //   Spec:   MAS §6.1; REQ-PRI-01
    //   How:    !rst |=> prio_reg[i] == (update to i ? prio : past)
    //   Fail:   update lost, misdirected, or spurious change
    //   Cover:  WC_PRIO_UPT[i]
    WB_PRIO_WRITE: assert property (@(posedge clk) !rst |=>
                                    prio_reg[i] == (($past(prio_upt) && $past(prio_id) == i) ? $past(prio) : $past(prio_reg[i])))
      else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_PRIO_WRITE[%0d]: exp %0d act %0d", i,
                  (($past(prio_upt) && $past(prio_id) == i) ? $past(prio) : $past(prio_reg[i])), $sampled(prio_reg[i])); end

    // WB_CREDIT_MAX
    //   Intent: credit never exceeds the largest refill value
    //   Spec:   MAS §15 CREDIT_W wide enough
    //   How:    !rst -> credit_r[i] <= 2**PRIORITY_W
    //   Fail:   credit above 2**PRIORITY_W
    //   Cover:  WC_CREDIT_AT_MAX[i] (the bound itself is reached), WC_LAST_CRED[i]
    WB_CREDIT_MAX: assert property (@(posedge clk) !rst |-> credit_r[i] <= CREDIT_W'(CREDIT_MAX))
      else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_CREDIT_MAX[%0d]: credit=%0d max=%0d", i, $sampled(credit_r[i]), CREDIT_MAX); end

    // Per-index antecedent covers
    WC_CREDIT_AT_MAX: cover property (@(posedge clk) !rst && credit_r[i] == CREDIT_W'(CREDIT_MAX)) begin wrr_sva_pkg::sva_hit("WC_CREDIT_AT_MAX"); wrr_sva_pkg::sva_hit($sformatf("WC_CREDIT_AT_MAX[%0d]", i)); end // WB_CREDIT_MAX boundary
    WC_GNT_ACK:   cover property (@(posedge clk) !rst && gnt_w[i] && ack) begin wrr_sva_pkg::sva_hit("WC_GNT_ACK"); wrr_sva_pkg::sva_hit($sformatf("WC_GNT_ACK[%0d]", i)); end                         // WB_CREDIT_DEC, WB_PTR_ADVANCE
    WC_GNT_HOLD:  cover property (@(posedge clk) !rst && gnt_w[i] && !ack) begin wrr_sva_pkg::sva_hit("WC_GNT_HOLD"); wrr_sva_pkg::sva_hit($sformatf("WC_GNT_HOLD[%0d]", i)); end                        // WB_PTR_HOLD / CREDIT_KEEP
    WC_LAST_CRED: cover property (@(posedge clk) !rst && gnt_w[i] && ack && credit_r[i] == CREDIT_W'(1)) begin wrr_sva_pkg::sva_hit("WC_LAST_CRED"); wrr_sva_pkg::sva_hit($sformatf("WC_LAST_CRED[%0d]", i)); end // credit reaches 0
    WC_SKIPPED:   cover property (@(posedge clk) !rst && req[i] && credit_r[i] == '0 && gnt_w != '0) begin wrr_sva_pkg::sva_hit("WC_SKIPPED"); wrr_sva_pkg::sva_hit($sformatf("WC_SKIPPED[%0d]", i)); end    // WB_FIRST_ELIGIBLE skip
    WC_REFILL_UPT:cover property (@(posedge clk) !rst && gnt_w == '0 && prio_upt && prio_id == i) begin wrr_sva_pkg::sva_hit("WC_REFILL_UPT"); wrr_sva_pkg::sva_hit($sformatf("WC_REFILL_UPT[%0d]", i)); end   // WB_REFILL pending value
    WC_PRIO_UPT:  cover property (@(posedge clk) !rst && prio_upt && prio_id == i) begin wrr_sva_pkg::sva_hit("WC_PRIO_UPT"); wrr_sva_pkg::sva_hit($sformatf("WC_PRIO_UPT[%0d]", i)); end               // WB_PRIO_WRITE
    WC_RST_BUSY:  cover property (@(posedge clk) rst && credit_r[i] != CREDIT_W'(1)) begin wrr_sva_pkg::sva_hit("WC_RST_BUSY"); wrr_sva_pkg::sva_hit($sformatf("WC_RST_BUSY[%0d]", i)); end                    // WB_RST_VALUES non-trivial
  end

  // Global antecedent covers
  WC_FIRST_ELIG_SCAN: cover property (@(posedge clk) !rst && ref_found && ref_id != pointer_r) wrr_sva_pkg::sva_hit("WC_FIRST_ELIG_SCAN");   // scan moved past the pointer
  WC_FIRST_ELIG_WRAP: cover property (@(posedge clk) !rst && ref_found && ref_id < pointer_r) wrr_sva_pkg::sva_hit("WC_FIRST_ELIG_WRAP");    // scan wrapped past N-1
  WC_NO_ELIG_REQ:     cover property (@(posedge clk) !rst && gnt_w == '0 && req != '0) wrr_sva_pkg::sva_hit("WC_NO_ELIG_REQ");           // WB_NO_GRANT_IDLE with requests
  WC_REFILL_IDLE:     cover property (@(posedge clk) !rst && gnt_w == '0 && req == '0) wrr_sva_pkg::sva_hit("WC_REFILL_IDLE");
  WC_PTR_WRAP:        cover property (@(posedge clk) !rst && gnt_w != '0 && ack && gnt_id == ID_BITS'(N - 1)) wrr_sva_pkg::sva_hit("WC_PTR_WRAP");
  WC_RST_PTR_BUSY:    cover property (@(posedge clk) rst && pointer_r != '0) wrr_sva_pkg::sva_hit("WC_RST_PTR_BUSY");                     // WB_RST_PTR non-trivial

  // Functional coverage of these registers lives in cov/wrr_wb_cov.sv (module wrr_wb_cov,
  // bound into the DUT next to this checker), so this module holds assertions and their
  // antecedent covers only.
endmodule

bind weighted_round_robin wrr_wb_sva #(.N(N), .PRIORITY_W(PRIORITY_W), .CREDIT_W(CREDIT_W), .ID_BITS(ID_BITS)) u_wb_sva (
  .clk(clk), .rst(rst), .req(req), .ack(ack), .prio(prio), .prio_id(prio_id), .prio_upt(prio_upt),
  .gnt_w(gnt_w), .gnt_id(gnt_id), .pointer_r(pointer_r), .prio_reg(prio_reg), .credit_r(credit_r)
);
