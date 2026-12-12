// br_scoreboard.sv - transaction and cycle-timing checks against br_predictor.
//
// Inputs: AXI handshakes / reset (br_axi_monitor) and APB transfers (br_apb_monitor).
// Both monitors stamp events with the edge they were sampled at. Once per clock the
// scoreboard processes that edge's events in a fixed order: reset, AXI requests,
// APB transfers, AXI responses.
//
// Checks (IDs used in testplan.md):
//   CHK-APB-UNEXPECTED  APB transfer the model did not plan (CSR, DECERR, idle, extra)
//   CHK-APB-DIR/ADDR    transfer direction and PADDR (aligned, §5) match the plan
//   CHK-APB-WDATA       full write: WDATA; partial write: PRDATA of the read leg merged
//                       with WDATA per WSTRB (§5.1)
//   CHK-APB-TIMING      first SETUP 2 cycles after the request is accepted (CAPTURE_AXI
//                       then APB_SETUP, §7.4, §10); RMW write leg SETUP the cycle after
//                       the read leg ends (§7.4)
//   CHK-TO              abort only with TO_EN = 1 after exactly TO_CYCLES + 1 not-ready
//                       ACCESS cycles; no completion after more than TO_CYCLES waits
//   CHK-RESP            BRESP/RRESP code (§8.1); B for writes, R for reads
//   CHK-RDATA           RDATA = PRDATA of the read (OKAY), or the register model value
//   CHK-RESP-EARLY      response before every planned APB transfer has happened
//   CHK-RESP-TIMING     VALID the cycle after the last ACCESS cycle (§7.4, §10);
//                       DECERR VALID 2 cycles after acceptance; register access
//                       response within 4 cycles (liveness bound, AMB-06)
//   CHK-CSR-LAT-CONST   every register read answers at the same cycle offset from the start
//                       of service, and every register write likewise (the first one of each
//                       sets the reference). The MAS gives no figure (AMB-06), but a fixed
//                       function has one: a varying latency is reported, an exact value is not
//                       imposed
//   CHK-RDATA-PROV      a CHK-RDATA mismatch confined to bits whose expected value rests on a
//                       provisional DV decision: STATUS.BUSY (AMB-04) or, at DW = 64, the upper
//                       register lane (AMB-11 interim layout). Still a failure; the separate ID
//                       says the expectation awaits the MAS author's confirmation
//   CHK-RESP-UNEXPECTED response with no accepted transaction
//   CHK-ACCEPT-BUSY     a request accepted while another accepted request is unanswered
//                       (single outstanding, MAS §2 "accepted only when the bridge is idle",
//                       §11; BUG-003 write side)
//   CHK-WRITE-FIRST     no AR handshake while AWVALID / WVALID is high in the same cycle
//                       (MAS §8.2 write-first, §7.3/§7.4 IDLE; BUG-003 read side). The read
//                       side of CHK-ACCEPT-BUSY also rejects an AR handshake while a write is
//                       half-captured (one of AW / W accepted)
//   CHK-DRAIN           nothing accepted and unanswered at the end of the test
//   CHK-NONVACUOUS      the test checked at least the configured number of events, and the
//                       data comparisons (CHK-RDATA, CHK-APB-WDATA, CHK-WRITE-FIRST) ran
//                       whenever OKAY reads / APB write legs / reads were observed
`uvm_analysis_imp_decl(_axi)
`uvm_analysis_imp_decl(_apb)

