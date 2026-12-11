// wrr_coverage.sv - functional coverage model (transaction level)
//
// Sampled once per clock. It reads only the observed pins (p.obs, the monitor's item that the
// predictor forwards); nothing from the predictor's model is used. The round-position context
// that some bins need (each requestor's credit, the weight it was refilled from, the pointer)
// comes from the coverage component's own tracker, rebuilt from the pins: it applies the
// OBSERVED grant, ack, refill (no-grant) cycles and priority writes, so a predictor error can
// neither hide nor create a coverage hit. COV-* IDs are listed per group in testplan.md §6.
// The tracker restates the MAS update rules (and reads the same AMB switches as the predictor),
// so it is cross-checked: CHK-COV-TRACK compares tracker credits, refill weights and pointer
// with the predictor's model snapshot every cycle in which the DUT has agreed with the model
// since the last reset. A tracker that drifts from the spec model therefore fails the test
// instead of silently binning the wrong round position.
//
// Design rules for this model:
//  * Every bin edge derives from N, PRIORITY_W or the package bounds (CREDIT_MAX,
//    STARVE_BOUND). No value is hard-coded for N=32 or PRIORITY_W=4, so every bin is
//    reachable and non-overlapping at each regressed configuration (N = 4, 8, 16, 32, 64).
//  * Reset cycles are named bins, never ignore_bins. Verilator 5.049 ignores `binsof`
//    selections and explicit cross bins (COVERIGN). Crosses that would need pruning are
//    therefore folded into single coverpoints whose named bins are the legal cells and
//    whose illegal_bins are the impossible ones (cp_load_event, cp_credit_rel). The model
//    then means the same on every tool. The remaining plain crosses have no impossible cells.
//  * Every bin is classified from the OBSERVED grant (gnt_w from the pins), looked up in the
//    pin-derived tracker described above. Illegal bins cover the rules the pins decide
//    (multi-hot gnt_w, gnt_id not matching gnt_w, a grant to a non-requestor, a wait beyond
//    STARVE_BOUND) and the impossible credit states of the granted requestor (a grant with no
//    tracked credit, credit above CREDIT_MAX or above its refill value: cp_credit.zero/.over,
//    cp_credit_rel.zero/.over). The scoreboard (CHK-GNT-W) and the white-box SVA (WB_ELIGIBLE,
//    WB_CREDIT_MAX) own the same rules as checks; the illegal bins make the coverage model say
//    the same thing on its own.
//  * Nothing is sampled before the first reset sampled high: the tracker, like the DUT, has
//    no defined state until then (power-up cycles of a 4-state run).
//  * Transition bins are written as explicit chains: Verilator 5.049 does not accept the
//    [*n] repetition form in cover transitions.
//  * Each covergroup counts its samples. report_phase prints one line per group:
//    "FCOV <name> samples=<n> pct=<p>".

typedef enum {EV_IDLE, EV_GRANT_ACK, EV_GRANT_HOLD, EV_REFILL_REQ, EV_RESET} wrr_event_e;

// Encodings for the folded coverpoints
typedef enum {UE_NOUPT, UE_UPT_IDLE, UE_UPT_GRANT_ACK, UE_UPT_GRANT_HOLD, UE_UPT_REFILL, UE_UPT_RESET} wrr_upt_ev_e;
typedef enum {RK_SINGLE, RK_MULTI, RK_GLITCH} wrr_rst_kind_e;
typedef enum {RC_IDLE, RC_GRANT_ACK, RC_GRANT_HOLD, RC_REFILL} wrr_rst_ctx_e;
typedef enum {CR_FULL, CR_PARTIAL, CR_LAST, CR_SINGLE, CR_ZERO, CR_OVER} wrr_credit_rel_e;

