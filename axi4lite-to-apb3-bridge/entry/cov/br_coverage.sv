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
//
// Both widths have the same goals. At DW = 64 the register block uses the AMB-11 interim
// layout (lanes 0-3 of an aligned word = register at the offset, lanes 4-7 = register at
// offset + 4), so every register-driven bin (ENABLE = 0, TO_EN = 1, TO_CYCLES = 0, STATUS /
// ERR_INFO read-back) is a goal at DW = 64 too. The only width-conditional cell is
// br_strb_cg.cp_shape.chunk_wise, which needs more than one 4-lane chunk (DW = 64).

// COV-TXN: every transaction kind with every response code, wait-state class,
// AW/W arrival order, response back-pressure and address alignment.
covergroup br_txn_cg with function sample(br_txn_kind_e kind, bit [1:0] resp, int unsigned waits,
                                          br_order_e order, int unsigned resp_wait, bit [2:0] lowbits,
                                          bit queued, bit [31:0] addr, bit enabled, bit to_en,
                                          int unsigned gap);
  option.per_instance = 1;
  // Intent: every transaction class the bridge distinguishes (register / APB read / full
  // write / partial write via RMW / DECERR). Vacuity: one sample per checked response.
  cp_kind : coverpoint int'(kind) {
    bins csr_rd = {K_CSR_RD}; bins csr_wr = {K_CSR_WR}; bins apb_rd = {K_APB_RD};
    bins apb_wr_full = {K_APB_WR_FULL}; bins apb_wr_part = {K_APB_WR_PART};
    bins dec_rd = {K_DEC_RD}; bins dec_wr = {K_DEC_WR};
  }
  // Intent: every response code the bridge may return (§8.1); EXOKAY is illegal.
  cp_resp : coverpoint int'(resp) {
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
  // offsets 4..7 cannot occur: hi_offsets_need_dw64 removes them at DW = 32. One named bin
  // per offset: Verilator 5.049 folds an array bin over a parameter range (off[] = {[1:SW-1]})
  // into one bin, so the offsets are listed explicitly.
  cp_low : coverpoint lowbits {
    bins aligned = {0};
    bins off1 = {1}; bins off2 = {2}; bins off3 = {3};
    bins off4 = {4}; bins off5 = {5}; bins off6 = {6}; bins off7 = {7};
    ignore_bins hi_offsets_need_dw64 = {(SW == 4) ? 4 : 99, (SW == 4) ? 5 : 99, (SW == 4) ? 6 : 99, (SW == 4) ? 7 : 99};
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
  // Intent: CTRL.ENABLE when the transaction was planned (§9.3): APB-window accesses are
  // forwarded only while enabled and answered DECERR while disabled.
  cp_en : coverpoint int'(enabled) {
    bins disabled = {0}; bins enabled = {1};
  }
  x_region_en : cross cp_region, cp_en;     // boundary words with the bridge enabled and disabled
  // Intent: every low-bit offset on every decode edge (0x0FFF, 0x1001, 0xFFFF_FFFF and the
  // words around them), so each edge decodes with the aligned word (MAS §5, §8.1; REQ-ADDR-02/03/04).
  x_region_low : cross cp_region, cp_low;
  // Intent: inter-request gap (AXI master pacing, §2, §7.3, §10): edges from the previous
  // response handshake to this request's first VALID. queued = presented while the previous
  // transaction was still in service (held off by READY low); b2b = presented on the edge
  // right after the handshake (the bridge is back in IDLE, READY pre-asserted: REQ-AXI-07);
  // short / long idle gaps. The first request after reset has no predecessor (ignored).
  cp_gap : coverpoint gap {
    bins queued = {0}; bins b2b = {1}; bins short_gap = {[2:4]}; bins long_gap = {[5:GAP_FIRST-1]};
    ignore_bins first_after_reset = {GAP_FIRST};
  }
  x_kind_gap : cross cp_kind, cp_gap {      // every transaction class issued back-to-back, queued and after idle
  }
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
  // Intent: every low-bit address offset for every transaction class (MAS §5: all accesses
  // are treated as naturally aligned, so each class must ignore the low bits; REQ-ADDR-02).
  x_kind_low : cross cp_kind, cp_low;
  // Intent: every transaction class answered under each master back-pressure class on B / R
  // (AXI A3.2.1: the bridge must hold the response stable until READY; REQ-AXI-05).
  x_kind_bp  : cross cp_kind, cp_bp {
  }
  // COV-TXN-RESPBP: every response code held under master back-pressure, so the
  // A_BVALID_HOLD / A_RVALID_HOLD rule is exercised on OKAY, SLVERR and DECERR alike.
  x_resp_bp  : cross cp_resp, cp_bp;
  // Intent: CTRL.TO_EN when the transaction was planned (§9.3, §7.4).
  cp_to_en : coverpoint int'(to_en) {
    bins off = {0}; bins on = {1};
  }
  // Intent: every transaction class under each CTRL configuration it can run in (§9.3):
  // ENABLE x TO_EN at planning time. An APB transfer with ENABLE = 0, or a DECERR with
  // ENABLE = 1, is a DUT error (illegal); register accesses run in all four configurations.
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
covergroup br_errrec_cg with function sample(bit is_info, bit [3:0] v, bit [2:0] prev);
  option.per_instance = 1;
  // Intent: error-record transitions between consecutive STATUS reads, {previous, current}
  // LAST_ERR fields (REQ-CSR-03, AMB-12): the first error after reset sets the record; a later
  // error of another class or the same class overwrites it (last error wins); the record
  // persists across reads (a read does not clear it) and only a reset returns it to 'none'.
  cp_status_tr : coverpoint {prev, v[3:1]} iff (!is_info) {
    bins stay_none        = {6'b000_000};
    bins first_error[]    = {6'b000_011, 6'b000_101, 6'b000_111};
    bins overwrite_other  = {6'b011_101, 6'b011_111, 6'b101_011, 6'b101_111, 6'b111_011, 6'b111_101};
    bins persist_same     = {6'b011_011, 6'b101_101, 6'b111_111};
    bins reset_clears     = {6'b011_000, 6'b101_000, 6'b111_000};
  }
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

// COV-ERRADDR: ERR_ADDR (offset 0x010) read back with OKAY (§9.6; REQ-CSR-03, AMB-05, AMB-12).
// Coverage only: the bin is chosen from the record state tracked here, from monitor-observed
// error responses and reset events, and the value read back is never compared (whether
// ERR_ADDR is right is CHK-RDATA's job in the scoreboard). State 0 = no error since time 0,
// 1 = an error was recorded and a reset has cleared it since, 2 / 3 = the last error's AXI
// address was aligned / unaligned to the data word.
// Intent: ERR_ADDR read back at reset (zero), cleared by a reset after an error, and holding
// the address of the last error, issued aligned and unaligned (AMB-05: the AXI address as
// issued, not the aligned PADDR), for each error source and direction.
covergroup br_erraddr_cg with function sample(int unsigned state, br_err_src_e src, bit is_wr);
  option.per_instance = 1;
  cp_state : coverpoint state {
    bins reset_zero       = {0};   // no error since time 0: the §9.2 reset value
    bins zero_after_reset = {1};   // an error was recorded, then a reset cleared it (AMB-12)
    bins recorded_aligned   = {2}; // ERR_ADDR = the aligned AXI address of the last error
    bins recorded_unaligned = {3}; // ERR_ADDR = the unaligned AXI address as issued (AMB-05)
  }
  // Intent: the source and direction of the error the record holds (§9.6 ERR_INFO fields).
  cp_src : coverpoint src iff (state == 2 || state == 3) {
    bins pslverr = {E_PSLVERR}; bins decerr = {E_DECERR}; bins timeout = {E_TIMEOUT};
  }
  cp_dir : coverpoint is_wr iff (state == 2 || state == 3) { bins read = {0}; bins write = {1}; }
  // Intent: the last error's address recorded aligned and unaligned for every source.
  x_state_src : cross cp_state, cp_src {
    ignore_bins no_record = binsof(cp_state) intersect {0, 1};
  }
  // Intent: every source on reads and on writes (the address of the last error either way).
  x_src_dir : cross cp_src, cp_dir;
endgroup

// COV-STRB: every WSTRB pattern on APB-window writes, with the outcome (§5.1). The full
// SW-bit strobe is sampled one 4-lane chunk at a time (chunk 0 = lanes 3..0, chunk 1 =
// lanes 7..4 at DW = 64), so every lane at either width has its own bins; cp_shape
// classifies the whole strobe, so a 64-bit write that is full in one chunk but not the
// other is never counted as 'full'.
typedef enum int { SH_FULL = 0, SH_NONE = 1, SH_CHUNK_WISE = 2, SH_PARTIAL = 3 } br_strb_shape_e;
covergroup br_strb_cg with function sample(bit [3:0] strb, int unsigned chunk, int unsigned shape, bit [1:0] resp);
  option.per_instance = 1;
  // Intent: which 4-lane chunk the sample describes; one bin per chunk of the configured width
  // (chunk 1 = lanes 7..4 exists only at DW = 64: hi_chunk_needs_dw64 removes it at DW = 32).
  // Named bins, not c[] = {[0:SW/4-1]}, which Verilator 5.049 folds into one bin.
  cp_chunk : coverpoint chunk {
    bins c0 = {0}; bins c1 = {1};
    ignore_bins hi_chunk_needs_dw64 = {(SW == 4) ? 1 : 99};
  }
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
  x_chunk_strb : cross cp_chunk, cp_strb;   // every pattern group in every chunk (upper lanes at DW = 64); single patterns are cp_strb's array bins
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
covergroup br_apb_xfer_cg with function sample(bit write, int unsigned waits, bit slverr, bit aborted, int unsigned gap,
                                               bit [31:0] paddr);
  option.per_instance = 1;
  // Intent: APB transfer direction (§5.1: reads, full writes, both RMW legs).
  cp_dir    : coverpoint write { bins read = {0}; bins write = {1}; }
  // Intent: PADDR region of the transfer (§9.1 APB window 0x1000-0xFFFF_FFFF, PADDR = AXI
  // address with the low bits cleared, §5): the first window word, the low 64 KB, the lower
  // and upper halves of the 32-bit space (PADDR[31] = 1 catches a truncated address path), and
  // the last window word.
  cp_region : coverpoint paddr {
    bins win_first = {[32'h0000_1000 : 32'h0000_1000 + SW - 1]};
    bins low_64k   = {[32'h0000_1000 + SW : 32'h0000_FFFF]};
    bins lower     = {[32'h0001_0000 : 32'h7FFF_FFFF]};
    bins upper     = {[32'h8000_0000 : 32'hFFFF_FFFF - SW]};
    bins win_last  = {[32'hFFFF_FFFF - (SW - 1) : 32'hFFFF_FFFF]};
  }
  x_region_dir : cross cp_region, cp_dir;
  // Intent: wait states per APB transfer (per leg, so an RMW contributes its read and its
  // write leg separately).
  cp_waits  : coverpoint waits { bins zero = {0}; bins one = {1}; bins few = {[2:4]}; bins many = {[5:15]}; bins long = {[16:$]}; }
  // Intent: PSLVERR on the completing ACCESS cycle (§8.1 -> SLVERR).
  cp_err    : coverpoint slverr { bins ok = {0}; bins pslverr = {1}; }
  // Intent: ACCESS completed by PREADY or abandoned by the timeout (§7.4).
  cp_abort  : coverpoint int'(aborted) {
    bins completed = {0}; bins timeout_abort = {1};
  }
  // Intent: idle cycles between the end of one transfer and the next SETUP. 0 = the next
  // SETUP immediately follows ACCESS: only the RMW write-back leg does that (§7.4). Two
  // independent transfers are separated by at least the response cycle, the IDLE cycle that
  // accepts the next request and its CAPTURE cycle (§7.4, §10), so a gap of 1 cannot occur on
  // a correct bridge (CHK-APB-TIMING would flag it): illegal, so a hit is a DUT error.
  // GAP_NONE marks the first transfer after reset, which has no predecessor: ignored.
  cp_gap    : coverpoint gap {
    bins b2b = {0}; bins short_gap = {[2:4]}; bins long_gap = {[5:GAP_NONE-1]};
    illegal_bins one_impossible = {1};
    ignore_bins no_predecessor  = {GAP_NONE};
  }
  x_dir_waits_err : cross cp_dir, cp_waits, cp_err;
  // Intent: PSLVERR returned from every PADDR region (first window word, low 64 KB, lower and
  // upper half incl. PADDR[31] = 1, last window word): the error path must not depend on the
  // address decode (§8.1 PSLVERR -> SLVERR for any forwarded address; REQ-ERR-01, REQ-ADDR-01).
  x_region_err    : cross cp_region, cp_err;
  // A read leg is never back-to-back: gap 0 exists only for the RMW write leg, so a
  // back-to-back read leg is a DUT error (illegal).
  x_dir_gap       : cross cp_dir, cp_gap {
    illegal_bins read_b2b = binsof(cp_dir.read) && binsof(cp_gap.b2b);
  }
endgroup

// COV-ERR: every error source on every leg it can occur in (§5.1, §7.4, §8.1).
covergroup br_err_cg with function sample(br_err_src_e src, br_err_leg_e leg);
  option.per_instance = 1;
  // Intent: error source (§8.1: PSLVERR -> SLVERR, timeout -> SLVERR, unmapped/disabled -> DECERR).
  cp_src : coverpoint int'(src) {
    bins pslverr = {E_PSLVERR}; bins timeout = {E_TIMEOUT}; bins decerr = {E_DECERR};
  }
  // Intent: the APB leg the error ended (§5.1 RMW read leg: no write-back; §7.4).
  cp_leg : coverpoint int'(leg) {
    bins none = {L_NONE}; bins read = {L_READ}; bins rmw_read = {L_RMW_READ}; bins write = {L_WRITE};
  }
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
  // Intent: TIMEOUT.TO_CYCLES while TO_EN = 0: 0 (the counter-ignores-TO_EN corner) or not.
  cp_thr   : coverpoint to_cycles {
    bins zero = {0}; bins nonzero = {[1:32'h7FFF_FFFF]};
  }
  // Intent: wait states with the timeout disabled, including long waits that must not abort.
  cp_waits : coverpoint waits { bins none = {0}; bins some = {[1:15]}; bins long_wait = {[16:$]}; }
  // Intent: a transfer with TO_EN = 0 is never abandoned (§9.3).
  cp_abort : coverpoint aborted { bins completed = {0}; illegal_bins timeout_while_disabled = {1}; }
  x_thr_waits : cross cp_thr, cp_waits;
endgroup

// COV-CSR: each register (and the reserved space) read and written, enabled and disabled,
// and every register written with full, empty and partial byte strobes (§9.3, §9.4).
// wclass: 0 full WSTRB, 1 WSTRB = 0, 2 partial, 3 read.
covergroup br_csr_cg with function sample(bit [11:0] off, bit is_write, bit enabled, int unsigned wclass, bit [3:0] s4);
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
  // Intent: which byte lanes a partial write strobes into each writable register (§9.3 CTRL,
  // §9.4 TIMEOUT: RW with byte strobes; REQ-CSR-02). One bin per single lane and one for a
  // multi-lane partial strobe, per register: a TIMEOUT write to lane 1 only (TO_CYCLES[15:8])
  // or to the reserved lanes 2-3 only, and a CTRL write that strobes only reserved lanes, are
  // distinct behaviours the lane-agnostic cp_wstrb 'partial' bin cannot tell apart. Sampled
  // as {offset[3:2], WSTRB nibble}: 01 = CTRL (0x004), 10 = TIMEOUT (0x008); point-level bins,
  // so no cross-level exclusion is needed.
  cp_wr_lanes : coverpoint {off[3:2], s4} iff (is_write && (off == 12'h004 || off == 12'h008) && s4 != 4'h0 && s4 != 4'hF) {
    bins ctrl_lane0    = {6'h11}; bins ctrl_lane1    = {6'h12}; bins ctrl_lane2    = {6'h14}; bins ctrl_lane3    = {6'h18};
    bins ctrl_multi    = {6'h13, 6'h15, 6'h16, 6'h17, 6'h19, 6'h1A, 6'h1B, 6'h1C, 6'h1D, 6'h1E};
    bins timeout_lane0 = {6'h21}; bins timeout_lane1 = {6'h22}; bins timeout_lane2 = {6'h24}; bins timeout_lane3 = {6'h28};
    bins timeout_multi = {6'h23, 6'h25, 6'h26, 6'h27, 6'h29, 6'h2A, 6'h2B, 6'h2C, 6'h2D, 6'h2E};
  }
endgroup

// COV-DATA: stimulus-side data corners only. It samples the two data inputs of the DUT as the
// stimulus drove them, never a DUT output: the WDATA bytes the AXI master strobed, at each W
// handshake (AXI monitor), and the PRDATA bytes the APB responder returned in each completing,
// OKAY read transfer (APB monitor). What the bridge does with the data (PWDATA, the RMW merge,
// RDATA) is checked by CHK-APB-WDATA / CHK-RDATA and A_PWDATA_MAP / A_RDATA_MAP; this group
// only shows the stimulus put each corner pattern on every lane, so those checks saw it.
covergroup br_data_cg with function sample(int unsigned lane, bit [7:0] b, bit write);
  option.per_instance = 1;
  // Intent: every byte lane of the data bus (SW lanes: 4 at DW = 32, 8 at DW = 64). One
  // named bin per lane: Verilator 5.049 folds an array bin over a parameter range
  // (bins lane[] = {[0:SW-1]}) into a single bin, which would lose the lane dimension.
  // Lanes 4-7 exist only at DW = 64: hi_lanes_need_dw64 removes them at DW = 32 (mirrored
  // by cov/fcov_exclusions.txt, since Verilator records a parameter-valued ignore_bins as an
  // ordinary bin).
  cp_lane  : coverpoint lane {
    bins lane0 = {0}; bins lane1 = {1}; bins lane2 = {2}; bins lane3 = {3};
    bins lane4 = {4}; bins lane5 = {5}; bins lane6 = {6}; bins lane7 = {7};
    ignore_bins hi_lanes_need_dw64 = {(SW == 4) ? 4 : 99, (SW == 4) ? 5 : 99, (SW == 4) ? 6 : 99, (SW == 4) ? 7 : 99};
  }
  // Intent: corner classes of one byte: all zeros, all ones, alternating 01 (0x55) and 10
  // (0xAA) - adjacent-bit shorts and inversions - and a single bit set (walking one).
  cp_class : coverpoint b {
    bins zero = {8'h00}; bins ones = {8'hFF}; bins alt_55 = {8'h55}; bins alt_aa = {8'hAA};
    bins walk1 = {8'h01, 8'h02, 8'h04, 8'h08, 8'h10, 8'h20, 8'h40, 8'h80};
  }
  // Intent: the walking-one position inside the byte (each bit line driven alone).
  cp_walk  : coverpoint b { bins bit0 = {8'h01}; bins bit1 = {8'h02}; bins bit2 = {8'h04}; bins bit3 = {8'h08};
                            bins bit4 = {8'h10}; bins bit5 = {8'h20}; bins bit6 = {8'h40}; bins bit7 = {8'h80}; }
  cp_dir   : coverpoint write { bins read = {0}; bins write = {1}; }
  x_lane_class_dir : cross cp_lane, cp_class, cp_dir;   // every corner class through every lane, written and read back
  x_lane_walk      : cross cp_lane, cp_walk;            // walking one on every bit of every lane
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
  // Intent: kind of transaction in service when reset hit (REQ-RST-04).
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
covergroup br_req_cg with function sample(int unsigned ch, int unsigned stall, int unsigned ar_cause, int unsigned overtaken);
  option.per_instance = 1;
  // Intent: the request channel (AXI A3.3: AW, W and AR are independent).
  cp_ch    : coverpoint ch { bins aw = {0}; bins w = {1}; bins ar = {2}; }
  // Intent: cycles the request waited with VALID high and READY low. none = accepted in the
  // VALID cycle (READY pre-asserted, REQ-AXI-07); one/few/many = held off by a transaction in
  // service or by write-first arbitration (§2, §7.3, §8.2).
  cp_stall : coverpoint stall { bins none = {0}; bins one = {1}; bins few = {[2:4]}; bins many = {[5:$]}; }
  // Intent: every channel accepted at once and held off by each stall class.
  x_ch_stall : cross cp_ch, cp_stall;
  // Intent: why an AR was held off (MAS §2, §7.3, §8.2; AMB-15): busy = a transaction was in
  // service (single outstanding); write_first = AWVALID or WVALID was high on the edge the AR
  // was first presented, so the write won arbitration (the same-cycle write/read race). none =
  // accepted in its VALID cycle. Tagged by the AXI monitor (br_axi_evt.ar_cause).
  cp_ar_cause : coverpoint ar_cause iff (ch == 2) { bins none = {0}; bins busy = {1}; bins write_first = {2}; }
  // Intent: each hold-off cause at each stall length. A held-off AR has stall >= 1 and an AR
  // accepted at once has no cause, by the definition of the classes. A write that wins
  // arbitration is captured and answered before the AR can be accepted (capture cycle, then
  // the response: 2 cycles for a register write, 4 for an APB write, MAS §7.4, §10), so a
  // write-first hold-off is never exactly one cycle (write_first_one).
  x_ar_cause_stall : cross cp_ar_cause, cp_stall {
    ignore_bins none_stalled    = binsof(cp_ar_cause) intersect {0} && !binsof(cp_stall) intersect {0};
    ignore_bins cause_no_stall  = binsof(cp_ar_cause) intersect {1, 2} && binsof(cp_stall) intersect {0};
    ignore_bins write_first_one = binsof(cp_ar_cause) intersect {2} && binsof(cp_stall) intersect {1};
  }
  // Intent: read progress under write contention (AMB-17, MAS §8.2): how many writes were
  // accepted while this AR was VALID and waiting - none, one (a single race or busy hold-off),
  // two or three, or a sustained stream of four or more (TS-07b storm).
  cp_overtaken : coverpoint overtaken iff (ch == 2) { bins none = {0}; bins one = {1}; bins few = {[2:3]}; bins stream = {[4:$]}; }
endgroup

// COV-LAT: response latency of APB-window transactions, sampled at the response handshake.
// The class is the latency beyond the normative best case of MAS §10 (4 edges from
// acceptance to response VALID for a read or full write, 6 for a partial write; a partial
// write whose read leg failed has no write leg, so its best case is 4). Each wait state and
// nothing else adds to it, so the classes also show that no extra cycles are inserted
// (CHK-APB-TIMING / CHK-RESP-TIMING check the exact edge).
covergroup br_lat_cg with function sample(int unsigned akind, int unsigned extra);
  option.per_instance = 1;
  // Intent: the APB-window transaction class (0 read, 1 full write, 2 partial write via RMW).
  cp_akind : coverpoint akind { bins apb_rd = {0}; bins apb_wr_full = {1}; bins apb_wr_part = {2}; }
  // Intent: latency beyond the §10 best case: exactly the best case, one wait state, a few,
  // many, and very long (16+ edges, up to the timeout ranges of COV-TO).
  cp_extra : coverpoint extra { bins best = {0}; bins plus1 = {1}; bins plus2_4 = {[2:4]}; bins plus5_15 = {[5:15]}; bins plus16_up = {[16:$]}; }
  x_akind_extra : cross cp_akind, cp_extra;
endgroup

// COV-CTRL: CTRL.{TO_EN, ENABLE} transitions made by register writes (§9.3), {previous, new},
// sampled on every OKAY CTRL write with WSTRB[0] = 1. The previous value starts at the reset
// value {TO_EN, ENABLE} = 2'b01 (§9.2) after every reset.
covergroup br_ctrl_cg with function sample(bit [1:0] prev, bit [1:0] nxt);
  option.per_instance = 1;
  // Intent: the bridge disabled and re-enabled (APB forwarding stops / resumes: DECERR window),
  // the timeout armed and disarmed, and a rewrite of the same value (no change).
  cp_tr : coverpoint {prev, nxt} {
    bins disable_bridge = {4'b01_00, 4'b01_10, 4'b11_00, 4'b11_10};
    bins enable_bridge  = {4'b00_01, 4'b00_11, 4'b10_01, 4'b10_11};
    bins arm_timeout    = {4'b00_10, 4'b01_11};
    bins disarm_timeout = {4'b10_00, 4'b11_01};
    bins rewrite_same   = {4'b00_00, 4'b01_01, 4'b10_10, 4'b11_11};
  }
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
  br_erraddr_cg   erraddr_cg;
  br_lat_cg       lat_cg;
  br_ctrl_cg      ctrl_cg;
  br_data_cg      data_cg;
  int unsigned n_txn, n_strb, n_err, n_to, n_to_off, n_csr, n_rst, n_req, n_apb_arc, n_apb_xfer, n_errrec, n_erraddr, n_lat, n_ctrl, n_data;   // samples per covergroup
  bit [2:0]    status_prev = 3'b000;  // last STATUS LAST_ERR fields read back (kept across reset: COV-ERRREC reset_clears)
  bit [1:0]    ctrl_prev   = 2'b01;   // CTRL {TO_EN, ENABLE}, reset value (§9.2)
  // COV-ERRADDR: the error record as tracked here (not read from the predictor's model)
  bit          rec_valid, rec_cleared;   // an error recorded since the last reset / a reset cleared one
  br_err_src_e rec_src;  bit rec_wr;  bit [31:0] rec_addr;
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
    txn_cg = new(); strb_cg = new(); err_cg = new(); to_off_cg = new(); rst_cg = new();
    req_cg = new(); apb_phase_cg = new(); apb_xfer_cg = new(); lat_cg = new();
    csr_cg = new(); to_cg = new(); errrec_cg = new(); erraddr_cg = new(); ctrl_cg = new(); data_cg = new();
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(br_env_cfg)::get(this, "", "cfg", cfg)) `uvm_fatal("NOCFG", "cfg")
  endfunction

  function void hit(string name); hits[name] = hits.exists(name) ? hits[name] + 1 : 1; endfunction

  // ---- Observed transaction record (F1) ----
  // Order, queueing, inter-request gap, latency, response back-pressure, wait states and the
  // error source / leg are classified here from the monitors' own events (AXI handshakes,
  // AXI responses, APB transfers), not taken from the scoreboard's transaction. The scoreboard
  // contributes only what is not a bus observation: the decode class (kind) and the register
  // state the transaction ran under (ENABLE, TO_EN, TO_CYCLES), both from the MAS model.
  typedef struct {
    bit wr; bit [31:0] addr; int unsigned accept, first_valid, gap, latency, resp_wait, max_waits, rd_leg_waits;
    br_order_e order; bit queued, responded, apb_err, apb_abort, err_on_write; bit [1:0] resp;
  } obs_t;
  obs_t        oq[$];                 // accepted transactions, oldest first
  br_axi_evt   aw_h[$], w_h[$];       // unpaired write-address / write-data handshakes
  bit          o_resp_seen;  int unsigned o_last_resp;
  int unsigned n_obs_mismatch;
  int unsigned wr_acc_hist[$];        // acceptance edges of the last 32 writes (COV-REQ cp_overtaken)

  function void obs_clear(); oq.delete(); aw_h.delete(); w_h.delete(); wr_acc_hist.delete(); o_resp_seen = 0; endfunction

  function void obs_accept(bit wr, bit [31:0] addr, int unsigned acc, int unsigned fv, br_order_e ord);
    obs_t o;
    o.latency = 0; o.resp_wait = 0; o.max_waits = 0; o.rd_leg_waits = 0; o.responded = 0;
    o.apb_err = 0; o.apb_abort = 0; o.err_on_write = 0; o.resp = 2'b00;
    o.wr = wr; o.addr = addr; o.accept = acc; o.first_valid = fv; o.order = ord;
    o.queued = o_resp_seen && fv <= o_last_resp;                  // presented before the previous response handshake
    o.gap    = !o_resp_seen ? GAP_FIRST : (fv > o_last_resp) ? fv - o_last_resp : 0;
    oq.push_back(o);
  endfunction

  function void obs_track(br_axi_evt e);
    case (e.kind)
      EV_AW, EV_W: begin
        if (e.kind == EV_AW) aw_h.push_back(e); else w_h.push_back(e);
        while (aw_h.size() != 0 && w_h.size() != 0) begin
          br_axi_evt a = aw_h.pop_front(), w = w_h.pop_front();
          wr_acc_hist.push_back((a.cycle > w.cycle) ? a.cycle : w.cycle);
          if (wr_acc_hist.size() > 32) void'(wr_acc_hist.pop_front());
          obs_accept(1, a.addr, (a.cycle > w.cycle) ? a.cycle : w.cycle,
                     (a.valid_cycle < w.valid_cycle) ? a.valid_cycle : w.valid_cycle,
                     (a.cycle == w.cycle) ? O_SAME : (a.cycle < w.cycle) ? O_AW_FIRST : O_W_FIRST);
        end
      end
      EV_AR: obs_accept(0, e.addr, e.cycle, e.valid_cycle, O_READ);
      EV_B, EV_R: begin
        foreach (oq[i]) if (!oq[i].responded) begin
          oq[i].responded = 1; oq[i].resp = e.resp;
          oq[i].latency = e.valid_cycle - oq[i].accept; oq[i].resp_wait = e.cycle - e.valid_cycle;
          break;
        end
        o_resp_seen = 1; o_last_resp = e.cycle;
      end
      EV_RST: obs_clear();
      default: ;
    endcase
  endfunction

  // An APB transfer belongs to the oldest accepted transaction not yet answered (one in service).
  function void obs_apb(br_apb_xfer x);
    foreach (oq[i]) if (!oq[i].responded) begin
      if (x.waits > oq[i].max_waits) oq[i].max_waits = x.waits;
      if (!x.write && !x.slverr && !x.aborted) oq[i].rd_leg_waits = x.waits;
      if ((x.slverr || x.aborted) && !oq[i].apb_err) begin
        oq[i].apb_err = 1; oq[i].apb_abort = x.aborted; oq[i].err_on_write = x.write;
      end
      break;
    end
  endfunction

  // The scoreboard's transaction with every bus-derived field replaced by the observed record.
  function br_txn observed(br_txn ts);
    br_txn t;
    obs_t o;
    t = br_txn::type_id::create("t_obs");
    t.copy_fields(ts);
    if (oq.size() == 0 || oq[0].wr != ts.is_write || oq[0].addr != ts.addr || !oq[0].responded) begin
      n_obs_mismatch++;
      `uvm_error("COV-OBS", $sformatf("observed record out of step with %s (%0d queued)", ts.convert2string(), oq.size()))
      return t;
    end
    o = oq.pop_front();
    t.order = o.order; t.queued = o.queued; t.gap = o.gap; t.latency = o.latency; t.resp_wait = o.resp_wait;
    t.max_waits = o.max_waits; t.obs_resp = o.resp;
    t.rd_leg_waits = (ts.kind == K_APB_WR_PART) ? o.rd_leg_waits : 0;
    t.err_src = (o.resp == 2'b11) ? E_DECERR : !o.apb_err ? E_NONE : o.apb_abort ? E_TIMEOUT : E_PSLVERR;
    t.err_leg = (t.err_src == E_NONE || t.err_src == E_DECERR) ? L_NONE :
                o.err_on_write ? L_WRITE : (ts.kind == K_APB_WR_PART ? L_RMW_READ : L_READ);
    t.to_boundary = ts.to_en && !o.apb_abort && o.max_waits == ts.to_cycles && ts.kind inside {K_APB_RD, K_APB_WR_FULL, K_APB_WR_PART};
    return t;
  endfunction

  function void write(br_txn ts);
    br_txn t = observed(ts);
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
    txn_cg.sample(t.kind, t.obs_resp, t.max_waits, t.order, t.resp_wait, 3'(t.addr & (SW - 1)), t.queued, t.addr, t.enabled, t.to_en,
                  t.gap);
    n_txn++;
    if (t.gap == 1) hit("b2b_request");
    if (apb) begin
      int unsigned best = (t.kind == K_APB_WR_PART && t.err_leg != L_RMW_READ) ? 6 : 4;
      lat_cg.sample(t.kind == K_APB_RD ? 0 : t.kind == K_APB_WR_FULL ? 1 : 2, (t.latency > best) ? t.latency - best : 0);
      n_lat++;
    end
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
    // COV-ERRADDR tracking: the last errored transaction (§9.6), from the response it was checked with
    if (t.err_src != E_NONE) begin rec_valid = 1; rec_src = t.err_src; rec_wr = t.is_write; rec_addr = t.addr; end   // observed error response
    // AMB-14: a partial write whose read leg waited and whose write leg then timed out (the
    // timeout count restarts for each leg).
    if (t.kind == K_APB_WR_PART && t.err_src == E_TIMEOUT && t.err_leg == L_WRITE && t.rd_leg_waits > 0)
      hit("timeout_rmw_write_after_wait");
    if (t.to_en && apb) begin
      to_cg.sample(t.to_cycles, t.err_src == E_TIMEOUT ? 2 : t.to_boundary ? 1 : 0); n_to++;
    end
    if (!t.to_en && apb) begin to_off_cg.sample(t.to_cycles, t.max_waits, t.err_src == E_TIMEOUT); n_to_off++; end
    // Register accesses, per 32-bit sub-word of the data word: sub-word k addresses the
    // register at the aligned offset + 4k (k = 0 at DW = 32; at DW = 64 lanes 4-7 carry the
    // register at offset + 4, the AMB-11 interim layout), with its own four strobes.
    if (t.kind == K_CSR_RD || t.kind == K_CSR_WR)
      for (int k = 0; k < SW / 4; k++) begin
        bit [11:0] off = 12'(br_predictor::align(t.addr)) + 12'(4 * k);
        bit [3:0]  s4  = t.strb[4*k +: 4];
        bit [31:0] d32 = t.data[32*k +: 32];
        bit [31:0] r32 = t.obs_rdata[32*k +: 32];
        if (t.is_write && s4 == 4'h0)                hit("csr_wstrb_none");
        if (t.is_write && s4 != 4'h0 && s4 != 4'hF)  hit("csr_wstrb_partial");
        csr_cg.sample(off, t.is_write, t.enabled, !t.is_write ? 3 : (s4 == 4'hF) ? 0 : (s4 == 4'h0) ? 1 : 2, s4);
        if (t.is_write && (off == 12'h004 || off == 12'h008) && s4 != 4'h0 && s4 != 4'hF && $onehot(s4)) begin
          string rn;
          rn = "timeout";
          if (off == 12'h004) rn = "ctrl";
          hit($sformatf("csr_lane%0d_%s", $clog2(s4), rn));
        end
        n_csr++;
        // COV-CTRL: an OKAY CTRL write with the ENABLE/TO_EN byte strobed.
        if (t.is_write && t.obs_resp == 2'b00 && off == 12'h004 && s4[0]) begin
          ctrl_cg.sample(ctrl_prev, d32[1:0]);
          n_ctrl++;
          if (ctrl_prev[0] != d32[0]) hit(d32[0] ? "ctrl_enable" : "ctrl_disable");
          ctrl_prev = d32[1:0];
        end
        // COV-ERRREC: STATUS / ERR_INFO as returned on RDATA (CHK-RDATA compares it with the prediction).
        if (!t.is_write && t.obs_resp == 2'b00 && off inside {12'h00C, 12'h014}) begin
          bit info = off == 12'h014;
          errrec_cg.sample(info, r32[3:0], status_prev);
          n_errrec++;
          if (!info) begin
            if (status_prev != 0 && r32[3:1] != status_prev) hit(r32[3:1] == 0 ? "errrec_reset_clears" : "errrec_overwrite");
            status_prev = r32[3:1];
          end
          if (info && r32[3:0] != 0) hit("errinfo_readback");
        end
        // COV-ERRADDR: an OKAY read of ERR_ADDR, binned by the tracked record state (the value
        // returned is not inspected here).
        if (!t.is_write && t.obs_resp == 2'b00 && off == 12'h010) begin
          int unsigned st = !rec_valid ? (rec_cleared ? 1 : 0) : ((rec_addr & (SW - 1)) == 0) ? 2 : 3;
          erraddr_cg.sample(st, rec_src, rec_wr);
          n_erraddr++;
          hit(st == 0 ? "erraddr_reset_zero" : st == 1 ? "erraddr_zero_after_reset" :
              st == 2 ? "erraddr_aligned" : "erraddr_unaligned");
        end
      end
  endfunction

  function void sample_data(int unsigned l, bit [7:0] b, bit wr);
    data_cg.sample(l, b, wr);
    n_data++;
    case (b)
      8'h00: hit(wr ? "data_zero_wr" : "data_zero_rd");
      8'hFF: hit(wr ? "data_ones_wr" : "data_ones_rd");
      8'h55: hit(wr ? "data_alt55_wr" : "data_alt55_rd");
      8'hAA: hit(wr ? "data_altaa_wr" : "data_altaa_rd");
      default: if ($onehot(b)) hit(wr ? "data_walk1_wr" : "data_walk1_rd");
    endcase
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
    apb_xfer_cg.sample(x.write, x.waits, x.slverr, x.aborted, gap, x.addr);
    if (x.slverr && !x.aborted) begin
      if (x.addr < 32'h0000_1000 + SW)              hit("pslverr_win_first");
      if (x.addr > 32'hFFFF_FFFF - SW)              hit("pslverr_win_last");
      if (x.addr >= 32'h8000_0000 && x.addr <= 32'hFFFF_FFFF - SW) hit("pslverr_upper");
    end
    n_apb_xfer++;
    obs_apb(x);
    // COV-DATA read side: PRDATA as the responder returned it (stimulus), every completed OKAY
    // read transfer (APB reads and RMW read legs)
    if (!x.write && !x.slverr && !x.aborted)
      for (int l = 0; l < SW; l++) sample_data(l, x.rdata[8*l +: 8], 1'b0);
    last_apb_end = x.end_cycle; have_apb_end = 1;
  endfunction

  function void write_rst(br_axi_evt e);
    int unsigned ph = e.rst_phase;          // stamped by the scoreboard before it clears its state
    if (ph == 3 && ctrl_prev[1]) hit("rst_in_armed_wait");   // reset during an APB phase with TO_EN = 1
    rst_cg.sample(ph, e.rst_mid, e.rst_kind);
    n_rst++;
    ctrl_prev = 2'b01;      // CTRL back to its reset value (§9.2); status_prev is kept (reset_clears)
    if (rec_valid) rec_cleared = 1;   // COV-ERRADDR: the reset returns the record to zero (§9.2, AMB-12)
    rec_valid = 0;
    have_apb_end = 0;
    obs_clear();
    hit($sformatf("rst_phase%0d", ph));
    if (e.rst_mid) hit("rst_mid");
  endfunction

  function void write_req(br_axi_evt e);
    if (e.kind == EV_AW || e.kind == EV_W || e.kind == EV_AR) begin
      int unsigned ovt = 0;
      if (e.kind == EV_AR) foreach (wr_acc_hist[i]) if (wr_acc_hist[i] >= e.valid_cycle && wr_acc_hist[i] < e.cycle) ovt++;
      req_cg.sample(e.kind == EV_AW ? 0 : e.kind == EV_W ? 1 : 2, e.cycle - e.valid_cycle, e.ar_cause, ovt);
      if (e.kind == EV_AR && ovt >= 4) hit("ar_held_by_write_stream");
      n_req++;
      if (e.cycle != e.valid_cycle) hit(e.kind == EV_AW ? "aw_stall" : e.kind == EV_W ? "w_stall" : "ar_stall");
      if (e.kind == EV_AR && e.ar_cause == 1) hit("ar_held_busy");
      if (e.kind == EV_AR && e.ar_cause == 2) hit("ar_held_write_first");
    end
    // COV-DATA write side: the strobed WDATA bytes as the master presented them (stimulus)
    if (e.kind == EV_W)
      for (int l = 0; l < SW; l++) if (e.strb[l]) sample_data(l, e.data[8*l +: 8], 1'b1);
    obs_track(e);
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

  // One line per covergroup, machine-readable: FCOV <name> samples=<n>. The hit rate is not
  // taken from get_inst_coverage(): Verilator 5.049 counts binsof()-selected illegal/ignore
  // cross cells as goals there, so its percentage would be wrong. Instead scripts/run.sh
  // computes the goal-only percentage of this run from its coverage file (fcov_union.py,
  // illegal/ignore cells and cov/fcov_exclusions.txt removed), appends one combined
  // "FCOV <name> samples=<n> pct=<p>" line per covergroup to the log, and FAILS the run if any
  // covergroup reported here has no percentage (a missing or unreadable coverage file).
  function void report_phase(uvm_phase phase);
    fcov("br_txn_cg",    n_txn);
    fcov("br_strb_cg",   n_strb);
    fcov("br_err_cg",    n_err);
    fcov("br_to_cg",     n_to);
    fcov("br_to_off_cg", n_to_off);
    fcov("br_csr_cg",    n_csr);
    fcov("br_rst_cg",    n_rst);
    fcov("br_req_cg",    n_req);
    fcov("br_apb_phase_cg", n_apb_arc);
    fcov("br_apb_xfer_cg",  n_apb_xfer);
    fcov("br_errrec_cg",    n_errrec);
    fcov("br_erraddr_cg",   n_erraddr);
    fcov("br_lat_cg",       n_lat);
    fcov("br_ctrl_cg",      n_ctrl);
    fcov("br_data_cg",      n_data);
    begin
      string l = "";
      foreach (hits[k]) l = {l, $sformatf(" %s=%0d", k, hits[k])};
      `uvm_info("COV", {"FTARGETS", l}, UVM_LOW)
    end
  endfunction

  function void fcov(string name, int unsigned n);
    `uvm_info("COV", $sformatf("FCOV %s samples=%0d", name, n), UVM_NONE)
  endfunction
endclass
