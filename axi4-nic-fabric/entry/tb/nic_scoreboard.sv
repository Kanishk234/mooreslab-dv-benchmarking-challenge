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
//   CHK-RESP         BRESP / RRESP differ from the expected response (§6, §8.4): DECERR for an
//                    unmapped address; otherwise the target's response passed through unchanged:
//                    OKAY, SLVERR (whole burst or per R beat), target DECERR, and EXOKAY for an
//                    exclusive access the target granted (AXI A7.2). Per R beat.
//   CHK-EXOKAY       EXOKAY at a subordinate port for a transaction that was not exclusive, or
//                    that the target did not answer with EXOKAY
//   CHK-B-EARLY      B accepted while its write was still collecting W beats (AXI A3.3.1)
//   CHK-RLAST        RLAST not on the last beat of the burst, as seen at the subordinate port
//   CHK-WDATA        after a successful B (OKAY / EXOKAY), target memory differs from the written bytes (§9)
//   CHK-WDATA-FWD    for every forwarded write, whatever its response (OKAY, EXOKAY, refused exclusive,
//                    SLVERR, target DECERR): the bytes strobed in the W beats at the manager port differ
//                    from the bytes strobed at the subordinate port (missing, extra or changed; §9, AXI A3.4.3)
//   CHK-RST-RESYNC   at reset, a byte a flushed write could touch holds a value that is neither its
//                    value before the write(s) nor a byte one of the flushed writes strobed (MAS §5.4)
//   CHK-WSTRB-KEEP   a byte of the burst whose WSTRB was low on every beat was changed (§9, AXI A3.4.3)
//   CHK-NOWRITE      an erroring write (SLVERR / DECERR) or a refused exclusive write changed target memory
//   CHK-RDATA        read data differs from the reference memory (bytes with an overlapping
//                    write in flight are not compared)
//   CHK-DECERR-ORDER a fabric DECERR B / first R beat overtakes an older same-ID transaction still owed
//                    by a target (AXI A5.3, A6.2; BUG-009)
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
  bit [7:0]     amb_vals[bit [39:0]][$]; // legal final values of an ambiguous byte: its value when the overlap began and each overlapping write's data

  int unsigned  n_wr, n_rd, n_bytes, n_skipped, n_decerr, n_slverr, n_mism, n_fwd, n_amb_resolved;
  int unsigned  n_req_held, n_rsp_held;   // back-pressure floors (CHK-NONVACUOUS, TS-07b)
  int unsigned  n_err_bytes;     // read bytes compared on SLVERR / target-DECERR beats
  int unsigned  last_acc [2][int];   // [is_write][port]: cycle of the previous request handshake (issue gap)
  int unsigned  n_pair_cls;      // R beats whose pairing the response class decided (not rsp_seq alone)
  int unsigned  n_pair_cls_b;    // B responses whose pairing the response class decided (not rsp_seq alone)
  int unsigned  n_tdecerr, n_exokay, n_xfail, n_ilv, n_w_early, n_keep;
  int unsigned  n_merge_chk;     // merged bursts whose forwarded AxLEN/AxSIZE were checked (CHK-MERGE)
  int unsigned  rsp_ctr;         // global response-start counter: stamps nic_txn.rsp_seq
  // Delivered throughput per subordinate port (MAS §12.5): bytes of completed transactions
  // between the first accepted request and the last completion, against the port ceiling of
  // one data-width beat per cycle. The MAS gives no target, so this is reported, not judged.
  longint unsigned perf_bytes[S_COUNT];
  int unsigned     perf_first[S_COUNT], perf_last[S_COUNT], perf_n[S_COUNT];
  // Per-phase windows: a sequence names its phase in perf_phase (between wait_idle() calls, so every
  // transaction of a phase completes inside it); the same figures are kept per phase and port.
  string           perf_phase = "";
  longint unsigned ph_bytes[string][int];
  int unsigned     ph_first[string][int], ph_last[string][int], ph_n[string][int];
  int unsigned     ph_depth[string][int];   // deepest same-direction outstanding level seen at an accept (incl. that one)
  function real ph_util(string ph, int p);
    if (!ph_n.exists(ph) || !ph_n[ph].exists(p) || ph_last[ph][p] <= ph_first[ph][p]) return 0.0;
    return 100.0 * real'(ph_bytes[ph][p]) / real'(ph_last[ph][p] - ph_first[ph][p]) / S_BYTES[p];
  endfunction
  function void perf_note(nic_txn t);
    if (perf_phase != "") begin
      if (!ph_n.exists(perf_phase) || !ph_n[perf_phase].exists(t.port)) begin
        ph_n[perf_phase][t.port] = 0; ph_bytes[perf_phase][t.port] = 0;
        ph_first[perf_phase][t.port] = t.accept_cycle; ph_last[perf_phase][t.port] = t.done_cycle;
        ph_depth[perf_phase][t.port] = 0;
      end
      if (t.depth + 1 > ph_depth[perf_phase][t.port]) ph_depth[perf_phase][t.port] = t.depth + 1;
      ph_bytes[perf_phase][t.port] += longint'(t.len + 1) << t.size;
      if (t.accept_cycle < ph_first[perf_phase][t.port]) ph_first[perf_phase][t.port] = t.accept_cycle;
      if (t.done_cycle > ph_last[perf_phase][t.port]) ph_last[perf_phase][t.port] = t.done_cycle;
      ph_n[perf_phase][t.port]++;
    end
    perf_bytes[t.port] += longint'(t.len + 1) << t.size;
    if (perf_n[t.port] == 0 || t.accept_cycle < perf_first[t.port]) perf_first[t.port] = t.accept_cycle;
    if (t.done_cycle > perf_last[t.port]) perf_last[t.port] = t.done_cycle;
    perf_n[t.port]++;
  endfunction
  nic_txn       last_r[S_COUNT];          // read whose R beat was last seen at each port (interleave tracking)
  // Reset snapshots -> coverage (nic_coverage.rst_cg samples them; the checker owns no covergroup).
  uvm_analysis_port #(nic_rst_info) rst_ap;
  int unsigned  n_rst;
  bit           in_rst;                   // inside a reset pulse (sample the group once per pulse)
  nic_ctl_vif_t ctl;                     // clock for the end-of-cycle flush (set by the env)
  nic_beat_evt  cyc_q[$];               // events sampled at the current posedge, not yet processed
  bit           trace;                   // +SB_TRACE: log every event as it is processed (debug aid)
  nic_beat_evt  parked[$];              // manager-side AW/AR seen before the subordinate handshake (AMB-09)
  nic_txn       mgr_wq[M_COUNT][$];     // forwarded writes per manager port, in forwarded-AW order (W data owner)
  nic_beat_evt  mgr_wearly[M_COUNT][$]; // manager-side W beats seen before their forwarded AW
  int unsigned  n_fwd_bytes, n_rst_bytes;
  // Cycles a parked request may wait for its subordinate handshake. The fabric accepts an AW only
  // after the previous write burst on that port has finished its W beats, which under random
  // back-pressure on a 256-beat burst can take well over 1000 cycles (AMB-09). Anything still
  // parked at end of test is reported regardless (check_phase).
  // The longest park actually observed is printed at the end of every run (max_park_cycles in the
  // SB summary line), so the logs show the margin PARK_MAX keeps over real traffic.
  localparam int unsigned PARK_MAX = 4096;
  int unsigned  max_park;               // longest observed park (cycles) before its subordinate handshake

  function new(string name, uvm_component parent);
    super.new(name, parent);
    evt_imp = new("evt_imp", this); done_ap = new("done_ap", this); rst_ap = new("rst_ap", this);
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

  // A manager-side write parked before its subordinate handshake (AMB-09) can already carry
  // W data to the target (W may be accepted before AWREADY, AXI A3.3.1), so its bytes count as
  // in flight from the moment it is seen: reads overlapping it are not compared.
  function void park_pend(nic_beat_evt e, int d);
    if (e.kind != EV_AW) return;
    for (int b = 0; b <= e.len; b++) begin
      bit [39:0] first; int cnt;
      beat_bytes(e.addr, e.len, e.size, e.burst, b, first, cnt);
      for (int k = 0; k < cnt; k++) begin
        bit [39:0] a = first + k;
        if (d > 0) pend[a]++; else if (pend.exists(a) && pend[a]) pend[a]--;
      end
    end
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
    if (e.kind != EV_RST) in_rst = 0;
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

  // Reset flushes every transaction in flight (MAS §5.4). A flushed write may or may not have
  // reached the target, so the reference is resynchronised from target memory over the bytes
  // those writes could touch, and only there: every other byte keeps its predicted value, so a
  // reset that corrupts memory outside the flushed bursts is still caught by later reads.
  function void on_reset();
    int unsigned n_rs = 0;
    if (!in_rst) begin
      int nw = 0, nr = 0; bit wmid = 0, rmid = 0, errp = 0, busy_d = 0, busy_a = 0;
      for (int p = 0; p < S_COUNT; p++) begin
        nw += wr_out[p].size(); nr += rd_out[p].size();
        if (wr_out[p].size() || rd_out[p].size()) begin if (S_BYTES[p] == M_BYTES) busy_d = 1; else busy_a = 1; end
        if (w_beat[p] != 0) wmid = 1;
        foreach (rd_out[p][i]) if (rd_out[p][i].beats_done != 0) rmid = 1;
        foreach (wr_out[p][i]) if (wr_out[p][i].exp_resp != 0) errp = 1;
        foreach (rd_out[p][i]) if (rd_out[p][i].mgr < 0 || slverr_addr(rd_out[p][i].addr)) errp = 1;
      end
      begin
        nic_rst_info ri = new();
        ri.wr_out = nw; ri.rd_out = nr; ri.w_mid = wmid; ri.r_mid = rmid; ri.err_pend = errp; ri.port_cls = {busy_a, busy_d};
        rst_ap.write(ri); n_rst++;
      end
      in_rst = 1;
    end
    // Legal values of every byte a flushed write could touch: its value before the flushed writes
    // (reference, or the overlap set if it was already ambiguous) and every byte a flushed write
    // strobed at the subordinate port, on any of its beats. The target may hold any of them (the
    // write may or may not have reached it, wholly or in part), never anything else.
    begin
      bit [7:0] legal [bit [39:0]][$];
      int bad = 0;
      for (int p = 0; p < S_COUNT; p++) foreach (wr_out[p][i]) begin
        bit [39:0] q[$];
        burst_span(wr_out[p][i], q);
        foreach (q[k]) begin
          if (!legal.exists(q[k])) begin
            legal[q[k]].push_back(ref_rd(q[k]));
            if (amb_vals.exists(q[k])) foreach (amb_vals[q[k]][j]) legal[q[k]].push_back(amb_vals[q[k]][j]);
          end
          // every beat's value: a FIXED burst cut by reset may leave an earlier beat's byte behind
          if (wr_out[p][i].wb_all.exists(q[k])) foreach (wr_out[p][i].wb_all[q[k]][j]) legal[q[k]].push_back(wr_out[p][i].wb_all[q[k]][j]);
          if (pend.exists(q[k]) && pend[q[k]]) pend[q[k]]--;
        end
      end
      foreach (legal[a]) begin
        bit [7:0] v = mem.rd(a); bit ok = 0;
        foreach (legal[a][j]) if (legal[a][j] == v) ok = 1;
        if (!ok) begin
          if (bad++ < 4) err("CHK-RST-RESYNC", $sformatf("reset: byte %010h of a flushed write holds %02h, legal values %p", a, v, legal[a]));
        end else n_rst_bytes++;
        refm[a] = v; amb.delete(a); amb_vals.delete(a); n_rs++;
      end
    end
    for (int p = 0; p < S_COUNT; p++) begin
      wr_out[p].delete(); rd_out[p].delete(); w_pend[p].delete(); w_beat[p] = 0; w_early[p].delete(); last_r[p] = null;
    end
    for (int m = 0; m < M_COUNT; m++) begin mgr_wq[m].delete(); mgr_wearly[m].delete(); end
    foreach (parked[i]) park_pend(parked[i], -1);
    parked.delete();
    last_acc[0].delete(); last_acc[1].delete();
    if (trace) `uvm_info("SB-TRACE", $sformatf("reset: reference resynchronised over %0d bytes of flushed writes", n_rs), UVM_NONE)
  endfunction

  function nic_txn mk_txn(nic_beat_evt e, bit is_write);
    nic_txn t = nic_txn::type_id::create("t");
    t.is_write = is_write; t.port = e.port; t.id = e.id[3:0]; t.addr = e.addr; t.len = e.len; t.size = e.size;
    t.burst = nic_burst_e'(e.burst); t.lock = e.lock; t.cache = e.cache; t.prot = e.prot; t.qos = e.qos;
    t.mgr = route(e.addr); t.accept_cycle = e.cycle;
    // COV-TIME issue gap: cycles since the previous request of the same direction was accepted on
    // this port (0: the first since reset, there is no previous one)
    t.issue_gap = last_acc[is_write].exists(e.port) ? int'(e.cycle - last_acc[is_write][e.port]) : 0;
    last_acc[is_write][e.port] = e.cycle;
    // Spec-derived prediction: DECERR from the fabric for an unmapped address (MAS §6), otherwise
    // the target's response from the address-region convention. An exclusive access is first
    // predicted OKAY; the target's EXOKAY, seen at the manager port, upgrades it (pass-through).
    t.exp_resp = tgt_b_resp(e.addr);
    t.responded = (t.mgr < 0);            // the fabric answers unmapped requests itself
    if (t.responded) t.rsp_seq = ++rsp_ctr; // its DECERR response starts once the request is accepted
    t.req_stall = e.stall; t.w_order = -1; t.last_r_owner = -1;
    t.n_same_out = 0; t.n_diff_out = 0; t.n_active = 0;
    foreach (wr_out[e.port][i]) if (wr_out[e.port][i].id == e.id[3:0]) t.n_same_out++; else t.n_diff_out++;
    foreach (rd_out[e.port][i]) if (rd_out[e.port][i].id == e.id[3:0]) t.n_same_out++; else t.n_diff_out++;
    t.depth   = is_write ? wr_out[e.port].size() : rd_out[e.port].size();
    t.opp_out = is_write ? rd_out[e.port].size() : wr_out[e.port].size();
    for (int q = 0; q < S_COUNT; q++) if (outstanding(q) || q == e.port) t.n_active++;
    // COV-MGR-CONT: ports (this one included) with a transaction outstanding to the same manager.
    t.n_mgr_req = 0;
    if (t.mgr >= 0)
      for (int q = 0; q < S_COUNT; q++) begin
        bit busy = (q == e.port);
        foreach (wr_out[q][i]) if (wr_out[q][i].mgr == t.mgr) busy = 1;
        foreach (rd_out[q][i]) if (rd_out[q][i].mgr == t.mgr) busy = 1;
        if (busy) t.n_mgr_req++;
      end
    // COV-ID-XPORT: the same 4-bit ID already in flight from another port to the same manager.
    // The fabric extends the ID with the port number (MAS §10), so both may be outstanding at
    // the manager at once and their responses must still return to the right port.
    t.n_xport_same = 0;
    if (t.mgr >= 0)
      for (int q = 0; q < S_COUNT; q++) if (q != e.port) begin
        foreach (wr_out[q][i]) if (wr_out[q][i].id == e.id[3:0] && wr_out[q][i].mgr == t.mgr) t.n_xport_same++;
        foreach (rd_out[q][i]) if (rd_out[q][i].id == e.id[3:0] && rd_out[q][i].mgr == t.mgr) t.n_xport_same++;
      end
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
        foreach (q[k]) begin
          if (pend.exists(q[k]) && pend[q[k]]) begin
            if (!amb.exists(q[k])) amb_vals[q[k]].push_back(ref_rd(q[k]));   // an unstrobed writer leaves the old value
            amb[q[k]] = 1;
          end
          pend[q[k]]++;
        end
        while (w_early[p].size() && w_pend[p].size()) sub_w(p, w_early[p].pop_front());
      end
      EV_W: if (w_pend[p].size() == 0) w_early[p].push_back(e); else sub_w(p, e);   // W ahead of its AW: hold it
      EV_B: begin
        // Candidates: the oldest same-ID write per manager (same-ID writes to one manager complete
        // in order, MAS §8.3) whose target has responded (or that is unmapped). Among those heads,
        // the one whose expected BRESP (the target's own B at the manager port, or DECERR for an
        // unmapped write) equals this B is preferred; ties, and a B that matches no head, go to the
        // earliest response start (rsp_seq). Same reasoning as the R path below: two managers can
        // answer the same ID a cycle apart and the crossbar's B arbitration may deliver the later
        // one first (MAS §11), and a subordinate-side B carries no manager tag.
        int idx = -1, any = -1, elig = -1, fit = -1;
        bit seen_mgr [int];
        foreach (wr_out[p][i]) if (wr_out[p][i].id == e.id[3:0]) begin
          nic_txn c = wr_out[p][i];
          if (any < 0) any = i;
          if (seen_mgr.exists(c.mgr)) continue;
          seen_mgr[c.mgr] = 1;
          if (!c.responded) continue;
          if (elig < 0 || c.rsp_seq < wr_out[p][elig].rsp_seq) elig = i;
          if ((c.mgr < 0 ? 2'b11 : c.tgt_bresp) == e.resp && (fit < 0 || c.rsp_seq < wr_out[p][fit].rsp_seq)) fit = i;
        end
        idx = (fit >= 0) ? fit : elig;
        if (fit >= 0 && elig >= 0 && fit != elig) begin
          n_pair_cls_b++;
          if (trace) `uvm_info("SB-TRACE", $sformatf("%s: response class pairs it with %s, not the earliest-started %s", e.convert2string(),
                                                    wr_out[p][fit].convert2string(), wr_out[p][elig].convert2string()), UVM_NONE)
        end
        if (any < 0) begin err("CHK-B", $sformatf("%s: no outstanding write with that ID", e.convert2string())); return; end
        if (idx < 0) begin
          err("CHK-ORDER", $sformatf("%s: returned before any target response for %s", e.convert2string(), wr_out[p][any].convert2string()));
          idx = any;
        end else if (idx != any && wr_out[p][any].mgr == wr_out[p][idx].mgr)
          err("CHK-ORDER", $sformatf("%s: answers %s ahead of the older same-ID write %s to the same manager", e.convert2string(),
              wr_out[p][idx].convert2string(), wr_out[p][any].convert2string()));
        t = wr_out[p][idx];
        // BUG-009: the fabric's own DECERR response must not overtake an older same-ID write that a
        // target still owes (AXI A5.3 / A6.2: same-ID responses return in issue order; the DECERR
        // responder is not a manager, so the AMB-04 cross-manager freedom does not apply to it).
        if (t.mgr < 0) for (int i = 0; i < idx; i++) if (wr_out[p][i].id == t.id && wr_out[p][i].mgr >= 0)
          err("CHK-DECERR-ORDER", $sformatf("%s: fabric DECERR for %s overtakes the older same-ID write %s still outstanding at M%0d",
              e.convert2string(), t.convert2string(), wr_out[p][i].convert2string(), wr_out[p][i].mgr));
        foreach (w_pend[p][i]) if (w_pend[p][i] == t)
          err("CHK-B-EARLY", $sformatf("%s: B accepted before the last W beat of %s (AXI A3.3.1)", e.convert2string(), t.convert2string()));
        t.ooo = (idx != 0);
        t.resp_stall = e.stall;
        foreach (rd_out[p][i]) if (rd_out[p][i].accept_cycle < t.accept_cycle) t.xdir_pass = 1;   // a write passed an older read
        wr_out[p].delete(idx);
        finish_write(t, e);
      end
      EV_AR: begin
        t = mk_txn(e, 0);
        rd_out[p].push_back(t);
        claim_parked(t, EV_AR);
      end
      EV_R: begin
        // Candidate reads with this ID. Same-ID reads to the same manager complete in order
        // (MAS §8.3); same-ID reads to different managers (including the fabric's own DECERR
        // responder) may complete out of order, but never interleave (AXI A5.3). So: the read
        // whose burst is already in progress takes the beat; otherwise the oldest read per
        // manager that is eligible (its target has responded, or it is unmapped) and whose
        // expected response for this beat matches; ties go to the earliest response start
        // (rsp_seq), i.e. pairing follows the per-(port, ID) manager response start order.
        int idx = -1, any = -1, prog = -1, fit = -1, elig = -1;
        bit seen_mgr [int];
        foreach (rd_out[p][i]) if (rd_out[p][i].id == e.id[3:0]) begin
          nic_txn c = rd_out[p][i];
          if (any < 0) any = i;
          if (c.beats_done > 0 && prog < 0) prog = i;
          if (!seen_mgr.exists(c.mgr)) begin
            seen_mgr[c.mgr] = 1;
            if (c.responded) begin
              bit [39:0] f; int n;
              beat_bytes(c.addr, c.len, c.size, c.burst, 0, f, n);
              // among eligible reads, the one whose target response started first wins
              if (elig < 0 || c.rsp_seq < rd_out[p][elig].rsp_seq) elig = i;
              if ((c.mgr < 0 ? 2'b11 : tgt_r_resp(c.addr, f)) == e.resp && (fit < 0 || c.rsp_seq < rd_out[p][fit].rsp_seq)) fit = i;
            end
          end
        end
        // Why the response class takes part in the pairing (not rsp_seq alone): when two managers
        // answer reads of this ID a cycle or two apart, the crossbar's R arbitration may deliver
        // the later one first (MAS §11), and a subordinate-side beat carries no manager tag. Among
        // the eligible per-manager heads, the one whose expected response matches this beat is
        // the only one it can belong to; rsp_seq orders the rest. A beat that matches no head
        // still pairs with the earliest-started head, so the mismatch is reported (CHK-R-RESP)
        // against the most likely read rather than silently re-paired.
        idx = (prog >= 0) ? prog : (fit >= 0) ? fit : elig;
        if (prog < 0 && fit >= 0 && elig >= 0 && fit != elig) begin
          n_pair_cls++;
          if (trace) `uvm_info("SB-TRACE", $sformatf("%s: response class pairs it with %s, not the earliest-started %s", e.convert2string(),
                                                    rd_out[p][fit].convert2string(), rd_out[p][elig].convert2string()), UVM_NONE)
        end
        if (any < 0) begin err("CHK-R", $sformatf("%s: no outstanding read with that ID", e.convert2string())); return; end
        if (idx < 0) begin
          err("CHK-ORDER", $sformatf("%s: returned before any target response for %s", e.convert2string(), rd_out[p][any].convert2string()));
          idx = any;
        end
        t = rd_out[p][idx];
        // BUG-009: as for B above, a fabric DECERR read must not start while an older same-ID read is
        // still owed by a target (AXI A5.3: same-ID read data returns in issue order).
        if (t.mgr < 0 && t.beats_done == 0) for (int i = 0; i < idx; i++) if (rd_out[p][i].id == t.id && rd_out[p][i].mgr >= 0)
          err("CHK-DECERR-ORDER", $sformatf("%s: fabric DECERR for %s overtakes the older same-ID read %s still outstanding at M%0d",
              e.convert2string(), t.convert2string(), rd_out[p][i].convert2string(), rd_out[p][i].mgr));
        // R interleaving (AXI A5.3): this beat follows a beat of a different, unfinished read.
        // (nested ifs: Verilator 5.049 does not short-circuit a null handle test inside &&)
        if (last_r[p] != null) if (last_r[p] != t) if (last_r[p].beats_done > 0 && last_r[p].beats_done <= last_r[p].len) begin
          t.ilv_depth++; last_r[p].ilv_depth++;
        end
        last_r[p] = t;
        if (e.stall > t.resp_stall) t.resp_stall = e.stall;
        read_beat(t, e);
        if (t.beats_done > t.len) begin
          t.ooo = (idx != 0);
          foreach (wr_out[p][i]) if (wr_out[p][i].accept_cycle < t.accept_cycle) t.xdir_pass = 1;   // a read passed an older write
          t.done_cycle = e.cycle;
          rd_out[p].delete(idx);
          n_rd++;
          perf_note(t);
          count_resp(t);
          if (t.ilv_depth) n_ilv++;
          if (t.req_stall >= 4) n_req_held++; if (t.resp_stall >= 4) n_rsp_held++;
          done_ap.write(t);
        end
      end
      default: ;
    endcase
  endfunction

  function void count_resp(nic_txn t);
    if (t.mgr < 0) n_decerr++;
    else if (t.exp_resp == 2'b11) begin n_decerr++; n_tdecerr++; end
    else if (t.exp_resp == 2'b10 || t.mixed_resp) n_slverr++;
    if (t.obs_resp == 2'b01) n_exokay++;
  endfunction

  function void finish_write(nic_txn t, nic_beat_evt e);
    bit [39:0] q[$];
    bit ok_wr;
    t.obs_resp = e.resp; t.done_cycle = e.cycle;
    // Forwarded data, independent of the response: what the manager port carried must be exactly
    // what the subordinate port wrote (so the data of a SLVERR / target-DECERR / refused exclusive
    // write, which never reaches memory, is still checked).
    if (t.fwd_seen) begin
      int bad = 0;
      foreach (t.wb[a]) begin
        if (!t.mwb.exists(a) || t.mwb[a] !== t.wb[a]) begin
          if (bad++ < 4) err("CHK-WDATA-FWD", $sformatf("%s (resp %0d): byte %010h written %02h at S%0d, forwarded %s at M%0d", t.convert2string(), e.resp, a,
                             t.wb[a], t.port, t.mwb.exists(a) ? $sformatf("%02h", t.mwb[a]) : "not strobed", t.mgr));
        end else n_fwd_bytes++;
      end
      foreach (t.mwb[a]) if (!t.wb.exists(a))
        if (bad++ < 4) err("CHK-WDATA-FWD", $sformatf("%s (resp %0d): byte %010h strobed at M%0d (%02h) but not written at S%0d", t.convert2string(), e.resp, a,
                           t.mgr, t.mwb[a], t.port));
    end
    // EXOKAY is passed through from the target, and only for an exclusive write (AXI A7.2).
    if (t.lock && t.mgr >= 0 && t.exp_resp == 2'b00 && t.responded && t.tgt_bresp == 2'b01) t.exp_resp = 2'b01;
    if (e.resp == 2'b01 && !t.lock)
      err("CHK-EXOKAY", $sformatf("%s: EXOKAY for a normal (non-exclusive) write %s", e.convert2string(), t.convert2string()));
    if (e.resp != t.exp_resp)
      err("CHK-RESP", $sformatf("%s: BRESP=%0d, expected %0d for %s", e.convert2string(), e.resp, t.exp_resp, t.convert2string()));
    if (t.lock && t.mgr >= 0 && t.exp_resp == 2'b00) n_xfail++;
    // Memory may change only for a successful write: OKAY for a normal write, EXOKAY for an exclusive one.
    ok_wr = (t.exp_resp == 2'b01) || (t.exp_resp == 2'b00 && !t.lock);
    burst_span(t, q);
    foreach (q[k]) begin
      if (pend[q[k]]) pend[q[k]]--;
      wr_done_cyc[q[k]] = e.cycle;
    end
    // Bytes of the burst never strobed must keep their value (WSTRB low = byte unchanged).
    begin
      int bad = 0;
      foreach (q[k]) begin
        bit [39:0] a = q[k];
        if (t.wb.exists(a) || amb.exists(a) || (pend.exists(a) && pend[a])) continue;
        if (mem.rd(a) !== ref_rd(a)) begin
          if (bad++ < 4) err("CHK-WSTRB-KEEP", $sformatf("%s: byte %010h had WSTRB low on every beat but changed %02h -> %02h",
                                                       t.convert2string(), a, ref_rd(a), mem.rd(a)));
        end else n_keep++;
      end
    end
    begin
      int bad = 0;
      foreach (t.wb[a]) begin
        if (amb.exists(a)) begin              // overlapping writes: no defined final value (AMB-08)
          n_skipped++;
          if (ok_wr) amb_vals[a].push_back(t.wb[a]);
          continue;                           // resolved below, over the whole burst span
        end
        if (ok_wr) begin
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
    // Resolve every ambiguous byte of this burst's span whose last overlapping write has now
    // completed, whether or not THIS write strobed it: the write that completes last may leave a
    // byte unstrobed that an earlier overlapping writer did strobe (found by the seed sweep,
    // nic_random_test seed 22: a FIXED burst from S1 and a one-beat FIXED write from S5 to the same
    // line). The target byte must be one of the overlapping writers' values or the value before
    // them; the reference then takes it.
    foreach (q[k]) begin
      bit [39:0] a = q[k];
      if (amb.exists(a) && (!pend.exists(a) || pend[a] == 0)) begin
        bit [7:0] v = mem.rd(a); bit legal = 0;
        foreach (amb_vals[a][j]) if (amb_vals[a][j] == v) legal = 1;
        if (!legal) err("CHK-WDATA-AMB", $sformatf("%s: byte %010h after overlapping writes = %02h, not one of the writers' values %p",
                                                    t.convert2string(), a, v, amb_vals[a]));
        refm[a] = v; amb.delete(a); amb_vals.delete(a); n_amb_resolved++;
      end
    end
    t.mwb.delete();
    n_wr++;
    perf_note(t);
    count_resp(t);
    if (t.req_stall >= 4) n_req_held++; if (t.resp_stall >= 4) n_rsp_held++;
    done_ap.write(t);
  endfunction

  // One R beat at the subordinate port. The expected response is decided per beat: DECERR for
  // an unmapped read; otherwise the target's response for the beat's address (whole-burst
  // SLVERR, per-line SLVERR, target DECERR), upgraded to EXOKAY for an exclusive read the
  // target granted. Data is compared on every beat a target answered, error beats included: the
  // fabric passes target RDATA through unchanged whatever RRESP says (MAS §8.4, §9; AXI A3.4.4),
  // and the test targets return their memory contents on SLVERR and DECERR beats too, so a
  // corrupted or mis-steered error beat is caught (n_err_bytes). A fabric DECERR beat (unmapped
  // address) carries no defined data (AXI A3.4.4, testplan AMB-06) and is not compared.
  function void read_beat(nic_txn t, nic_beat_evt e);
    bit [39:0] first; int cnt;
    int p = t.port;
    bit [1:0] er;
    beat_bytes(t.addr, t.len, t.size, t.burst, t.beats_done, first, cnt);
    er = (t.mgr < 0) ? 2'b11 : tgt_r_resp(t.addr, first);
    if (er == 2'b00 && t.lock && t.tgt_rresp.size() && t.tgt_rresp[0] == 2'b01) er = 2'b01;
    if (t.beats_done == 0) t.obs_resp = e.resp;
    else if (e.resp != t.obs_resp) begin t.mixed_resp = 1; if (e.resp[1]) t.obs_resp = e.resp; end
    if (t.beats_done == 0) t.exp_resp = er; else if (er[1]) t.exp_resp = er;     // worst expected response of the burst
    if (e.resp == 2'b01 && !t.lock)
      err("CHK-EXOKAY", $sformatf("%s: EXOKAY for a normal (non-exclusive) read %s", e.convert2string(), t.convert2string()));
    if (e.resp != er)
      err("CHK-RESP", $sformatf("%s: RRESP=%0d, expected %0d for %s (beat %0d)", e.convert2string(), e.resp, er, t.convert2string(), t.beats_done));
    if (e.last != (t.beats_done == t.len))
      err("CHK-RLAST", $sformatf("%s: RLAST=%0b on beat %0d of %0d for %s", e.convert2string(), e.last, t.beats_done, t.len + 1, t.convert2string()));
    if (t.beats_done) t.max_beat_gap = (e.cycle - t.last_beat_cyc > t.max_beat_gap) ? e.cycle - t.last_beat_cyc : t.max_beat_gap;
    t.last_beat_cyc = e.cycle;
    if (t.mgr >= 0) begin
      int bad = 0;
      for (int k = 0; k < cnt; k++) begin
        bit [39:0] a = first + k;
        int lane = a % S_BYTES[p];
        if ((pend.exists(a) && pend[a]) || (wr_done_cyc.exists(a) && wr_done_cyc[a] >= t.accept_cycle)) begin n_skipped++; continue; end
        if (e.data[lane*8 +: 8] !== ref_rd(a)) begin
          if (bad++ < 4) err("CHK-RDATA", $sformatf("%s: beat %0d byte %010h (lane %0d) = %02h, expected %02h", t.convert2string(),
                             t.beats_done, a, lane, e.data[lane*8 +: 8], ref_rd(a)));
        end else begin n_bytes++; if (er[1]) n_err_bytes++; end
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
          parked.push_back(e); park_pend(e, 1);
          return;
        end
        t = is_w ? wr_out[p][idx] : rd_out[p][idx];
        t.fwd_seen = 1; n_fwd++;
        t.mgr_req_stall = e.stall; t.fwd_cycle = e.cycle; t.tgt_rsp_cycle = 0;
        check_attr(t, e);
        if (is_w) mgr_fwd(t, e.cycle);
      end
      EV_W: if (mgr_wq[m].size() == 0) mgr_wearly[m].push_back(e); else mgr_w(m, e);
      EV_B: begin
        foreach (wr_out[p][i]) if (wr_out[p][i].id == sid && wr_out[p][i].mgr == m && wr_out[p][i].fwd_seen && !wr_out[p][i].responded) begin
          wr_out[p][i].responded = 1; wr_out[p][i].rsp_seq = ++rsp_ctr; wr_out[p][i].tgt_bresp = e.resp;
          wr_out[p][i].tgt_rsp_cycle = e.cycle;
          if (e.resp == 2'b01 && !wr_out[p][i].lock)
            err("CHK-EXOKAY", $sformatf("%s: target answered EXOKAY to the normal write %s", e.convert2string(), wr_out[p][i].convert2string()));
          return;
        end
        // CHK-MGR-RSP: a target B that no forwarded, unanswered write of that {port, ID} to this
        // manager can own (a target answering twice, or answering a write it never received).
        err("CHK-MGR-RSP", $sformatf("%s: target B at M%0d matches no forwarded, unanswered write of S%0d id %0h", e.convert2string(), m, p, sid));
      end
      EV_R: begin
        // A manager-side beat belongs to the oldest same-ID read to this manager whose forwarded
        // burst (AxLEN as seen at the manager, merged bursts included) still has beats to come.
        foreach (rd_out[p][i]) if (rd_out[p][i].id == sid && rd_out[p][i].mgr == m && rd_out[p][i].fwd_seen
                                   && rd_out[p][i].mgr_rbeats <= rd_out[p][i].fwd_len) begin
          if (!rd_out[p][i].responded) begin rd_out[p][i].rsp_seq = ++rsp_ctr; rd_out[p][i].tgt_rsp_cycle = e.cycle; end   // first target beat: response start
          rd_out[p][i].responded = 1; rd_out[p][i].mgr_rbeats++; rd_out[p][i].tgt_rresp.push_back(e.resp); return;
        end
        // CHK-MGR-RSP: a target R beat beyond every forwarded burst of that {port, ID} at this manager.
        err("CHK-MGR-RSP", $sformatf("%s: target R beat at M%0d matches no forwarded read of S%0d id %0h with beats still due", e.convert2string(), m, p, sid));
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
    if (w_beat[p] == 0) begin
      t.w_order = (e.cycle < t.accept_cycle) ? 2 : (e.cycle == t.accept_cycle) ? 1 : 0;
      if (t.w_order == 2) n_w_early++;
    end else t.max_beat_gap = (e.cycle - t.last_beat_cyc > t.max_beat_gap) ? e.cycle - t.last_beat_cyc : t.max_beat_gap;
    t.last_beat_cyc = e.cycle;
    t.obs_strb.push_back(e.strb);
    beat_bytes(t.addr, t.len, t.size, t.burst, w_beat[p], first, cnt);
    for (int k = 0; k < cnt; k++) begin
      bit [39:0] a = first + k;
      int lane = a % S_BYTES[p];
      if (e.strb[lane]) begin t.wb[a] = e.data[lane*8 +: 8]; t.wb_all[a].push_back(e.data[lane*8 +: 8]); end
    end
    if (w_beat[p] == t.len) begin void'(w_pend[p].pop_front()); w_beat[p] = 0; end else w_beat[p]++;
  endfunction

  // A write forwarded to manager port t.mgr: it owns the next W burst there (AXI4 has no write
  // interleaving, so forwarded W bursts follow forwarded-AW order). W beats that reached the
  // manager port before this AW were held in mgr_wearly.
  function void mgr_fwd(nic_txn t, int unsigned aw_cycle);
    int m = t.mgr;
    mgr_wq[m].push_back(t);
    if (mgr_wearly[m].size() && mgr_wq[m].size() == 1) t.mgr_w_early = (mgr_wearly[m][0].cycle < aw_cycle);
    while (mgr_wearly[m].size() && mgr_wq[m].size()) mgr_w(m, mgr_wearly[m].pop_front());
  endfunction

  // One W beat at manager port m: the bytes it strobes, by the beat addressing of the burst as
  // forwarded (merged bursts on the up-sized ports use the forwarded AxLEN / AxSIZE).
  function void mgr_w(int m, nic_beat_evt e);
    bit [39:0] first; int cnt;
    nic_txn t = mgr_wq[m][0];
    beat_bytes(t.addr, t.fwd_len, t.fwd_size, t.fwd_burst, t.mgr_wbeat, first, cnt);
    for (int k = 0; k < cnt; k++) begin
      bit [39:0] a = first + k;
      int lane = a % M_BYTES;
      if (e.strb[lane]) t.mwb[a] = e.data[lane*8 +: 8];
    end
    if (t.mgr_wbeat == t.fwd_len) void'(mgr_wq[m].pop_front()); else t.mgr_wbeat++;
  endfunction

  // A request just accepted at a subordinate port: take the oldest parked manager-side
  // request with the same port, ID, kind and expected manager.
  function void claim_parked(nic_txn t, nic_ev_kind_e k);
    if (t.mgr < 0) return;
    foreach (parked[i]) if (parked[i].kind == k && parked[i].port == t.mgr && parked[i].id[6:4] == t.port && parked[i].id[3:0] == t.id) begin
      t.fwd_seen = 1; n_fwd++;
      check_attr(t, parked[i]);
      begin
        int unsigned c = parked[i].cycle;
        if (t.accept_cycle > c && t.accept_cycle - c > max_park) max_park = t.accept_cycle - c;
        park_pend(parked[i], -1); parked.delete(i);
        if (k == EV_AW) mgr_fwd(t, c);
      end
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
      park_pend(parked[i], -1); parked.delete(i);
    end
  endfunction

  function void check_attr(nic_txn t, nic_beat_evt e);
    bit adapted = (S_BYTES[t.port] != M_BYTES);
    bit may_merge = adapted && t.cache[1] && ((1 << t.size) == S_BYTES[t.port]);
    t.fwd_len = e.len; t.fwd_size = e.size; t.fwd_burst = e.burst;
    if (e.addr != t.addr || e.burst != t.burst || e.lock != t.lock || e.prot != t.prot || e.qos != t.qos || e.cache != t.cache)
      err("CHK-ATTR", $sformatf("%s: forwarded attributes differ from %s (prot %0h qos %0h lock %0b)", e.convert2string(), t.convert2string(),
          t.prot, t.qos, t.lock));
    if (!may_merge && (e.len != t.len || e.size != t.size))
      err("CHK-ATTR", $sformatf("%s: length/size changed for %s, which must pass through unmerged", e.convert2string(), t.convert2string()));
    // CHK-MERGE (MAS §9, REQ-ATTR-01, AMB-01): a merged burst keeps the byte count. When an
    // eligible INCR burst is forwarded with a different AxLEN/AxSIZE, it must use the full manager
    // width (AxSIZE = log2(M_BYTES)) and exactly the beats that cover the subordinate burst's bytes:
    // from the manager-aligned start to the end of the last subordinate beat,
    //   (fwd_len + 1) * M_BYTES == ceil((align(addr, 2^size) + (len + 1) * 2^size - align(addr, M_BYTES)) / M_BYTES) * M_BYTES.
    // A shorter burst drops bytes, a longer one touches bytes the initiator did not address.
    if (may_merge && t.burst == B_INCR && (e.len != t.len || e.size != t.size)) begin
      longint unsigned nb    = longint'(1) << t.size;
      longint unsigned start = (longint'(t.addr) / M_BYTES) * M_BYTES;
      longint unsigned fin   = (longint'(t.addr) / nb) * nb + (longint'(t.len) + 1) * nb;
      longint unsigned want  = (fin - start + M_BYTES - 1) / M_BYTES;
      n_merge_chk++;
      if ((1 << e.size) != M_BYTES || longint'(e.len) + 1 != want)
        err("CHK-MERGE", $sformatf("%s: merged burst for %s has AxSIZE %0d / %0d beats; the subordinate burst's bytes need AxSIZE %0d / %0d beats",
            e.convert2string(), t.convert2string(), e.size, int'(e.len) + 1, $clog2(M_BYTES), want));
    end
  endfunction

  function void check_phase(uvm_phase phase);
    if (cyc_q.size()) flush_cycle();
    expire_parked(0, 1);
    for (int p = 0; p < S_COUNT; p++) begin
      if (w_early[p].size()) `uvm_error("CHK-DRAIN", $sformatf("S%0d: %0d W beats never matched to an accepted AW", p, w_early[p].size()))
      foreach (wr_out[p][i]) `uvm_error("CHK-DRAIN", $sformatf("never completed: %s (forwarded=%0b)", wr_out[p][i].convert2string(), wr_out[p][i].fwd_seen))
      foreach (rd_out[p][i]) `uvm_error("CHK-DRAIN", $sformatf("never completed: %s (forwarded=%0b, %0d beats)", rd_out[p][i].convert2string(),
                                         rd_out[p][i].fwd_seen, rd_out[p][i].beats_done))
    end
    if (n_wr < cfg.min_wr)         `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d writes checked, need %0d", n_wr, cfg.min_wr))
    if (n_rd < cfg.min_rd)         `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d reads checked, need %0d", n_rd, cfg.min_rd))
    if (n_bytes < cfg.min_bytes)   `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d read bytes compared, need %0d", n_bytes, cfg.min_bytes))
    if (n_decerr < cfg.min_decerr) `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d DECERR transactions, need %0d", n_decerr, cfg.min_decerr))
    if (n_slverr < cfg.min_slverr) `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d SLVERR transactions, need %0d", n_slverr, cfg.min_slverr))
    if (n_tdecerr < cfg.min_tdecerr) `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d target DECERR transactions, need %0d", n_tdecerr, cfg.min_tdecerr))
    if (n_exokay < cfg.min_exokay) `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d EXOKAY responses, need %0d", n_exokay, cfg.min_exokay))
    if (n_xfail < cfg.min_xfail)   `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d refused exclusive writes, need %0d", n_xfail, cfg.min_xfail))
    if (n_ilv < cfg.min_ilv)       `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d interleaved reads, need %0d", n_ilv, cfg.min_ilv))
    if (n_w_early < cfg.min_w_early) `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d writes with W before AW, need %0d", n_w_early, cfg.min_w_early))
    if (n_req_held < cfg.min_req_held) `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d requests held >= 4 cycles by AxREADY, need %0d", n_req_held, cfg.min_req_held))
    if (n_rsp_held < cfg.min_rsp_held) `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d responses held >= 4 cycles by B/RREADY, need %0d", n_rsp_held, cfg.min_rsp_held))
    // CHK-PERF-FLOOR (TS-07d): a regression floor on delivered throughput, not a MAS target (the MAS
    // states none): a port streaming zero-idle max-length bursts must stay above the floor its test sets.
    // CHK-PHASE (TS-05c): each phase of a multi-phase test has its own verdict, judged on its window.
    foreach (cfg.ph_min_n[ph, p]) begin
      int unsigned n = (ph_n.exists(ph) && ph_n[ph].exists(p)) ? ph_n[ph][p] : 0;
      int unsigned d = (ph_depth.exists(ph) && ph_depth[ph].exists(p)) ? ph_depth[ph][p] : 0;
      bit ok = (n >= cfg.ph_min_n[ph][p]);
      if (cfg.ph_min_depth.exists(ph) && cfg.ph_min_depth[ph].exists(p) && d < cfg.ph_min_depth[ph][p]) ok = 0;
      if (cfg.ph_max_depth.exists(ph) && cfg.ph_max_depth[ph].exists(p) && d > cfg.ph_max_depth[ph][p]) ok = 0;
      if (!ok) `uvm_error("CHK-PHASE", $sformatf("phase %s S%0d: %0d completed (need %0d), max depth %0d outside its bounds", ph, p, n, cfg.ph_min_n[ph][p], d))
      else `uvm_info("CHK-PHASE", $sformatf("phase %s S%0d PASS: %0d completed, max depth %0d", ph, p, n, d), UVM_NONE)
    end
    // The floor applies to the phase cfg.util_phase names (TS-07d: "single", one port streaming alone).
    foreach (cfg.min_util[p]) begin
      real u = ph_util(cfg.util_phase, p);
      if (u < cfg.min_util[p]) `uvm_error("CHK-PERF-FLOOR", $sformatf("S%0d utilisation %0.1f%% in phase '%s', floor %0.1f%%", p, u, cfg.util_phase, cfg.min_util[p]))
      else `uvm_info("CHK-PERF-FLOOR", $sformatf("S%0d utilisation %0.1f%% in phase '%s' >= floor %0.1f%%", p, u, cfg.util_phase, cfg.min_util[p]), UVM_NONE)
    end
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SB", $sformatf("writes=%0d reads=%0d forwarded=%0d read_bytes_compared=%0d skipped_in_flight=%0d decerr=%0d slverr=%0d mismatches=%0d",
              n_wr, n_rd, n_fwd, n_bytes, n_skipped, n_decerr, n_slverr, n_mism), UVM_NONE)
    `uvm_info("SB", $sformatf("target_decerr=%0d exokay=%0d excl_refused=%0d interleaved_reads=%0d w_before_aw=%0d unstrobed_bytes_kept=%0d",
              n_tdecerr, n_exokay, n_xfail, n_ilv, n_w_early, n_keep), UVM_NONE)
    `uvm_info("SB", $sformatf("forwarded_w_bytes_compared=%0d reset_resync_bytes_checked=%0d merged_bursts_checked=%0d max_park_cycles=%0d (PARK_MAX=%0d)",
                              n_fwd_bytes, n_rst_bytes, n_merge_chk, max_park, PARK_MAX), UVM_NONE)
    `uvm_info("SB", $sformatf("error_beat_bytes_compared=%0d r_pairings_by_response_class=%0d b_pairings_by_response_class=%0d requests_held_4plus=%0d responses_held_4plus=%0d overlap_bytes_resolved=%0d", n_err_bytes, n_pair_cls, n_pair_cls_b, n_req_held, n_rsp_held, n_amb_resolved), UVM_NONE)
    for (int p = 0; p < S_COUNT; p++) if (perf_n[p] && perf_last[p] > perf_first[p]) begin
      real bpc = real'(perf_bytes[p]) / real'(perf_last[p] - perf_first[p]);
      `uvm_info("PERF", $sformatf("PERF S%0d txns=%0d bytes=%0d cycles=%0d bytes_per_cycle=%0.2f ceiling=%0d utilisation=%0.1f%%",
                p, perf_n[p], perf_bytes[p], perf_last[p] - perf_first[p], bpc, S_BYTES[p], 100.0 * bpc / S_BYTES[p]), UVM_NONE)
    end
    foreach (ph_n[ph, p])
      `uvm_info("PERF", $sformatf("PERF-PHASE %s S%0d txns=%0d bytes=%0d cycles=%0d utilisation=%0.1f%% max_depth=%0d",
                ph, p, ph_n[ph][p], ph_bytes[ph][p], ph_last[ph][p] - ph_first[ph][p], ph_util(ph, p), ph_depth[ph][p]), UVM_NONE)
  endfunction
endclass
