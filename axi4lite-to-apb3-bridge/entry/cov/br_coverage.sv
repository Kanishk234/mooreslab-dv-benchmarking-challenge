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
                                          br_order_e order, int unsigned resp_wait, bit [2:0] lowbits,
                                          bit queued, bit [31:0] addr, bit enabled, bit to_en);
  option.per_instance = 1;
  // Intent: every transaction class the bridge distinguishes (register / APB read / full
  // write / partial write via RMW / DECERR). Vacuity: one sample per checked response.
  cp_kind : coverpoint kind {
    bins csr_rd = {K_CSR_RD}; bins csr_wr = {K_CSR_WR}; bins apb_rd = {K_APB_RD};
    bins apb_wr_full = {K_APB_WR_FULL}; bins apb_wr_part = {K_APB_WR_PART};
    bins dec_rd = {K_DEC_RD}; bins dec_wr = {K_DEC_WR};
  }
  // Intent: every response code the bridge may return (§8.1); EXOKAY is illegal.
  cp_resp : coverpoint resp {
    bins okay   = {2'b00};
    bins slverr = {2'b10};
    bins decerr = {2'b11};
    illegal_bins exokay = {2'b01};          // AXI4-Lite has no EXOKAY (MAS §8.1)
  }
  // Intent: APB wait states on the slowest leg (§6): none, one, short, long, very long.
  cp_waits : coverpoint waits {
    bins zero = {0}; bins one = {1}; bins few = {[2:4]}; bins many = {[5:15]}; bins long = {[16:$]};
  }
  // Intent: AW/W arrival order of writes (same edge, AW first, W first); reads are O_READ.
  cp_order : coverpoint order { bins same = {O_SAME}; bins aw_first = {O_AW_FIRST}; bins w_first = {O_W_FIRST}; bins read = {O_READ}; }
  // Intent: master back-pressure on B/R (AXI A3.2.1 hold rule exercised).
  cp_bp : coverpoint resp_wait { bins none = {0}; bins one = {1}; bins more = {[2:$]}; }
  // Intent: every byte offset inside a data word, at either width (MAS §5: the low
  // log2(DW/8) bits are ignored). The sample is addr[log2(DW/8)-1:0]; at DW = 32 the
  // offsets 4..7 cannot occur and are not bins.
  cp_low : coverpoint lowbits {
    bins aligned = {0};
    bins off[]   = {[1:SW-1]};
  }
  // Intent: a request the master presented while the previous transaction was still in
  // service (VALID before that response's handshake), so the bridge had to hold it off
  // (MAS §2 single outstanding). Tagged by the scoreboard from the monitor's valid_cycle.
  cp_queued : coverpoint queued { bins accepted_idle = {0}; bins held_off_busy = {1}; }
  // Intent: address-decode boundaries (MAS §9.1), exactly one data word each at the
  // configured width: first and last control-block word, first and last APB-window word
  // (32-bit: 0x000, 0xFFC, 0x1000, 0xFFFF_FFFC; 64-bit: 0x000, 0xFF8, 0x1000, 0xFFFF_FFF8).
  cp_region : coverpoint addr {
    bins csr_base = {[32'h0000_0000 : 32'(SW - 1)]};
    bins csr_top  = {[32'h0000_1000 - SW : 32'h0000_0FFF]};
    bins apb_base = {[32'h0000_1000 : 32'h0000_1000 + SW - 1]};
    bins apb_top  = {[32'hFFFF_FFFF - (SW - 1) : 32'hFFFF_FFFF]};
    bins csr_mid  = {[32'(SW) : 32'h0000_1000 - SW - 1]};
    bins apb_mid  = {[32'h0000_1000 + SW : 32'hFFFF_FFFF - SW]};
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
  // COV-TXN-RESPBP: every response code held under master back-pressure, so the
  // A_BVALID_HOLD / A_RVALID_HOLD rule is exercised on OKAY, SLVERR and DECERR alike.
  x_resp_bp  : cross cp_resp, cp_bp;
  // Intent: every transaction class under each CTRL configuration it can run in (§9.3):
  // ENABLE x TO_EN at planning time. An APB transfer with ENABLE = 0, or a DECERR with
  // ENABLE = 1, is a DUT error (illegal); register accesses run in all four configurations.
  cp_to_en : coverpoint to_en { bins off = {0}; bins on = {1}; }
  x_kind_cfg : cross cp_kind, cp_en, cp_to_en {
    illegal_bins apb_while_disabled = binsof(cp_kind) intersect {K_APB_RD, K_APB_WR_FULL, K_APB_WR_PART} && binsof(cp_en.disabled);
    illegal_bins decerr_while_enabled = binsof(cp_kind) intersect {K_DEC_RD, K_DEC_WR} && binsof(cp_en.enabled);
  }
endgroup

// COV-ERRREC: the error record read back through the control block (§9.5, §9.6; REQ-CSR-03).
// Sampled on every checked STATUS and ERR_INFO read with the value the register returned.
// Intent: the record is read back as "no error yet" and after each error class; ERR_INFO is
// read back for each source on reads and on writes. Records the spec does not allow (valid
// with code 00, a code without valid, more than one source bit, IS_WRITE alone) are illegal.
covergroup br_errrec_cg with function sample(bit is_info, bit [3:0] v);
  option.per_instance = 1;
  // STATUS[3:1] = {LAST_ERR_CODE, LAST_ERR_VALID}
  cp_status : coverpoint v[3:1] iff (!is_info) {
    bins no_error = {3'b000}; bins pslverr = {3'b011}; bins decerr = {3'b101}; bins timeout = {3'b111};
    illegal_bins valid_no_code = {3'b001};
    illegal_bins code_no_valid = {3'b010, 3'b100, 3'b110};
  }
  // ERR_INFO[3:0] = {TIMEOUT, DECODE_ERR, APB_PSLVERR, IS_WRITE}
  cp_info : coverpoint v iff (is_info) {
    bins none = {4'b0000};
    bins pslverr_rd = {4'b0010}; bins pslverr_wr = {4'b0011};
    bins decerr_rd  = {4'b0100}; bins decerr_wr  = {4'b0101};
    bins timeout_rd = {4'b1000}; bins timeout_wr = {4'b1001};
    illegal_bins write_no_source = {4'b0001};
    illegal_bins several_sources = {4'b0110, 4'b0111, 4'b1010, 4'b1011, 4'b1100, 4'b1101, 4'b1110, 4'b1111};
  }
endgroup

// COV-STRB: every WSTRB pattern on APB-window writes, with the outcome (§5.1). The full
// SW-bit strobe is sampled one 4-lane chunk at a time (chunk 0 = lanes 3..0, chunk 1 =
// lanes 7..4 at DW = 64), so every lane at either width has its own bins; cp_shape
// classifies the whole strobe, so a 64-bit write that is full in one chunk but not the
// other is never counted as 'full'.
typedef enum int { SH_FULL = 0, SH_NONE = 1, SH_CHUNK_WISE = 2, SH_PARTIAL = 3 } br_strb_shape_e;
covergroup br_strb_cg with function sample(bit [3:0] strb, int unsigned chunk, int unsigned shape, bit [1:0] resp);
  option.per_instance = 1;
  // Intent: which 4-lane chunk the sample describes; one bin per chunk of the configured width.
  cp_chunk : coverpoint chunk { bins c[] = {[0:SW/4-1]}; }
  // Intent: whole-strobe shape. chunk_wise (every chunk all-ones or all-zeros, not full or
  // empty overall) needs two chunks, so it only exists at DW = 64.
  cp_shape : coverpoint shape {
    bins full = {SH_FULL}; bins none = {SH_NONE}; bins partial = {SH_PARTIAL};
    bins chunk_wise = {SH_CHUNK_WISE};
    ignore_bins chunk_wise_needs_dw64 = {(SW == 4) ? int'(SH_CHUNK_WISE) : 99};
  }
  // Intent: every lane pattern inside a chunk (§5.1 byte enables, RMW merge per lane).
  cp_strb : coverpoint strb {
    bins full     = {4'b1111};
    bins none     = {4'b0000};
    bins byte_[]  = {4'b0001, 4'b0010, 4'b0100, 4'b1000};
    bins half[]   = {4'b0011, 4'b1100};
    bins three[]  = {4'b0111, 4'b1011, 4'b1101, 4'b1110};
    bins sparse[] = {4'b0101, 4'b1010, 4'b1001, 4'b0110};
  }
  cp_resp : coverpoint resp { bins okay = {2'b00}; bins slverr = {2'b10}; }
  x_strb_resp  : cross cp_strb, cp_resp;
  x_chunk_strb : cross cp_chunk, cp_strb;   // every pattern in every chunk (upper lanes at DW = 64)
endgroup

// COV-APB: the APB phase sequence and each transfer, fed by br_apb_monitor (MAS §6, §7.3,
// APB §3). Phase codes: 0 IDLE (PSEL=0), 1 SETUP (PSEL=1, PENABLE=0), 2 ACCESS (PSEL=1,
// PENABLE=1), 3 = PENABLE without PSEL. The transition is sampled every clock out of reset
// as prev*4 + cur, so each legal arc is a bin and each protocol-illegal arc an illegal bin.
covergroup br_apb_phase_cg with function sample(int unsigned arc);
  option.per_instance = 1;
  cp_arc : coverpoint arc {
    bins idle_hold      = {0*4 + 0};
    bins idle_to_setup  = {0*4 + 1};
    bins setup_to_acc   = {1*4 + 2};
    bins acc_wait       = {2*4 + 2};   // PREADY = 0: wait state
    bins acc_to_idle    = {2*4 + 0};   // transfer done (or timeout abort)
    bins acc_to_setup   = {2*4 + 1};   // back-to-back transfer (RMW write-back leg)
    illegal_bins idle_to_access  = {0*4 + 2};   // ACCESS without SETUP
    illegal_bins setup_to_idle   = {1*4 + 0};   // SETUP abandoned
    illegal_bins setup_to_setup  = {1*4 + 1};   // SETUP longer than one cycle
    illegal_bins penable_no_psel = {0*4 + 3, 1*4 + 3, 2*4 + 3, 3*4 + 0, 3*4 + 1, 3*4 + 2, 3*4 + 3};
  }
endgroup

localparam int unsigned GAP_NONE = 32'hFFFF_FFFF;   // br_apb_xfer_cg: no previous transfer since reset
covergroup br_apb_xfer_cg with function sample(bit write, int unsigned waits, bit slverr, bit aborted, int unsigned gap);
  option.per_instance = 1;
  cp_dir    : coverpoint write { bins read = {0}; bins write = {1}; }
  // Intent: wait states per APB transfer (per leg, so an RMW contributes its read and its
  // write leg separately).
  cp_waits  : coverpoint waits { bins zero = {0}; bins one = {1}; bins few = {[2:4]}; bins many = {[5:15]}; bins long = {[16:$]}; }
  cp_err    : coverpoint slverr { bins ok = {0}; bins pslverr = {1}; }
  cp_abort  : coverpoint aborted { bins completed = {0}; bins timeout_abort = {1}; }
  // Intent: idle cycles between the end of one transfer and the next SETUP. 0 = the next
  // SETUP immediately follows ACCESS: only the RMW write-back leg does that (§7.4). Two
  // independent transfers are separated by at least the response cycle, the IDLE cycle that
  // accepts the next request and its CAPTURE cycle (§7.4, §10), so a gap of 1 cannot occur on
  // a correct bridge (CHK-APB-TIMING would flag it) and is ignored rather than counted as a
  // hole. GAP_NONE marks the first transfer after reset, which has no predecessor: ignored.
  cp_gap    : coverpoint gap {
    bins b2b = {0}; bins short_gap = {[2:4]}; bins long_gap = {[5:GAP_NONE-1]};
    ignore_bins one_unreachable = {1};
    ignore_bins no_predecessor  = {GAP_NONE};
  }
  x_dir_waits_err : cross cp_dir, cp_waits, cp_err;
  // A read leg is never back-to-back: gap 0 exists only for the RMW write leg.
  x_dir_gap       : cross cp_dir, cp_gap {
    ignore_bins read_b2b = binsof(cp_dir.read) && binsof(cp_gap.b2b);
  }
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
  // Intent: threshold classes including the reset value 0x1000 and the 16-bit maximum
  // 0xFFFF (§9.2, §9.4), where a narrow or wrapping counter would abort early.
  cp_thr : coverpoint to_cycles {
    bins zero = {0}; bins one = {1}; bins mid_thr = {[2:15]}; bins big_thr = {[16:16'h0FFF], [16'h1001:16'hFFFE]};
    bins reset_thr = {16'h1000}; bins max_thr = {16'hFFFF};
  }
  cp_out : coverpoint outcome { bins below = {0}; bins at_limit = {1}; bins aborted = {2}; }
  // Unreachable by construction: with TO_CYCLES = 0 an enabled timeout aborts at the first
  // not-ready cycle and a zero-wait transfer is classified at_limit (waits == TO_CYCLES),
  // so no transfer completes 'below' a zero threshold.
  x_thr_out : cross cp_thr, cp_out {
    ignore_bins zero_below = binsof(cp_thr.zero) && binsof(cp_out.below);
  }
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
  // Intent: every register accessed by read and by write (writes to RO registers must be
  // ignored, §9.2), with the bridge enabled and disabled (the register block ignores CTRL.EN).
  cp_dir : coverpoint is_write { bins read = {0}; bins write = {1}; }
  cp_en  : coverpoint enabled  { bins disabled = {0}; bins enabled = {1}; }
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
  // Intent: reset asserted on a clock edge vs between edges (§4.1 asynchronous assertion).
  cp_mid   : coverpoint mid { bins on_edge = {0}; bins mid_cycle = {1}; }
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
`uvm_analysis_imp_decl(_apbx)
`uvm_analysis_imp_decl(_arc)

class br_coverage extends uvm_subscriber #(br_txn);
  `uvm_component_utils(br_coverage)
  uvm_analysis_imp_rst #(br_axi_evt, br_coverage) rst_imp;
  uvm_analysis_imp_req #(br_axi_evt, br_coverage) req_imp;   // AXI monitor: request handshakes
  uvm_analysis_imp_apbx #(br_apb_xfer, br_coverage) apb_imp;  // APB monitor: completed/aborted transfers
  uvm_analysis_imp_arc #(br_apb_arc, br_coverage)  arc_imp;  // APB monitor: per-clock phase arc
  br_txn_cg  txn_cg;
  br_strb_cg strb_cg;
  br_err_cg  err_cg;
  br_to_cg   to_cg;
  br_to_off_cg to_off_cg;
  br_csr_cg  csr_cg;
  br_rst_cg  rst_cg;
  br_req_cg  req_cg;
  br_apb_phase_cg apb_phase_cg;
  br_apb_xfer_cg  apb_xfer_cg;
  br_errrec_cg    errrec_cg;
  int unsigned n_txn, n_strb, n_err, n_to, n_to_off, n_csr, n_rst, n_req, n_apb_arc, n_apb_xfer, n_errrec;   // samples per covergroup
  int unsigned last_apb_end;  bit have_apb_end;
  // Named target behaviours, counted where they are sampled. Each test lists the targets
  // it exists to exercise in cfg.need_cov; check_phase fails the test (CHK-COV) if one of
  // them was never hit, so a test cannot pass vacuously.
  int unsigned hits[string];
  br_env_cfg   cfg;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    rst_imp = new("rst_imp", this);
    req_imp = new("req_imp", this);
    apb_imp = new("apb_imp", this);
    arc_imp = new("arc_imp", this);
    txn_cg = new(); strb_cg = new(); err_cg = new(); to_cg = new(); to_off_cg = new(); csr_cg = new(); rst_cg = new();
    req_cg = new(); apb_phase_cg = new(); apb_xfer_cg = new(); errrec_cg = new();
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
    if (t.to_en && t.to_boundary && t.err_src != E_TIMEOUT && t.to_cycles == 16'h1000) hit("limit_reset_thr");
    if (t.to_en && t.to_boundary && t.err_src != E_TIMEOUT && t.to_cycles == 16'hFFFF) hit("limit_max_thr");
    if (t.to_en && t.err_src == E_TIMEOUT && t.to_cycles == 16'hFFFF) hit("timeout_max_thr");
    if (t.to_en && t.err_src == E_TIMEOUT && t.to_cycles == 16'h1000) hit("timeout_reset_thr");
    if (!t.to_en && apb && t.to_cycles == 0 && t.max_waits > 0) hit("to_off_zero_threshold");
    if (t.order == O_AW_FIRST)              hit("aw_first");
    if (t.order == O_W_FIRST)               hit("w_first");
    if (t.queued)                           hit("queued");
    if (t.resp_wait > 0)                    hit("resp_backpressure");
    if ((t.addr & (SW - 1)) != 0)           hit("unaligned");
    if (br_predictor::align(t.addr) == 32'h0000_0FFC || (SW == 8 && br_predictor::align(t.addr) == 32'h0000_0FF8))
      hit(t.enabled ? "edge_csr_top_en" : "edge_csr_top_dis");
    // first / last data word of the APB window at the configured width (SW bytes per word)
    if ((t.addr & ~32'(SW - 1)) == 32'h0000_1000)             hit(t.enabled ? "edge_apb_base_en" : "edge_apb_base_dis");
    if ((t.addr & ~32'(SW - 1)) == (32'hFFFF_FFFF & ~32'(SW - 1))) hit(t.enabled ? "edge_apb_top_en" : "edge_apb_top_dis");
    if ((t.kind == K_CSR_WR) && t.strb[3:0] == 4'h0) hit("csr_wstrb_none");
    if ((t.kind == K_CSR_WR) && t.strb[3:0] != 4'h0 && t.strb[3:0] != 4'hF) hit("csr_wstrb_partial");
    txn_cg.sample(t.kind, t.obs_resp, t.max_waits, t.order, t.resp_wait, 3'(t.addr & (SW - 1)), t.queued, t.addr, t.enabled, t.to_en);
    n_txn++;
    if (t.kind == K_APB_WR_FULL || t.kind == K_APB_WR_PART) begin
      br_strb_shape_e sh = strb_shape(t.strb);
      for (int c = 0; c < SW / 4; c++) begin
        strb_cg.sample(t.strb[4*c +: 4], c, sh, t.obs_resp);
        n_strb++;
        if (c > 0 && t.strb[4*c +: 4] != 4'hF && t.strb[4*c +: 4] != 4'h0) hit("strb_upper_partial");
      end
      if (sh == SH_CHUNK_WISE) hit("strb_chunk_wise");
    end
    if (t.err_src != E_NONE) begin err_cg.sample(t.err_src, t.err_leg); n_err++; end
    if (t.to_en && apb) begin
      to_cg.sample(t.to_cycles, t.err_src == E_TIMEOUT ? 2 : t.to_boundary ? 1 : 0); n_to++;
    end
    if (!t.to_en && apb) begin to_off_cg.sample(t.to_cycles, t.max_waits, t.err_src == E_TIMEOUT); n_to_off++; end
    if (t.kind == K_CSR_RD || t.kind == K_CSR_WR) begin
      csr_cg.sample(t.addr[11:0] & 12'hFFC, t.is_write, t.enabled,
                    !t.is_write ? 3 : (t.strb[3:0] == 4'hF) ? 0 : (t.strb[3:0] == 4'h0) ? 1 : 2);
      n_csr++;
      // The register actually read is the one at the DW-aligned address (MAS §5): at DW = 64,
      // 0x00C and 0x014 address the upper half of the 0x008 / 0x010 words, which return
      // TIMEOUT / ERR_ADDR, so STATUS and ERR_INFO are sampled at DW = 32 only.
      if (t.kind == K_CSR_RD && t.rdata_known && (br_predictor::align(t.addr) & 32'hFFF) inside {32'h00C, 32'h014}) begin
        bit info = (br_predictor::align(t.addr) & 32'hFFF) == 32'h014;
        errrec_cg.sample(info, t.exp_rdata[3:0]);   // the checked value (CHK-RDATA compares it with RDATA)
        n_errrec++;
        if (info && t.exp_rdata[3:0] != 0) hit("errinfo_readback");
      end
    end
  endfunction

  // Whole-strobe shape at the configured width (see br_strb_cg).
  static function br_strb_shape_e strb_shape(bit [SW-1:0] st);
    bit chunk_wise = 1;
    if (st == '1) return SH_FULL;
    if (st == '0) return SH_NONE;
    for (int c = 0; c < SW / 4; c++) if (st[4*c +: 4] != 4'hF && st[4*c +: 4] != 4'h0) chunk_wise = 0;
    return chunk_wise ? SH_CHUNK_WISE : SH_PARTIAL;
  endfunction

  function void write_arc(br_apb_arc a);
    apb_phase_cg.sample(a.prev * 4 + a.cur);
    n_apb_arc++;
    if (a.prev == 2 && a.cur == 1) hit("apb_b2b");
  endfunction

  function void write_apbx(br_apb_xfer x);
    int unsigned gap = !have_apb_end ? GAP_NONE : (x.setup_cycle > last_apb_end) ? x.setup_cycle - last_apb_end - 1 : 0;
    apb_xfer_cg.sample(x.write, x.waits, x.slverr, x.aborted, gap);
    n_apb_xfer++;
    last_apb_end = x.end_cycle; have_apb_end = 1;
  endfunction

  function void write_rst(br_axi_evt e);
    int unsigned ph = e.rst_phase;          // stamped by the scoreboard before it clears its state
    rst_cg.sample(ph, e.rst_mid, e.rst_kind);
    n_rst++;
    have_apb_end = 0;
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
    fcov("br_apb_phase_cg", n_apb_arc,  apb_phase_cg.get_inst_coverage());
    fcov("br_apb_xfer_cg",  n_apb_xfer, apb_xfer_cg.get_inst_coverage());
    fcov("br_errrec_cg",    n_errrec,   errrec_cg.get_inst_coverage());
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