// ---------------------------------------------------------------------------------------
// COV-CYC: what happened in each cycle
// ---------------------------------------------------------------------------------------
covergroup wrr_cycle_cg with function sample(wrr_event_e ev, int unsigned evi, int unsigned nreq, int unsigned load_ev,
                                             wrr_upt_ev_e upt_ev, bit upt_hits_winner, bit ack_without_gnt,
                                             int unsigned gnt_shape, bit gnt_id_match);
  option.per_instance = 1;
  option.name = "cg_cycle";
  // COV-CYC-EVENT: per-cycle outcome (MAS §6.3 ARBITRATION / REPLENISH)
  cp_event: coverpoint ev {
    bins idle        = {EV_IDLE};        // no requests: refill with nobody asking
    bins grant_ack   = {EV_GRANT_ACK};
    bins grant_hold  = {EV_GRANT_HOLD};  // grant not accepted, so it must be held
    bins refill_req  = {EV_REFILL_REQ};  // requests present, all of their credits spent
    bins reset       = {EV_RESET};       // named bin: reset cycles are counted, not ignored
  }
  // COV-CYC-TRANS: event sequences the spec singles out (transition bins on the same event)
  cp_event_seq: coverpoint evi {   // integer copy of ev: Verilator 5.049 crashes on enum items in transitions
    // Literal values (1 grant_ack, 2 grant_hold, 3 refill_req, 4 reset): Verilator 5.049
    // aborts on enum items or named constants inside transition bins.
    bins refill_to_ack    = (3 => 1);              // MAS §12.2 refill latency 2: grant right after refill
    bins refill_to_hold   = (3 => 2);
    bins reset_to_ack     = (4 => 1);              // first grant after reset
    bins reset_to_hold    = (4 => 2);
    bins hold_then_ack    = (2 => 1);
    bins long_hold        = (2 => 2 => 2 => 2);    // stall of 4+ cycles
    bins grant_burst      = (1 => 1 => 1 => 1);    // back-to-back acceptance
    bins grant_to_refill  = (1 => 3);              // last credit spent
    bins hold_to_reset    = (2 => 4);              // reset on a held grant
    bins back_to_back_rst = (4 => 4);
  }
  // COV-CYC-LOAD: number of simultaneous requestors (edges derived from N, N >= 4)
  cp_nreq: coverpoint nreq {
    bins none        = {0};
    bins one         = {1};
    bins few         = {[2:N-2]};
    bins all_but_one = {N-1};
    bins all         = {N};
  }
  // COV-CYC-LOADxEV: load class (0 none, 1 one, 2 few, 3 all_but_one, 4 all) against the
  // outcome, folded into one coverpoint (code = ev*5 + class). Only legal cells exist:
  // idle needs no requests, and a grant or refill_req needs at least one. Reset cycles are a
  // named row, not an ignore.
  cp_load_event: coverpoint load_ev {
    bins idle_none   = {EV_IDLE*5 + 0};
    bins grant_ack[] = {[EV_GRANT_ACK*5 + 1  : EV_GRANT_ACK*5 + 4]};
    bins hold[]      = {[EV_GRANT_HOLD*5 + 1 : EV_GRANT_HOLD*5 + 4]};
    bins refill[]    = {[EV_REFILL_REQ*5 + 1 : EV_REFILL_REQ*5 + 4]};
    bins reset[]     = {[EV_RESET*5 + 0      : EV_RESET*5 + 4]};
  }
  // COV-CYC-UPT: priority update coinciding with each kind of cycle (MAS §5, §6.1, §17 C/E).
  // The update-during-reset case is a named bin (the update must be dropped).
  cp_upt_event: coverpoint upt_ev {
    bins no_update        = {UE_NOUPT};
    bins upt_idle         = {UE_UPT_IDLE};
    bins upt_grant_ack    = {UE_UPT_GRANT_ACK};
    bins upt_grant_hold   = {UE_UPT_GRANT_HOLD};
    bins upt_refill       = {UE_UPT_REFILL};     // pending value must be used by the refill
    bins upt_during_reset = {UE_UPT_RESET};      // update must be dropped
  }
  // COV-CYC-UPTWIN: update to the requestor being granted in that same cycle
  cp_upt_win: coverpoint upt_hits_winner { bins hit = {1}; }
  // COV-CYC-ILLACK: ack with nothing granted (MAS §16.2 "illegal_ack")
  cp_ack_no_gnt: coverpoint ack_without_gnt { bins seen = {1}; }
  // COV-CYC-SHAPE: shape of gnt_w out of reset (MAS §5, §6.3: at most one grant, one-hot).
  // 0 = no grant (refill or idle), 1 = one-hot, 2 = more than one bit set. A multi-hot
  // vector is a coverage error as well as a CHK-GNT-W / A_GNT_ONEHOT failure.
  cp_gnt_shape: coverpoint gnt_shape {
    bins none    = {0};
    bins one_hot = {1};
    illegal_bins multi_hot = {2};
  }
  // COV-CYC-IDMATCH: gnt_id equals the index of the one-hot gnt_w bit (MAS §5). Sampled on
  // every cycle out of reset with a one-hot grant; a mismatch is illegal.
  cp_gnt_id_match: coverpoint gnt_id_match {
    bins match = {1};
    illegal_bins mismatch = {0};
  }
endgroup

