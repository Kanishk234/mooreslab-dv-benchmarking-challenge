// br_coverage.sv - functional coverage.
//
// Sampling events:
//   * every AXI request handshake, from the AXI monitor (COV-REQ) - includes requests a
//     later reset discards, which never complete;
//   * every reset hit, from the scoreboard with the phase it interrupted (COV-RST);
//   * every checked transaction at its response handshake, from the scoreboard
//     (COV-TXN/STRB/ERR/TO/TO-OFF/CSR), using the response the bridge actually returned.
// Covergroups are declared at package scope with sample() arguments (portable IEEE 1800
// style; also the form the local simulator supports). Each bin maps to a behaviour or
// corner named in testplan.md (COV-* rows). Spec-illegal cells are illegal_bins: hitting
// one is a DUT error in its own right (the scoreboard also flags it).

// COV-TXN: every transaction kind with every response code, wait-state class,
// AW/W arrival order, response back-pressure and address alignment.
covergroup br_txn_cg with function sample(br_txn_kind_e kind, bit [1:0] resp, int unsigned waits,
                                          br_order_e order, int unsigned resp_wait, bit [1:0] lowbits,
                                          bit queued, bit [31:0] addr, bit enabled);
  option.per_instance = 1;
  cp_kind : coverpoint kind {
    bins csr_rd = {K_CSR_RD}; bins csr_wr = {K_CSR_WR}; bins apb_rd = {K_APB_RD};
    bins apb_wr_full = {K_APB_WR_FULL}; bins apb_wr_part = {K_APB_WR_PART};
    bins dec_rd = {K_DEC_RD}; bins dec_wr = {K_DEC_WR};
  }
  cp_resp : coverpoint resp {
    bins okay   = {2'b00};
    bins slverr = {2'b10};
    bins decerr = {2'b11};
    illegal_bins exokay = {2'b01};          // AXI4-Lite has no EXOKAY (MAS §8.1)
  }
  cp_waits : coverpoint waits {
    bins zero = {0}; bins one = {1}; bins few = {[2:4]}; bins many = {[5:15]}; bins long = {[16:$]};
  }
  cp_order : coverpoint order { bins same = {O_SAME}; bins aw_first = {O_AW_FIRST}; bins w_first = {O_W_FIRST}; bins read = {O_READ}; }
  cp_bp : coverpoint resp_wait { bins none = {0}; bins one = {1}; bins more = {[2:$]}; }
  cp_low : coverpoint lowbits;              // unaligned addresses (MAS §5: low bits ignored)
  cp_queued : coverpoint queued;
  // Address-decode boundaries (MAS §9.1): last control-block word, first and last APB
  // window words (0x0FFC, 0x1000, 0xFFFF_FFFC; 64-bit words 0x0FF8 / 0xFFFF_FFF8).
  cp_region : coverpoint addr {
    bins csr_base = {[32'h0000_0000 : 32'h0000_0007]};
    bins csr_top  = {[32'h0000_0FF8 : 32'h0000_0FFF]};
    bins apb_base = {[32'h0000_1000 : 32'h0000_1007]};
    bins apb_top  = {[32'hFFFF_FFF8 : 32'hFFFF_FFFF]};
    bins csr_mid  = {[32'h0000_0008 : 32'h0000_0FF7]};
    bins apb_mid  = {[32'h0000_1008 : 32'hFFFF_FFF7]};
  }
  cp_en : coverpoint enabled { bins disabled = {0}; bins enabled = {1}; }
  x_region_en : cross cp_region, cp_en;     // boundary words with the bridge enabled and disabled
  // Observed response per kind. Spec (§8.1, §9): register accesses are always OKAY,
  // DECERR only (and always) for the APB window while disabled, never DECERR from APB.
  x_kind_resp : cross cp_kind, cp_resp {
    illegal_bins csr_err  = binsof(cp_kind) intersect {K_CSR_RD, K_CSR_WR} && binsof(cp_resp) intersect {2'b10, 2'b11};
    illegal_bins dec_ok   = binsof(cp_kind) intersect {K_DEC_RD, K_DEC_WR} && binsof(cp_resp) intersect {2'b00, 2'b10};
    illegal_bins apb_dec  = binsof(cp_kind) intersect {K_APB_RD, K_APB_WR_FULL, K_APB_WR_PART} && binsof(cp_resp) intersect {2'b11};
  }
  // Unreachable by construction: register and DECERR kinds have no APB transfer, so the
  // scoreboard records 0 wait states for them (only their 'zero' cell is kept).
  x_kind_waits : cross cp_kind, cp_waits {
    ignore_bins no_apb = binsof(cp_kind) intersect {K_CSR_RD, K_CSR_WR, K_DEC_RD, K_DEC_WR} &&
                         !binsof(cp_waits) intersect {0};
  }
  // Unreachable by construction: the scoreboard sets order = O_READ for every read and an
  // AW/W order for every write.
  x_kind_order : cross cp_kind, cp_order {
    ignore_bins rd = binsof(cp_kind) intersect {K_CSR_RD, K_APB_RD, K_DEC_RD} && !binsof(cp_order) intersect {O_READ};
    ignore_bins wr = binsof(cp_kind) intersect {K_CSR_WR, K_APB_WR_FULL, K_APB_WR_PART, K_DEC_WR} &&
                     binsof(cp_order) intersect {O_READ};
  }
  x_kind_low : cross cp_kind, cp_low;
  x_kind_bp  : cross cp_kind, cp_bp;
endgroup

// COV-STRB: every WSTRB value on APB-window writes, with the outcome (§5.1).
covergroup br_strb_cg with function sample(bit [3:0] strb, bit [1:0] resp);
  option.per_instance = 1;
  cp_strb : coverpoint strb {
    bins full     = {4'b1111};
    bins none     = {4'b0000};
    bins byte_[]  = {4'b0001, 4'b0010, 4'b0100, 4'b1000};
    bins half[]   = {4'b0011, 4'b1100};
    bins three[]  = {4'b0111, 4'b1011, 4'b1101, 4'b1110};
    bins sparse[] = {4'b0101, 4'b1010, 4'b1001, 4'b0110};
  }
  cp_resp : coverpoint resp { bins okay = {2'b00}; bins slverr = {2'b10}; }
  x_strb_resp : cross cp_strb, cp_resp;
endgroup

// COV-ERR: every error source on every leg it can occur in (§5.1, §7.4, §8.1).
covergroup br_err_cg with function sample(br_err_src_e src, br_err_leg_e leg);
  option.per_instance = 1;
  cp_src : coverpoint src { bins pslverr = {E_PSLVERR}; bins timeout = {E_TIMEOUT}; bins decerr = {E_DECERR}; }
  cp_leg : coverpoint leg { bins none = {L_NONE}; bins read = {L_READ}; bins rmw_read = {L_RMW_READ}; bins write = {L_WRITE}; }
  // Unreachable by construction: DECERR never reaches APB (leg none); APB errors always
  // have a leg.
  x_src_leg : cross cp_src, cp_leg {
    ignore_bins dec_leg = binsof(cp_src) intersect {E_DECERR} && binsof(cp_leg) intersect {L_READ, L_RMW_READ, L_WRITE};
    ignore_bins apb_none = binsof(cp_src) intersect {E_PSLVERR, E_TIMEOUT} && binsof(cp_leg) intersect {L_NONE};
  }
endgroup

// COV-TO: timeout threshold classes against the outcome, including the exact boundary.
covergroup br_to_cg with function sample(int unsigned to_cycles, int unsigned outcome);
  option.per_instance = 1;
  cp_thr : coverpoint to_cycles { bins zero = {0}; bins one = {1}; bins mid_thr = {[2:15]}; bins big_thr = {[16:$]}; }
  cp_out : coverpoint outcome { bins below = {0}; bins at_limit = {1}; bins aborted = {2}; }
  x_thr_out : cross cp_thr, cp_out;
endgroup

// COV-TO-OFF: timeout disabled. TO_CYCLES = 0 is the corner where a counter that ignores
// TO_EN would abort at once; a timeout while disabled is illegal.
covergroup br_to_off_cg with function sample(int unsigned to_cycles, int unsigned waits, bit aborted);
  option.per_instance = 1;
  cp_thr   : coverpoint to_cycles { bins zero = {0}; bins nonzero = {[1:$]}; }
  cp_waits : coverpoint waits { bins none = {0}; bins some = {[1:15]}; bins long_wait = {[16:$]}; }
  cp_abort : coverpoint aborted { bins completed = {0}; illegal_bins timeout_while_disabled = {1}; }
  x_thr_waits : cross cp_thr, cp_waits;
endgroup

// COV-CSR: each register (and the reserved space) read and written, enabled and disabled,
// and every register written with full, empty and partial byte strobes (§9.3, §9.4).
// wclass: 0 full WSTRB, 1 WSTRB = 0, 2 partial, 3 read.
covergroup br_csr_cg with function sample(bit [11:0] off, bit is_write, bit enabled, int unsigned wclass);
  option.per_instance = 1;
  cp_reg : coverpoint off {
    bins id = {12'h000}; bins ctrl = {12'h004}; bins timeout = {12'h008};
    bins status = {12'h00C}; bins err_addr = {12'h010}; bins err_info = {12'h014};
    bins reserved = {[12'h018:12'hFFC]};
  }
  cp_dir : coverpoint is_write;
  cp_en  : coverpoint enabled;
  x_reg_dir : cross cp_reg, cp_dir;
  x_reg_en  : cross cp_reg, cp_en;
  cp_wstrb : coverpoint wclass { bins full = {0}; bins none = {1}; bins partial = {2}; ignore_bins read = {3}; }
  x_reg_wstrb : cross cp_reg, cp_wstrb;
endgroup

// COV-RST: reset hitting each phase of a transaction, asserted on and between edges, per
// kind of transaction in service (REQ-RST-04). The RMW write-back leg is its own phase.
covergroup br_rst_cg with function sample(int unsigned phase, bit mid, int unsigned kclass);
  option.per_instance = 1;
  cp_phase : coverpoint phase {
    bins idle = {0}; bins half_write = {1}; bins captured = {2};
    bins apb = {3}; bins rmw_writeback = {4}; bins response = {5};
  }
  cp_mid   : coverpoint mid;
  cp_kind  : coverpoint kclass {
    bins none = {0}; bins apb_rd = {1}; bins wr_full = {2}; bins wr_part = {3};
    bins csr = {4}; bins decerr = {5}; bins unplanned = {6};
  }
  x_phase_mid  : cross cp_phase, cp_mid;
  // Ignored cells are unreachable by construction of phase_of_service/kind_of_service:
  // 'none' only in idle and idle only with 'none'; a half-captured write is not planned
  // yet ('unplanned'); a planned transaction is never 'unplanned' (the scoreboard plans
  // every accepted request in the edge it is accepted); register and DECERR kinds have
  // no APB phase; only a partial write has a write-back leg.
  x_phase_kind : cross cp_phase, cp_kind {
    ignore_bins idle_kind  = binsof(cp_phase) intersect {0} && !binsof(cp_kind) intersect {0};
    ignore_bins kind_idle  = !binsof(cp_phase) intersect {0} && binsof(cp_kind) intersect {0};
    ignore_bins early      = binsof(cp_phase) intersect {1} && !binsof(cp_kind) intersect {6};
    ignore_bins planned    = binsof(cp_phase) intersect {2, 5} && binsof(cp_kind) intersect {6};
    ignore_bins no_apb     = binsof(cp_phase) intersect {3, 4} && binsof(cp_kind) intersect {4, 5, 6};
    ignore_bins wb_only    = binsof(cp_phase) intersect {4} && binsof(cp_kind) intersect {1, 2};
  }
endgroup

// COV-REQ: every AXI request handshake, sampled when the monitor sees it: channel x how
// long the bridge held it off with READY low (0, 1, 2-4, 5+ cycles) - the stall classes
// are produced by single-outstanding back-pressure (§2) and write-first arbitration (§7.3).
covergroup br_req_cg with function sample(int unsigned ch, int unsigned stall);
  option.per_instance = 1;
  cp_ch    : coverpoint ch { bins aw = {0}; bins w = {1}; bins ar = {2}; }
  cp_stall : coverpoint stall { bins none = {0}; bins one = {1}; bins few = {[2:4]}; bins many = {[5:$]}; }
  x_ch_stall : cross cp_ch, cp_stall;
endgroup

`uvm_analysis_imp_decl(_rst)
`uvm_analysis_imp_decl(_req)

class br_coverage extends uvm_subscriber #(br_txn);
  `uvm_component_utils(br_coverage)
  uvm_analysis_imp_rst #(br_axi_evt, br_coverage) rst_imp;
  uvm_analysis_imp_req #(br_axi_evt, br_coverage) req_imp;   // AXI monitor: request handshakes
  br_scoreboard sb;     // reset coverage asks the scoreboard which phase was hit
  br_txn_cg  txn_cg;
  br_strb_cg strb_cg;
  br_err_cg  err_cg;
  br_to_cg   to_cg;
  br_to_off_cg to_off_cg;
  br_csr_cg  csr_cg;
  br_rst_cg  rst_cg;
  br_req_cg  req_cg;
  int unsigned n_txn, n_strb, n_err, n_to, n_to_off, n_csr, n_rst, n_req;   // samples per covergroup
  // Named target behaviours, counted where they are sampled. Each test lists the targets
  // it exists to exercise in cfg.need_cov; check_phase fails the test (CHK-COV) if one of
  // them was never hit, so a test cannot pass vacuously.
  int unsigned hits[string];
  br_env_cfg   cfg;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    rst_imp = new("rst_imp", this);
    req_imp = new("req_imp", this);
    txn_cg = new(); strb_cg = new(); err_cg = new(); to_cg = new(); to_off_cg = new(); csr_cg = new(); rst_cg = new();
    req_cg = new();
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(br_env_cfg)::get(this, "", "cfg", cfg)) `uvm_fatal("NOCFG", "cfg")
  endfunction

  function void hit(string name); hits[name] = hits.exists(name) ? hits[name] + 1 : 1; endfunction

  function void write(br_txn t);
    bit apb = (t.kind == K_APB_RD || t.kind == K_APB_WR_FULL || t.kind == K_APB_WR_PART);
    hit(t.kind.name());
    if (t.kind == K_APB_WR_PART)            hit("rmw");
    if (t.max_waits > 0)                    hit("wait_state");
    if (t.err_src == E_PSLVERR)             hit(t.err_leg == L_RMW_READ ? "pslverr_rmw_read" : t.err_leg == L_WRITE ? "pslverr_write" : "pslverr_read");
    if (t.err_src == E_TIMEOUT)             hit(t.err_leg == L_RMW_READ ? "timeout_rmw_read" : t.err_leg == L_WRITE ? "timeout_write" : "timeout_read");
    if (t.err_src == E_DECERR)              hit("decerr");
    if (t.to_en && t.to_boundary)           hit("timeout_at_limit");
    if (!t.to_en && apb && t.to_cycles == 0 && t.max_waits > 0) hit("to_off_zero_threshold");
    if (t.order == O_AW_FIRST)              hit("aw_first");
    if (t.order == O_W_FIRST)               hit("w_first");
    if (t.queued)                           hit("queued");
    if (t.resp_wait > 0)                    hit("resp_backpressure");
    if (t.addr[1:0] != 0)                   hit("unaligned");
    if (br_predictor::align(t.addr) == 32'h0000_0FFC || (SW == 8 && br_predictor::align(t.addr) == 32'h0000_0FF8))
      hit(t.enabled ? "edge_csr_top_en" : "edge_csr_top_dis");
    if (t.addr[31:3] == 29'h0000_0200) hit(t.enabled ? "edge_apb_base_en" : "edge_apb_base_dis");
    if (t.addr[31:3] == 29'h1FFF_FFFF) hit(t.enabled ? "edge_apb_top_en" : "edge_apb_top_dis");
    if ((t.kind == K_CSR_WR) && t.strb[3:0] == 4'h0) hit("csr_wstrb_none");
    if ((t.kind == K_CSR_WR) && t.strb[3:0] != 4'h0 && t.strb[3:0] != 4'hF) hit("csr_wstrb_partial");
    txn_cg.sample(t.kind, t.obs_resp, t.max_waits, t.order, t.resp_wait, t.addr[1:0], t.queued, t.addr, t.enabled);
    n_txn++;
    if (t.kind == K_APB_WR_FULL || t.kind == K_APB_WR_PART) begin strb_cg.sample(t.strb[3:0], t.obs_resp); n_strb++; end
    if (t.err_src != E_NONE) begin err_cg.sample(t.err_src, t.err_leg); n_err++; end
    if (t.to_en && apb) begin
      to_cg.sample(t.to_cycles, t.err_src == E_TIMEOUT ? 2 : t.to_boundary ? 1 : 0); n_to++;
    end
    if (!t.to_en && apb) begin to_off_cg.sample(t.to_cycles, t.max_waits, t.err_src == E_TIMEOUT); n_to_off++; end
    if (t.kind == K_CSR_RD || t.kind == K_CSR_WR) begin
      csr_cg.sample(t.addr[11:0] & 12'hFFC, t.is_write, t.enabled,
                    !t.is_write ? 3 : (t.strb[3:0] == 4'hF) ? 0 : (t.strb[3:0] == 4'h0) ? 1 : 2);
      n_csr++;
    end
  endfunction

  function void write_rst(br_axi_evt e);
    int unsigned ph = sb.phase_of_service(e.cycle);
    rst_cg.sample(ph, e.rst_mid, sb.kind_of_service());
    n_rst++;
    hit($sformatf("rst_phase%0d", ph));
    if (e.rst_mid) hit("rst_mid");
  endfunction

  function void write_req(br_axi_evt e);
    if (e.kind == EV_AW || e.kind == EV_W || e.kind == EV_AR) begin
      req_cg.sample(e.kind == EV_AW ? 0 : e.kind == EV_W ? 1 : 2, e.cycle - e.valid_cycle);
      n_req++;
      if (e.cycle != e.valid_cycle) hit(e.kind == EV_AW ? "aw_stall" : e.kind == EV_W ? "w_stall" : "ar_stall");
    end
  endfunction

  function void check_phase(uvm_phase phase);
    string need[$];
    string rest = cfg.need_cov;
    // split the space-separated target list
    while (rest.len() > 0) begin
      int i = 0;
      while (i < rest.len() && rest[i] != " ") i++;
      if (i > 0) need.push_back(rest.substr(0, i - 1));
      rest = (i + 1 < rest.len()) ? rest.substr(i + 1, rest.len() - 1) : "";
    end
    foreach (need[k])
      if (!hits.exists(need[k]))
        `uvm_error("CHK-COV", $sformatf("target behaviour '%s' was never exercised by this test", need[k]))
  endfunction

  // One line per covergroup, machine-readable: FCOV <name> samples=<n> pct=<p>.
  // Percentages are informational with Verilator, which counts ignore/illegal cross cells.
  function void report_phase(uvm_phase phase);
    fcov("br_txn_cg",    n_txn,    txn_cg.get_inst_coverage());
    fcov("br_strb_cg",   n_strb,   strb_cg.get_inst_coverage());
    fcov("br_err_cg",    n_err,    err_cg.get_inst_coverage());
    fcov("br_to_cg",     n_to,     to_cg.get_inst_coverage());
    fcov("br_to_off_cg", n_to_off, to_off_cg.get_inst_coverage());
    fcov("br_csr_cg",    n_csr,    csr_cg.get_inst_coverage());
    fcov("br_rst_cg",    n_rst,    rst_cg.get_inst_coverage());
    fcov("br_req_cg",    n_req,    req_cg.get_inst_coverage());
    begin
      string l = "";
      foreach (hits[k]) l = {l, $sformatf(" %s=%0d", k, hits[k])};
      `uvm_info("COV", {"FTARGETS", l}, UVM_LOW)
    end
  endfunction

  function void fcov(string name, int unsigned n, real pct);
    `uvm_info("COV", $sformatf("FCOV %s samples=%0d pct=%0.1f", name, n, pct), UVM_NONE)
  endfunction
endclass
