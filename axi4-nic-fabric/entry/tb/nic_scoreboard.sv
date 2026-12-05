// nic_scoreboard.sv - transaction tracking across all nine ports.
//
// Expected behaviour is derived from the MAS only: the target manager from the address
// map (§6), the manager-side ID from the port index and the 4-bit ID (§10), response
// codes (§8.4), ordering (§8.3), and byte-exact data (§1, §9).
//
// Checks (IDs used in testplan.md):
//   CHK-ROUTE        a manager-side AW/AR with no matching request from the port its ID names
//                    to that manager (misrouted, duplicated or invented)
//   CHK-ID-EXT       manager-side ID upper bits not zero, or port index out of range (§10)
//   CHK-ATTR         forwarded address / burst / lock / cache / prot / qos differ from the
//                    request; length/size differ for a burst that must pass through unmerged (§9)
//   CHK-DECERR-FWD   a request to an unmapped address reached a manager port (§6)
//   CHK-B / CHK-R    response on a subordinate port with no outstanding transaction of that ID
//   CHK-RESP         BRESP / RRESP differ from the expected OKAY / SLVERR / DECERR (§6, §8.4)
//   CHK-RLAST        RLAST not on the last beat of the burst, as seen at the subordinate port
//   CHK-WDATA        after B OKAY, target memory differs from the written bytes (§9)
//   CHK-NOWRITE      an erroring write (SLVERR / DECERR) changed target memory
//   CHK-RDATA        read data differs from the reference memory (bytes with an overlapping
//                    write in flight are not compared)
//   CHK-ORDER        same-ID, same-manager responses returned out of order (§8.3); detected as
//                    a response for a transaction whose target has not responded yet
//   CHK-DRAIN        transactions still outstanding at the end of the test
//   CHK-NONVACUOUS   per-test floors
`uvm_analysis_imp_decl(_evt)

class nic_scoreboard extends uvm_component;
  `uvm_component_utils(nic_scoreboard)
  uvm_analysis_imp_evt #(nic_beat_evt, nic_scoreboard) evt_imp;
  uvm_analysis_port #(nic_txn)      done_ap;    // completed transactions -> coverage
  nic_env_cfg cfg;
  nic_mem     mem;

  nic_txn       wr_out[S_COUNT][$];     // outstanding writes per port, in AW order
  nic_txn       rd_out[S_COUNT][$];
  nic_txn       w_pend[S_COUNT][$];     // writes still collecting W beats on the subordinate port
  int unsigned  w_beat[S_COUNT];
  nic_beat_evt  w_early[S_COUNT][$];    // W beats accepted before their AW (legal in AXI4, AMB-07)

  bit [7:0]     refm[bit [39:0]];        // reference memory
  int unsigned  pend[bit [39:0]];        // writes in flight covering a byte
  int unsigned  wr_done_cyc[bit [39:0]]; // cycle the latest write to a byte completed
  bit           amb[bit [39:0]];         // byte had two overlapping writes in flight: final value not defined by AXI (AMB-08)

  int unsigned  n_wr, n_rd, n_bytes, n_skipped, n_decerr, n_slverr, n_mism, n_fwd;
  nic_ctl_vif_t ctl;                     // clock for the end-of-cycle flush (set by the env)
  nic_beat_evt  cyc_q[$];               // events sampled at the current posedge, not yet processed
  bit           trace;                   // +SB_TRACE: log every event as it is processed (debug aid)
  nic_beat_evt  parked[$];              // manager-side AW/AR seen before the subordinate handshake (AMB-09)
  // Cycles a parked request may wait for its subordinate handshake. The fabric accepts an AW only
  // after the previous write burst on that port has finished its W beats, which under random
  // back-pressure on a 256-beat burst can take well over 1000 cycles (AMB-09). Anything still
  // parked at end of test is reported regardless (check_phase).
  localparam int unsigned PARK_MAX = 4096;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    evt_imp = new("evt_imp", this); done_ap = new("done_ap", this);
    trace = $test$plusargs("SB_TRACE");
  endfunction

  function void err(string id, string msg); n_mism++; `uvm_error(id, msg) endfunction

  function bit [7:0] ref_rd(bit [39:0] a); return refm.exists(a) ? refm[a] : init_byte(a); endfunction

  function int unsigned outstanding(int p); return wr_out[p].size() + rd_out[p].size(); endfunction
  // Diagnostic for drain timeouts: every transaction still waiting, with its progress.
  function void dump_outstanding();
    for (int p = 0; p < S_COUNT; p++) begin
      foreach (wr_out[p][i]) `uvm_info("SB-OUTSTANDING", $sformatf("%s accepted @%0d forwarded=%0b target_responded=%0b w_beats_pending=%0b",
                                     wr_out[p][i].convert2string(), wr_out[p][i].accept_cycle, wr_out[p][i].fwd_seen, wr_out[p][i].responded,
                                     (w_pend[p].size() && w_pend[p][0] == wr_out[p][i])), UVM_NONE)
      foreach (rd_out[p][i]) `uvm_info("SB-OUTSTANDING", $sformatf("%s accepted @%0d forwarded=%0b target_responded=%0b beats_done=%0d",
                                     rd_out[p][i].convert2string(), rd_out[p][i].accept_cycle, rd_out[p][i].fwd_seen, rd_out[p][i].responded,
                                     rd_out[p][i].beats_done), UVM_NONE)
    end
    foreach (parked[i]) `uvm_info("SB-OUTSTANDING", $sformatf("parked manager-side request %s", parked[i].convert2string()), UVM_NONE)
  endfunction
  function int unsigned total_outstanding();
    int unsigned n = 0;
    for (int p = 0; p < S_COUNT; p++) n += outstanding(p);
    return n;
  endfunction

  // All bytes a burst may touch (used for the in-flight write set).
  function void burst_span(nic_txn t, ref bit [39:0] q[$]);
    for (int b = 0; b <= t.len; b++) begin
      bit [39:0] first; int cnt;
      beat_bytes(t.addr, t.len, t.size, t.burst, b, first, cnt);
      for (int k = 0; k < cnt; k++) q.push_back(first + k);
    end
  endfunction

  // The crossbar can pass a request or a response through in the same cycle it is accepted, so
  // the two monitors report cause and effect at the same posedge in arbitrary order. Events are
  // buffered (the monitors sample at the falling edge) and processed once per cycle, at the
  // rising edge that completes those handshakes, in causal order:
  // subordinate AW/AR, subordinate W, manager AW/AR, manager W, manager B/R, subordinate B/R.
  function void write_evt(nic_beat_evt e);
    if (e.kind == EV_RST) begin if (trace) `uvm_info("SB-TRACE", $sformatf("reset @%0d (%0d buffered events dropped)", e.cycle, cyc_q.size()), UVM_NONE) cyc_q.delete(); on_reset(); return; end
    cyc_q.push_back(e);
  endfunction

  static function int causal_rank(nic_beat_evt e);
    int r = (e.kind == EV_AW || e.kind == EV_AR) ? 0 : (e.kind == EV_W) ? 1 : 2;
    if (r == 2) return e.mgr_side ? 4 : 5;      // responses: manager side first
    return e.mgr_side ? r + 2 : r;              // requests: subordinate side first
  endfunction

  function void flush_cycle();
    nic_beat_evt q[$] = cyc_q;
    cyc_q.delete();
    for (int r = 0; r <= 5; r++)
      foreach (q[i]) if (causal_rank(q[i]) == r) begin if (trace) `uvm_info("SB-TRACE", q[i].convert2string(), UVM_NONE) if (q[i].mgr_side) on_mgr(q[i]); else on_sub(q[i]); end
    if (parked.size() && q.size()) expire_parked(q[0].cycle, 0);
  endfunction

  task run_phase(uvm_phase phase);
    forever begin @(posedge ctl.clk); if (cyc_q.size()) flush_cycle(); end
  endtask

  function void on_reset();
    for (int p = 0; p < S_COUNT; p++) begin
      foreach (wr_out[p][i]) begin bit [39:0] q[$]; burst_span(wr_out[p][i], q); foreach (q[k]) if (pend.exists(q[k]) && pend[q[k]]) pend[q[k]]--; end
      wr_out[p].delete(); rd_out[p].delete(); w_pend[p].delete(); w_beat[p] = 0; w_early[p].delete();
    end
    amb.delete();
    parked.delete();
    // Writes interrupted by reset may or may not have reached memory: resynchronise the reference.
    foreach (mem.m[a]) refm[a] = mem.m[a];
  endfunction

  function nic_txn mk_txn(nic_beat_evt e, bit is_write);
    nic_txn t = nic_txn::type_id::create("t");
    t.is_write = is_write; t.port = e.port; t.id = e.id[3:0]; t.addr = e.addr; t.len = e.len; t.size = e.size;
    t.burst = nic_burst_e'(e.burst); t.lock = e.lock; t.cache = e.cache; t.prot = e.prot; t.qos = e.qos;
    t.mgr = route(e.addr); t.accept_cycle = e.cycle;
    t.exp_resp = (t.mgr < 0) ? 2'b11 : slverr_addr(e.addr) ? 2'b10 : 2'b00;
    t.responded = (t.mgr < 0);            // the fabric answers unmapped requests itself
    return t;
  endfunction

  // ---------------- subordinate side ----------------
  function void on_sub(nic_beat_evt e);
    int p = e.port;
    nic_txn t;
    case (e.kind)
      EV_AW: begin
        bit [39:0] q[$];
        t = mk_txn(e, 1);
        wr_out[p].push_back(t); w_pend[p].push_back(t);
        claim_parked(t, EV_AW);
        burst_span(t, q);
        foreach (q[k]) begin if (pend.exists(q[k]) && pend[q[k]]) amb[q[k]] = 1; pend[q[k]]++; end
        while (w_early[p].size() && w_pend[p].size()) sub_w(p, w_early[p].pop_front());
      end
      EV_W: if (w_pend[p].size() == 0) w_early[p].push_back(e); else sub_w(p, e);   // W ahead of its AW: hold it
      EV_B: begin
        int idx = -1, any = -1;
        foreach (wr_out[p][i]) if (wr_out[p][i].id == e.id[3:0]) begin
          if (any < 0) any = i;
          if (wr_out[p][i].responded && idx < 0) idx = i;
        end
        if (any < 0) begin err("CHK-B", $sformatf("%s: no outstanding write with that ID", e.convert2string())); return; end
        if (idx < 0) begin
          err("CHK-ORDER", $sformatf("%s: returned before any target response for %s", e.convert2string(), wr_out[p][any].convert2string()));
          idx = any;
        end else if (idx != any && wr_out[p][any].mgr == wr_out[p][idx].mgr)
          err("CHK-ORDER", $sformatf("%s: answers %s ahead of the older same-ID write %s to the same manager", e.convert2string(),
              wr_out[p][idx].convert2string(), wr_out[p][any].convert2string()));
        t = wr_out[p][idx]; wr_out[p].delete(idx);
        finish_write(t, e);
      end
      EV_AR: begin
        t = mk_txn(e, 0);
        rd_out[p].push_back(t);
        claim_parked(t, EV_AR);
      end
      EV_R: begin
        int idx = -1, any = -1;
        foreach (rd_out[p][i]) if (rd_out[p][i].id == e.id[3:0]) begin
          if (any < 0) any = i;
          if ((rd_out[p][i].responded || rd_out[p][i].beats_done > 0) && idx < 0) idx = i;
        end
        if (any < 0) begin err("CHK-R", $sformatf("%s: no outstanding read with that ID", e.convert2string())); return; end
        if (idx < 0) begin
          err("CHK-ORDER", $sformatf("%s: returned before any target response for %s", e.convert2string(), rd_out[p][any].convert2string()));
          idx = any;
        end else if (idx != any && rd_out[p][any].mgr == rd_out[p][idx].mgr && rd_out[p][any].mgr >= 0)
          err("CHK-ORDER", $sformatf("%s: answers %s ahead of the older same-ID read %s to the same manager", e.convert2string(),
              rd_out[p][idx].convert2string(), rd_out[p][any].convert2string()));
        t = rd_out[p][idx];
        read_beat(t, e);
        if (t.beats_done > t.len) begin
          rd_out[p].delete(idx);
          n_rd++;
          if (t.exp_resp == 2'b11) n_decerr++; else if (t.exp_resp == 2'b10) n_slverr++;
          done_ap.write(t);
        end
      end
      default: ;
    endcase
  endfunction

  function void finish_write(nic_txn t, nic_beat_evt e);
    bit [39:0] q[$];
    t.obs_resp = e.resp;
    if (e.resp != t.exp_resp)
      err("CHK-RESP", $sformatf("%s: BRESP=%0d, expected %0d for %s", e.convert2string(), e.resp, t.exp_resp, t.convert2string()));
    burst_span(t, q);
    foreach (q[k]) begin
      if (pend[q[k]]) pend[q[k]]--;
      wr_done_cyc[q[k]] = e.cycle;
    end
    begin
      int bad = 0;
      foreach (t.wb[a]) begin
        if (amb.exists(a)) begin              // overlapping writes: no defined final value (AMB-08)
          n_skipped++;
          if (!pend.exists(a) || pend[a] == 0) begin refm[a] = mem.rd(a); amb.delete(a); end
          continue;
        end
        if (t.exp_resp == 2'b00) begin
          if (mem.rd(a) !== t.wb[a]) begin
            if (bad++ < 4) err("CHK-WDATA", $sformatf("%s: target byte %010h = %02h, written %02h", t.convert2string(), a, mem.rd(a), t.wb[a]));
          end
          refm[a] = t.wb[a];
        end else if (mem.rd(a) !== ref_rd(a)) begin
          if (bad++ < 4) err("CHK-NOWRITE", $sformatf("%s (resp %0d): target byte %010h changed to %02h", t.convert2string(), t.exp_resp, a, mem.rd(a)));
        end
      end
      t.wb.delete();
    end
    n_wr++;
    if (t.exp_resp == 2'b11) n_decerr++; else if (t.exp_resp == 2'b10) n_slverr++;
    done_ap.write(t);
  endfunction

  function void read_beat(nic_txn t, nic_beat_evt e);
    bit [39:0] first; int cnt;
    int p = t.port;
    if (t.beats_done == 0 || e.resp != t.exp_resp) t.obs_resp = e.resp;   // first beat, or the first wrong one
    if (e.resp != t.exp_resp)
      err("CHK-RESP", $sformatf("%s: RRESP=%0d, expected %0d for %s (beat %0d)", e.convert2string(), e.resp, t.exp_resp, t.convert2string(), t.beats_done));
    if (e.last != (t.beats_done == t.len))
      err("CHK-RLAST", $sformatf("%s: RLAST=%0b on beat %0d of %0d for %s", e.convert2string(), e.last, t.beats_done, t.len + 1, t.convert2string()));
    if (t.exp_resp == 2'b00) begin
      int bad = 0;
      beat_bytes(t.addr, t.len, t.size, t.burst, t.beats_done, first, cnt);
      for (int k = 0; k < cnt; k++) begin
        bit [39:0] a = first + k;
        int lane = a % S_BYTES[p];
        if ((pend.exists(a) && pend[a]) || (wr_done_cyc.exists(a) && wr_done_cyc[a] >= t.accept_cycle)) begin n_skipped++; continue; end
        if (e.data[lane*8 +: 8] !== ref_rd(a)) begin
          if (bad++ < 4) err("CHK-RDATA", $sformatf("%s: beat %0d byte %010h (lane %0d) = %02h, expected %02h", t.convert2string(),
                             t.beats_done, a, lane, e.data[lane*8 +: 8], ref_rd(a)));
        end else n_bytes++;
      end
    end
    t.beats_done++;
  endfunction

  // ---------------- manager side ----------------
  function void on_mgr(nic_beat_evt e);
    int m = e.port;
    int p = e.id[6:4];
    bit [3:0] sid = e.id[3:0];
    case (e.kind)
      EV_AW, EV_AR: begin
        bit is_w = (e.kind == EV_AW);
        int idx = -1, other = -1;
        nic_txn t;
        if (e.id[17:7] != 0 || p >= S_COUNT) begin
          err("CHK-ID-EXT", $sformatf("%s: manager-side ID must be {zeros, port[2:0], id[3:0]} with port < 6", e.convert2string()));
          return;
        end
        if (is_w) begin foreach (wr_out[p][i]) if (wr_out[p][i].id == sid && !wr_out[p][i].fwd_seen) begin
                    if (wr_out[p][i].mgr == m && idx < 0) idx = i; else if (other < 0) other = i; end
        end else  begin foreach (rd_out[p][i]) if (rd_out[p][i].id == sid && !rd_out[p][i].fwd_seen) begin
                    if (rd_out[p][i].mgr == m && idx < 0) idx = i; else if (other < 0) other = i; end
        end
        if (idx < 0) begin
          // AMB-09: the crossbar may present a request at the manager port while the same
          // request is still waiting for AWREADY/ARREADY at the subordinate port (legal: the
          // initiator holds it stable). Park it until that handshake arrives; an unmatched
          // parked request becomes a routing error after PARK_MAX cycles (expire_parked).
          parked.push_back(e);
          return;
        end
        t = is_w ? wr_out[p][idx] : rd_out[p][idx];
        t.fwd_seen = 1; n_fwd++;
        check_attr(t, e);
      end
      EV_B: begin
        foreach (wr_out[p][i]) if (wr_out[p][i].id == sid && wr_out[p][i].mgr == m && wr_out[p][i].fwd_seen && !wr_out[p][i].responded) begin
          wr_out[p][i].responded = 1; return;
        end
      end
      EV_R: begin
        foreach (rd_out[p][i]) if (rd_out[p][i].id == sid && rd_out[p][i].mgr == m && rd_out[p][i].fwd_seen && !rd_out[p][i].responded) begin
          rd_out[p][i].responded = 1; return;
        end
      end
      default: ;
    endcase
  endfunction

  // Attributes are forwarded unchanged (§8, §9). On the up-sized ports a modifiable burst
  // whose AxSIZE equals the narrow port width may be merged into wider beats, so only its
  // start address, type and sideband are compared.
  // One W beat at subordinate port p, collected into the oldest write still taking data.
  function void sub_w(int p, nic_beat_evt e);
    bit [39:0] first; int cnt;
    nic_txn t = w_pend[p][0];
    beat_bytes(t.addr, t.len, t.size, t.burst, w_beat[p], first, cnt);
    for (int k = 0; k < cnt; k++) begin
      bit [39:0] a = first + k;
      int lane = a % S_BYTES[p];
      if (e.strb[lane]) t.wb[a] = e.data[lane*8 +: 8];
    end
    if (w_beat[p] == t.len) begin void'(w_pend[p].pop_front()); w_beat[p] = 0; end else w_beat[p]++;
  endfunction

  // A request just accepted at a subordinate port: take the oldest parked manager-side
  // request with the same port, ID, kind and expected manager.
  function void claim_parked(nic_txn t, nic_ev_kind_e k);
    if (t.mgr < 0) return;
    foreach (parked[i]) if (parked[i].kind == k && parked[i].port == t.mgr && parked[i].id[6:4] == t.port && parked[i].id[3:0] == t.id) begin
      t.fwd_seen = 1; n_fwd++;
      check_attr(t, parked[i]);
      parked.delete(i);
      return;
    end
  endfunction

  // Parked requests that never found their subordinate-side handshake.
  function void expire_parked(int unsigned now, bit all);
    for (int i = parked.size() - 1; i >= 0; i--) if (all || now > parked[i].cycle + PARK_MAX) begin
      nic_beat_evt e = parked[i];
      int p = e.id[6:4];
      nic_txn t[$];
      t = (e.kind == EV_AW) ? wr_out[p].find_first(x) with (x.id == e.id[3:0] && !x.fwd_seen)
                            : rd_out[p].find_first(x) with (x.id == e.id[3:0] && !x.fwd_seen);
      if (t.size())
        err((t[0].mgr < 0) ? "CHK-DECERR-FWD" : "CHK-ROUTE", $sformatf("%s: request %s belongs to %s", e.convert2string(),
            t[0].convert2string(), (t[0].mgr < 0) ? "no manager (unmapped address)" : $sformatf("M%0d", t[0].mgr)));
      else
        err("CHK-ROUTE", $sformatf("%s: no matching %s was accepted at S%0d within %0d cycles", e.convert2string(),
            (e.kind == EV_AW) ? "write" : "read", p, PARK_MAX));
      parked.delete(i);
    end
  endfunction

  function void check_attr(nic_txn t, nic_beat_evt e);
    bit adapted = (S_BYTES[t.port] != M_BYTES);
    bit may_merge = adapted && t.cache[1] && ((1 << t.size) == S_BYTES[t.port]);
    if (e.addr != t.addr || e.burst != t.burst || e.lock != t.lock || e.prot != t.prot || e.qos != t.qos || e.cache != t.cache)
      err("CHK-ATTR", $sformatf("%s: forwarded attributes differ from %s (prot %0h qos %0h lock %0b)", e.convert2string(), t.convert2string(),
          t.prot, t.qos, t.lock));
    if (!may_merge && (e.len != t.len || e.size != t.size))
      err("CHK-ATTR", $sformatf("%s: length/size changed for %s, which must pass through unmerged", e.convert2string(), t.convert2string()));
  endfunction

  function void check_phase(uvm_phase phase);
    if (cyc_q.size()) flush_cycle();
    expire_parked(0, 1);
    for (int p = 0; p < S_COUNT; p++) begin
      foreach (wr_out[p][i]) `uvm_error("CHK-DRAIN", $sformatf("never completed: %s (forwarded=%0b)", wr_out[p][i].convert2string(), wr_out[p][i].fwd_seen))
      foreach (rd_out[p][i]) `uvm_error("CHK-DRAIN", $sformatf("never completed: %s (forwarded=%0b, %0d beats)", rd_out[p][i].convert2string(),
                                         rd_out[p][i].fwd_seen, rd_out[p][i].beats_done))
    end
    if (n_wr < cfg.min_wr)         `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d writes checked, need %0d", n_wr, cfg.min_wr))
    if (n_rd < cfg.min_rd)         `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d reads checked, need %0d", n_rd, cfg.min_rd))
    if (n_bytes < cfg.min_bytes)   `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d read bytes compared, need %0d", n_bytes, cfg.min_bytes))
    if (n_decerr < cfg.min_decerr) `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d DECERR transactions, need %0d", n_decerr, cfg.min_decerr))
    if (n_slverr < cfg.min_slverr) `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d SLVERR transactions, need %0d", n_slverr, cfg.min_slverr))
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SB", $sformatf("writes=%0d reads=%0d forwarded=%0d read_bytes_compared=%0d skipped_in_flight=%0d decerr=%0d slverr=%0d mismatches=%0d",
              n_wr, n_rd, n_fwd, n_bytes, n_skipped, n_decerr, n_slverr, n_mism), UVM_NONE)
  endfunction
endclass