// ---------------------------------------------------------------------------------------
// COV-GNT: every grant the DUT shows (observed gnt_id, model state at that cycle)
// ---------------------------------------------------------------------------------------
covergroup wrr_grant_cg with function sample(int unsigned gid, int unsigned dist_from_ptr, bit wrapped,
                                             int unsigned credit, int unsigned prio, wrr_credit_rel_e rel,
                                             int unsigned prio_rel, bit acked, bit req_of_winner, bit moved_from_hold,
                                             int unsigned n_skipped_dry);
  option.per_instance = 1;
  option.name = "cg_grant";
  cp_gid: coverpoint gid { bins id[] = {[0:N-1]}; }                    // COV-GNT-ID: every requestor wins
  cp_dist: coverpoint dist_from_ptr {                                  // COV-GNT-SCAN: how far the scan went
    bins at_ptr = {0};
    bins near   = {[1:N/4]};
    bins far    = {[N/4+1:N-2]};
    bins last   = {N-1};
  }
  cp_wrap: coverpoint wrapped;                                         // COV-GNT-WRAP: scan wrapped past N-1
  cp_credit: coverpoint credit {                                       // COV-GNT-CREDIT: tracked credit of the granted requestor
    bins last_credit = {1};
    bins two         = {2};
    bins mid         = {[3:CREDIT_MAX-1]};
    bins max         = {CREDIT_MAX};
    illegal_bins zero = {0};                    // grant with no credit (also CHK-GNT-W, WB_ELIGIBLE)
    illegal_bins over = {[CREDIT_MAX+1:$]};     // credit above 2^PW (also WB_CREDIT_MAX)
  }
  cp_prio: coverpoint prio {                                           // COV-GNT-PRIO: weight the credit came from
    bins zero = {0};
    bins low  = {[1:PRIO_MAX/2]};
    bins high = {[PRIO_MAX/2+1:PRIO_MAX-1]};
    bins max  = {PRIO_MAX};
  }
  // COV-GNT-REL: credit relative to the weight it was refilled from. This is the pruned
  // prio x credit cross: cells with credit > prio+1 cannot occur and are illegal.
  cp_credit_rel: coverpoint rel {
    bins first_of_round = {CR_FULL};     // credit == prio+1 (prio > 0)
    bins mid_round      = {CR_PARTIAL};  // 1 < credit < prio+1
    bins last_of_round  = {CR_LAST};     // credit == 1, prio > 0
    bins single_credit  = {CR_SINGLE};   // prio == 0: one grant per round
    illegal_bins zero = {CR_ZERO};       // granted with no credit left (also CHK-GNT-W, WB_ELIGIBLE)
    illegal_bins over = {CR_OVER};       // credit above the weight it was refilled from (also WB_CREDIT_MAX)
  }
  // COV-GNT-ACK: the grant accepted (credit spent, pointer moves) or held (MAS §6.2).
  // Non-vacuity: sampled on every observed grant; both values needed for x_gid_acked.
  cp_acked: coverpoint acked;
  // COV-GNT-PRIOxREL: weight class against round position, folded (code = prio_class*8 + rel)
  // so that only reachable cells exist: prio 0 has a single credit, prio > 0 has
  // first/mid/last. mid_round needs prio >= 2. At PRIORITY_W = 2 the low class is prio 1
  // only (two credits: first and last), so low_mid is removed there by ignore_bins
  // low_mid_pw2; at PRIORITY_W >= 3 that ignore set holds a code that is never sampled.
  cp_prio_rel: coverpoint prio_rel {
    bins zero_single  = {0*8 + CR_SINGLE};
    bins low_first    = {1*8 + CR_FULL};  bins low_mid  = {1*8 + CR_PARTIAL}; bins low_last  = {1*8 + CR_LAST};
    bins high_first   = {2*8 + CR_FULL};  bins high_mid = {2*8 + CR_PARTIAL}; bins high_last = {2*8 + CR_LAST};
    bins max_first    = {3*8 + CR_FULL};  bins max_mid  = {3*8 + CR_PARTIAL}; bins max_last  = {3*8 + CR_LAST};
    ignore_bins low_mid_pw2 = {(PRIORITY_W < 3) ? 1*8 + CR_PARTIAL : 1023};
  }
  // COV-GNT-IDxACK: every requestor both accepted and held. Written as one folded coverpoint
  // (code = gid*2 + acked; bin ga[2g] = requestor g held, ga[2g+1] = requestor g accepted), not
  // as `cross cp_gid, cp_acked`: Verilator 5.049 records the array bins of a coverpoint that
  // takes part in a cross as one bin (cp_gid.id and the cross collapsed to 3 bins at N = 32 in
  // v8), which hid N-1 goals. A folded coverpoint keeps all 2*N cells as separate bins, and
  // scripts/fcov_union.py now fails the union when any `bins x[]` array is recorded unexpanded.
  x_gid_acked: coverpoint gid * 2 + acked { bins ga[] = {[0:2*N-1]}; }
  // COV-GNT-REQ: the requestor the DUT granted was requesting (MAS §6.3, REQ-GNT-03).
  // Sampled on the observed grant, so a grant to a non-requestor is a coverage error.
  cp_obs_req: coverpoint req_of_winner {
    bins requesting = {1};
    illegal_bins not_requesting = {0};
  }
  // COV-GNT-MOVE: a held (unaccepted) grant moved to another requestor because the
  // grantee withdrew (MAS §6.2: the hold rule applies only while the winner requests).
  // Same event as the CHK-COVER label hold_to_other, now also a covergroup bin.
  cp_moved: coverpoint moved_from_hold { bins moved = {1}; }
  // COV-GNT-SKIP: requestors the scan passed over before reaching the winner although they
  // were requesting, because their credit was 0 (MAS §6.3: eligibility needs req AND credit).
  // Counted from the tracker's credits between the pointer and the winner in scan order. Both
  // a grant with no such requestor and a grant that skipped at least one are goals; the SVA
  // cover WC_SKIPPED[i] counts the same event per requestor.
  cp_skip_dry: coverpoint n_skipped_dry { bins none = {0}; bins skipped = {[1:$]}; }
endgroup

