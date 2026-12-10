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
  // boundary cover takes its place.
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
  WB_PTR_ADVANCE: assert property (@(posedge clk) !rst && gnt_w != '0 && ack |=> pointer_r == ID_BITS'(($past(gnt_id) + 1) % N))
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
                                pointer_r == (wrr_sva_pkg::AMB09_PTR_ON_UNACKED ? ID_BITS'(($past(gnt_id) + 1) % N) : $past(pointer_r)))
    else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_PTR_HOLD: pointer %0d -> %0d on an unaccepted grant (AMB-09 switch = %0b)",
                $past(pointer_r), $sampled(pointer_r), wrr_sva_pkg::AMB09_PTR_ON_UNACKED); end
  WB_PTR_REFILL: assert property (@(posedge clk) !rst && gnt_w == '0 |=>
                                  pointer_r == ID_BITS'((int'($past(pointer_r)) + int'(wrr_sva_pkg::AMB02_PTR_ADV_ON_REFILL)) % N))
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
    end
  end
  // Scheduling assumptions of WB_SYNC_RST (simulation form): the RTL updates state only from
  // its clocked block, whose results land in the NBA region (or after the RTL's own #2
  // intra-assignment delay, i.e. at edge + 2 ns). The bench moves rst only at edge + 1 ns
  // (driver) or inside [edge + ACK_DLY_NS, edge + ACK_DLY_NS + GLITCH_NS] (glitches), and
  // TIMING_OK (wrr_pkg) guarantees those windows sit strictly inside the cycle, so a state
  // change seen 1 ps after a rst change can only be caused by rst.
  //
  // WB_SYNC_RST_F: the same property in a clocked, formal-friendly form. A formal tool with
  // a global clock (SymbiYosys/Jasper/VC Formal: multiclock / $global_clock) proves "state
  // changes only on a rising clk edge", whatever rst does. It needs $global_clock, which this
  // entry's 5.049 simulation flow does not provide, so it is compiled only with +define+WRR_FORMAL;
  // it has not been run in this entry (README "Not validated").
`ifdef WRR_FORMAL
  logic [N*(CREDIT_W+PRIORITY_W)+ID_BITS-1:0] state_vec;
  always_comb begin
    state_vec[ID_BITS-1:0] = pointer_r;
    for (int i = 0; i < N; i++)
      state_vec[ID_BITS + i*(CREDIT_W+PRIORITY_W) +: CREDIT_W+PRIORITY_W] = {credit_r[i], prio_reg[i]};
  end
  WB_SYNC_RST_F: assert property (@($global_clock) !$rising_gclk(clk) |-> $steady_gclk(state_vec))
    else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_SYNC_RST_F: state changed away from a rising clk edge"); end
`endif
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
    WB_CREDIT_DEC: assert property (@(posedge clk) !rst && gnt_w[i] && ack |=> credit_r[i] == $past(credit_r[i]) - 1'b1)
      else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_CREDIT_DEC[%0d]: exp %0d act %0d", i, $past(credit_r[i]) - 1, $sampled(credit_r[i])); end

    // WB_CREDIT_KEEP
    //   Intent: non-winners keep their credit outside refills
    //   Spec:   MAS §6.2; REQ-CRD-02
    //   How:    !rst && gnt_w!=0 && !(gnt_w[i] && ack) |=> credit_r[i] == past
    //   Fail:   credit of a non-winner (or unaccepted winner) changed
    //   Cover:  WC_GNT_HOLD[i]
    WB_CREDIT_KEEP: assert property (@(posedge clk) !rst && gnt_w != '0 && !(gnt_w[i] && ack) |=> credit_r[i] == $past(credit_r[i]))
      else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_CREDIT_KEEP[%0d]: exp %0d act %0d", i, $past(credit_r[i]), $sampled(credit_r[i])); end

    // WB_REFILL
    //   Intent: a refill sets credit to prio+1, using a same-cycle update
    //   Spec:   MAS §5, §6.2, §14.2; REQ-CRD-03, REQ-PRI-02
    //   How:    !rst && gnt_w==0 |=> credit_r[i] == (pending prio or prio_reg[i]) + 1
    //   Fail:   wrong refill value or stale priority
    //   Cover:  WC_REFILL_UPT[i], WC_NO_ELIG_REQ
    WB_REFILL: assert property (@(posedge clk) !rst && gnt_w == '0 |=>
                                credit_r[i] == CREDIT_W'(((wrr_sva_pkg::UPT_REFILL_USES_NEW && $past(prio_upt) && $past(prio_id) == i) ? $past(prio) : $past(prio_reg[i]))) + 1'b1)
      else begin wrr_sva_pkg::sva_fail(); $error("%m: WB_REFILL[%0d]: exp %0d act %0d", i,
                  (((wrr_sva_pkg::UPT_REFILL_USES_NEW && $past(prio_upt) && $past(prio_id) == i) ? $past(prio) : $past(prio_reg[i])) + 1), $sampled(credit_r[i])); end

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

  // ------------------------------------------------------------------------------------
  // COV-WB: functional coverage of the DUT's own state registers (white-box, bound). The
  // class-based model (cov/wrr_coverage.sv) bins a state tracker rebuilt from the pins; these
  // groups bin the RTL registers directly. Both sample at each rising edge out of reset, and
  // read the registers as they are during the cycle (credit_r / pointer_r update 2 ns after
  // the edge in this RTL, so the edge sees the pre-update value).
  //   cg_wb_state: pointer position, pointer and credit (requestors 0 and N-1) against what the
  //                cycle did to them, and pointer transitions (COV-WB-PTR, -MOVE, -XMOVE, -STEP)
  //   cg_wb_req:   every requestor's credit level and credit transition, and the weight class
  //                held in prio_reg, sampled once per requestor per cycle (COV-WB-REQ, -PRIO)
  // ------------------------------------------------------------------------------------
  int unsigned        n_wb_state = 0, n_wb_req = 0;   // samples, printed on the FCOV-WB lines
  logic [ID_BITS-1:0] ptr_q;                          // pointer_r in the previous sampled cycle
  bit                 ptr_q_valid = 1'b0;             // previous cycle was out of reset
  logic [CREDIT_W-1:0] cred_q [N];                    // credit_r[i] in the previous sampled cycle
  // pointer transition, previous cycle -> this cycle: 0 hold, 1 step (+1), 2 wrap (N-1 -> 0),
  // 3 jump forward (+2 or more), 4 jump that crosses N-1 (any other move to a lower index)
  function automatic int unsigned ptr_step(logic [ID_BITS-1:0] prev, logic [ID_BITS-1:0] cur);
    if (cur == prev)                                     return 0;
    if (int'(prev) == N-1 && cur == '0)                  return 2;
    if (int'(cur) == int'(prev) + 1)                     return 1;
    if (cur > prev)                                      return 3;
    return 4;
  endfunction

  covergroup wb_state_cg @(posedge clk);
    option.per_instance = 1;
    option.name = "cg_wb_state";
    cp_pointer: coverpoint pointer_r iff (!rst) { bins ptr[] = {[0:N-1]}; }          // COV-WB-PTR: every pointer position
    cp_credit_first: coverpoint credit_r[0] iff (!rst) {
      bins zero = {0}; bins one = {1}; bins mid = {[2:CREDIT_MAX-1]}; bins at_max = {CREDIT_MAX};
    }
    cp_credit_last: coverpoint credit_r[N-1] iff (!rst) {
      bins zero = {0}; bins one = {1}; bins mid = {[2:CREDIT_MAX-1]}; bins at_max = {CREDIT_MAX};
    }
    cp_ptr_move: coverpoint {gnt_w != '0, ack} iff (!rst) {                          // COV-WB-MOVE
      bins refill = {2'b00, 2'b01};   // no grant: pointer held (AMB-02)
      bins hold   = {2'b10};          // unaccepted grant: pointer held (AMB-09)
      bins move   = {2'b11};          // accepted grant: pointer -> gnt_id + 1
    }
    // COV-WB-XMOVE: what the cycle does to the pointer, with the pointer at the first, an inner
    // and the last position, and with the wrap neighbours' credit at each level.
    cp_ptr_cls: coverpoint ((pointer_r == '0) ? 0 : (int'(pointer_r) == N-1) ? 2 : 1) iff (!rst) {
      bins first = {0}; bins inner = {1}; bins last = {2};
    }
    x_ptr_move:          cross cp_ptr_cls, cp_ptr_move;
    x_credit_first_move: cross cp_credit_first, cp_ptr_move;
    x_credit_last_move:  cross cp_credit_last, cp_ptr_move;
    // COV-WB-STEP: register transition of pointer_r between consecutive cycles out of reset
    cp_ptr_step: coverpoint ptr_step(ptr_q, pointer_r) iff (!rst && ptr_q_valid) {
      bins hold = {0}; bins step = {1}; bins wrap_last_to_first = {2}; bins jump = {3}; bins jump_wrap = {4};
    }
  endgroup

  covergroup wb_req_cg with function sample(int unsigned id, int unsigned ccls, int unsigned pcls, int unsigned cstep);
    option.per_instance = 1;
    option.name = "cg_wb_req";
    // COV-WB-REQ: credit level of EVERY requestor (folded id*3 + level: 0 spent, 1 last credit,
    // 2 two or more), so no requestor's credit counter goes unobserved at any level.
    cp_req_credit: coverpoint id * 3 + ccls { bins req_lvl[] = {[0:3*N-1]}; }
    // COV-WB-PRIO: weight class held in prio_reg (0 zero, 1 low, 2 high, 3 max), all requestors
    cp_prio_cls: coverpoint pcls { bins zero = {0}; bins low = {1}; bins high = {2}; bins max = {3}; }
    // COV-WB-CSTEP: credit_r[i] transition between consecutive cycles out of reset:
    // 0 kept, 1 spent (-1), 2 refilled from zero (0 -> prio+1), 3 reloaded while not zero
    cp_credit_step: coverpoint cstep { bins keep = {0}; bins spend = {1}; bins refill_from_zero = {2}; bins reload_nonzero = {3}; }
  endgroup

  wb_state_cg cg_wb = new();
  wb_req_cg   cg_wb_r = new();
  always @(posedge clk) begin
    if (!rst) begin
      n_wb_state++;
      for (int k = 0; k < N; k++) begin
        // Assigned (not initialized) each iteration: a declaration initializer inside a
        // module's always block is static and would run only once, at time zero.
        int unsigned c, pv, st;
        c  = credit_r[k];
        pv = prio_reg[k];
        if (!ptr_q_valid || c == int'(cred_q[k]))  st = 0;
        else if (c + 1 == int'(cred_q[k]))         st = 1;
        else if (cred_q[k] == '0)                  st = 2;
        else                                       st = 3;
        cg_wb_r.sample(k, (c == 0) ? 0 : (c == 1) ? 1 : 2,
                       (pv == 0) ? 0 : (pv <= PRIO_MAX/2) ? 1 : (pv < PRIO_MAX) ? 2 : 3, st);
        n_wb_req++;
      end
    end
    ptr_q       <= pointer_r;
    ptr_q_valid <= !rst;
    for (int k = 0; k < N; k++) cred_q[k] <= credit_r[k];
  end
  final begin
    $display("FCOV-WB %m cg_wb_state samples=%0d pct=%0.1f", n_wb_state, cg_wb.get_inst_coverage());
    $display("FCOV-WB %m cg_wb_req samples=%0d pct=%0.1f", n_wb_req, cg_wb_r.get_inst_coverage());
  end
endmodule

bind weighted_round_robin wrr_wb_sva #(.N(N), .PRIORITY_W(PRIORITY_W), .CREDIT_W(CREDIT_W), .ID_BITS(ID_BITS)) u_wb_sva (
  .clk(clk), .rst(rst), .req(req), .ack(ack), .prio(prio), .prio_id(prio_id), .prio_upt(prio_upt),
  .gnt_w(gnt_w), .gnt_id(gnt_id), .pointer_r(pointer_r), .prio_reg(prio_reg), .credit_r(credit_r)
);
