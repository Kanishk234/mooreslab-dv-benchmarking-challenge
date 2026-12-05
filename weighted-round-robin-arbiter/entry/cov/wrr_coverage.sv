// wrr_coverage.sv - functional coverage model (transaction level), sampled once per
// clock from the predictor's view of the cycle (pins + model context such as the
// pointer position). COV-* IDs are referenced from testplan.md.

typedef enum {EV_IDLE, EV_GRANT_ACK, EV_GRANT_HOLD, EV_REFILL_REQ, EV_RESET} wrr_event_e;

// COV-CYC: what happened in each cycle
covergroup wrr_cycle_cg with function sample(wrr_event_e ev, int unsigned nreq, bit ack, bit prio_upt,
                                             bit upt_hits_winner, bit ack_without_gnt);
  option.per_instance = 1;
  // COV-CYC-EVENT: the arbiter's per-cycle outcomes (MAS §8.2 ARBITRATION/REPLENISH)
  cp_event: coverpoint ev {
    bins idle       = {EV_IDLE};        // no requests (refill with nobody asking)
    bins grant_ack  = {EV_GRANT_ACK};
    bins grant_hold = {EV_GRANT_HOLD};  // grant not accepted -> must be held
    bins refill_req = {EV_REFILL_REQ};  // requests present but all credits spent
    bins reset      = {EV_RESET};
  }
  // COV-CYC-LOAD: number of simultaneous requestors
  cp_nreq: coverpoint nreq {
    bins none   = {0};
    bins one    = {1};
    bins few    = {[2:3]};
    bins some   = {[4:N/2]};
    bins many   = {[N/2+1:N-1]};
    bins all    = {N};
  }
  // COV-CYC-UPT: priority update coinciding with each kind of cycle (MAS §5, §6.1, §17 C/E)
  cp_upt: coverpoint prio_upt;
  x_upt_event: cross cp_upt, cp_event {
    ignore_bins no_upt_reset = binsof(cp_event.reset);
  }
  // COV-CYC-UPTWIN: update to the requestor being granted in that same cycle
  cp_upt_win: coverpoint upt_hits_winner { bins hit = {1}; }
  // COV-CYC-ILLACK: ack with nothing granted (MAS §16.2 "illegal_ack")
  cp_ack_no_gnt: coverpoint ack_without_gnt { bins seen = {1}; }
  x_load_event: cross cp_nreq, cp_event {
    ignore_bins impossible_idle   = binsof(cp_nreq) intersect {[1:N]} && binsof(cp_event.idle);
    ignore_bins impossible_grant0 = binsof(cp_nreq.none) && (binsof(cp_event.grant_ack) || binsof(cp_event.grant_hold) || binsof(cp_event.refill_req));
    ignore_bins rst               = binsof(cp_event.reset);
  }
endgroup

// COV-GNT: every grant decision
covergroup wrr_grant_cg with function sample(int unsigned gid, int unsigned dist_from_ptr, bit wrapped,
                                             int unsigned credit, int unsigned prio);
  option.per_instance = 1;
  cp_gid: coverpoint gid { bins id[] = {[0:N-1]}; }                    // COV-GNT-ID: every requestor wins
  cp_dist: coverpoint dist_from_ptr {                                  // COV-GNT-SCAN: how far the scan went
    bins at_ptr = {0}; bins near = {[1:3]}; bins far = {[4:N-2]}; bins last = {N-1};
  }
  cp_wrap: coverpoint wrapped;                                         // COV-GNT-WRAP: scan wrapped past N-1
  cp_credit: coverpoint credit {                                       // COV-GNT-CREDIT: credit left at grant
    bins last_credit = {1}; bins two = {2}; bins mid = {[3:15]}; bins max = {16};
    illegal_bins zero = {0};                                           // a zero-credit requestor is never eligible
  }
  cp_prio: coverpoint prio { bins zero = {0}; bins low = {[1:7]}; bins high = {[8:14]}; bins max = {15}; }
  x_prio_credit: cross cp_prio, cp_credit {
    ignore_bins impossible = binsof(cp_prio.zero) && binsof(cp_credit) intersect {[2:16]};
  }
endgroup

// COV-PRIO: priority sideband (MAS §6.1, §11.1)
covergroup wrr_prio_cg with function sample(int unsigned id, int unsigned value, bit with_ack, bit during_refill);
  option.per_instance = 1;
  cp_id:    coverpoint id    { bins id[] = {[0:N-1]}; }
  cp_value: coverpoint value { bins v[]  = {[0:(2**PRIORITY_W)-1]}; }
  cp_with_ack: coverpoint with_ack;
  cp_refill:   coverpoint during_refill;                               // pending update used by the refill
  x_value_refill: cross cp_value, cp_refill;
endgroup

class wrr_coverage extends uvm_subscriber #(wrr_pred_item);
  `uvm_component_utils(wrr_coverage)
  wrr_cycle_cg cg_cycle;
  wrr_grant_cg cg_grant;
  wrr_prio_cg  cg_prio;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    cg_cycle = new(); cg_grant = new(); cg_prio = new();
  endfunction

  function void write(wrr_pred_item p);
    wrr_cycle_item t = p.obs;
    wrr_event_e ev;
    int unsigned d;
    if (t.rst)                    ev = EV_RESET;
    else if (p.exp_found && t.ack) ev = EV_GRANT_ACK;
    else if (p.exp_found)          ev = EV_GRANT_HOLD;
    else if (t.req != 0)           ev = EV_REFILL_REQ;
    else                           ev = EV_IDLE;
    cg_cycle.sample(ev, $countones(t.req), t.ack, t.prio_upt, p.upt_hits_winner,
                    t.ack && !p.exp_found && !t.rst);
    if (p.exp_found && !t.rst) begin
      d = (p.exp_gnt_id + N - p.ptr_before) % N;
      cg_grant.sample(p.exp_gnt_id, d, p.exp_gnt_id < p.ptr_before, p.credit_of_winner, p.prio_of_winner);
    end
    if (t.prio_upt && !t.rst)
      cg_prio.sample(t.prio_id, t.prio, t.ack, p.refill);
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("COV", $sformatf("cg_cycle=%0.1f%% cg_grant=%0.1f%% cg_prio=%0.1f%% (informational)",
              cg_cycle.get_inst_coverage(), cg_grant.get_inst_coverage(), cg_prio.get_inst_coverage()), UVM_NONE)
  endfunction
endclass