// ---------------------------------------------------------------------------------------
// COV-PRIO: priority sideband (MAS §6.1, §11.1)
// ---------------------------------------------------------------------------------------
covergroup wrr_prio_cg with function sample(int unsigned id, int unsigned value, bit with_ack, bit during_refill);
  option.per_instance = 1;
  option.name = "cg_prio";
  // COV-PRIO-ID / COV-PRIO-VAL: every requestor's weight written, and every weight value
  // 0..PRIO_MAX written (MAS §6.1, REQ-PRI-01). Sampled on each prio_upt cycle out of reset.
  cp_id:    coverpoint id    { bins id[] = {[0:N-1]}; }
  cp_value: coverpoint value { bins v[]  = {[0:PRIO_MAX]}; }
  // COV-PRIO-ACK: an update in the same cycle as an accepted grant (MAS §17 C; REQ-PRI-02)
  cp_with_ack: coverpoint with_ack;
  cp_refill:   coverpoint during_refill;                               // update in a cycle where the DUT shows no grant (refill)
  // COV-PRIO-REFILL: every weight value written both in an ordinary cycle and in a refill
  // cycle, where the new value must be the one the refill uses (MAS §6.1, §17 E).
  // Folded for the same Verilator reason as x_gid_acked: code = value*2 + during_refill,
  // bin vr[2v] = weight v written in an ordinary cycle, vr[2v+1] = in a refill cycle.
  x_value_refill: coverpoint value * 2 + during_refill { bins vr[] = {[0:2*PRIO_MAX+1]}; }
endgroup

// ---------------------------------------------------------------------------------------
// COV-RST: reset events (REQ-RST-01/02, MAS §10.2/§10.3)
// ---------------------------------------------------------------------------------------
covergroup wrr_reset_cg with function sample(wrr_rst_kind_e kind, wrr_rst_ctx_e ctx, bit upt_pending, bit ack_in_rst);
  option.per_instance = 1;
  option.name = "cg_reset";
  cp_kind: coverpoint kind {
    bins single_cycle = {RK_SINGLE};
    bins multi_cycle  = {RK_MULTI};
    bins glitch       = {RK_GLITCH};   // pulse covering no edge: must be ignored (REQ-RST-02)
  }
  cp_ctx: coverpoint ctx {             // what the arbiter was doing when reset arrived
    bins idle       = {RC_IDLE};
    bins grant_ack  = {RC_GRANT_ACK};
    bins grant_hold = {RC_GRANT_HOLD};
    bins refill     = {RC_REFILL};
  }
  cp_upt: coverpoint upt_pending { bins dropped_update = {1}; }   // update in the reset cycle
  cp_ack: coverpoint ack_in_rst  { bins ack_ignored    = {1}; }   // ack in the reset cycle
  // COV-RST-CTX: every kind of reset (single, multi-cycle, glitch) arriving in every
  // arbiter state, so reset recovery is shown from each FSM context (MAS §10.2, §10.3).
  x_kind_ctx: cross cp_kind, cp_ctx;
endgroup

// ---------------------------------------------------------------------------------------
// COV-TMP: temporal behaviour (durations measured in cycles)
// ---------------------------------------------------------------------------------------
covergroup wrr_hold_cg with function sample(int unsigned hold_len, int unsigned load_cls);
  option.per_instance = 1;
  option.name = "cg_hold";
  // COV-TMP-HOLD: how long a grant was held before acceptance (MAS §6.2). Sampled when a
  // held grant is finally accepted, so a value is a completed hold, never a partial one.
  cp_hold: coverpoint hold_len { bins one = {1}; bins short = {[2:3]}; bins long = {[4:15]}; bins very_long = {[16:$]}; }
  // COV-TMP-HOLDxLOAD: number of requestors when the held grant was accepted (a grant needs at
  // least one: 1 one, 2 few, 3 all_but_one, 4 all, same classes as cp_nreq)
  cp_load: coverpoint load_cls { bins one = {1}; bins few = {2}; bins all_but_one = {3}; bins all = {4}; }
  x_hold_load: cross cp_hold, cp_load;   // every hold length under light and full load
endgroup

covergroup wrr_wait_cg with function sample(int unsigned id, int unsigned wait_len, int unsigned wcls);
  option.per_instance = 1;
  option.name = "cg_wait";
  // COV-TMP-WAIT: progressing cycles a requestor waited before its acked grant, against
  // the bound derived in testplan.md §1.2 (REQ-LIVE-01).
  cp_wait: coverpoint wait_len {
    bins immediate    = {0};
    bins within_pass  = {[1:N-1]};                               // inside one pointer pass
    bins within_round = {[N:(N-1)*CREDIT_MAX]};                  // other requestors spending credits
    bins worst_case   = {[(N-1)*CREDIT_MAX+1:STARVE_BOUND-1]};   // refill needed first
    bins at_bound     = {STARVE_BOUND};                          // the tight worst case itself (TS-09)
    illegal_bins starved = {[STARVE_BOUND+1:$]};
  }
  // COV-WAIT-WHO: waits seen by low- and high-numbered requestors, so the bound is not
  // only exercised on the requestors next to the pointer start (MAS §6.3).
  cp_waiter: coverpoint id { bins lo = {[0:N/2-1]}; bins hi = {[N/2:N-1]}; }
  // COV-WAIT-WHO (cross): every wait class, the bound itself included, reached by a
  // low-numbered and by a high-numbered requestor. TS-09 drives the worst case for a
  // requestor in each half (testplan §6). The starved bin stays illegal in every cell.
  x_wait_who: cross cp_wait, cp_waiter;
  // COV-WAITxWEIGHT: the waiter's own weight class when its acked grant arrives (0 zero,
  // 1 low, 2 high, 3 max, same classes as cp_prio). The bound does not depend on the waiter's
  // weight. Folded (code = wait_class*4 + weight class). The claim is scoped to what is
  // binned: the three classes below one full round (immediate, within one pass, within one
  // round) are crossed with every weight class, so the bound is shown to hold for a waiter of
  // any weight there. The two tail classes are separate bins but NOT crossed with weight:
  // worst_case (beyond one round, below the bound) and at_bound (the tight case) are reached
  // by TS-09, whose construction fixes every weight at the maximum (testplan §1.2), so their
  // weight cells other than max are not claimed as covered.
  cp_wclass: coverpoint wcls { bins zero = {0}; bins low = {1}; bins high = {2}; bins max = {3}; }
  cp_wait_weight: coverpoint ((wait_len == 0) ? 0 : (wait_len <= N-1) ? 1 : (wait_len <= (N-1)*CREDIT_MAX) ? 2 :
                              (wait_len < STARVE_BOUND) ? 3 : (wait_len == STARVE_BOUND) ? 4 : 5) * 4 + wcls {
    bins immediate[]    = {[0:3]};
    bins within_pass[]  = {[4:7]};
    bins within_round[] = {[8:11]};
    bins worst_case     = {[12:15]};   // beyond one round, below the bound (any weight, not crossed)
    bins at_bound       = {[16:19]};   // the tight case itself (TS-09; any weight, not crossed)
    ignore_bins starved = {[20:23]};   // already illegal in cp_wait
  }