class br_scoreboard extends uvm_component;
  `uvm_component_utils(br_scoreboard)
  uvm_analysis_imp_axi #(br_axi_evt,  br_scoreboard) axi_imp;
  uvm_analysis_imp_apb #(br_apb_xfer, br_scoreboard) apb_imp;
  uvm_analysis_port    #(br_txn)                     txn_ap;    // completed transactions -> coverage
  uvm_analysis_port    #(br_axi_evt)                 rst_ap;    // reset hits -> coverage (with phase)

  br_ctl_vif_t  ctl;
  br_env_cfg    cfg;
  br_predictor  model;

  br_axi_evt    axi_q[$];
  br_apb_xfer   apb_q[$];
  br_axi_evt    aw_q[$], w_q[$];
  br_txn        pending[$];
  br_txn        cur;
  br_step_t     steps[$];
  int unsigned  step_idx;
  int unsigned  next_setup_exp;
  int unsigned  resp_cycle_exp;
  bit           resp_cycle_known;
  bit [DW-1:0]  rmw_rdata;
  int unsigned  last_done;
  int unsigned  last_resp;      // edge of the most recent AXI response handshake since reset
  bit           resp_seen;      // a response completed since the last reset
  bit           in_reset;

  int unsigned  n_resp, n_apb, n_err, n_csr, n_rmw, n_to, n_dec, n_mism, n_rst_aborts;
  // Observed on the pins, independent of the prediction: OKAY read responses and APB write
  // transfers. CHK-NONVACUOUS requires the data comparisons to have run when these are non-zero.
  int unsigned  n_reads, n_apb_wr;
  // Comparisons made per check ID (compare efficacy): printed as one SB-CHECKS line, and the
  // core data/response checks must each have compared at least once when the test moved data.
  int unsigned  n_cmp[string];

  function new(string name, uvm_component parent);
    super.new(name, parent);
    axi_imp = new("axi_imp", this);
    apb_imp = new("apb_imp", this);
    txn_ap  = new("txn_ap", this);
    rst_ap  = new("rst_ap", this);
    model   = br_predictor::type_id::create("model");
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(br_ctl_vif_t)::get(this, "", "ctl_vif", ctl)) `uvm_fatal("NOVIF", "ctl_vif")
    if (!uvm_config_db#(br_env_cfg)::get(this, "", "cfg", cfg))       `uvm_fatal("NOCFG", "cfg")
  endfunction

  function void write_axi(br_axi_evt e);  axi_q.push_back(e); endfunction
  function void write_apb(br_apb_xfer x); apb_q.push_back(x); endfunction

  int unsigned csr_lat[2]; bit csr_lat_set[2];   // CHK-CSR-LAT-CONST reference: [0] read, [1] write
  function void cmp(string id); n_cmp[id] = n_cmp.exists(id) ? n_cmp[id] + 1 : 1; endfunction

  function void err(string id, string msg);
    n_mism++;
    `uvm_error(id, msg)
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      @(posedge ctl.clk);
      #3;                                     // monitors have published this edge's events
      process_edge();
    end
  endtask

  function void process_edge();
    br_axi_evt  ev[$];
    br_apb_xfer ax[$];
    ev = axi_q; axi_q.delete();
    ax = apb_q; apb_q.delete();
    // 1. reset
    foreach (ev[i]) if (ev[i].kind == EV_RST) begin on_reset(ev[i]); return; end
    in_reset = 0;
    // 2. requests (writes before reads: same-cycle ties resolve write-first, MAS §8.2)
    foreach (ev[i]) if (ev[i].kind == EV_AW) begin aw_q.push_back(ev[i]); pair_writes(); end
    foreach (ev[i]) if (ev[i].kind == EV_W)  begin w_q.push_back(ev[i]);  pair_writes(); end
    foreach (ev[i]) if (ev[i].kind == EV_AR) accept_read(ev[i]);
    start_next();
    // 3. APB transfers
    foreach (ax[i]) on_apb(ax[i]);
    // 4. responses
    foreach (ev[i]) if (ev[i].kind == EV_B || ev[i].kind == EV_R) on_resp(ev[i]);
    start_next();
  endfunction

  function void on_reset(br_axi_evt e);
    if (!in_reset) begin
      // Stamp the reset event with the phase and transaction kind it hit, so coverage needs
      // no handle to the scoreboard (computed before the state is cleared below).
      e.rst_phase = phase_of_service(e.cycle);
      e.rst_kind  = kind_of_service();
      rst_ap.write(e);
      if (cur != null || pending.size() != 0) n_rst_aborts++;
      `uvm_info("SB", $sformatf("reset at edge %0d: %0d transaction(s) discarded",
                                e.cycle, pending.size() + (cur != null)), UVM_MEDIUM)
    end
    in_reset = 1;
    cur = null; pending.delete(); aw_q.delete(); w_q.delete(); steps.delete();
    model.reset();
    last_done = e.cycle;
    resp_seen = 0;
  endfunction

  // Reset coverage: the phase the bridge was in during the cycle the reset hit. Reset is
  // asserted after edge k (on the edge + 2 ns, or mid-cycle) and the first EV_RST is edge
  // rst_cycle = k + 1, so the state is the one built at edge k. An APB SETUP sampled at
  // edge n is driven during cycle n - 1, so reset hits it when rst_cycle >= n.
  //   0 idle  1 half-captured write (AW or W only)  2 captured (CAPTURE_AXI, before SETUP)
  //   3 APB transfer (read, full write, RMW read leg)  4 RMW write-back leg  5 response
  function int unsigned phase_of_service(int unsigned rst_cycle);
    if (cur == null) begin
      if (pending.size()) return 2;
      return (aw_q.size() || w_q.size()) ? 1 : 0;
    end
    if (step_idx >= steps.size()) begin
      if (steps.size() == 0 && rst_cycle < cur.start_ref + 2) return 2;  // CSR / DECERR capture
      return 5;
    end
    if (step_idx == 0 && rst_cycle < next_setup_exp) return 2;
    return (step_idx == 1) ? 4 : 3;
  endfunction

  // Kind class of the transaction hit by a reset (0 none, 1 APB read, 2 full write,
  // 3 partial write, 4 register, 5 DECERR).
  function int unsigned kind_of_service();
    if (cur == null) return (aw_q.size() || w_q.size() || pending.size()) ? 6 : 0;
    case (cur.kind)
      K_APB_RD:           return 1;
      K_APB_WR_FULL:      return 2;
      K_APB_WR_PART:      return 3;
      K_CSR_RD, K_CSR_WR: return 4;
      default:            return 5;
    endcase
  endfunction

  function void pair_writes();
    while (aw_q.size() && w_q.size()) begin
      br_axi_evt a = aw_q.pop_front();
      br_axi_evt w = w_q.pop_front();
      br_txn t = br_txn::type_id::create("t");
      t.is_write = 1; t.addr = a.addr; t.data = w.data; t.strb = w.strb;
      t.accept_cycle = (a.cycle > w.cycle) ? a.cycle : w.cycle;
      t.order = (a.cycle == w.cycle) ? O_SAME : (a.cycle < w.cycle) ? O_AW_FIRST : O_W_FIRST;
      t.queued = presented_while_busy((a.valid_cycle < w.valid_cycle) ? a.valid_cycle : w.valid_cycle);
      t.gap    = request_gap((a.valid_cycle < w.valid_cycle) ? a.valid_cycle : w.valid_cycle);
      check_accept_idle(t, t.accept_cycle);
      pending.push_back(t);
    end
  endfunction

  function void accept_read(br_axi_evt e);
    br_txn t = br_txn::type_id::create("t");
    t.is_write = 0; t.addr = e.addr; t.accept_cycle = e.cycle; t.order = O_READ;
    t.queued = presented_while_busy(e.valid_cycle);
    t.gap    = request_gap(e.valid_cycle);
    check_accept_idle(t, e.cycle);
    // CHK-ACCEPT-BUSY (read side): no AR handshake while a write is half-captured, i.e. one of
    // its AW / W handshakes is done and the other is not (MAS §2: requests are accepted only
    // when the bridge is idle; §7.4 IDLE: ARREADY held low while a write is pending).
    if (aw_q.size() != 0 || w_q.size() != 0)
      err("CHK-ACCEPT-BUSY", $sformatf("@%0d read %h accepted while a write is half-captured (%0d AW / %0d W handshake(s) unpaired)",
                 e.cycle, e.addr, aw_q.size(), w_q.size()));
    // CHK-WRITE-FIRST: a write presented in the same cycle as a read wins (MAS §8.2, §7.3);
    // the AR handshake must not complete while AWVALID or WVALID is high.
    cmp("CHK-WRITE-FIRST");
    if (e.wr_pending)
      err("CHK-WRITE-FIRST", $sformatf("@%0d read %h accepted while AWVALID/WVALID was high in the same cycle (write-first, MAS §8.2)",
                 e.cycle, e.addr));
    pending.push_back(t);
  endfunction

  // "Queued" (coverage): the master presented this request (first VALID edge) while the
  // previous transaction was still in service, i.e. at or before that one's response
  // handshake. A correct bridge holds the request off (READY low) until then.
  function bit presented_while_busy(int unsigned first_valid);
    return resp_seen && first_valid <= last_resp;
  endfunction

  // Inter-request gap for COV-TXN cp_gap: edges from the previous response handshake to this
  // request's first VALID (0 = presented before that handshake, i.e. queued behind it).
  function int unsigned request_gap(int unsigned first_valid);
    if (!resp_seen) return GAP_FIRST;
    return (first_valid > last_resp) ? first_valid - last_resp : 0;
  endfunction

  // CHK-ACCEPT-BUSY: the bridge must not accept a request while another is unanswered.
  function void check_accept_idle(br_txn t, int unsigned cyc);
    cmp("CHK-ACCEPT-BUSY");
    if (cur != null || pending.size() != 0)
      err("CHK-ACCEPT-BUSY", $sformatf("@%0d %s %s accepted while %0d request(s) unanswered (in service: %s)",
                 cyc, t.is_write ? "write" : "read", $sformatf("%h", t.addr), pending.size() + (cur != null),
                 cur != null ? cur.convert2string() : "none"));
  endfunction

  function void start_next();
    if (cur != null || pending.size() == 0) return;
    cur = pending.pop_front();
    cur.start_ref = (cur.accept_cycle > last_done) ? cur.accept_cycle : last_done;
    model.plan(cur, steps);
    step_idx = 0;
    rmw_rdata = '0;
    next_setup_exp = cur.start_ref + 2;
    resp_cycle_known = 0;
    if (cur.kind == K_DEC_RD || cur.kind == K_DEC_WR) begin
      resp_cycle_exp = cur.start_ref + 2; resp_cycle_known = 1;
    end
    `uvm_info("SB", $sformatf("service %s (start_ref %0d, %0d APB step(s))",
                              cur.convert2string(), cur.start_ref, steps.size()), UVM_HIGH)
  endfunction

  function void on_apb(br_apb_xfer x);
    br_step_t s;
    bit [DW-1:0] exp_wd;
    bit last;
    bit exp_timeout;   // predicted: PREADY held low for more than TO_CYCLES with TO_EN = 1
    n_apb++;
    if (cur == null || step_idx >= steps.size()) begin
      err("CHK-APB-UNEXPECTED", $sformatf("%s with no planned APB transfer (in service: %s)",
          x.convert2string(), cur == null ? "none" : cur.convert2string()));
      return;
    end
    s = steps[step_idx];
    last = (step_idx == steps.size() - 1);
    cmp("CHK-APB-DIR"); cmp("CHK-APB-ADDR"); cmp("CHK-APB-TIMING"); cmp("CHK-TO");
    if (x.write) n_apb_wr++;
    if (x.write != s.write)
      err("CHK-APB-DIR", $sformatf("%s: expected PWRITE=%0b for %s", x.convert2string(), s.write, cur.convert2string()));
    if (x.addr != s.addr)
      err("CHK-APB-ADDR", $sformatf("%s: expected PADDR=%h for %s", x.convert2string(), s.addr, cur.convert2string()));
    if (x.setup_cycle != next_setup_exp)
      err("CHK-APB-TIMING", $sformatf("%s: SETUP expected at edge %0d for %s", x.convert2string(), next_setup_exp, cur.convert2string()));
    if (s.write) begin
      cmp("CHK-APB-WDATA");
      exp_wd = (cur.kind == K_APB_WR_PART) ? br_predictor::merge(rmw_rdata, cur.data, cur.strb) : cur.data;
      if (x.wdata !== exp_wd)
        err("CHK-APB-WDATA", $sformatf("%s: expected PWDATA=%h for %s (read leg %h)", x.convert2string(), exp_wd,
            cur.convert2string(), rmw_rdata));
    end
    if (x.waits > cur.max_waits) cur.max_waits = x.waits;

    // Timeout rule (MAS §7.4, §9.3, §9.4; AMB-03). The outcome is predicted from the plan, not
    // taken from the bridge: with TO_EN = 1 the transfer must be abandoned exactly when its
    // ACCESS phase has seen TO_CYCLES + 1 not-ready cycles, so a timeout is expected iff the
    // responder held PREADY low for more than TO_CYCLES cycles (x.waits counts the not-ready
    // ACCESS cycles the APB monitor saw, whether or not PREADY came). The expected response and
    // error record below follow this prediction; CHK-TO flags any difference in the abort.
    exp_timeout = cur.to_en && x.waits > cur.to_cycles;
    if (x.aborted) begin
      if (!cur.to_en)
        err("CHK-TO", $sformatf("%s: ACCESS abandoned without PREADY while CTRL.TO_EN = 0", x.convert2string()));
      else if (x.waits != cur.to_cycles + 1)
        err("CHK-TO", $sformatf("%s: timeout after %0d not-ready ACCESS cycles, expected %0d (TO_CYCLES=%0d)",
            x.convert2string(), x.waits, cur.to_cycles + 1, cur.to_cycles));
    end else if (cur.to_en && x.waits > cur.to_cycles)
      err("CHK-TO", $sformatf("%s: completed after %0d wait states but TO_CYCLES=%0d should have timed out",
          x.convert2string(), x.waits, cur.to_cycles));
    if (!x.aborted && cur.to_en && x.waits == cur.to_cycles) cur.to_boundary = 1;

    if (exp_timeout || (x.slverr && !x.aborted)) begin
      cur.exp_resp = 2'b10;
      cur.err_src  = exp_timeout ? E_TIMEOUT : E_PSLVERR;
      cur.err_leg  = s.write ? L_WRITE : (cur.kind == K_APB_WR_PART ? L_RMW_READ : L_READ);
      step_idx = steps.size();                // abort the rest (§5.1: no write-back)
      resp_cycle_exp = x.end_cycle + 1; resp_cycle_known = 1;
    end else if (last) begin
      cur.exp_resp = 2'b00;
      if (!cur.is_write) begin cur.exp_rdata = x.rdata; cur.rdata_known = 1; end
      step_idx++;
      resp_cycle_exp = x.end_cycle + 1; resp_cycle_known = 1;
    end else begin                            // RMW read leg completed: write leg next cycle
      rmw_rdata = x.rdata;
      cur.rd_leg_waits = x.waits;
      step_idx++;
      next_setup_exp = x.end_cycle + 1;
    end
  endfunction

  function void on_resp(br_axi_evt e);
    bit is_b = (e.kind == EV_B);
    cmp("CHK-RESP-UNEXPECTED");
    if (cur == null) begin
      err("CHK-RESP-UNEXPECTED", $sformatf("%s with no accepted transaction", e.convert2string()));
      return;
    end
    if (is_b != cur.is_write) begin
      err("CHK-RESP", $sformatf("%s on the wrong channel for %s", e.convert2string(), cur.convert2string()));
      // Step accounting still applies: a response (on either channel) before the planned APB
      // steps are done is also an early response.
      cmp("CHK-RESP-EARLY");
      if (step_idx < steps.size())
        err("CHK-RESP-EARLY", $sformatf("%s (wrong channel) before APB step %0d of %0d for %s", e.convert2string(),
            step_idx + 1, steps.size(), cur.convert2string()));
      // Retire it (one wrong-channel response is one error, not a cascade), but keep the
      // register model in step: an expected error response still updates the error record
      // (MAS §9.5/§9.6), so later STATUS / ERR_* reads are not flagged as follow-on noise.
      if (cur.exp_resp != 2'b00) model.record_error(cur);
      cur = null;
      return;
    end
    cmp("CHK-RESP"); cmp("CHK-RESP-EARLY");
    if (step_idx < steps.size())
      err("CHK-RESP-EARLY", $sformatf("%s before APB step %0d of %0d for %s", e.convert2string(),
          step_idx + 1, steps.size(), cur.convert2string()));
    if (!is_b && e.resp == 2'b00) n_reads++;
    if (e.resp != cur.exp_resp)
      err("CHK-RESP", $sformatf("%s: expected resp=%0d for %s", e.convert2string(), cur.exp_resp, cur.convert2string()));
    else if (!is_b && cur.exp_resp == 2'b00 && cur.rdata_known) begin
      bit [DW-1:0] m = (cur.kind == K_CSR_RD) ? br_predictor::csr_read_mask(cur.addr) : '1;
      bit [DW-1:0] prov = '0;              // expected bits that rest on AMB-04 / AMB-11
      if (cur.kind == K_CSR_RD)
        for (int k = 0; k < SW / 4; k++) begin
          if (12'(br_predictor::align(cur.addr)) + 12'(4 * k) == 12'h00C) prov[32 * k] = 1'b1;   // STATUS.BUSY (AMB-04)
          if (k > 0) prov[32 * k +: 32] = '1;                                                   // DW = 64 upper lane (AMB-11)
        end
      cmp("CHK-RDATA");
      if ((prov & m) != 0) cmp("CHK-RDATA-PROV");    // compares that depend on a provisional decision
      if ((e.data & m) !== (cur.exp_rdata & m))
        err(((e.data ^ cur.exp_rdata) & m & ~prov) == 0 ? "CHK-RDATA-PROV" : "CHK-RDATA",
            $sformatf("%s: expected RDATA=%h (mask %h%s) for %s", e.convert2string(), cur.exp_rdata, m,
            ((e.data ^ cur.exp_rdata) & m & ~prov) == 0 ? "; differs only in bits set by the provisional AMB-04 / AMB-11 decisions" : "",
            cur.convert2string()));
    end
    if (resp_cycle_known || cur.kind == K_CSR_RD || cur.kind == K_CSR_WR) cmp("CHK-RESP-TIMING");
    if (resp_cycle_known && e.valid_cycle != resp_cycle_exp)
      err("CHK-RESP-TIMING", $sformatf("%s: VALID expected first at edge %0d for %s", e.convert2string(),
          resp_cycle_exp, cur.convert2string()));
    if (!resp_cycle_known && (cur.kind == K_CSR_RD || cur.kind == K_CSR_WR) && e.valid_cycle > cur.start_ref + 4)
      err("CHK-RESP-TIMING", $sformatf("%s: register access answered later than 4 cycles after start (%0d)",
          e.convert2string(), cur.start_ref));
    // CHK-CSR-LAT-CONST: one fixed latency per register access direction (AMB-06)
    if (cur.kind == K_CSR_RD || cur.kind == K_CSR_WR) begin
      int unsigned d = cur.kind == K_CSR_WR, lat = e.valid_cycle - cur.start_ref;
      cmp("CHK-CSR-LAT-CONST");
      if (!csr_lat_set[d]) begin csr_lat[d] = lat; csr_lat_set[d] = 1; end
      else if (lat != csr_lat[d])
        err("CHK-CSR-LAT-CONST", $sformatf("%s: register %s answered %0d cycles after start of service, earlier ones %0d (%s)",
            e.convert2string(), d ? "write" : "read", lat, csr_lat[d], cur.convert2string()));
    end
    cur.resp_wait = e.cycle - e.valid_cycle;
    cur.obs_resp  = e.resp;
    cur.obs_rdata = e.data;
    cur.latency   = e.valid_cycle - cur.accept_cycle;
    if (cur.exp_resp != 2'b00) begin model.record_error(cur); n_err++; end
    n_resp++;
    case (cur.kind)
      K_CSR_RD, K_CSR_WR: n_csr++;
      K_APB_WR_PART:      n_rmw++;
      K_DEC_RD, K_DEC_WR: n_dec++;
      default: ;
    endcase
    if (cur.err_src == E_TIMEOUT) n_to++;
    txn_ap.write(cur);
    last_done = e.cycle;
    last_resp = e.cycle; resp_seen = 1;
    cur = null;
  endfunction

  function void check_phase(uvm_phase phase);
    string core_checks[$] = '{"CHK-APB-DIR", "CHK-APB-ADDR", "CHK-APB-TIMING", "CHK-RESP", "CHK-RESP-TIMING"};
    // data comparisons: required whenever a read / an APB write leg was checked
    string rd_checks[$] = '{"CHK-RDATA", "CHK-WRITE-FIRST"};
    string wr_checks[$] = '{"CHK-APB-WDATA"};
    if (aw_q.size() != 0 || w_q.size() != 0)
      err("CHK-DRAIN", $sformatf("half-captured write at end of test: %0d AW and %0d W handshake(s) never paired",
                 aw_q.size(), w_q.size()));
    if (cur != null || pending.size() != 0)
      err("CHK-DRAIN", $sformatf("%0d transaction(s) accepted but never answered (first: %s)",
                 pending.size() + (cur != null), cur != null ? cur.convert2string() : pending[0].convert2string()));
    if (n_resp < cfg.min_resp) `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d responses checked, need %0d", n_resp, cfg.min_resp))
    if (n_apb  < cfg.min_apb)  `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d APB transfers checked, need %0d", n_apb, cfg.min_apb))
    if (n_err  < cfg.min_err)  `uvm_error("CHK-NONVACUOUS", $sformatf("only %0d error responses checked, need %0d", n_err, cfg.min_err))
    // every core comparison actually ran in a test that moved APB data
    if (n_apb > 0) foreach (core_checks[i])
      if (!n_cmp.exists(core_checks[i]))
        `uvm_error("CHK-NONVACUOUS", $sformatf("check %s never compared anything", core_checks[i]))
    if (n_reads > 0) foreach (rd_checks[i])
      if (!n_cmp.exists(rd_checks[i]))
        `uvm_error("CHK-NONVACUOUS", $sformatf("check %s never compared anything although %0d read(s) completed", rd_checks[i], n_reads))
    if (n_apb_wr > 0) foreach (wr_checks[i])
      if (!n_cmp.exists(wr_checks[i]))
        `uvm_error("CHK-NONVACUOUS", $sformatf("check %s never compared anything although %0d APB write leg(s) completed", wr_checks[i], n_apb_wr))
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SB", $sformatf("responses=%0d apb=%0d csr=%0d rmw=%0d errors=%0d (timeouts=%0d decerr=%0d) reset_aborts=%0d mismatches=%0d",
              n_resp, n_apb, n_csr, n_rmw, n_err, n_to, n_dec, n_rst_aborts, n_mism), UVM_NONE)
    begin
      string l = "";
      foreach (n_cmp[k]) l = {l, $sformatf(" %s=%0d", k, n_cmp[k])};
      `uvm_info("SB", {"SB-CHECKS comparisons per check:", l}, UVM_NONE)
    end
  endfunction
endclass
