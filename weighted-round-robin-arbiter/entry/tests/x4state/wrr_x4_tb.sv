// wrr_x4_tb.sv - TS-10: 4-state X/reset sign-off for REQ-GNT-04 and REQ-RST-01
// (MAS §5 timing, §10.2, §10.3)
//
// Why a separate bench: the UVM environment runs on Verilator, which is 2-state, so the
// A_KNOWN* assertions can never fire there. This bench runs on Icarus Verilog 12 (4-state,
// `iverilog -g2012`), which has no UVM and no concurrent SVA, so the same rules are written
// as clocked immediate checks with the same IDs:
//   X4_KNOWN     (= A_KNOWN, A_KNOWN_ID) rst sampled low after a real reset |-> gnt_w is 0/1,
//                                 and gnt_id is 0/1 whenever gnt_w != 0 (AMB-04)
//   X4_RST_STATE (= A_RST_STATE)  first cycle after reset grants the lowest requestor
//   X4_GRANT     (= CHK-GNT-W/ID) the grant sequence matches the MAS §6 rules (expected list)
//   X4_STATE_KNOWN                after reset the arbiter state (pointer, credits, weights)
//                                 is 0/1 [white-box: hierarchical reads of dut.*]
//   X4_IN_X      (= A_KNOWN_IN, A_KNOWN_UPT)  out of reset, req/ack/prio_upt are 0/1, and
//                                 prio_id/prio are 0/1 while prio_upt = 1. Phase 3 injects
//                                 exactly X4_IN_X_EXP such cycles; the run requires exactly that
//                                 many detections (the check fires, and only on injected cycles).
//   X4_PRE_X     (non-vacuity)    before the first reset that state really is X. The grant
//                                 outputs themselves read 0 there, because the RTL's
//                                 `if (req[idx] && credit != 0)` takes the else branch on X,
//                                 which is why the state is checked directly.
//
// Configuration: N = X4_N (default 4; scripts/run_x4.sh runs N = 4, 8 and 32), PRIORITY_W = 4,
// CREDIT_W = 8. Expected sequence (MAS §6.2/§6.3, §10.3, AMB-02): after reset every credit
// is 1 and the pointer is 0, so with all N requesting and ack = 1 the grants are 0 .. N-1,
// then one refill cycle (no grant), then 0 .. N-1 again. A held grant (ack = 0) stays put. A priority update on the refill cycle
// (prio[2] = 2) gives requestor 2 three grants in the next round; the refill after it
// leaves the pointer at 3 (AMB-02: the pointer moves only on a grant), so #3 is next
// (#2 is the last winner before that refill for every N >= 4).
// Stimulus phases:
//   1. power-up straight into a 2-cycle reset with req/ack/prio_upt X: any state flop that
//      reset does not initialise stays X past reset (negative control: pointer reset removed);
//   2. reset X for 5 cycles in mid-run (WRR_LATE_RST semantics), then a real reset must
//      restore known outputs and the same grant sequence;
//   3. X on the inputs out of reset: one cycle each of X on req, X on ack, and X on
//      prio_id/prio with prio_upt = 1. Output and state checks are suspended from the first
//      injected cycle until the next real reset (the X legitimately propagates into the
//      grant and the credits); a real reset must then restore the full grant sequence.
// The run prints "TS10 PASSED" or "TS10 FAILED" and calls $fatal on failure.
`timescale 1ns/1ps
module wrr_x4_tb;
`ifndef X4_N
  `define X4_N 4
`endif
  localparam int N = `X4_N, PRIORITY_W = 4, ID_BITS = $clog2(N), CREDIT_W = 8;
  logic                  clk = 1'b0;
  logic                  rst;
  logic [N-1:0]          req;
  logic                  ack;
  logic [PRIORITY_W-1:0] prio;
  logic [ID_BITS-1:0]    prio_id;
  logic                  prio_upt;
  wire  [N-1:0]          gnt_w;
  wire  [ID_BITS-1:0]    gnt_id;

  weighted_round_robin #(.N(N), .PRIORITY_W(PRIORITY_W), .ID_BITS(ID_BITS), .CREDIT_W(CREDIT_W)) dut (
    .clk(clk), .rst(rst), .req(req), .ack(ack), .gnt_w(gnt_w), .gnt_id(gnt_id),
    .prio(prio), .prio_id(prio_id), .prio_upt(prio_upt));

  always #5 clk = ~clk;

  // ------------------------------------------------------------------ checkers
  int unsigned n_err = 0, n_pre_x = 0, n_checked = 0;
  bit          seen_rst = 1'b0;
  logic        rst_q    = 1'b0;
  int          got [$];             // granted id per progressing cycle, -1 = refill
  bit          record   = 1'b0;
  bit          x_phase  = 1'b0;     // phase 3: X inputs injected; output/state checks off until reset
  int unsigned n_in_x   = 0;
  localparam int X4_IN_X_EXP = 3;   // injected input-X cycles in phase 3

  // XOR-reduce over the whole arbiter state: X if any bit of it is X/Z
  function automatic logic state_x();
    logic r;
    r = ^dut.pointer_r;
    for (int i = 0; i < N; i++) r = r ^ (^dut.credit_r[i]) ^ (^dut.prio_reg[i]);
    return r;
  endfunction

  always @(posedge clk) begin
    // Values read here are the pre-edge (sampled) values, like $sampled in SVA.
    if (!seen_rst) begin
      if (state_x() === 1'bx) n_pre_x++;                     // arbiter state X before reset
    end else if (rst === 1'b0 && !x_phase) begin
      n_checked++;
      if ((^gnt_w) === 1'bx || (gnt_w != '0 && (^gnt_id) === 1'bx)) begin   // A_KNOWN / A_KNOWN_ID (Icarus 12 $isunknown is unreliable)
        n_err++;
        $display("%0t %m: X4_KNOWN FAILED: gnt_w=%b gnt_id=%b out of reset", $time, gnt_w, gnt_id);
      end
      if (state_x() === 1'bx) begin                                  // X4_STATE_KNOWN
        n_err++;
        $display("%0t %m: X4_STATE_KNOWN FAILED: pointer=%b credit[0]=%b out of reset", $time, dut.pointer_r, dut.credit_r[0]);
      end
      if (rst_q === 1'b1 && gnt_w !== (req & (~req + 1'b1))) begin   // A_RST_STATE
        n_err++;
        $display("%0t %m: X4_RST_STATE FAILED: first grant %b after reset, expected %b (req=%b)",
                 $time, gnt_w, req & (~req + 1'b1), req);
      end
      if (gnt_w !== '0 && gnt_w[gnt_id] !== 1'b1) begin                // A_GNT_ID
        n_err++;
        $display("%0t %m: X4_GRANT FAILED: gnt_id=%0d does not match gnt_w=%b", $time, gnt_id, gnt_w);
      end
      if (record && (ack === 1'b1 || gnt_w === '0)) got.push_back(gnt_w === '0 ? -1 : int'(gnt_id));
    end
    // X4_IN_X: input legality out of reset (same rule as A_KNOWN_IN / A_KNOWN_UPT)
    if (seen_rst && rst === 1'b0 &&
        ((^{req, ack, prio_upt}) === 1'bx || (prio_upt === 1'b1 && (^{prio_id, prio}) === 1'bx))) begin
      n_in_x++;
      $display("%0t %m: X4_IN_X detected: req=%b ack=%b prio_upt=%b prio_id=%b prio=%b%s", $time,
               req, ack, prio_upt, prio_id, prio, x_phase ? " (injected)" : " (NOT injected)");
    end
    if (rst === 1'b1)      seen_rst <= 1'b1;
    else if (rst !== 1'b0) seen_rst <= 1'b0;    // unknown reset re-arms the check (phase 2)
    rst_q <= rst;
  end

  // ------------------------------------------------------------------ stimulus
  task automatic tick(int n = 1); repeat (n) @(negedge clk); endtask

  int exp [$];

  // one round with all N requesting and every grant accepted, plus a held grant and an
  // update on the refill cycle; appends the expected progressing-cycle ids to exp
  task automatic round();
    req = '1; ack = 1'b1; prio_upt = 1'b0;
    record = 1'b1;
    tick(2);                exp.push_back(0); exp.push_back(1);
    ack = 1'b0; tick(2);    // grant to #2 held for two cycles (MAS §6.2: credit only on ack)
    ack = 1'b1; tick(N - 2); for (int i = 2; i < N; i++) exp.push_back(i);
    // refill cycle with a priority update to #2 (credit 2 + 1 = 3 after refill, MAS §6.1/§6.2)
    prio_upt = 1'b1; prio_id = ID_BITS'(2); prio = 4'd2; tick(1); exp.push_back(-1);
    prio_upt = 1'b0;
    tick(N + 4);            // 0 .. N-1, then #2 alone (credits 2, 1 left), refill, then #3
    for (int i = 0; i < N; i++) exp.push_back(i);
    exp.push_back(2); exp.push_back(2); exp.push_back(-1); exp.push_back(3);
    record = 1'b0;
    req = '0; ack = 1'b0; tick(2);
  endtask

  initial begin
    prio = '0; prio_id = '0;
    // Phase 1: power-up straight into reset, inputs unknown.
    rst = 1'b1; req = 'x; ack = 1'bx; prio_upt = 1'bx; tick(2);
    req = '0; ack = 1'b0; prio_upt = 1'b0; tick(1);
    rst = 1'b0;
    round();
    // Phase 2: reset unknown for 5 cycles in mid-run, then a real reset.
    rst = 1'bx; req = {N/2{2'b10}}; ack = 1'b1; tick(5);
    rst = 1'b1; req = '0; ack = 1'b0; tick(2);
    rst = 1'b0;
    round();
    // Phase 3: X on the inputs out of reset (REQ-GNT-04, environment side), then recovery.
    req = '1; ack = 1'b1; prio_upt = 1'b0; tick(2);                // known traffic, not recorded
    x_phase = 1'b1;
    req = {N/2{2'bx1}}; tick(1);                                    // X on req
    req = '1; ack = 1'bx; tick(1);                                   // X on ack
    ack = 1'b1; prio_upt = 1'b1; prio_id = 'x; prio = 4'bxxxx; tick(1);      // X payload on an update
    prio_upt = 1'b0; prio_id = '0; prio = '0;
    rst = 1'b1; req = '0; ack = 1'b0; tick(2);
    x_phase = 1'b0; rst = 1'b0;
    round();

    // ---------------------------------------------------------------- verdict
    if (n_in_x != X4_IN_X_EXP) begin
      n_err++;
      $display("%m: X4_IN_X FAILED: %0d input-X cycles detected, %0d injected", n_in_x, X4_IN_X_EXP);
    end
    if (got.size() != exp.size()) begin
      n_err++;
      $display("%m: X4_GRANT FAILED: %0d progressing cycles observed, %0d expected", got.size(), exp.size());
    end
    foreach (exp[i]) if (i < got.size() && got[i] != exp[i]) begin
      n_err++;
      $display("%m: X4_GRANT FAILED: progressing cycle %0d granted %0d, expected %0d (-1 = refill)", i, got[i], exp[i]);
    end
    if (n_pre_x == 0) begin
      n_err++;
      $display("%m: X4_PRE_X FAILED: arbiter state never X before the first reset (test would be vacuous)");
    end
    $display("TS10 summary (N=%0d): pre-reset X samples=%0d, checked edges=%0d, input-X detections=%0d/%0d, progressing cycles=%0d/%0d, failures=%0d",
             N, n_pre_x, n_checked, n_in_x, X4_IN_X_EXP, got.size(), exp.size(), n_err);
    if (n_err == 0) $display("TS10 PASSED");
    else begin $display("TS10 FAILED"); $fatal(1, "TS-10 failed"); end
    $finish;
  end
endmodule
