// dma_scoreboard.sv - end-to-end transfer checking, AXI burst rules, register and
// interrupt checks against dma_predictor.
//
// Once per clock the scoreboard processes that edge's events in a fixed order:
//   1. reset
//   2. external starts, evaluated against the register state *before* this edge's APB
//      write (the DUT samples ENABLE/SYNC_ENABLE/LENGTH/SOURCE/DESTINATION at the same edge
//      the APB write updates them, so a same-edge write cannot affect the external start)
//   3. APB accesses (register model, software starts, completion seen in CHANNEL_STATUS)
//   4. AXI handshakes
//   5. interrupts
//
// Spec sources: MAS v2 (spec/dma_v2_mas.pdf) §5-§17 and its addendum §23-§26 (same PDF,
// pages 12-15: §23 descriptor/ID rules, §24 AXI ordering and the RTL ID assertions), the
// register XML (spec/dma_v2_register.xml) and AMBA AXI4 / APB3.
//
// Checks (IDs used in testplan.md):
//   CHK-THROUGHPUT     TS-14, full-rate slave, each clean >= 64 KiB transfer (MAS §12.1 "one data
//                      beat per cycle once streaming"): inside a burst no W idle cycle and no R
//                      beat held by RREADY low; between bursts at most STREAM_GAP idle cycles per
//                      burst on W and on R (one address handshake + one burst switch, H-01)
//   CHK-STATUS-LATE    IRQ_ENABLE = 0: a CHANNEL_STATUS read more than STATUS_WIN cycles after
//                      the transfer's AXI work ended must report the completion (DONE or
//                      ERROR); a read showing neither is a late completion (AMB-08 window)
//   CHK-REG (LATCHED)  SYNC_LATCH.LATCHED predicted per AMB-11: 0 idle / once the request is
//                      queued, 1 while the descriptor queue is provably full (TS-20)
//   CHK-REG            APB read data vs the register model (masked where timing is open)
//   CHK-STATUS-OUTCOME the CHANNEL_STATUS read that reports a completion shows DONE for a
//                      clean transfer and ERROR for a failed one (and not the other bit,
//                      unless it was already sticky from an earlier completion)
//   CHK-ERRCODE        ERR_CODE non-zero after an error completion; zero from reset until
//                      the channel's first error (reset value, REQ-REG-06)
//   CHK-AXI-UNEXPECTED AXI traffic for a channel with no started transfer
//   CHK-ONE-DESC       all outstanding AXI transactions belong to one descriptor (addendum §23.3)
//   CHK-ID             ARID/AWID/RID/BID = channel index (addendum §23.3)
//   CHK-ID-FAULT       TS-19 negative test: every wrong RID/BID the slave injected is seen,
//                      and nothing else (the RTL's §24.3 assertion flags each one, run.sh)
//   CHK-BURST          INCR, AxSIZE = bus width, no burst crosses a 4 KB boundary (§6.4, §17.2)
//   CHK-RD-ADDR        read bursts walk the source contiguously from SOURCE_ADDRESS
//   CHK-RD-RANGE       no read beyond the word containing the last source byte
//   CHK-AW-ADDR        each write burst starts where the previous one ended (addendum §24.2)
//   CHK-WLAST          WLAST exactly on the last beat of each burst
//   CHK-WR-RANGE       no byte written outside [DESTINATION, DESTINATION + length) (§6.4, §7.2)
//   CHK-WDATA          every written byte equals the source byte at the same offset (after a
//                      read error: every byte whose source was read with OKAY)
//   CHK-COMPLETE       completion only after all bytes written and all responses
//                      received (§6.4, §8.3); DONE vs ERROR from the AXI responses seen
//   CHK-COPY           destination memory equals the source snapshot at completion
//   CHK-IRQ            per-channel interrupt only on completion with IRQ_ENABLE (rising
//                      edge = completion, AMB-05); global interrupt predicted from the model:
//                      high with every masked-in IRQ_ENABLE completion, otherwise only inside
//                      the AMB-02 window of a masked-in IRQ_ENABLE = 0 completion
//   CHK-IRQ-LATE       completion reported within 64 cycles of the last AXI response
//   CHK-IRQ-LEVEL      every cycle: dma_irq = OR(IRQ_STATUS & IRQ_ENABLE_MASK) as a held level (REQ-IRQ-04)
//   CHK-OUTS           at most MAX_OUTSTANDING_TXNS read and write transactions in flight (MAS §15, §9.1)
//   CHK-ARB-WAIT       round-robin bound (MAS §9.3): while a started channel waits for its
//                      first AXI request, no other channel starts two descriptors
//   CHK-RETRIGGER      a start accepted while the channel is busy runs once, after the
//                      current transfer, with the parameters latched at the re-trigger (AMB-06)
//   CHK-DRAIN          every started (or latched) transfer completed by the end of the test
//   CHK-NONVACUOUS     per-test floors
`uvm_analysis_imp_decl(_apb)
`uvm_analysis_imp_decl(_irq)
`uvm_analysis_imp_decl(_axi)
`uvm_analysis_imp_decl(_state)   // used by dma_coverage (scoreboard state at reset)

