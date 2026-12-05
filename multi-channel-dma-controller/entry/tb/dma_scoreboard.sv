// dma_scoreboard.sv - end-to-end transfer checking, AXI burst rules, register and
// interrupt checks against dma_predictor.
//
// Once per clock the scoreboard processes that edge's events in a fixed order: reset,
// APB accesses (register model, software starts), external starts, AXI handshakes,
// interrupts.
//
// Checks (IDs used in testplan.md):
//   CHK-REG            APB read data vs the register model (masked where timing is open)
//   CHK-ERRCODE        ERR_CODE non-zero after an error completion
//   CHK-AXI-UNEXPECTED AXI traffic for a channel with no started transfer
//   CHK-ONE-DESC       all outstanding AXI transactions belong to one descriptor (addendum §23.3)
//   CHK-ID             ARID/AWID/RID/BID = channel index (addendum §23.3)
//   CHK-BURST          INCR, AxSIZE = bus width, no burst crosses a 4 KB boundary (§6.4, §17.2)
//   CHK-RD-ADDR        read bursts walk the source contiguously from SOURCE_ADDRESS
//   CHK-RD-RANGE       no read beyond the word containing the last source byte
//   CHK-AW-ADDR        each write burst starts where the previous one ended (addendum §24.2)
//   CHK-WLAST          WLAST exactly on the last beat of each burst
//   CHK-WR-RANGE       no byte written outside [DESTINATION, DESTINATION + length) (§6.4, §7.2)
//   CHK-WDATA          every written byte equals the source byte at the same offset
//   CHK-COMPLETE       completion only after all bytes written and all responses
//                      received (§6.4, §8.3); DONE vs ERROR from the AXI responses seen
//   CHK-COPY           destination memory equals the source snapshot at completion
//   CHK-IRQ            per-channel interrupt only on completion with IRQ_ENABLE; global
//                      interrupt = OR of completion events masked by IRQ_ENABLE_MASK (§8.1)
//   CHK-IRQ-LATE       completion reported within 64 cycles of the last AXI response
//   CHK-ZERO-LEN       zero length: no AXI traffic, reported as an error (§6.1)
//   CHK-DRAIN          every started transfer completed by the end of the test
//   CHK-NONVACUOUS     per-test floors
`uvm_analysis_imp_decl(_apb)
`uvm_analysis_imp_decl(_irq)
`uvm_analysis_imp_decl(_axi)

class dma_scoreboard extends uvm_component;
  `uvm_component_utils(dma_scoreboard)
  uvm_analysis_imp_apb #(dma_apb_evt, dma_scoreboard) apb_imp;
  uvm_analysis_imp_irq #(dma_irq_evt, dma_scoreboard) irq_imp;
  uvm_analysis_imp_axi #(dma_axi_evt, dma_scoreboard) axi_imp;
  uvm_analysis_port #(dma_xfer)    xfer_ap;    // completed transfers -> coverage
  uvm_analysis_port #(dma_axi_evt) burst_ap;   // AR/AW bursts and R/B responses -> coverage
  uvm_analysis_port #(dma_apb_evt) reg_ap;     // register accesses -> coverage

  dma_ctl_vif_t  ctl;
  dma_env_cfg    cfg;
  dma_axi_slave  mem;          // memory model (backdoor) for snapshots and CHK-COPY
  dma_predictor  model;

  dma_apb_evt    apb_q[$];
  dma_irq_evt    irq_q[$];
  dma_axi_evt    axi_q[$];

  dma_xfer       active[N_CH];         // started, not yet reported complete
  int unsigned   axi_done_cyc[N_CH];   // cycle the transfer's AXI work finished (0: not yet)
  int unsigned   last_complete[N_CH];  // cycle of the last completion report
  dma_xfer       wq[$];                // owner of each AW burst still expecting W beats (AW order)
  dma_xfer       bq[$];                // owner of each AW burst still expecting B (AW order)
  dma_xfer       rq[$];                // owner of each outstanding R beat burst (AR order)
  int unsigned   rq_beats[$];
  int            out_id = -1;          // ID of outstanding AXI transactions
  int unsigned   n_out;                // outstanding bursts (AR not fully returned, AW without B)
  int unsigned   last_irq_free_cyc[N_CH];  // irq_en = 0 completion: global IRQ may pulse until then

  int unsigned   n_xfers, n_bytes, n_reg_rd, n_err, n_mism, n_bursts;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    apb_imp = new("apb_imp", this); irq_imp = new("irq_imp", this); axi_imp = new("axi_imp", this);
    xfer_ap = new("xfer_ap", this); burst_ap = new("burst_ap", this); reg_ap = new("reg_ap", this);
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
    foreach (a[i]) on_apb(a[i]);
    foreach (q[i]) for (int c = 0; c < N_CH; c++)
      if (q[i].sync[c] && model.en[c] && model.sync_en[c]) start_xfer(c, S_EXT, q[i].cycle);
    foreach (x[i]) on_axi(x[i]);
    foreach (q[i]) on_irq(q[i]);
    // completion watchdog (channels with IRQ_ENABLE = 1; others complete when CHANNEL_STATUS shows it)
    for (int c = 0; c < N_CH; c++) if (active[c] != null && axi_done_cyc[c] != 0 && model.irq_en[c]) begin
      if (cyc > axi_done_cyc[c] + 64) begin
        err("CHK-IRQ-LATE", $sformatf("%s: AXI work finished at %0d, no completion interrupt by %0d",
            active[c].convert2string(), axi_done_cyc[c], cyc));
        active[c] = null; axi_done_cyc[c] = 0;
      end
    end
  endfunction

  function void on_reset(int unsigned cyc);
    foreach (active[c]) begin active[c] = null; axi_done_cyc[c] = 0; last_complete[c] = cyc; end
    wq.delete(); bq.delete(); rq.delete(); rq_beats.delete(); out_id = -1; n_out = 0;
    model.reset();
  endfunction

  // ---------------- transfers ----------------
  function void start_xfer(int c, dma_start_src_e how, int unsigned cyc);
    dma_xfer t;
    if (active[c] != null) begin
      `uvm_warning("TB-RETRIGGER", $sformatf("ch%0d restarted while %s is in progress; not modelled (AMB-06)", c, active[c].convert2string()))
      return;
    end
    t = dma_xfer::type_id::create("t");
    t.ch = c; t.len = model.eff_len(c); t.src = model.src[c]; t.dst = model.dst[c];
    t.block_mode = model.mode_blk[c]; t.start_src = how; t.trigger_cycle = cyc;
    t.concurrent = n_active();
    t.ar_next = t.src; t.aw_next = t.dst;
    t.snap = new[t.len];
    foreach (t.snap[i]) t.snap[i] = mem.rd_byte(t.src + i);
    active[c] = t; axi_done_cyc[c] = 0;
    model.on_start(c);
    if (t.len == 0) axi_done_cyc[c] = cyc + 1;      // nothing to move: completion expected (as an error)
    `uvm_info("SB", $sformatf("start %s", t.convert2string()), UVM_MEDIUM)
  endfunction

  function bit work_done(dma_xfer t);
    if (t.rd_beats_got != t.rd_beats_req || bq.size() != 0 || wq.size() != 0) return 0;
    if (t.rd_err || t.wr_err) return (n_out == 0);
    return t.bytes_written >= t.len;
  endfunction

  function void finish(int c, int unsigned cyc, int unsigned unsure);
    dma_xfer t = active[c];
    bit is_err;
    if (t.len == 0)       t.outcome = OUT_ZERO_LEN;
    else if (t.rd_err)    t.outcome = (t.rd_err_resp == 2'b11) ? OUT_RD_DECERR : OUT_RD_SLVERR;
    else if (t.wr_err)    t.outcome = (t.wr_err_resp == 2'b11) ? OUT_WR_DECERR : OUT_WR_SLVERR;
    else                  t.outcome = OUT_DONE;
    is_err = (t.outcome != OUT_DONE);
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
    end else n_err++;
    model.on_complete(c, is_err, unsure);
    if (!model.irq_en[c]) last_irq_free_cyc[c] = unsure;
    n_xfers++;
    xfer_ap.write(t);
    `uvm_info("SB", $sformatf("complete %s -> %s", t.convert2string(), t.outcome.name()), UVM_MEDIUM)
    active[c] = null; axi_done_cyc[c] = 0; last_complete[c] = cyc;
  endfunction

  // ---------------- APB ----------------
  function void on_apb(dma_apb_evt e);
    int c = e.addr[11:8];
    reg_ap.write(e);
    if (e.write) begin
      int ch; dma_start_src_e how;
      if (model.write(e.addr, e.data, ch, how)) start_xfer(ch, how, e.cycle);
    end else begin
      bit [31:0] exp, chk;
      int busy = 2; bit idle = 1;
      // A CHANNEL_STATUS read showing DONE or ERROR completes the channel's transfer (the only
      // completion indication when IRQ_ENABLE = 0).
      if (dma_predictor::is_ch(e.addr) && e.addr[7:0] == 8'h10 && active[c] != null && (e.data[1] || e.data[2])) begin
        if (!active[c].rd_err && !active[c].wr_err && active[c].len != 0 && axi_done_cyc[c] == 0)
          err("CHK-COMPLETE", $sformatf("CHANNEL_STATUS=%08h at %0d reports completion of %s before its AXI work finished (%0d of %0d bytes, %0d B pending)",
              e.data, e.cycle, active[c].convert2string(), active[c].bytes_written, active[c].len, bq.size()));
        finish(c, e.cycle, e.cycle);
      end
      // Likewise an IRQ_STATUS bit for a channel whose transfer is still open (IRQ_ENABLE = 0).
      if (e.addr == 12'hF00) for (int k = 0; k < N_CH; k++) if (e.data[k] && active[k] != null) begin
        if (!active[k].rd_err && !active[k].wr_err && active[k].len != 0 && axi_done_cyc[k] == 0)
          err("CHK-COMPLETE", $sformatf("IRQ_STATUS=%08h at %0d reports completion of %s before its AXI work finished", e.data, e.cycle, active[k].convert2string()));
        finish(k, e.cycle, e.cycle);
      end
      if (dma_predictor::is_ch(e.addr)) begin
        idle = (active[c] == null) && (e.cycle > last_complete[c] + 16);
        if (active[c] != null && active[c].first_ar_seen && axi_done_cyc[c] == 0) busy = 1;
        else if (idle) busy = 0;
      end
      model.read(e.addr, e.cycle, busy, idle, exp, chk);
      n_reg_rd++;
      if ((e.data & chk) !== (exp & chk))
        err("CHK-REG", $sformatf("read %03h = %08h, expected %08h (checked bits %08h)", e.addr, e.data, exp, chk));
      if (dma_predictor::is_ch(e.addr) && e.addr[7:0] == 8'h10 && model.code_nz[c] && e.cycle > model.st_unsure[c]
          && e.data[11:4] == 0)
        err("CHK-ERRCODE", $sformatf("ch%0d CHANNEL_STATUS=%08h: ERR_CODE is 0 after an error completion", c, e.data));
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
    burst_ap.write(e);
  endfunction

  function void on_axi(dma_axi_evt e);
    dma_xfer t;
    case (e.kind)
      AX_AR: begin
        t = (e.id < N_CH) ? active[e.id] : null;
        if (t == null) begin err("CHK-AXI-UNEXPECTED", $sformatf("%s: no transfer started on that channel", e.convert2string())); return; end
        note_out(e); burst_rules(e, t);
        t.first_ar_seen = 1;
        axi_done_cyc[t.ch] = 0;
        if (e.addr != t.ar_next)
          err("CHK-RD-ADDR", $sformatf("%s: expected ARADDR %08h for %s", e.convert2string(), t.ar_next, t.convert2string()));
        t.ar_next = e.addr + (e.len + 1) * 4;
        t.rd_beats_req += e.len + 1;
        if (t.rd_beats_req * 4 > ((t.len + 3) & ~32'd3))
          err("CHK-RD-RANGE", $sformatf("%s: %0d bytes requested for a %0d-byte transfer", e.convert2string(), t.rd_beats_req * 4, t.len));
        rq.push_back(t); rq_beats.push_back(e.len + 1);
      end
      AX_R: begin
        if (rq.size() == 0) begin err("CHK-AXI-UNEXPECTED", $sformatf("%s with no outstanding read", e.convert2string())); return; end
        burst_ap.write(e);   // response coverage (dma_resp_cg)
        t = rq[0];
        t.rd_beats_got++;
        if (e.resp != 2'b00 && !t.rd_err) begin t.rd_err = 1; t.rd_err_resp = e.resp; end
        if (--rq_beats[0] == 0) begin void'(rq.pop_front()); void'(rq_beats.pop_front()); n_out--; end
      end
      AX_AW: begin
        t = (e.id < N_CH) ? active[e.id] : null;
        if (t == null) begin err("CHK-AXI-UNEXPECTED", $sformatf("%s: no transfer started on that channel", e.convert2string())); return; end
        axi_done_cyc[t.ch] = 0;
        note_out(e); burst_rules(e, t);
        if (e.addr != t.aw_next)
          err("CHK-AW-ADDR", $sformatf("%s: expected AWADDR %08h (destination + bytes already issued) for %s",
              e.convert2string(), t.aw_next, t.convert2string()));
        t.aw_next = e.addr + (e.len + 1) * 4;
        t.aw_count++;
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
        if (e.last != (t.wbursts[0].seen == t.wbursts[0].beats))
          err("CHK-WLAST", $sformatf("%s: beat %0d of %0d", e.convert2string(), t.wbursts[0].seen, t.wbursts[0].beats));
        for (int i = 0; i < 4; i++) if (e.strb[i]) begin
          bit [31:0] ba = base + i;
          if (ba < t.dst || ba >= t.dst + t.len)
            err("CHK-WR-RANGE", $sformatf("%s: byte %08h is outside the destination [%08h, %08h) of %s",
                e.convert2string(), ba, t.dst, t.dst + t.len, t.convert2string()));
          else begin
            t.bytes_written++;
            if (!t.rd_err && e.data[i*8 +: 8] !== t.snap[ba - t.dst] && t.n_bad_wdata++ < 8)
              err("CHK-WDATA", $sformatf("%s: byte %08h = %02h, source byte = %02h (%s)", e.convert2string(), ba,
                  e.data[i*8 +: 8], t.snap[ba - t.dst], t.convert2string()));
          end
        end
        if (t.wbursts[0].seen == t.wbursts[0].beats) begin void'(t.wbursts.pop_front()); void'(wq.pop_front()); end
      end
      AX_B: begin
        if (bq.size() == 0) begin err("CHK-AXI-UNEXPECTED", $sformatf("%s with no outstanding write", e.convert2string())); return; end
        burst_ap.write(e);   // response coverage (dma_resp_cg)
        t = bq.pop_front();
        if (e.id != t.ch) err("CHK-ID", $sformatf("%s: BID must be %0d", e.convert2string(), t.ch));
        t.b_count++; n_out--;
        if (e.resp != 2'b00 && !t.wr_err) begin t.wr_err = 1; t.wr_err_resp = e.resp; end
      end
      default: ;
    endcase
    if (e.kind == AX_R || e.kind == AX_B || e.kind == AX_W) begin
      if (t != null && active[t.ch] == t && axi_done_cyc[t.ch] == 0 && work_done(t)) axi_done_cyc[t.ch] = e.cycle;
    end
  endfunction

  // ---------------- interrupts ----------------
  function void on_irq(dma_irq_evt e);
    bit [N_CH-1:0] masked_events = e.ch_irq & model.mask;
    bit            free = 0;
    for (int c = 0; c < N_CH; c++) if (e.ch_irq[c]) begin
      if (!model.irq_en[c])
        err("CHK-IRQ", $sformatf("ch_irq[%0d] at %0d with IRQ_ENABLE = 0", c, e.cycle));
      else if (active[c] == null)
        err("CHK-IRQ", $sformatf("ch_irq[%0d] at %0d with no transfer in progress", c, e.cycle));
      else if (axi_done_cyc[c] == 0)
        err("CHK-COMPLETE", $sformatf("ch_irq[%0d] at %0d before the transfer's AXI work finished: %s (reads %0d/%0d, %0d W bursts and %0d B pending, %0d of %0d bytes)",
            c, e.cycle, active[c].convert2string(), active[c].rd_beats_got, active[c].rd_beats_req, wq.size(), bq.size(),
            active[c].bytes_written, active[c].len));
      if (active[c] != null && model.irq_en[c]) finish(c, e.cycle, e.cycle + 2);
    end
    // AMB-02: a masked-in completion on a channel with IRQ_ENABLE = 0 may also pulse dma_irq.
    for (int c = 0; c < N_CH; c++)
      if (model.mask[c] && (e.cycle <= last_irq_free_cyc[c] || (active[c] != null && !model.irq_en[c]))) free = 1;
    if (masked_events != 0 && !e.dma_irq)
      err("CHK-IRQ", $sformatf("dma_irq low at %0d although ch_irq=%b and IRQ_ENABLE_MASK=%b", e.cycle, e.ch_irq, model.mask));
    if (masked_events == 0 && e.dma_irq && !free)
      err("CHK-IRQ", $sformatf("dma_irq high at %0d without a masked-in completion (ch_irq=%b mask=%b)", e.cycle, e.ch_irq, model.mask));
  endfunction

  function void check_phase(uvm_phase phase);
    foreach (active[c]) if (active[c] != null)
      `uvm_error("CHK-DRAIN", $sformatf("%s never completed (AXI work %s)", active[c].convert2string(),
                 axi_done_cyc[c] ? "finished" : "unfinished"))
    if (n_xfers   < cfg.min_xfers)  `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d transfers checked, need %0d", n_xfers, cfg.min_xfers))
    if (n_bytes   < cfg.min_bytes)  `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d bytes compared, need %0d", n_bytes, cfg.min_bytes))
    if (n_reg_rd  < cfg.min_reg_rd) `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d register reads checked, need %0d", n_reg_rd, cfg.min_reg_rd))
    if (n_err     < cfg.min_err)    `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d error completions, need %0d", n_err, cfg.min_err))
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SB", $sformatf("transfers=%0d bytes_compared=%0d error_completions=%0d bursts=%0d register_reads=%0d mismatches=%0d",
              n_xfers, n_bytes, n_err, n_bursts, n_reg_rd, n_mism), UVM_NONE)
  endfunction
endclass