endgroup

covergroup wrr_refill_cg with function sample(int unsigned spacing);
  option.per_instance = 1;
  option.name = "cg_refill";
  // COV-TMP-REFILL: cycles between consecutive refill (no-grant) cycles out of reset
  cp_spacing: coverpoint spacing {
    bins back_to_back = {1};
    bins short        = {[2:N]};
    bins mid_range    = {[N+1:N*CREDIT_MAX]};
    bins long         = {[N*CREDIT_MAX+1:$]};
  }
endgroup

class wrr_coverage extends uvm_subscriber #(wrr_pred_item);
  `uvm_component_utils(wrr_coverage)
  wrr_cycle_cg  cg_cycle;
  wrr_grant_cg  cg_grant;
  wrr_prio_cg   cg_prio;
  wrr_reset_cg  cg_reset;
  wrr_hold_cg   cg_hold;
  wrr_wait_cg   cg_wait;
  wrr_refill_cg cg_refill;
  int unsigned  n_cycle, n_grant, n_prio, n_reset, n_hold, n_wait, n_refill;
  wrr_env_cfg   cfg;
  // Named scenario events (CHK-COVER). Each is keyed on spec-level state in the same
  // sample as the covergroups; tests list the ones they must reach in cfg.req_covers.
  int unsigned  hits [string];
  wrr_event_e   prev_ev = EV_RESET;
  int unsigned  prev_hold_id;
  bit           prev_hold;
  function void hit(string name); if (hits.exists(name)) hits[name]++; else hits[name] = 1; endfunction

  // Pin-derived round-position tracker (header note). Same state-update rules as MAS §6.2/§6.3,
  // §10.2, applied to what the DUT DID (observed grant and ack), not to a prediction.
  bit [PRIORITY_W-1:0] tk_prio [N];     // last weight written per requestor (prio_upt)
  bit [PRIORITY_W-1:0] tk_refw [N];     // weight each credit was last refilled from
  int unsigned         tk_credit [N];   // credits left this round (saturates at 0)
  bit [ID_BITS-1:0]    tk_ptr;          // pointer: one past the last accepted grant
  bit                  tk_valid;        // a reset has been sampled high
  bit                  trk_sync;        // DUT grant == model grant in every cycle since the last reset
  int unsigned         n_trk_checks, n_trk_err;   // CHK-COV-TRACK compares and failures
  // temporal trackers
  int unsigned  hold_run;          // consecutive hold cycles on the current grant
  bit [ID_BITS-1:0] hold_id;       // requestor the current hold run belongs to
  int unsigned  wait_prog [N];     // progressing cycles waited per requestor (same rule as A_LIVE)
  int unsigned  since_refill;      // cycles since the last refill cycle
  bit           refill_seen;
  int unsigned  rst_run;           // consecutive reset cycles
  wrr_rst_ctx_e last_ctx;
  bit           rst_upt, rst_ack;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    cg_cycle = new(); cg_grant = new(); cg_prio = new(); cg_reset = new();
    cg_hold = new(); cg_wait = new(); cg_refill = new();
    foreach (tk_prio[i]) begin tk_prio[i] = '0; tk_refw[i] = '0; tk_credit[i] = 1; end
  endfunction

  // +SB_ONLY (scripts/mutate.sh scoreboard-alone pass only): no covergroup is sampled. An
  // illegal_bins hit calls $stop, which ends the run in the same cycle, before the scoreboard
  // has compared it; muting coverage lets the scoreboard's own verdict be measured. Never
  // used for a sign-off run (the test prints a warning, and CHK-COVER then fails).
  bit sb_only = $test$plusargs("SB_ONLY");

  function void write(wrr_pred_item p);
    wrr_cycle_item t = p.obs;
    wrr_event_e    ev;
    wrr_upt_ev_e   ue;
    bit            moved_now;
    int unsigned   load_cls_now;
    // The grant the DUT actually showed, looked up in the pin-derived tracker (tk_*), not in
    // the predictor. These are locals: the broadcast item p is read, never written.
    bit                  obs_found = !$isunknown(t.gnt_w) && $onehot(t.gnt_w);
    bit [ID_BITS-1:0]    obs_id = '0;
    bit [CREDIT_W-1:0]   credit_of_obs = '0;
    bit [PRIORITY_W-1:0] refill_prio_of_obs = '0;
    bit                  obs_req = 1'b0;
    bit                  upt_hits_obs;
    int unsigned         gshape;
    if (sb_only) return;
    if (t.rst === 1'b1) tk_valid = 1'b1;
    if (!tk_valid) return;   // power-up cycles before the first reset: no defined state to bin
    // CHK-COV-TRACK (header note): while the DUT has shown the model's grant in every cycle
    // since the last reset, the pin-derived tracker and the predictor have seen the same
    // grants, acks, refills and updates, so their state must be identical. A difference is a
    // coverage-model error (the tracker restated a rule wrongly), not a DUT error. Once the DUT
    // diverges, the scoreboard owns the failure and the compare pauses until the next reset.
    if (!t.rst && trk_sync && p.model_valid) begin
      n_trk_checks++;
      if (tk_ptr != p.ptr_before) begin
        n_trk_err++;
        `uvm_error("CHK-COV-TRACK", $sformatf("@%0d tracker pointer %0d != predictor pointer %0d", t.cycle, tk_ptr, p.ptr_before))
      end
      for (int j = 0; j < N; j++)
        if (tk_credit[j] != int'(p.credit_snap[j]) || tk_refw[j] != p.refill_prio_snap[j]) begin
          n_trk_err++;
          `uvm_error("CHK-COV-TRACK", $sformatf("@%0d requestor %0d: tracker credit %0d / refill weight %0d != predictor %0d / %0d",
                                                 t.cycle, j, tk_credit[j], tk_refw[j], p.credit_snap[j], p.refill_prio_snap[j]))
          break;
        end
    end
    if (!t.rst && t.gnt_w !== p.exp_gnt_w) trk_sync = 1'b0;
    if (obs_found) begin
      for (int k = 0; k < N; k++) if (t.gnt_w[k]) obs_id = k[ID_BITS-1:0];
      credit_of_obs      = CREDIT_W'(tk_credit[obs_id]);
      refill_prio_of_obs = tk_refw[obs_id];
      obs_req            = t.req[obs_id];
    end
    gshape       = $isunknown(t.gnt_w) ? 2 : (t.gnt_w == '0) ? 0 : $onehot(t.gnt_w) ? 1 : 2;
    upt_hits_obs = t.prio_upt && obs_found && (t.prio_id == obs_id);
    if (t.rst)                   ev = EV_RESET;
    else if (obs_found && t.ack) ev = EV_GRANT_ACK;
    else if (obs_found)          ev = EV_GRANT_HOLD;
    else if (t.req != 0)         ev = EV_REFILL_REQ;
    else                         ev = EV_IDLE;
    if (!t.prio_upt) ue = UE_NOUPT;
    else case (ev)
      EV_IDLE:       ue = UE_UPT_IDLE;
      EV_GRANT_ACK:  ue = UE_UPT_GRANT_ACK;
      EV_GRANT_HOLD: ue = UE_UPT_GRANT_HOLD;
      EV_REFILL_REQ: ue = UE_UPT_REFILL;
      default:       ue = UE_UPT_RESET;
    endcase
    begin
      int unsigned nr = $countones(t.req);
      int unsigned nc = (nr == 0) ? 0 : (nr == 1) ? 1 : (nr == N) ? 4 : (nr == N-1) ? 3 : 2;
      // Shape and id-match are sampled out of reset only; id-match only with a one-hot grant
      // (the bins of a reset cycle would describe the reset values, which A_RST_OUT checks).
      cg_cycle.sample(ev, int'(ev), nr, int'(ev) * 5 + nc, ue, upt_hits_obs && !t.rst,
                      t.ack && !obs_found && !t.rst,
                      t.rst ? 0 : gshape, t.rst || !obs_found || (t.gnt_id == obs_id));
      load_cls_now = nc;
    end
    n_cycle++;
    case (ev)
      EV_GRANT_HOLD: hit("hold");
      EV_REFILL_REQ: hit("refill_req");
      EV_IDLE:       hit("idle");
      EV_RESET:      hit("reset");
      default: ;
    endcase
    if (prev_ev == EV_RESET && (ev == EV_GRANT_ACK || ev == EV_GRANT_HOLD)) hit("reset_to_grant");
    case (ue)
      UE_UPT_GRANT_ACK:  hit("upt_with_ack");
      UE_UPT_GRANT_HOLD: hit("upt_hold");
      UE_UPT_REFILL:     hit("upt_refill");
      UE_UPT_RESET:      hit("upt_during_reset");
      default: ;
    endcase
    if (upt_hits_obs && !t.rst) hit("upt_hits_winner");
    if (t.ack && !obs_found && !t.rst) hit("ack_no_gnt");
    moved_now = !t.rst && obs_found && prev_hold && obs_id != prev_hold_id;
    if (moved_now) hit("hold_to_other");   // held grant moved (grantee withdrew)
    prev_hold    = !t.rst && obs_found && !t.ack;
    prev_hold_id = obs_id;
    prev_ev      = ev;

    // ---- COV-RST: classify reset events. A real reset is sampled when it ends (so the
    // single/multi length is known). A glitch is sampled in the cycle it occurred in.
    if (t.rst) begin
      if (rst_run == 0) begin rst_upt = t.prio_upt; rst_ack = t.ack; end
      rst_run++;
    end else begin
      if (rst_run != 0) begin
        cg_reset.sample(rst_run == 1 ? RK_SINGLE : RK_MULTI, last_ctx, rst_upt, rst_ack); n_reset++;
        if (rst_run > 1) hit("rst_multi");
        case (last_ctx)   // if/case, not ?: (Verilator pads ?: string literals to equal width)
          RC_IDLE:       hit("rst_ctx_idle");
          RC_GRANT_ACK:  hit("rst_ctx_grant_ack");
          RC_GRANT_HOLD: hit("rst_ctx_grant_hold");
          default:       hit("rst_ctx_refill");
        endcase
      end
      rst_run = 0;
      if (t.rst_glitch) begin   // context = this cycle's own outcome (the glitch fell inside it)
        wrr_rst_ctx_e gctx;
        case (ev)
          EV_GRANT_ACK:  gctx = RC_GRANT_ACK;
          EV_GRANT_HOLD: gctx = RC_GRANT_HOLD;
          EV_REFILL_REQ: gctx = RC_REFILL;
          default:       gctx = RC_IDLE;
        endcase
        cg_reset.sample(RK_GLITCH, gctx, t.prio_upt, t.ack); n_reset++;
        hit("glitch");
      end
    end

    // ---- COV-GNT: the grant the DUT shows, looked up in model state
    if (!t.rst && obs_found) begin
      int unsigned     d   = (int'(obs_id) + N - int'(tk_ptr)) % N;
      int unsigned     c   = credit_of_obs;
      int unsigned     w   = refill_prio_of_obs;
      wrr_credit_rel_e rel;
      int unsigned     pc;
      int unsigned     n_dry;
      if (c == 0)               rel = CR_ZERO;
      else if (c > w + 1)       rel = CR_OVER;
      else if (w == 0)          rel = CR_SINGLE;
      else if (c == w + 1)      rel = CR_FULL;
      else if (c == 1)          rel = CR_LAST;
      else                      rel = CR_PARTIAL;
      pc = (w == 0) ? 0 : (w <= PRIO_MAX/2) ? 1 : (w < PRIO_MAX) ? 2 : 3;
      n_dry = 0;
      for (int unsigned k = 0; k < d; k++) begin
        int unsigned j = (int'(tk_ptr) + k) % N;
        if (t.req[j] && tk_credit[j] == 0) n_dry++;
      end
      cg_grant.sample(obs_id, d, obs_id < tk_ptr, c, w, rel, pc * 8 + int'(rel), t.ack,
                      obs_req, moved_now, n_dry);
      if (n_dry > 0) hit("skip_dry");
      if (obs_id < tk_ptr) hit("wrap");
      if (w == 0)        hit("prio_zero_grant");
      if (w == PRIO_MAX) hit("prio_max_grant");
      if (t.req == '1 && t.ack) hit("all_req_grant");
      n_grant++;
    end
    if (t.prio_upt && !t.rst) begin
      cg_prio.sample(t.prio_id, t.prio, t.ack, !obs_found);
      n_prio++;
    end

    // ---- COV-TMP
    if (t.rst) begin
      hold_run = 0; refill_seen = 0; since_refill = 0;
      foreach (wait_prog[i]) wait_prog[i] = 0;
    end else begin
      // hold duration, sampled when a held grant is finally accepted
      // A hold run belongs to one requestor: if the held grant moves to another requestor
      // (a request withdrawn, or the AMB-09 override), the old run ends unsampled (it was
      // never accepted) and a new run starts for the new requestor.
      if (obs_found && !t.ack && hold_run != 0 && obs_id != hold_id) begin hold_run = 0; hit("hold_moved"); end
      if (obs_found && !t.ack) begin hold_run++; hold_id = obs_id; if (hold_run == 4) hit("long_hold"); end
      else begin
        if (obs_found && t.ack && hold_run != 0 && obs_id == hold_id) begin cg_hold.sample(hold_run, load_cls_now); n_hold++; end
        hold_run = 0;
      end
      // wait latency, sampled on each acked grant
      for (int i = 0; i < N; i++) begin
        if (obs_found && t.ack && obs_id == i) begin
          if (t.req[i]) begin
            begin
              int unsigned wv = tk_prio[i];
              cg_wait.sample(i, wait_prog[i], (wv == 0) ? 0 : (wv <= PRIO_MAX/2) ? 1 : (wv < PRIO_MAX) ? 2 : 3);
            end
            n_wait++;
            if (wait_prog[i] > (N - 1) * CREDIT_MAX) hit("worst_wait");
          end
          wait_prog[i] = 0;
        end else if (!t.req[i]) wait_prog[i] = 0;
        else if (!obs_found || t.ack) wait_prog[i]++;
      end
      // refill spacing
      since_refill++;
      if (!obs_found) begin
        if (refill_seen) begin cg_refill.sample(since_refill); n_refill++; end
        refill_seen = 1; since_refill = 0;
      end
    end
    // ---- tracker update at this edge (after every group has sampled the state of this cycle)
    if (t.rst !== 1'b0) begin
      foreach (tk_prio[i]) begin tk_prio[i] = '0; tk_refw[i] = '0; tk_credit[i] = 1; end
      tk_ptr = '0;
      trk_sync = 1'b1;   // tracker and predictor both restart from the reset state
    end else begin
      if (obs_found && t.ack) begin
        if (tk_credit[obs_id] != 0) tk_credit[obs_id]--;
        tk_ptr = ID_BITS'((int'(obs_id) + 1) % N);
      end else if (obs_found && wrr_sva_pkg::AMB09_PTR_ON_UNACKED) begin
        tk_ptr = ID_BITS'((int'(obs_id) + 1) % N);
      end else if (!obs_found) begin   // observed refill cycle
        foreach (tk_refw[j]) begin
          tk_refw[j]   = PRIORITY_W'(wrr_sva_pkg::refill_weight(t.prio_upt, t.prio_id, t.prio, j, tk_prio[j]));
          tk_credit[j] = int'(tk_refw[j]) + 1;
        end
        if (wrr_sva_pkg::AMB02_PTR_ADV_ON_REFILL) tk_ptr = ID_BITS'((int'(tk_ptr) + 1) % N);
      end
      if (t.prio_upt) tk_prio[t.prio_id] = t.prio;
    end
    // context for the next reset classification
    case (ev)
      EV_GRANT_ACK:  last_ctx = RC_GRANT_ACK;
      EV_GRANT_HOLD: last_ctx = RC_GRANT_HOLD;
      EV_REFILL_REQ: last_ctx = RC_REFILL;
      EV_IDLE:       last_ctx = RC_IDLE;
      default: ;    // keep the pre-reset context during a multi-cycle reset
    endcase
  endfunction

  // CHK-COVER: every scenario event the test names in cfg.req_covers was reached.
  function void check_phase(uvm_phase phase);
    if (cfg != null) foreach (cfg.req_covers[k])
      if (!hits.exists(cfg.req_covers[k]))
        `uvm_error("CHK-COVER", $sformatf("required coverage event '%s' was never reached", cfg.req_covers[k]))
  endfunction

  static wrr_coverage inst;   // read by tb_top's final block (dump_fcov)
  bit dumped;

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    inst = this;
  endfunction

  // Same FCOV lines as report_phase, printed with $display from tb_top's final block when the
  // report phase did not run (a $fatal or a timeout ends the run before it).
  function void dump_fcov(string where);
    if (dumped) return;
    $display("FCOV[%s] cg_cycle samples=%0d pct=%0.1f",  where, n_cycle,  cg_cycle.get_inst_coverage());
    $display("FCOV[%s] cg_grant samples=%0d pct=%0.1f",  where, n_grant,  cg_grant.get_inst_coverage());
    $display("FCOV[%s] cg_prio samples=%0d pct=%0.1f",   where, n_prio,   cg_prio.get_inst_coverage());
    $display("FCOV[%s] cg_reset samples=%0d pct=%0.1f",  where, n_reset,  cg_reset.get_inst_coverage());
    $display("FCOV[%s] cg_hold samples=%0d pct=%0.1f",   where, n_hold,   cg_hold.get_inst_coverage());
    $display("FCOV[%s] cg_wait samples=%0d pct=%0.1f",   where, n_wait,   cg_wait.get_inst_coverage());
    $display("FCOV[%s] cg_refill samples=%0d pct=%0.1f", where, n_refill, cg_refill.get_inst_coverage());
  endfunction

  function void report_phase(uvm_phase phase);
    string ev_list = "";
    dumped = 1;   // report_phase printed the FCOV lines; the final block stays quiet
    foreach (hits[k]) ev_list = {ev_list, $sformatf(" %s=%0d", k, hits[k])};
    `uvm_info("COV", {"EVENTS", ev_list}, UVM_NONE)
    `uvm_info("COV", $sformatf("CHK-COV-TRACK tracker-vs-predictor compares=%0d errors=%0d", n_trk_checks, n_trk_err), UVM_NONE)
    `uvm_info("COV", $sformatf("FCOV cg_cycle samples=%0d pct=%0.1f",  n_cycle,  cg_cycle.get_inst_coverage()),  UVM_NONE)
    `uvm_info("COV", $sformatf("FCOV cg_grant samples=%0d pct=%0.1f",  n_grant,  cg_grant.get_inst_coverage()),  UVM_NONE)
    `uvm_info("COV", $sformatf("FCOV cg_prio samples=%0d pct=%0.1f",   n_prio,   cg_prio.get_inst_coverage()),   UVM_NONE)
    `uvm_info("COV", $sformatf("FCOV cg_reset samples=%0d pct=%0.1f",  n_reset,  cg_reset.get_inst_coverage()),  UVM_NONE)
    `uvm_info("COV", $sformatf("FCOV cg_hold samples=%0d pct=%0.1f",   n_hold,   cg_hold.get_inst_coverage()),   UVM_NONE)
    `uvm_info("COV", $sformatf("FCOV cg_wait samples=%0d pct=%0.1f",   n_wait,   cg_wait.get_inst_coverage()),   UVM_NONE)
    `uvm_info("COV", $sformatf("FCOV cg_refill samples=%0d pct=%0.1f", n_refill, cg_refill.get_inst_coverage()), UVM_NONE)
  endfunction
endclass