class dma_scoreboard extends uvm_component;
  `uvm_component_utils(dma_scoreboard)
  uvm_analysis_imp_apb #(dma_apb_evt, dma_scoreboard) apb_imp;
  uvm_analysis_imp_irq #(dma_irq_evt, dma_scoreboard) irq_imp;
  uvm_analysis_imp_axi #(dma_axi_evt, dma_scoreboard) axi_imp;
  uvm_analysis_port #(dma_xfer)    xfer_ap;    // completed transfers -> coverage
  uvm_analysis_port #(dma_state_evt) state_ap; // scoreboard state at each reset -> coverage (COV-RST)

  localparam int unsigned STATUS_WIN = 16;     // AMB-08: completion visible up to 16 cycles after the last response
  localparam int unsigned IRQ_LATE   = 64;     // CHK-IRQ-LATE bound
  localparam int unsigned OUTS_MAX   = 4;      // CHK-OUTS: MAX_OUTSTANDING_TXNS (MAS §15, §9.1; DUT default)
  localparam int unsigned DESC_DEPTH = 8;      // descriptor queue depth (MAS §6.2 queue; depth RTL-derived, dma.sv DESC_DEPTH)
  localparam int unsigned ACCEPT_MAX = 16;
  localparam int unsigned STREAM_GAP = 2;      // CHK-THROUGHPUT: idle cycles allowed per burst boundary (W and R).
                                               // The MAS requires one beat per cycle once streaming but does not
                                               // require the next burst's address before the current burst ends:
                                               // allowance = 1 cycle for the AW/AR handshake + 1 for the burst
                                               // switch; a strict 0 is hypothesis H-01 (dut_bugs/README.md)
  localparam int unsigned STREAM_START = 8;    // CHK-THROUGHPUT: start-up idle allowance (first burst only)     // AMB-11: a request is accepted within 16 cycles while the queue has room
  int unsigned   n_dq_full;                    // SYNC_LATCH reads made while the queue was provably full
  int unsigned   n_thru;                       // transfers measured by CHK-THROUGHPUT

  dma_ctl_vif_t  ctl;
  dma_env_cfg    cfg;
  dma_mem_model  mem;          // shared memory model (backdoor) for snapshots and CHK-COPY
  bit [N_CH-1:0] sync_prev;    // external start inputs at the last reported edge (rising-edge detect)
  int unsigned   sync_prev_cyc = 32'hFFFF_FFF0;
  dma_predictor  model;

  dma_apb_evt    apb_q[$];
  dma_irq_evt    irq_q[$];
  dma_axi_evt    axi_q[$];

  dma_xfer       active[N_CH];         // started, not yet reported complete
  dma_xfer       pend[N_CH];           // start accepted while active[] was busy (runs next, AMB-06)
  dma_xfer       closing[N_CH];        // AXI work done, completion not yet reported, successor already running
  int unsigned   axi_done_cyc[N_CH];   // cycle the active transfer's AXI work finished (0: not yet)
  int unsigned   closing_done_cyc[N_CH];
  int unsigned   last_complete[N_CH];  // cycle of the last completion report
  dma_xfer       wq[$];                // owner of each AW burst still expecting W beats (AW order)
  dma_xfer       bq[$];                // owner of each AW burst still expecting B (AW order)
  dma_xfer       rq[$];                // owner of each outstanding R beat burst (AR order)
  int unsigned   rq_beats[$];
  int            out_id = -1;          // ID of outstanding AXI transactions
  int unsigned   n_out;                // outstanding bursts (AR not fully returned, AW without B)
  int unsigned   irq_free_until[N_CH]; // AMB-02 window end for a masked-in IRQ_ENABLE = 0 completion
  int unsigned   irq_lvl_grace;        // CHK-IRQ-LEVEL not applied up to this cycle (IRQ_STATUS read, mask write, reset)
  bit            ext_seen[N_CH];       // an external start since the channel was last seen idle or accepted (BUG-012)
  int unsigned   n_irq_lvl;            // cycles on which the dma_irq level was compared
  bit [N_CH-1:0] prev_ch_irq;          // ch_irq at the previous edge (rising-edge detection)
  bit            prev_dma_irq;
  int unsigned   prev_irq_cyc;
  int unsigned   dma_irq_run;          // consecutive cycles dma_irq has been high

  int unsigned   n_xfers, n_bytes, n_reg_rd, n_err, n_mism, n_bursts, n_retrig, n_arb_chk;
  int unsigned   n_idf_r, n_idf_b;   // TS-19: wrong RID / BID seen (expected only when injected)
  int unsigned   amb06_dec[string];  // AMB-06 decisions by reason (printed in the report: which branches ran)
  int unsigned   last_irqst_rd;      // cycle of the last IRQ_STATUS read
  int unsigned   n_irqst_live;       // completions within 2 cycles of an IRQ_STATUS read (REQ-IRQ-03 live case)
  int unsigned   n_irq_booked;       // IRQ_ENABLE = 0 completions booked by the STATUS_WIN bound (S8)
  int unsigned   n_replaced;         // early re-triggers that replaced a not-yet-accepted request (AMB-06)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    apb_imp = new("apb_imp", this); irq_imp = new("irq_imp", this); axi_imp = new("axi_imp", this);
    xfer_ap = new("xfer_ap", this); state_ap = new("state_ap", this);
    model = dma_predictor::type_id::create("model");
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(dma_ctl_vif_t)::get(this, "", "ctl_vif", ctl)) `uvm_fatal("NOVIF", "ctl_vif")
    if (!uvm_config_db#(dma_env_cfg)::get(this, "", "cfg", cfg))       `uvm_fatal("NOCFG", "cfg")
  endfunction

  function void write_apb(dma_apb_evt e); apb_q.push_back(e); endfunction
  function void write_irq(dma_irq_evt e); irq_q.push_back(e); endfunction
  function void write_axi(dma_axi_evt e); axi_q.push_back(e); endfunction

  function void err(string id, string msg); n_mism++; `uvm_error(id, msg) endfunction

  task run_phase(uvm_phase phase);
    forever begin
      @(posedge ctl.clk);
      #3;
      process_edge(ctl.cycle - 1);
    end
  endtask

  function int unsigned n_active();
    int unsigned n = 0;
    foreach (active[c]) if (active[c] != null) n++;
    return n;
  endfunction

  function void process_edge(int unsigned cyc);
    dma_apb_evt a[$]; dma_irq_evt q[$]; dma_axi_evt x[$];
    a = apb_q; apb_q.delete(); q = irq_q; irq_q.delete(); x = axi_q; axi_q.delete();
    foreach (q[i]) if (q[i].rst) begin on_reset(q[i].cycle); return; end
    // External starts first: pre-write ENABLE / SYNC_ENABLE and channel parameters.
    // REQ-START-04 / BUG-009: an external start is the RISING edge of ch_sync_i[c]; a level held over
    // consecutive edges is one start (the monitor reports every edge on which an input is high).
    foreach (q[i]) begin
      bit [N_CH-1:0] rise = q[i].sync & ~((sync_prev_cyc + 1 == q[i].cycle) ? sync_prev : '0);
      for (int c = 0; c < N_CH; c++)
        if (rise[c] && model.en[c] && model.sync_en[c]) start_xfer(c, S_EXT, q[i].cycle);
      sync_prev = q[i].sync; sync_prev_cyc = q[i].cycle;
    end
    foreach (a[i]) on_apb(a[i]);
    foreach (x[i]) on_axi(x[i]);
    foreach (q[i]) on_irq(q[i]);
    check_irq_level(cyc, q);
    // completion watchdog (channels with IRQ_ENABLE = 1; others complete when CHANNEL_STATUS shows it)
    for (int c = 0; c < N_CH; c++) begin
      // A zero-length start has no AXI work of its own, but is only granted when the engine is
      // free: while another channel's transfer is unfinished its completion window restarts.
      if (active[c] != null && active[c].len == 0) begin
        bit engine_busy;
        engine_busy = 0;
        for (int o = 0; o < N_CH; o++) if (o != c && active[o] != null && active[o].len != 0 && axi_done_cyc[o] == 0) engine_busy = 1;
        if (engine_busy) axi_done_cyc[c] = cyc;
      end
      // IRQ_ENABLE = 0 (AMB-02, AMB-08): the completion sets IRQ_STATUS without a ch_irq edge, at the
      // latest STATUS_WIN cycles after the AXI work ended. Book the pending bit then, so dma_irq
      // (under the mask) and IRQ_STATUS reads are checked before software reads CHANNEL_STATUS.
      if (!model.irq_en[c] && reporting(c) != null) begin
        dma_xfer r = reporting(c);
        if (!r.irq_booked && r.len != 0 && reporting_done_cyc(c) != 0 && cyc > reporting_done_cyc(c) + STATUS_WIN) begin
          r.irq_booked = 1;
          model.irq_pend[c] = 1; model.irq_unsure[c] = cyc;
          n_irq_booked++;
        end
      end
      if (closing[c] != null && model.irq_en[c] && cyc > closing_done_cyc[c] + IRQ_LATE) begin
        err("CHK-IRQ-LATE", $sformatf("%s: AXI work finished at %0d, no completion interrupt by %0d",
            closing[c].convert2string(), closing_done_cyc[c], cyc));
        closing[c] = null;
      end
      if (active[c] != null && axi_done_cyc[c] != 0 && model.irq_en[c] && cyc > axi_done_cyc[c] + IRQ_LATE) begin
        err("CHK-IRQ-LATE", $sformatf("%s: AXI work finished at %0d, no completion interrupt by %0d",
            active[c].convert2string(), axi_done_cyc[c], cyc));
        active[c] = null; axi_done_cyc[c] = 0;
      end
    end
  endfunction

  function void on_reset(int unsigned cyc);
    begin   // COV-RST: state as the reset hits (before it is cleared below)
      dma_state_evt s = dma_state_evt::type_id::create("s");
      s.cycle = cyc; s.n_active = n_active(); s.rd_out = (rq.size() != 0); s.wr_out = (bq.size() != 0);
      s.irq_pend_any = 0; foreach (model.irq_pend[c]) if (model.irq_pend[c]) s.irq_pend_any = 1;
      state_ap.write(s);
    end
    foreach (active[c]) begin
      active[c] = null; pend[c] = null; closing[c] = null; axi_done_cyc[c] = 0; last_complete[c] = cyc;
      irq_free_until[c] = 0; ext_seen[c] = 0;
    end
    irq_lvl_grace = cyc + 2;
    wq.delete(); bq.delete(); rq.delete(); rq_beats.delete(); out_id = -1; n_out = 0;
    prev_ch_irq = '0; prev_dma_irq = 0; dma_irq_run = 0;
    model.reset();
  endfunction

  // ---------------- transfers ----------------
  // Descriptors that may sit in the descriptor queue: started transfers without a first AR, and
  // latched requests (AMB-06 timing bound).
  function int unsigned n_queued();
    int unsigned n = 0;
    for (int c = 0; c < N_CH; c++) begin
      if (active[c] != null && !active[c].first_ar_seen && active[c].len != 0) n++;
      if (pend[c] != null && !pend[c].early) n++;
    end
    return n;
  endfunction

  // AMB-06 replacement found after the original's first AR: the request object keeps its place in
  // the bus bookkeeping (rq / wq / bq hold it), so the replacing request's parameters are adopted.
  function void adopt(int c, string why);
    dma_xfer t = active[c], p = pend[c];
    `uvm_info("SB", $sformatf("ch%0d: %s replaced the not-yet-accepted %s (AMB-06, decided by %s)", c,
              p.convert2string(), t.convert2string(), why), UVM_MEDIUM)
    t.len = p.len; t.dst = p.dst; t.aw_next = p.dst; t.snap = p.snap; t.block_mode = p.block_mode;
    n_replaced++; amb06_dec[{"replaced by ", why}]++;
    pend[c] = null;
  endfunction

  function dma_xfer new_xfer(int c, dma_start_src_e how, int unsigned cyc);
    dma_xfer t = dma_xfer::type_id::create("t");
    t.ch = c; t.len = model.eff_len(c); t.src = model.src[c]; t.dst = model.dst[c];
    t.block_mode = model.mode_blk[c]; t.start_src = how; t.trigger_cycle = cyc;
    t.concurrent = n_active();
    t.ar_next = t.src; t.aw_next = t.dst;
    t.snap = new[t.len];
    foreach (t.snap[i]) t.snap[i] = mem.rd_byte(t.src + i);
    return t;
  endfunction

  function void start_xfer(int c, dma_start_src_e how, int unsigned cyc);
    bit accepted_by_timing;
    if (how == S_EXT) ext_seen[c] = 1;
    if (active[c] != null) begin
      if (active[c].trigger_cycle == cyc) return;      // START write and external pulse at the same edge: one start
      // Timing bound (AMB-06 with AMB-11): a request is accepted within ACCEPT_MAX cycles while the
      // queue has room, so a re-trigger at least that long after the original START, with the queue
      // not full, finds the original accepted: it is latched, never a replacement.
      accepted_by_timing = !active[c].first_ar_seen && active[c].len != 0 &&
                           cyc >= active[c].trigger_cycle + ACCEPT_MAX && n_queued() < DESC_DEPTH;
      if (accepted_by_timing) amb06_dec["latched by timing bound"]++;
      if (!active[c].first_ar_seen && active[c].len != 0 && !accepted_by_timing) begin
        // AMB-06 (closed): before its descriptor is accepted into the queue the channel holds one
        // pending request, and a new START replaces its parameters (one transfer, latest values).
        // After acceptance a START is latched as a second descriptor. Acceptance is internal, so
        // the request is kept as an early candidate and the bus decides (owner_for_request):
        // first ARADDR = the candidate's SOURCE (not the original's) -> replaced; same SOURCE ->
        // the first AWADDR decides by DESTINATION; same DESTINATION too -> the byte count decides
        // (reads past the original's span, or completion at the candidate's length); identical
        // parameters -> indistinguishable, the second transfer is optional. Otherwise latched.
        pend[c] = new_xfer(c, how, cyc);
        pend[c].retriggered = 1; pend[c].early = 1;
        n_retrig++;
        `uvm_info("SB", $sformatf("early re-trigger %s before the first AR of %s (AMB-06: replacement or latched)",
                  pend[c].convert2string(), active[c].convert2string()), UVM_MEDIUM)
        return;
      end
      // Busy: the request is latched and runs after the current transfer (AMB-06 resolution).
      // A later request before that replaces the latched parameters.
      pend[c] = new_xfer(c, how, cyc);
      pend[c].retriggered = 1;
      n_retrig++;
      `uvm_info("SB", $sformatf("latched re-trigger %s behind %s", pend[c].convert2string(), active[c].convert2string()), UVM_MEDIUM)
      return;
    end
    activate(c, new_xfer(c, how, cyc));
  endfunction

  function void activate(int c, dma_xfer t);
    active[c] = t; axi_done_cyc[c] = 0;
    if (t.len_tie && t.early) amb06_dec["latched by byte count"]++;   // ran after the original: it was latched
    t.early = 0; t.src_tie = 0; t.len_tie = 0;      // a candidate that runs is resolved (latched or replacing)
    model.on_start(c);
    if (t.len == 0) axi_done_cyc[c] = t.trigger_cycle + 1;   // nothing to move: completion expected (as an error)
    `uvm_info("SB", $sformatf("start %s", t.convert2string()), UVM_MEDIUM)
  endfunction

  function bit work_done(dma_xfer t);
    if (t.rd_beats_got != t.rd_beats_req || bq.size() != 0 || wq.size() != 0) return 0;
    if (t.rd_err || t.wr_err) return (n_out == 0);
    return t.bytes_written >= t.len;
  endfunction

  // The transfer whose completion the DUT reports next on channel c.
  function dma_xfer reporting(int c); return (closing[c] != null) ? closing[c] : active[c]; endfunction
  function int unsigned reporting_done_cyc(int c); return (closing[c] != null) ? closing_done_cyc[c] : axi_done_cyc[c]; endfunction

  function void finish(int c, int unsigned cyc, int unsigned unsure);
    dma_xfer t = reporting(c);
    int unsigned done_cyc = reporting_done_cyc(c);
    bit is_err;
    if (t.len == 0)       t.outcome = OUT_ZERO_LEN;
    else if (t.rd_err)    t.outcome = (t.rd_err_resp == 2'b11) ? OUT_RD_DECERR : OUT_RD_SLVERR;
    else if (t.wr_err)    t.outcome = (t.wr_err_resp == 2'b11) ? OUT_WR_DECERR : OUT_WR_SLVERR;
    else                  t.outcome = OUT_DONE;
    is_err = (t.outcome != OUT_DONE);
    t.complete_cycle = cyc;
    if (!is_err) begin
      int unsigned bad = 0;
      if (t.bytes_written != t.len)
        err("CHK-COMPLETE", $sformatf("%s: %0d bytes written, expected %0d", t.convert2string(), t.bytes_written, t.len));
      for (int i = 0; i < t.len; i++) if (mem.rd_byte(t.dst + i) !== t.snap[i]) begin
        if (bad < 4) err("CHK-COPY", $sformatf("%s: dst[%0d] @%08h = %02h, source byte = %02h", t.convert2string(), i,
                         t.dst + i, mem.rd_byte(t.dst + i), t.snap[i]));
        bad++;
      end
      if (bad == 0) n_bytes += t.len;
      // CHK-THROUGHPUT (MAS §12.1: one data beat per cycle once streaming), full-rate slave only.
      if (cfg.chk_stream && t.len >= 65536 && t.n_wbeats > 1) begin
        int unsigned w_span = t.last_w_cycle - t.first_w_cycle + 1;
        int unsigned r_span = t.last_r_cycle - t.first_r_cycle + 1;
        int unsigned r_idle = r_span - t.n_rbeats - t.r_stall;     // cycles with RVALID low (no AR outstanding yet)
        int unsigned bursts = t.aw_count;
        int unsigned allow  = STREAM_GAP * (bursts - 1) + STREAM_START;
        n_thru++;
        `uvm_info("THROUGHPUT", $sformatf("%s: W %0d beats in %0d cycles (%0d %%), idle in-burst %0d, between %0d bursts %0d (allowed %0d); R %0d beats in %0d cycles (%0d %%), RREADY stalls %0d, idle %0d (allowed %0d)",
                  t.convert2string(), t.n_wbeats, w_span, (t.n_wbeats * 100) / w_span, t.w_inburst_idle, bursts, t.w_between_idle, allow,
                  t.n_rbeats, r_span, (t.n_rbeats * 100) / r_span, t.r_stall, r_idle, allow), UVM_NONE)
        if (t.w_inburst_idle != 0)
          err("CHK-THROUGHPUT", $sformatf("%s: %0d cycles with WVALID low inside W bursts (MAS §12.1: one beat per cycle once streaming)", t.convert2string(), t.w_inburst_idle));
        if (t.r_stall != 0)
          err("CHK-THROUGHPUT", $sformatf("%s: R beats held %0d cycles by RREADY low with a full-rate slave (MAS §12.1)", t.convert2string(), t.r_stall));
        if (t.w_between_idle > allow)
          err("CHK-THROUGHPUT", $sformatf("%s: %0d idle W cycles between %0d bursts > %0d (STREAM_GAP %0d per burst, MAS §12.1)", t.convert2string(), t.w_between_idle, bursts, allow, STREAM_GAP));
        if (r_idle > allow)
          err("CHK-THROUGHPUT", $sformatf("%s: %0d idle R cycles over %0d bursts > %0d (STREAM_GAP %0d per burst, MAS §12.1)", t.convert2string(), r_idle, bursts, allow, STREAM_GAP));
      end
    end else n_err++;
    begin
      bit p0 = model.irq_pend[c]; int unsigned u0 = model.irq_unsure[c];
      model.on_complete(c, is_err, unsure);
      // Already booked by the STATUS_WIN bound: the IRQ_STATUS bit may have been read (cleared) since.
      if (t.irq_booked) begin model.irq_pend[c] = p0; model.irq_unsure[c] = u0; end
    end
    if (!model.irq_en[c] && model.mask[c] && done_cyc != 0) irq_free_until[c] = done_cyc + STATUS_WIN;
    n_xfers++;
    t.irq_en_at_done = model.irq_en[c]; t.mask_at_done = model.mask[c];
    xfer_ap.write(t);
    `uvm_info("SB", $sformatf("complete %s -> %s", t.convert2string(), t.outcome.name()), UVM_MEDIUM)
    last_complete[c] = cyc;
    if (closing[c] == t) closing[c] = null;
    else begin active[c] = null; axi_done_cyc[c] = 0; end
    if (active[c] == null && pend[c] != null) begin activate(c, pend[c]); pend[c] = null; end
  endfunction

  // ---------------- descriptor queue (AMB-11) ----------------
  // True when channel c's newest request t has provably not been accepted: the engine has been
  // busy with one descriptor R since before every request counted below (the engine takes the
  // next descriptor only after finishing R, MAS §9.3), and at least DESC_DEPTH other non-zero
  // descriptors were requested after R's first AR and at least ACCEPT_MAX cycles before t. Each
  // of them is either in the queue or found it full (work-conserving arbitration, MAS §6.3), and
  // nothing has left the queue since, so the queue was full when t was requested and still is.
  // Early re-triggers whose replace/latch outcome is not known yet are not counted (lower bound).
  function bit dq_full_proved(int c, output dma_xfer t);
    int r = -1; int unsigned n = 0;
    t = null;
    // (nested ifs: each object is tested for null before any member is read)
    if (active[c] == null) return 0;
    if (pend[c] != null) t = pend[c];
    else if (!active[c].first_ar_seen) t = active[c];
    if (t == null) return 0;
    if (t.len == 0) return 0;
    foreach (active[o]) if (active[o] != null) begin
      if (active[o] != t && active[o].first_ar_seen && active[o].len != 0 && axi_done_cyc[o] == 0) r = o;
    end
    if (r < 0) return 0;
    foreach (active[o]) begin
      if (o != r && active[o] != null) begin
        if (active[o] != t && !active[o].first_ar_seen && active[o].len != 0 &&
            active[o].trigger_cycle > active[r].first_ar_cycle && active[o].trigger_cycle + ACCEPT_MAX <= t.trigger_cycle) n++;
      end
      if (pend[o] != null) begin
        if (pend[o] != t && !pend[o].early && pend[o].len != 0 &&
            pend[o].trigger_cycle > active[r].first_ar_cycle && pend[o].trigger_cycle + ACCEPT_MAX <= t.trigger_cycle) n++;
      end
    end
    return n >= DESC_DEPTH;
  endfunction

  // Expected SYNC_LATCH.LATCHED (AMB-11): 0 when idle or once the channel's newest transfer has
  // issued its first AR (accepted before that) with no later request; 1 while the queue is
  // provably full (dq_full_proved); otherwise not determined (2).
  // REQ-START-05 / BUG-012: LATCHED records an EXTERNAL start only (XML SYNC_LATCH.LATCHED "Read 1
  // when an external start event was latched"; MAS §11.2). With no external start since the channel
  // was idle or had its newest request accepted, it reads 0 whatever software starts are pending.
  function int latched_exp(int c, bit idle);
    dma_xfer t;
    if (idle) begin ext_seen[c] = 0; return 0; end
    if (pend[c] == null && active[c] != null) begin
      if (active[c].first_ar_seen) begin ext_seen[c] = 0; return 0; end
    end
    if (!ext_seen[c]) return 0;
    if (dq_full_proved(c, t)) begin
      t.dq_stalled = 1;                             // the request provably waits on a full queue
      if (t.start_src != S_EXT) return 2;           // software request after an external one: LATCHED not determined
      n_dq_full++; return 1;
    end
    return 2;
  endfunction

  // ---------------- APB ----------------
  function void on_apb(dma_apb_evt e);
    int c = e.addr[11:8];
    // IRQ_STATUS read-to-clear or an IRQ_ENABLE_MASK write changes dma_irq after this edge.
    if ((!e.write && e.addr == 12'hF00) || (e.write && e.addr == 12'hF04)) irq_lvl_grace = e.cycle + 2;
    if (e.write) begin
      int ch; dma_start_src_e how;
      if (model.write(e.addr, e.data, ch, how)) start_xfer(ch, how, e.cycle);
    end else begin
      bit [31:0] exp, chk;
      int busy = 2; bit idle = 1;
      // With IRQ_ENABLE = 0, a CHANNEL_STATUS read showing DONE or ERROR is the completion event.
      // (With IRQ_ENABLE = 1 the ch_irq rising edge is, and a DONE seen before it fails CHK-REG.)
      if (dma_predictor::is_ch(e.addr) && e.addr[7:0] == 8'h10 && !model.irq_en[c] && reporting(c) != null && (e.data[1] || e.data[2])) begin
        dma_xfer t = reporting(c);
        bit prior_done = model.done_st[c] || (e.cycle <= model.st_unsure[c]);
        bit prior_err  = model.err_st[c]  || (e.cycle <= model.st_unsure[c]);
        if (!t.rd_err && !t.wr_err && t.len != 0 && reporting_done_cyc(c) == 0)
          err("CHK-COMPLETE", $sformatf("CHANNEL_STATUS=%08h at %0d reports completion of %s before its AXI work finished (%0d of %0d bytes, %0d B pending)",
              e.data, e.cycle, t.convert2string(), t.bytes_written, t.len, bq.size()));
        finish(c, e.cycle, e.cycle);
        // Outcome on the completing read itself, before the sticky model takes over.
        if (t.outcome == OUT_DONE) begin
          if (!e.data[1]) err("CHK-STATUS-OUTCOME", $sformatf("CHANNEL_STATUS=%08h at %0d: %s completed cleanly but DONE is 0", e.data, e.cycle, t.convert2string()));
          if (e.data[2] && !prior_err) err("CHK-STATUS-OUTCOME", $sformatf("CHANNEL_STATUS=%08h at %0d: ERROR set for clean transfer %s", e.data, e.cycle, t.convert2string()));
        end else begin
          if (!e.data[2]) err("CHK-STATUS-OUTCOME", $sformatf("CHANNEL_STATUS=%08h at %0d: %s ended with %s but ERROR is 0", e.data, e.cycle, t.convert2string(), t.outcome.name()));
          if (e.data[1] && !prior_done) err("CHK-STATUS-OUTCOME", $sformatf("CHANNEL_STATUS=%08h at %0d: DONE set for failed transfer %s (%s)", e.data, e.cycle, t.convert2string(), t.outcome.name()));
        end
      end
      // IRQ_ENABLE = 0 lateness bound: the AXI work of the reported transfer ended more than
      // STATUS_WIN cycles ago, so this CHANNEL_STATUS read must show DONE or ERROR.
      if (dma_predictor::is_ch(e.addr) && e.addr[7:0] == 8'h10 && !model.irq_en[c] && !e.data[1] && !e.data[2]) begin
        dma_xfer t = reporting(c);
        if (t != null) begin
          int unsigned d = reporting_done_cyc(c);
          if (t.len != 0 && d != 0 && e.cycle > d + STATUS_WIN) begin
            err("CHK-STATUS-LATE", $sformatf("CHANNEL_STATUS=%08h at %0d: %s finished its AXI work at %0d, no DONE/ERROR within %0d cycles (IRQ_ENABLE = 0)",
                e.data, e.cycle, t.convert2string(), d, STATUS_WIN));
            finish(c, e.cycle, e.cycle);
          end
        end
      end
      // Likewise an IRQ_STATUS bit for a channel whose transfer is still open (IRQ_ENABLE = 0).
      if (e.addr == 12'hF00) for (int k = 0; k < N_CH; k++) if (e.data[k] && !model.irq_en[k] && reporting(k) != null) begin
        dma_xfer t;
        t = reporting(k);
        if (!t.rd_err && !t.wr_err && t.len != 0 && reporting_done_cyc(k) == 0)
          err("CHK-COMPLETE", $sformatf("IRQ_STATUS=%08h at %0d reports completion of %s before its AXI work finished", e.data, e.cycle, t.convert2string()));
        finish(k, e.cycle, e.cycle);
      end
      if (dma_predictor::is_ch(e.addr)) begin
        idle = (active[c] == null) && (pend[c] == null) && (e.cycle > last_complete[c] + STATUS_WIN);
        // REQ-STA-01 / BUG-008: BUSY = 1 while the channel's transfer is active, including a transfer
        // latched by a re-trigger while the previous one was busy (XML: "1 = channel active").
        if (active[c] != null && active[c].first_ar_seen && axi_done_cyc[c] == 0) busy = 1;
        else if (idle) busy = 0;
      end
      model.read(e.addr, e.cycle, busy, idle,
                 (dma_predictor::is_ch(e.addr) && e.addr[7:0] == 8'h14) ? latched_exp(c, idle) : 2, exp, chk);
      n_reg_rd++;
      if ((e.data & chk) !== (exp & chk))
        err("CHK-REG", $sformatf("read %03h = %08h, expected %08h (checked bits %08h)", e.addr, e.data, exp, chk));
      if (dma_predictor::is_ch(e.addr) && e.addr[7:0] == 8'h10) begin
        if (model.code_nz[c] && e.cycle > model.st_unsure[c] && e.data[11:4] == 0)
          err("CHK-ERRCODE", $sformatf("ch%0d CHANNEL_STATUS=%08h: ERR_CODE is 0 after an error completion", c, e.data));
        // From reset until the first error the field keeps its reset value 0. A transfer that is
        // already failing (error response seen, or zero length) may update it before ERROR shows.
        if (!model.err_ever[c] && e.data[11:4] != 0 &&
            !(active[c] != null && (active[c].rd_err || active[c].wr_err || active[c].len == 0)))
          err("CHK-ERRCODE", $sformatf("ch%0d CHANNEL_STATUS=%08h: ERR_CODE non-zero with no error since reset (reset value 0)", c, e.data));
      end
      if (dma_predictor::is_glb(e.addr) && e.addr[7:0] == 8'h00) last_irqst_rd = e.cycle;
      model.after_read(e.addr, e.data, e.cycle);
    end
  endfunction

  // ---------------- AXI ----------------
  function void note_out(dma_axi_evt e);
    if (n_out != 0 && out_id >= 0 && out_id != e.id)
      err("CHK-ONE-DESC", $sformatf("%s while %0d burst(s) of ID %0d are outstanding", e.convert2string(), n_out, out_id));
    out_id = e.id; n_out++;
  endfunction

  function void burst_rules(dma_axi_evt e, dma_xfer t);
    int unsigned bytes = (e.len + 1) * 4;
    if (e.burst != 2'b01) err("CHK-BURST", $sformatf("%s: burst type must be INCR", e.convert2string()));
    if (e.size != 3'd2)   err("CHK-BURST", $sformatf("%s: AxSIZE must be 2 (32-bit bus)", e.convert2string()));
    if ({20'd0, e.addr[11:0]} + bytes > 4096)
      err("CHK-BURST", $sformatf("%s: burst crosses a 4 KB boundary", e.convert2string()));
    if (e.id != t.ch) err("CHK-ID", $sformatf("%s: ID must be the channel index %0d", e.convert2string(), t.ch));
    if (e.len + 1 > t.max_burst) t.max_burst = e.len + 1;
    if ({20'd0, e.addr[11:0]} + bytes == 4096) begin
      if (e.kind == AX_AR) t.crossed_4k_rd = 1; else t.crossed_4k_wr = 1;
    end
    n_bursts++;
  endfunction

  // A new AR/AW on a channel whose transfer has finished its AXI work, with a latched
  // re-trigger: the DUT has started the latched transfer before the old completion was
  // reported. The old one moves to closing[] until its interrupt / status read.
  function dma_xfer owner_for_request(dma_axi_evt e);
    int c = e.id;
    if (e.id >= N_CH) return null;
    // AMB-06: an early re-trigger is resolved by the active transfer's first read address.
    if (e.kind == AX_AR && active[c] != null && pend[c] != null) if (!active[c].first_ar_seen && pend[c].early) begin
      if (e.addr == pend[c].src && e.addr != active[c].src) begin
        `uvm_info("SB", $sformatf("ch%0d: %s replaced the not-yet-accepted %s (AMB-06, decided by ARADDR)", c,
                  pend[c].convert2string(), active[c].convert2string()), UVM_MEDIUM)
        pend[c].trigger_cycle = active[c].trigger_cycle;   // the request has been pending since the first START
        pend[c].retriggered = 0; pend[c].early = 0;
        n_replaced++; amb06_dec["replaced by ARADDR"]++;
        activate(c, pend[c]); pend[c] = null;
      end else if (pend[c].src == active[c].src && pend[c].len != 0) begin
        if (pend[c].dst != active[c].dst) pend[c].src_tie = 1;            // first AW decides
        else if (pend[c].len != active[c].len) pend[c].len_tie = 1;       // byte count decides
        else begin pend[c].optional = 1; pend[c].early = 0; amb06_dec["identical (second run optional)"]++; end
      end else begin pend[c].early = 0; amb06_dec["latched by ARADDR"]++; end   // accepted before the re-trigger
    end
    if (e.kind == AX_AW && active[c] != null && pend[c] != null && pend[c].early && pend[c].src_tie && active[c].aw_count == 0) begin
      if (e.addr == pend[c].dst) adopt(c, "AWADDR");
      else begin pend[c].early = 0; pend[c].src_tie = 0; amb06_dec["latched by AWADDR"]++; end   // original DESTINATION
    end
    if (active[c] != null && axi_done_cyc[c] != 0 && pend[c] != null) begin
      closing[c] = active[c]; closing_done_cyc[c] = axi_done_cyc[c];
      activate(c, pend[c]); pend[c] = null;
    end
    return active[c];
  endfunction

  // Round-robin bound at the first request of a descriptor (MAS §9.3, CHK-ARB-WAIT).
  function void arb_first_request(dma_xfer t, int unsigned cyc);
    t.first_ar_seen = 1; t.first_ar_cycle = cyc;
    for (int w = 0; w < N_CH; w++) begin
      dma_xfer o = active[w];
      if (w == t.ch || o == null || o.first_ar_seen || o.len == 0 || o.trigger_cycle >= cyc) continue;
      t.waiters_at_grant++;
      o.served_by[t.ch]++;
      if (o.served_by[t.ch] > o.max_served_while_waiting) o.max_served_while_waiting = o.served_by[t.ch];
      n_arb_chk++;
      if (o.served_by[t.ch] > 1)
        err("CHK-ARB-WAIT", $sformatf("ch%0d started its %0d-th descriptor (%s) while %s has been waiting since %0d: round-robin bound broken",
            t.ch, o.served_by[t.ch], t.convert2string(), o.convert2string(), o.trigger_cycle));
    end
  endfunction

  function void on_axi(dma_axi_evt e);
    dma_xfer t;
    case (e.kind)
      AX_AR: begin
        t = owner_for_request(e);
        if (t == null) begin err("CHK-AXI-UNEXPECTED", $sformatf("%s: no transfer started on that channel", e.convert2string())); return; end
        note_out(e); burst_rules(e, t);
        if (!t.first_ar_seen) arb_first_request(t, e.cycle);
        axi_done_cyc[t.ch] = 0;
        if (e.addr != t.ar_next)
          err("CHK-RD-ADDR", $sformatf("%s: expected ARADDR %08h for %s", e.convert2string(), t.ar_next, t.convert2string()));
        // AXI A3.4.1: beats after the first are aligned to the transfer size, so the next burst
        // starts at the aligned address after this one even when SOURCE is unaligned (AMB-09).
        t.ar_next = {e.addr[31:2], 2'b00} + (e.len + 1) * 4;
        t.rd_beats_req += e.len + 1;
        if (pend[t.ch] != null && pend[t.ch].early && pend[t.ch].len_tie && active[t.ch] == t &&
            64'(t.rd_beats_req) * 4 > ((64'(t.src[1:0]) + 64'(t.len) + 3) & ~64'd3)) adopt(t.ch, "read span");
        // Words spanned by [SOURCE, SOURCE + length): the source offset in its first word counts
        // (64-bit arithmetic: a transfer may end at 0xFFFF_FFFF).
        if (64'(t.rd_beats_req) * 4 > ((64'(t.src[1:0]) + 64'(t.len) + 3) & ~64'd3))
          err("CHK-RD-RANGE", $sformatf("%s: %0d bytes requested for a %0d-byte transfer from %08h", e.convert2string(), t.rd_beats_req * 4, t.len, t.src));
        if (rq.size() >= OUTS_MAX)
          err("CHK-OUTS", $sformatf("%s: read transaction %0d issued while %0d are outstanding (limit MAX_OUTSTANDING_TXNS = %0d)",
              e.convert2string(), rq.size() + 1, rq.size(), OUTS_MAX));
        if (rq.size() + 1 > t.max_outstanding_r) t.max_outstanding_r = rq.size() + 1;
        rq.push_back(t); rq_beats.push_back(e.len + 1);
      end
      AX_R: begin
        if (rq.size() == 0) begin err("CHK-AXI-UNEXPECTED", $sformatf("%s with no outstanding read", e.convert2string())); return; end
        t = rq[0];
        if (t.n_rbeats == 0) t.first_r_cycle = e.cycle;
        t.r_stall += e.wait_cyc;
        t.last_r_cycle = e.cycle; t.n_rbeats++;
        if (e.id != t.ch) begin
          if (cfg.id_fault_r != 0) n_idf_r++;   // TS-19: injected by the slave, flagged by the RTL (§24.3)
          else err("CHK-ID", $sformatf("%s: RID must be %0d (the slave echoes ARID)", e.convert2string(), t.ch));
        end
        t.rd_beats_got++;
        if (e.resp == 2'b00 && !t.rd_err) t.rd_ok_bytes += 4;
        if (e.resp != 2'b00 && !t.rd_err) begin t.rd_err = 1; t.rd_err_resp = e.resp; end
        if (--rq_beats[0] == 0) begin void'(rq.pop_front()); void'(rq_beats.pop_front()); n_out--; end
      end
      AX_AW: begin
        t = owner_for_request(e);
        if (t == null) begin err("CHK-AXI-UNEXPECTED", $sformatf("%s: no transfer started on that channel", e.convert2string())); return; end
        axi_done_cyc[t.ch] = 0;
        note_out(e); burst_rules(e, t);
        if (!t.first_ar_seen) arb_first_request(t, e.cycle);
        if (e.addr != t.aw_next)
          err("CHK-AW-ADDR", $sformatf("%s: expected AWADDR %08h (destination + bytes already issued) for %s",
              e.convert2string(), t.aw_next, t.convert2string()));
        t.aw_next = e.addr + (e.len + 1) * 4;
        t.aw_count++;
        if (bq.size() >= OUTS_MAX)
          err("CHK-OUTS", $sformatf("%s: write transaction %0d issued while %0d await B (limit MAX_OUTSTANDING_TXNS = %0d)",
              e.convert2string(), bq.size() + 1, bq.size(), OUTS_MAX));
        if (bq.size() + 1 > t.max_outstanding_w) t.max_outstanding_w = bq.size() + 1;
        t.wbursts.push_back('{addr: e.addr, beats: e.len + 1, seen: 0});
        wq.push_back(t); bq.push_back(t);
      end
      AX_W: begin
        bit [31:0] base;
        if (wq.size() == 0) begin err("CHK-AXI-UNEXPECTED", $sformatf("%s before its AW", e.convert2string())); return; end
        t = wq[0];
        base = {t.wbursts[0].addr[31:2], 2'b00} + t.wbursts[0].seen * 4;
        t.wbursts[0].seen++;
        if (t.n_wbeats == 0) t.first_w_cycle = e.cycle;
        else if (e.cycle > t.last_w_cycle + 1 + e.wait_cyc) begin   // cycles with WVALID low since the previous beat
          if (t.wbursts[0].seen > 1) t.w_inburst_idle += e.cycle - t.last_w_cycle - 1 - e.wait_cyc;
          else                       t.w_between_idle += e.cycle - t.last_w_cycle - 1 - e.wait_cyc;
        end
        t.last_w_cycle = e.cycle; t.n_wbeats++;
        if (e.last != (t.wbursts[0].seen == t.wbursts[0].beats))
          err("CHK-WLAST", $sformatf("%s: beat %0d of %0d", e.convert2string(), t.wbursts[0].seen, t.wbursts[0].beats));
        for (int i = 0; i < 4; i++) if (e.strb[i]) begin
          bit [31:0] ba = base + i;
          if (ba < t.dst || 33'(ba) >= 33'(t.dst) + 33'(t.len))     // 33 bits: the destination may end at 0xFFFF_FFFF
            err("CHK-WR-RANGE", $sformatf("%s: byte %08h is outside the destination [%08h, %08h) of %s",
                e.convert2string(), ba, t.dst, 33'(t.dst) + 33'(t.len), t.convert2string()));
          else begin
            t.bytes_written++;
            if ((!t.rd_err || (ba - t.dst) < t.rd_ok_bytes) && e.data[i*8 +: 8] !== t.snap[ba - t.dst] && t.n_bad_wdata++ < 8)
              err("CHK-WDATA", $sformatf("%s: byte %08h = %02h, source byte = %02h (%s)", e.convert2string(), ba,
                  e.data[i*8 +: 8], t.snap[ba - t.dst], t.convert2string()));
          end
        end
        if (t.wbursts[0].seen == t.wbursts[0].beats) begin void'(t.wbursts.pop_front()); void'(wq.pop_front()); end
      end
      AX_B: begin
        if (bq.size() == 0) begin err("CHK-AXI-UNEXPECTED", $sformatf("%s with no outstanding write", e.convert2string())); return; end
        t = bq.pop_front();
        if (e.id != t.ch) begin
          if (cfg.id_fault_b != 0) n_idf_b++;   // TS-19: injected by the slave, flagged by the RTL (§24.3)
          else err("CHK-ID", $sformatf("%s: BID must be %0d", e.convert2string(), t.ch));
        end
        if (e.resp != 2'b00 && !t.wr_err) begin
          t.wr_err = 1; t.wr_err_resp = e.resp; t.wr_err_burst = t.b_count; t.wr_err_out = bq.size() + 1;
        end else if (e.resp == 2'b00 && t.wr_err) t.b_ok_after_err++;   // error was not the last response
        t.b_count++; n_out--;
      end
      default: ;
    endcase
    if (e.kind == AX_R || e.kind == AX_B || e.kind == AX_W) begin
      // AMB-06 length tie, shorter candidate: the DUT ran the replacing request if its AXI work ends
      // with exactly the candidate's byte count written (reads done, nothing outstanding).
      if (t != null && active[t.ch] == t && pend[t.ch] != null && pend[t.ch].early && pend[t.ch].len_tie &&
          pend[t.ch].len < t.len && t.bytes_written == pend[t.ch].len && t.rd_beats_got == t.rd_beats_req && bq.size() == 0 && wq.size() == 0)
        adopt(t.ch, "byte count");
      if (t != null && active[t.ch] == t && axi_done_cyc[t.ch] == 0 && work_done(t)) axi_done_cyc[t.ch] = e.cycle;
    end
  endfunction

  // ---------------- interrupts ----------------
  function void on_irq(dma_irq_evt e);
    bit            contiguous;
    bit [N_CH-1:0] rising;
    bit [N_CH-1:0] exp_global;      // model: masked-in completions with IRQ_ENABLE at this edge
    bit            free;
    dma_xfer       t;
    int unsigned   d;
    contiguous = (e.cycle == prev_irq_cyc + 1);
    rising     = e.ch_irq & ~(contiguous ? prev_ch_irq : {N_CH{1'b0}});
    exp_global = '0;
    free       = 0;
    for (int c = 0; c < N_CH; c++) if (rising[c]) begin
      t = reporting(c);
      if (!model.irq_en[c])
        err("CHK-IRQ", $sformatf("ch_irq[%0d] at %0d with IRQ_ENABLE = 0", c, e.cycle));
      else if (t == null)
        err("CHK-IRQ", $sformatf("ch_irq[%0d] at %0d with no transfer in progress", c, e.cycle));
      else if (reporting_done_cyc(c) == 0)
        err("CHK-COMPLETE", $sformatf("ch_irq[%0d] at %0d before the transfer's AXI work finished: %s (reads %0d/%0d, %0d W bursts and %0d B pending, %0d of %0d bytes)",
            c, e.cycle, t.convert2string(), t.rd_beats_got, t.rd_beats_req, wq.size(), bq.size(), t.bytes_written, t.len));
      // REQ-IRQ-03 (XML: a read "clears sticky bits back to the current live IRQ state"): an
      // IRQ_STATUS read within 2 cycles of this completion event meets the live source, so the bit
      // must survive the read; the completion is booked after the read (unsure for 2 cycles) and
      // the next IRQ_STATUS read must show it (CHK-REG). Counted as the live-read case.
      if (t != null && model.irq_en[c] && last_irqst_rd != 0 && e.cycle <= last_irqst_rd + 2) begin n_irqst_live++; t.irqst_live = 1; end
      if (t != null && model.irq_en[c]) finish(c, e.cycle, e.cycle + 2);
    end
    // Model prediction: every masked-in IRQ_ENABLE completion at this edge must raise dma_irq.
    for (int c = 0; c < N_CH; c++) if (rising[c] && model.irq_en[c] && model.mask[c]) exp_global = exp_global | (N_CH'(1) << c);
    // AMB-02: a masked-in completion on a channel with IRQ_ENABLE = 0 may also pulse dma_irq,
    // but only around that completion: from the end of its AXI work for STATUS_WIN cycles.
    for (int c = 0; c < N_CH; c++) if (model.mask[c] && !model.irq_en[c]) begin
      d = reporting_done_cyc(c);
      if (d != 0 && e.cycle >= d && e.cycle <= d + STATUS_WIN) free = 1;
      if (e.cycle <= irq_free_until[c]) free = 1;
    end
    // AMB-05: the pulse width is open, so a high level continuing from an accepted pulse is
    // allowed for up to STATUS_WIN cycles.
    if (contiguous && prev_dma_irq && dma_irq_run < STATUS_WIN) free = 1;
    // REQ-IRQ-04 / BUG-010: dma_irq is the level |(IRQ_STATUS & MASK), so it stays high while a
    // masked-in bit is pending (checked exactly by CHK-IRQ-LEVEL below).
    for (int c = 0; c < N_CH; c++) begin
      if (model.mask[c] && model.irq_pend[c]) free = 1;
      // a masked-in completion the model has not booked yet (IRQ_ENABLE = 0: booked at the status read)
      if (model.mask[c] && reporting(c) != null && reporting_done_cyc(c) != 0 && e.cycle >= reporting_done_cyc(c)) free = 1;
    end
    if (e.cycle <= irq_lvl_grace) free = 1;
    if (exp_global != 0 && !e.dma_irq)
      err("CHK-IRQ", $sformatf("dma_irq low at %0d although channels %b completed with IRQ_ENABLE and IRQ_ENABLE_MASK=%b", e.cycle, exp_global, model.mask));
    if (exp_global == 0 && e.dma_irq && !free)
      err("CHK-IRQ", $sformatf("dma_irq high at %0d without a masked-in completion (ch_irq=%b rising=%b irq_en0=%0b mask=%b)", e.cycle, e.ch_irq, rising, model.irq_en[0], model.mask));
    dma_irq_run  = (e.dma_irq && contiguous && prev_dma_irq) ? dma_irq_run + 1 : (e.dma_irq ? 1 : 0);
    prev_ch_irq  = e.ch_irq; prev_dma_irq = e.dma_irq; prev_irq_cyc = e.cycle;
  endfunction

  // CHK-IRQ-LEVEL (REQ-IRQ-04, BUG-010). XML: IRQ_STATUS = "Sticky pending interrupt bits",
  // IRQ_ENABLE_MASK = "Mask bits controlling each channel's contribution to the global IRQ"; MAS §8.1
  // "Global interrupt ... OR of per-channel events masked by software-controlled enables". So
  // dma_irq = |(IRQ_STATUS & IRQ_ENABLE_MASK), a level held until software clears IRQ_STATUS.
  // The host monitor reports every edge on which dma_irq is high, so no event = low.
  //   low  while a masked-in pending bit is settled (past its unsure window)  -> error
  //   high while no masked-in bit is pending, none can be (a masked channel whose AXI work has
  //        finished but whose completion the model has not booked yet), and no grace applies -> error
  function void check_irq_level(int unsigned cyc, ref dma_irq_evt q[$]);
    bit lvl, can;
    bit [N_CH-1:0] p_sure, p_any;
    lvl = 0; can = 0; p_sure = '0; p_any = '0;
    foreach (q[i]) if (q[i].dma_irq) lvl = 1;
    for (int c = 0; c < N_CH; c++) begin
      p_any[c]  = model.irq_pend[c] && model.mask[c];
      p_sure[c] = p_any[c] && (cyc > model.irq_unsure[c]);
      if (model.mask[c] && reporting(c) != null && reporting_done_cyc(c) != 0 && cyc >= reporting_done_cyc(c)) can = 1;
      if (model.mask[c] && cyc <= irq_free_until[c]) can = 1;
    end
    if (cyc <= irq_lvl_grace) return;
    n_irq_lvl++;
    if (p_sure != 0 && !lvl)
      err("CHK-IRQ-LEVEL", $sformatf("dma_irq low at %0d while IRQ_STATUS bits %b are pending under IRQ_ENABLE_MASK=%b (global IRQ must hold until IRQ_STATUS is read)",
          cyc, p_sure, model.mask));
    if (lvl && p_any == 0 && !can)
      err("CHK-IRQ-LEVEL", $sformatf("dma_irq high at %0d with no pending IRQ_STATUS bit under IRQ_ENABLE_MASK=%b", cyc, model.mask));
  endfunction

  function void check_phase(uvm_phase phase);
    foreach (active[c]) begin
      if (active[c] != null)
        `uvm_error("CHK-DRAIN", $sformatf("%s never completed (AXI work %s)", active[c].convert2string(),
                   axi_done_cyc[c] ? "finished" : "unfinished"))
      if (closing[c] != null)
        `uvm_error("CHK-DRAIN", $sformatf("%s finished its AXI work but its completion was never reported", closing[c].convert2string()))
      if (pend[c] != null && !pend[c].optional)
        `uvm_error("CHK-RETRIGGER", $sformatf("%s was accepted while the channel was busy but never ran", pend[c].convert2string()))
    end
    if (n_xfers   < cfg.min_xfers)  `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d transfers checked, need %0d", n_xfers, cfg.min_xfers))
    if (n_bytes   < cfg.min_bytes)  `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d bytes compared, need %0d", n_bytes, cfg.min_bytes))
    if (n_reg_rd  < cfg.min_reg_rd) `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d register reads checked, need %0d", n_reg_rd, cfg.min_reg_rd))
    if (n_err     < cfg.min_err)    `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d error completions, need %0d", n_err, cfg.min_err))
    if (n_retrig  < cfg.min_retrig) `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d busy re-triggers, need %0d", n_retrig, cfg.min_retrig))
    if (cfg.chk_stream && n_thru == 0) `uvm_error("CHK-NONVACUOUS", "CHK-THROUGHPUT enabled but no clean transfer of 64 KiB or more was measured")
    if (n_dq_full < cfg.min_dq_full) `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d SYNC_LATCH reads with the descriptor queue provably full (LATCHED = 1 checked), need %0d", n_dq_full, cfg.min_dq_full))
    if (n_arb_chk < cfg.min_arb)    `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d arbitration-wait observations, need %0d", n_arb_chk, cfg.min_arb))
    // CHK-ID-FAULT (TS-19): the mismatching RID/BID values the monitor saw are exactly the
    // faults the slave injected, and at least one of each kind was injected. The RTL's
    // §24.3 assertion must flag each one: scripts/run.sh compares its message count with
    // the ID-FAULT line printed here.
    if (cfg.id_fault_r != 0 || cfg.id_fault_b != 0) begin
      `uvm_info("ID-FAULT", $sformatf("ID-FAULT injected r=%0d b=%0d seen r=%0d b=%0d", cfg.id_inj_r, cfg.id_inj_b, n_idf_r, n_idf_b), UVM_NONE)
      if (n_idf_r != cfg.id_inj_r || n_idf_b != cfg.id_inj_b)
        `uvm_error("CHK-ID-FAULT", $sformatf("monitor saw %0d wrong RID / %0d wrong BID, slave injected %0d / %0d", n_idf_r, n_idf_b, cfg.id_inj_r, cfg.id_inj_b))
      if ((cfg.id_fault_r != 0 && cfg.id_inj_r == 0) || (cfg.id_fault_b != 0 && cfg.id_inj_b == 0))
        `uvm_error("CHK-NONVACUOUS", $sformatf("ID faults requested r=%0d b=%0d but injected r=%0d b=%0d", cfg.id_fault_r, cfg.id_fault_b, cfg.id_inj_r, cfg.id_inj_b))
    end
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SB", $sformatf("transfers=%0d bytes_compared=%0d error_completions=%0d bursts=%0d register_reads=%0d retriggers=%0d (replaced=%0d) queue_full_reads=%0d arb_waits=%0d mismatches=%0d",
              n_xfers, n_bytes, n_err, n_bursts, n_reg_rd, n_retrig, n_replaced, n_dq_full, n_arb_chk, n_mism), UVM_NONE)
    `uvm_info("SB", $sformatf("IRQ_STATUS reads meeting a live completion: %0d", n_irqst_live), UVM_NONE)
    `uvm_info("SB", $sformatf("IRQ_ENABLE=0 completions booked by the STATUS_WIN bound: %0d", n_irq_booked), UVM_NONE)
    foreach (amb06_dec[k]) `uvm_info("SB", $sformatf("AMB-06 decision: %s x%0d", k, amb06_dec[k]), UVM_NONE)
  endfunction
endclass
