// nic_coverage.sv - functional coverage model (MAS §12.2): package-scope covergroups with sample()
// arguments, and the four components that sample them, each at its own event:
//   nic_req_cov   - every request handshake at a subordinate port (AW / AR events of the
//                   subordinate-side monitors): COV-ROUTE, COV-BURST, COV-WIDTH, COV-ATTR,
//                   COV-EXCL. Request shape is a property of the request, so it is sampled when
//                   the request is accepted, whatever happens to the transaction afterwards.
//   nic_wdata_cov - every W beat of every completed, checked write (scoreboard done_ap, which
//                   carries the beat's address so its valid lanes are known): COV-WSTRB,
//                   COV-WSTRB-CHUNK, COV-STRB.
//   nic_coverage  - every completed, checked transaction (scoreboard done_ap: its B, or its last R
//                   beat, at the subordinate port): COV-RESP / COV-ID*, COV-LOCK-RESP,
//                   COV-MGR-CONT, COV-ERR, COV-ERR-MGR, COV-TIME, COV-MTIME, COV-UPSIZE, COV-MGRW,
//                   COV-OUT; it also owns the per-test goals (CHK-COV-GOAL) over all groups.
//   nic_rst_cov   - every reset edge, from the nic_rst_info snapshot the scoreboard publishes on
//                   rst_ap: COV-RST.
// Every component prints one "FCOV <group> samples=<n> pct=<p>" line per group in report_phase.
// The COV-* tags in this file are the coverage IDs of testplan.md §6 (one row per ID); scripts/
// check_docs.sh fails on a tag that has no §6 row.

// COV-ROUTE: every subordinate port to every manager and to the unmapped region, both
// directions, including the first and last byte of each manager window and of the unmapped
// region (MAS §6).
// Port and AxPROT bins are written out one by one, not as `bins s[] = {[0:5]}`: Verilator 5.049
// records an array bin on a coverpoint that takes part in a cross as ONE bin (and the crosses
// then see one port), which would make the 6-port matrices unmeasured. Named scalar bins expand
// normally; scripts/fcov_union.py (FCOV-ARRAY) fails the union if any array bin collapses.
`define NIC_PORT_BINS bins s0 = {0}; bins s1 = {1}; bins s2 = {2}; bins s3 = {3}; bins s4 = {4}; bins s5 = {5};
`define NIC_PROT_BINS bins p0 = {0}; bins p1 = {1}; bins p2 = {2}; bins p3 = {3}; bins p4 = {4}; bins p5 = {5}; bins p6 = {6}; bins p7 = {7};

covergroup nic_route_cg with function sample(int port, int mgr, bit is_write, bit edge_lo, bit edge_hi);
  option.per_instance = 1;
  cp_port : coverpoint port { `NIC_PORT_BINS }
  cp_mgr  : coverpoint mgr  { bins m0 = {0}; bins m1 = {1}; bins m2 = {2}; bins unmapped = {-1}; }
  cp_dir  : coverpoint is_write { bins rd = {0}; bins wr = {1}; }
  cp_edge : coverpoint {edge_hi, edge_lo} { bins interior = {2'b00}; bins region_min = {2'b01}; bins region_max = {2'b10}; }
  x_route_dir : cross cp_port, cp_mgr, cp_dir;      // 6 x 4 x 2 routing matrix
  x_mgr_edge  : cross cp_mgr, cp_edge;              // first / last byte of M0, M1, M2 and of the unmapped region
endgroup

// COV-BURST: burst types, lengths and sizes per port (MAS §8, §12.2 "Bursts"), 4 KB placement
// of INCR bursts (AXI A3.4.1), and the legal WRAP / FIXED lengths.
//   size_rel   : log2(port bytes) - AxSIZE (0 = full port width)
//   pos_4kb    : INCR only (sampled iff INCR). 0 interior, 1 starts on a 4 KB boundary, 2 ends on
//                the last byte before one, 3 fills the whole 4 KB page
//   WRAP / FIXED lengths the spec forbids are illegal bins (they would be fabric or stimulus bugs),
//   and so are an INCR burst that crosses a 4 KB boundary and a WRAP burst whose start address is
//   not AxSIZE-aligned (AXI A3.4.1): sampling one means an illegal request was issued and checked.
//   MAS §12.2 enumerates INCR {1, 2, 16, 256}: each of these lengths has its own bin.
covergroup nic_burst_cg with function sample(int port, bit [1:0] burst, int beats, int size_rel, bit modifiable, int pos_4kb,
                                             bit crosses_4kb, bit wrap_unaligned, int prev_burst);
  option.per_instance = 1;
  cp_port  : coverpoint port { `NIC_PORT_BINS }
  cp_burst : coverpoint burst { bins fixed = {0}; bins incr = {1}; bins wrap = {2}; illegal_bins reserved = {3}; }
  cp_beats : coverpoint beats { bins one = {1}; bins two = {2}; bins four = {4}; bins eight = {8}; bins sixteen = {16};
                                bins mid = {3, [5:7], [9:15]}; bins long_burst = {[17:255]}; bins max_len = {256}; }
  cp_size  : coverpoint size_rel { bins full = {0}; bins half = {1}; bins quarter = {2}; bins narrower = {[3:6]};
                                  illegal_bins wider_than_port = {[-7:-1]}; }   // AxSIZE above the port width (AXI A3.4.1)
  cp_mod   : coverpoint modifiable;
  // Per-burst-type points are guarded with iff, so no sentinel values and no ignore_bins.
  cp_4kb   : coverpoint pos_4kb iff (burst == 2'b01) { bins interior = {0}; bins starts_on_4kb = {1}; bins ends_at_4kb = {2}; bins whole_page = {3}; }
  cp_wrap_len  : coverpoint beats iff (burst == 2'b10) { bins len[] = {2, 4, 8, 16};
                                                         illegal_bins bad_wrap_len = {1, 3, [5:7], [9:15], [17:256]}; }   // AXI A3.4.1
  cp_fixed_len : coverpoint beats iff (burst == 2'b00) { bins single = {1}; bins short_fixed = {[2:15]}; bins max_fixed = {16};
                                                         illegal_bins too_long = {[17:256]}; }                             // AXI A3.4.1
  // Lengths per burst type as separate points (a burst x beats cross would carry the AXI-illegal
  // WRAP / FIXED lengths as unhittable cells).
  cp_incr_beats : coverpoint beats iff (burst == 2'b01) { bins one = {1}; bins two = {2}; bins short_incr = {[3:15]};
                                                          bins sixteen = {16}; bins long_incr = {[17:255]}; bins max_len = {256}; }
  // Intent: legality of the issued burst shape (AXI A3.4.1) - illegal_bins, never goals.
  cp_4kb_cross  : coverpoint crosses_4kb iff (burst == 2'b01) { bins within_page = {0}; illegal_bins crosses_4kb = {1}; }
  cp_wrap_align : coverpoint wrap_unaligned iff (burst == 2'b10) { bins aligned = {0}; illegal_bins misaligned = {1}; }
  x_port_burst  : cross cp_port, cp_burst;
  // Intent: every burst type at every relative size (full / half / quarter / narrower beat) - the
  // beat-address arithmetic differs per type and size (AXI A3.4.1, MAS §12.2 "legal AxSIZE per port").
  x_burst_size  : cross cp_burst, cp_size;
  x_port_size   : cross cp_port, cp_size;
  x_port_mod    : cross cp_port, cp_mod;
  x_port_4kb    : cross cp_port, cp_4kb;
  // Intent: every length class on every port, single beat to the 256-beat maximum (MAS §12.2,
  // AXI A3.4.1): the up-sizer and the pass-through ports each split / count beats differently.
  x_port_len    : cross cp_port, cp_beats;
  // Intent: burst type of this transaction after the previous one in the same direction on the
  // same port (prev_burst * 3 + burst; -1 = first on the port): the adapter FSMs of ports 2/3/4
  // and the address arithmetic switch mode between consecutive bursts (MAS §9).
  cp_btrans : coverpoint (prev_burst * 3 + int'(burst)) iff (prev_burst >= 0 && burst != 2'b11) {
    bins fixed_fixed = {0}; bins fixed_incr = {1}; bins fixed_wrap = {2};
    bins incr_fixed  = {3}; bins incr_incr  = {4}; bins incr_wrap  = {5};
    bins wrap_fixed  = {6}; bins wrap_incr  = {7}; bins wrap_wrap  = {8}; }
  x_port_btrans : cross cp_port, cp_btrans;
endgroup

// COV-WIDTH: data-width conversion on the up-sized ports 2/3/4 (MAS §9, §12.2): alignment,
// partial strobes, modifiable (mergeable) vs not, and every burst type at every size.
covergroup nic_width_cg with function sample(int port, bit unaligned, bit partial_strb, bit modifiable, int size_rel, bit [1:0] burst);
  option.per_instance = 1;
  cp_port  : coverpoint port { bins p2 = {2}; bins p3 = {3}; bins p4 = {4}; }
  cp_unal  : coverpoint unaligned;
  cp_part  : coverpoint partial_strb;
  cp_mod   : coverpoint modifiable;
  cp_size  : coverpoint size_rel { bins full = {0}; bins half = {1}; bins narrower = {[2:6]}; }
  cp_burst : coverpoint burst { bins fixed = {0}; bins incr = {1}; bins wrap = {2}; }
  x_port_unal       : cross cp_port, cp_unal;
  x_port_part       : cross cp_port, cp_part;
  x_mod_size        : cross cp_port, cp_mod, cp_size;
  x_port_burst_size : cross cp_port, cp_burst, cp_size;
endgroup

// COV-STRB: shape of every W beat's WSTRB on the up-sized ports, relative to the port width
// (MAS §9): the up-sizer must place each narrow strobe pattern in the right wide lanes.
//   0 all lanes, 1 none, 2 one byte, 3 contiguous low part, 4 contiguous high part,
//   5 contiguous middle, 6 non-contiguous
covergroup nic_strb_cg with function sample(int port, int shape, bit last_beat);
  option.per_instance = 1;
  cp_port  : coverpoint port { bins p2 = {2}; bins p3 = {3}; bins p4 = {4}; }
  cp_shape : coverpoint shape { bins full = {0}; bins none = {1}; bins single_byte = {2}; bins low_part = {3};
                                bins high_part = {4}; bins middle = {5}; bins sparse = {6}; }
  cp_last  : coverpoint last_beat;
  x_port_shape : cross cp_port, cp_shape;
  x_shape_last : cross cp_shape, cp_last;
endgroup

// COV-ATTR: AxLOCK / AxPROT / AxQOS / AxCACHE pass-through (MAS §8, §9).
covergroup nic_attr_cg with function sample(int port, bit is_write, bit lock, bit [2:0] prot, bit [3:0] qos, bit [3:0] cache);
  option.per_instance = 1;
  cp_port  : coverpoint port { `NIC_PORT_BINS }
  cp_dir   : coverpoint is_write { bins rd = {0}; bins wr = {1}; }
  cp_lock  : coverpoint lock { bins normal = {0}; bins exclusive = {1}; }
  cp_prot  : coverpoint prot { `NIC_PROT_BINS }
  cp_qos   : coverpoint qos { bins zero = {0}; bins low = {[1:7]}; bins high = {[8:14]}; bins max_qos = {15}; }
  cp_cache : coverpoint cache { bins device = {[0:1]}; bins normal_nc = {[2:3]}; bins cacheable = {6, 7, 10, 11, 14, 15};
                                illegal_bins reserved = {4, 5, 8, 9, 12, 13}; }   // AXI A4.4 reserved (also A_CACHE_RSVD_*)
  x_lock_dir  : cross cp_lock, cp_dir;
  x_port_lock : cross cp_port, cp_lock;
  x_prot_dir  : cross cp_prot, cp_dir;
endgroup

// COV-RESP / COV-ID: response codes per port and direction; transactions issued while other
// transactions with the same or a different ID were outstanding on the port, and while other
// ports were busy (counts taken when the subordinate port accepted the request).
covergroup nic_resp_cg with function sample(int port, bit is_write, bit [1:0] resp, int same_id_out, int other_id_out, int active_ports,
                                            int mgr, int xport_same, int id, bit lock, int mgr_req);
  option.per_instance = 1;
  cp_port : coverpoint port { `NIC_PORT_BINS }
  cp_dir  : coverpoint is_write;
  cp_resp : coverpoint resp { bins okay = {0}; bins exokay = {1}; bins slverr = {2}; bins decerr = {3}; }
  cp_same : coverpoint same_id_out  { bins none = {0}; bins one = {1}; bins several = {[2:$]}; }
  cp_diff : coverpoint other_id_out { bins none = {0}; bins some = {[1:3]}; bins many = {[4:$]}; }
  cp_act  : coverpoint active_ports { bins one = {1}; bins two_three = {[2:3]}; bins four_five = {[4:5]}; bins six = {6}; }
  x_port_resp : cross cp_port, cp_resp;
  x_dir_resp  : cross cp_dir, cp_resp;
  x_same_diff : cross cp_same, cp_diff;
  // REQ-RT-05 / BUG-009: a DECERR (fabric or target) answered for a request that was issued while an
  // older same-ID transaction from the port was outstanding. behind_older is the ordering case that
  // CHK-DECERR-ORDER guards (TS-06 same-ID mapped + unmapped pairs).
  cp_decerr_same : coverpoint same_id_out iff (resp == 2'b11) { bins alone = {0}; bins behind_older = {[1:$]}; }
  // COV-ID-XPORT (MAS §10, §12.2): per manager, a transaction issued while the same 4-bit ID was
  // already outstanding from ANOTHER port to that manager (shared), or not (alone). Folded as
  // mgr*2 + shared with named bins (an array bin in a cross would collapse in Verilator).
  // Unmapped requests (mgr = -1) never reach a manager and are not sampled.
  cp_xport_id : coverpoint (mgr * 2 + (xport_same > 0)) iff (mgr >= 0) {
    bins m0_alone = {0}; bins m0_shared = {1}; bins m1_alone = {2}; bins m1_shared = {3};
    bins m2_alone = {4}; bins m2_shared = {5}; }
  // COV-ID-VAL (MAS §10): AxID values at the edges and inside the 4-bit range, on every port. The
  // fabric prepends the port number to the ID; the all-zero and all-one IDs are the corner
  // values of that concatenation.
  cp_id : coverpoint id { bins id_min = {0}; bins id_mid = {[1:14]}; bins id_max = {15}; }
  x_port_id : cross cp_port, cp_id;
  // COV-LOCK-RESP (AXI A7.2, MAS §8): normal and exclusive accesses against every response. An
  // exclusive access is answered EXOKAY (granted), OKAY (refused), SLVERR or DECERR; a normal
  // access is never EXOKAY (illegal: CHK-EXOKAY / A_EXOKAY_* also fire).
  cp_lock : coverpoint lock { bins normal = {0}; bins exclusive = {1}; }
  x_lock_resp : cross cp_lock, cp_resp {
    illegal_bins normal_exokay = binsof(cp_lock.normal) && binsof(cp_resp.exokay); }
  // COV-MGR-CONT (MAS §11, §12.3): per manager, how many subordinate ports had a transaction
  // outstanding to it when this one was accepted (this port included): alone, two, or three or
  // more competing for the manager's AW / AR arbiter. Folded as mgr * 3 + class with named bins.
  cp_mgr_cont : coverpoint (mgr * 3 + (mgr_req >= 3 ? 2 : mgr_req >= 2 ? 1 : 0)) iff (mgr >= 0) {
    bins m0_alone = {0}; bins m0_two = {1}; bins m0_three_plus = {2};
    bins m1_alone = {3}; bins m1_two = {4}; bins m1_three_plus = {5};
    bins m2_alone = {6}; bins m2_two = {7}; bins m2_three_plus = {8}; }
endgroup

// COV-ERR: response classes as observed at the subordinate port (MAS §6, §8.4, §12.3; AXI A3.4.4,
// A7.2). The class combines where the request went (mapped / unmapped) with the response the
// DUT actually returned. Target responses are passed through, so OKAY, EXOKAY, SLVERR and a
// target-generated DECERR are all legal for a mapped address. The one combination the spec
// rules out is an unmapped address answered with anything but DECERR (illegal bin).
// mixed = a read whose beats carried different responses (per-beat SLVERR).
covergroup nic_err_cg with function sample(bit unmapped, bit [1:0] resp, bit mixed, bit is_write, int beats, int port, int mgr);
  option.per_instance = 1;
  cp_class : coverpoint {unmapped, resp} {
    bins okay            = {3'b000};
    bins exokay          = {3'b001};
    bins target_slverr   = {3'b010};
    bins target_decerr   = {3'b011};
    bins unmapped_decerr = {3'b111};
    illegal_bins unmapped_not_decerr = {3'b100, 3'b101, 3'b110};
  }
  cp_mixed : coverpoint mixed iff (!is_write) { bins uniform = {0}; bins per_beat = {1}; }
  cp_dir   : coverpoint is_write { bins rd = {0}; bins wr = {1}; }
  cp_beats : coverpoint beats { bins single = {1}; bins multi = {[2:16]}; bins long_burst = {[17:256]}; }
  cp_port  : coverpoint port { `NIC_PORT_BINS }
  x_class_dir   : cross cp_class, cp_dir;            // every class on both B and R
  // single / multi / long bursts, both directions. EXOKAY needs an exclusive access, and an
  // exclusive burst is at most 16 beats and 128 bytes (AXI A7.2.4), so EXOKAY on a 17+ beat
  // burst cannot be produced by a legal manager: ignore_bins.
  x_class_beats : cross cp_class, cp_dir, cp_beats {
    ignore_bins excl_long = binsof(cp_class.exokay) && binsof(cp_beats.long_burst);
  }
  x_class_port  : cross cp_class, cp_port;           // every port sees each class
  // COV-ERR-MGR: response class per manager (each target answers OKAY, EXOKAY, SLVERR and DECERR
  // through the fabric) and the fabric's own DECERR for the unmapped region. Folded as
  // mgr*4 + resp for a mapped address (named bins: an array bin in a cross collapses in Verilator);
  // an unmapped address can only be DECERR (12 = unmapped_decerr; the others are illegal in cp_class).
  cp_class_mgr : coverpoint (unmapped ? 12 : mgr * 4 + int'(resp)) {
    bins m0_okay = {0}; bins m0_exokay = {1}; bins m0_slverr = {2}; bins m0_decerr = {3};
    bins m1_okay = {4}; bins m1_exokay = {5}; bins m1_slverr = {6}; bins m1_decerr = {7};
    bins m2_okay = {8}; bins m2_exokay = {9}; bins m2_slverr = {10}; bins m2_decerr = {11};
    bins unmapped_decerr = {12}; }
endgroup

// COV-TIME: temporal behaviour of each transaction at its subordinate port.
//   latency   : cycles from the request handshake to the B / last R beat
//   req_stall : cycles AxVALID waited for AxREADY
//   beat_gap  : largest gap between consecutive W (writes) or R (reads) beats
//   ooo       : completed ahead of an older outstanding transaction of the same direction
//   w_order   : writes only: first W beat after (0), with (1) or before (2) the AW handshake
//   ilv       : reads only: R beats interleaved with another read (AXI A5.3)
//   resp_stall: cycles BVALID (largest over the R beats: RVALID) waited for the initiator's READY
//   issue_gap : cycles since the previous same-direction request handshake on the port (0: first)
covergroup nic_time_cg with function sample(bit is_write, int latency, int req_stall, int beat_gap, bit ooo, int w_order,
                                            int ilv, int beats, int resp_stall, bit [1:0] burst, int issue_gap);
  option.per_instance = 1;
  cp_dir     : coverpoint is_write { bins rd = {0}; bins wr = {1}; }
  cp_latency : coverpoint latency { bins fast = {[0:4]}; bins short_lat = {[5:16]}; bins mid_lat = {[17:64]};
                                    bins long_lat = {[65:512]}; bins very_long = {[513:$]}; }
  // Accepted at once, held off for a short arbitration / slice wait, or blocked behind a
  // long burst. (A 1-cycle hold-off is folded into 'few': the input register slice accepts at
  // once or waits a full arbitration round, so exactly one cycle was never observed.)
  cp_stall   : coverpoint req_stall { bins none = {0}; bins few = {[1:7]}; bins many = {[8:$]}; }
  cp_gap     : coverpoint beat_gap iff (beats > 1) { bins back_to_back = {1}; bins short_gap = {[2:3]}; bins long_gap = {[4:$]}; }
  cp_ooo     : coverpoint ooo { bins in_order = {0}; bins out_of_order = {1}; }
  cp_w_order : coverpoint w_order iff (is_write) { bins w_after_aw = {0}; bins w_with_aw = {1}; bins w_before_aw = {2}; }
  cp_ilv     : coverpoint ilv iff (!is_write) { bins whole = {0}; bins interleaved = {[1:$]}; }
  x_dir_latency : cross cp_dir, cp_latency;
  x_dir_stall   : cross cp_dir, cp_stall;
  x_dir_ooo     : cross cp_dir, cp_ooo;
  x_dir_gap     : cross cp_dir, cp_gap;
  // Intent: burst length against timing (MAS §12.3 back-pressure and max-length bursts): single,
  // short and long bursts each accepted at once and held off; multi-beat bursts with back-to-back
  // and gapped beats.
  cp_len       : coverpoint beats { bins single = {1}; bins short_len = {[2:16]}; bins long_len = {[17:256]}; }
  cp_len_multi : coverpoint beats iff (beats > 1) { bins short_len = {[2:16]}; bins long_len = {[17:256]}; }
  x_len_stall  : cross cp_len, cp_stall;
  x_len_gap    : cross cp_len_multi, cp_gap;
  // Intent: the initiator stalling BREADY / RREADY (MAS §12.3): the response held at the port.
  cp_rsp_stall : coverpoint resp_stall { bins taken_at_once = {0}; bins short_hold = {[1:3]}; bins long_hold = {[4:$]}; }
  x_dir_rsp_stall : cross cp_dir, cp_rsp_stall;
  // Intent: every burst type accepted at once, after a short hold-off and after a long one.
  cp_btype      : coverpoint burst { bins fixed_b = {2'b00}; bins incr_b = {2'b01}; bins wrap_b = {2'b10}; }
  x_burst_stall : cross cp_btype, cp_stall;
  // Intent (MAS §12.3 throughput): how closely requests follow each other on a port, against the
  // burst length: a long burst issued right behind the previous request (pipelined), after a short
  // pause and after a long idle. issue_gap 0 is the first request since reset (no previous one).
  cp_issue_gap : coverpoint issue_gap iff (issue_gap > 0) { bins back_to_back = {1}; bins short_gap = {[2:8]}; bins long_gap = {[9:$]}; }
  x_gap_len    : cross cp_issue_gap, cp_len;
endgroup

// COV-MTIME (MAS §12.3): the manager side of each forwarded transaction, sampled at completion:
// how long the forwarded AxVALID waited for the target's AxREADY, and how long the target took
// from the forwarded request to its first B / R beat, per manager. Unmapped transactions never
// reach a manager and are not sampled.
covergroup nic_mgr_time_cg with function sample(int mgr, bit is_write, int tgt_stall, int tgt_lat);
  option.per_instance = 1;
  cp_mgr   : coverpoint mgr { bins m0 = {0}; bins m1 = {1}; bins m2 = {2}; }
  cp_dir   : coverpoint is_write { bins rd = {0}; bins wr = {1}; }
  cp_stall : coverpoint tgt_stall { bins ready_at_once = {0}; bins short_hold = {[1:3]}; bins long_hold = {[4:$]}; }
  cp_lat   : coverpoint tgt_lat { bins fast = {[0:2]}; bins mid_lat = {[3:16]}; bins slow = {[17:$]}; }
  x_mgr_stall : cross cp_mgr, cp_stall;
  x_mgr_lat   : cross cp_mgr, cp_lat;
  x_dir_stall : cross cp_dir, cp_stall;
endgroup

// COV-WSTRB: WSTRB of every W beat on every subordinate port, per 4-lane chunk of the beat's
// valid lanes (AXI A3.4.3; MAS §9 up-sizer lane steering on ports 2/3/4, pass-through on 0/1/5).
// Each chunk is full (all its valid lanes strobed), partial or none; the beat's worst chunk:
//   0 every chunk full, 1 full and empty chunks only (holes), 2 a partial chunk, 3 no lane strobed
covergroup nic_wstrb_cg with function sample(int port, int worst, bit has_full, bit has_partial, bit has_none);
  option.per_instance = 1;
  cp_port  : coverpoint port { `NIC_PORT_BINS }
  cp_worst : coverpoint worst { bins all_full = {0}; bins with_holes = {1}; bins partial_chunk = {2}; bins all_none = {3}; }
  cp_full    : coverpoint has_full;
  cp_partial : coverpoint has_partial;
  x_port_worst : cross cp_port, cp_worst;        // every strobe class on every port, incl. the direct 512-bit ports
  x_full_partial : cross cp_full, cp_partial;    // partial chunks with and without full chunks in the same beat
endgroup

// COV-UPSIZE: what the up-sizer did with each forwarded burst on ports 2/3/4 (MAS §9, AMB-01):
// passed through with the narrow AxSIZE, or merged into wider beats (modifiable INCR at the port
// width), seen by comparing the manager-side AW with the request. Both directions.
covergroup nic_upsize_cg with function sample(int port, bit merged, bit is_write);
  option.per_instance = 1;
  cp_port  : coverpoint port { bins p2 = {2}; bins p3 = {3}; bins p4 = {4}; }
  cp_merge : coverpoint merged { bins passed_through = {0}; bins merged = {1}; }
  cp_dir   : coverpoint is_write { bins rd = {0}; bins wr = {1}; }
  x_port_merge : cross cp_port, cp_merge;
  x_merge_dir  : cross cp_merge, cp_dir;
endgroup

// COV-MGRW: manager-side write data order (AXI A3.3.1, AMB-07): the first forwarded W beat
// reached each manager port after (or with) the forwarded AW, or before it.
covergroup nic_mgr_w_cg with function sample(int mgr, bit w_first);
  option.per_instance = 1;
  cp_mgr   : coverpoint mgr { bins m0 = {0}; bins m1 = {1}; bins m2 = {2}; }
  cp_order : coverpoint w_first { bins aw_first = {0}; bins w_first = {1}; }
  x_mgr_order : cross cp_mgr, cp_order;
endgroup

// COV-OUT: outstanding depth and read/write concurrency per port (MAS §8.3, §12.2 "max
// outstanding per port", §12.3 "read/write interleaving with reordered completion").
//   depth  : same-direction transactions outstanding on the port when this one was accepted
//   Direct 512-bit ports 0/1/5: buckets up to the effective limit S_THREADS x M_ISSUE = 8
//   (AMB-13; the S_ACCEPT = 16 counter limit is not reachable). Width-adapted ports 2/3/4: one
//   write and one read (MAS §8.3: AW held until BRESP, AR held until RLAST) - only depth 0 is
//   legal; any depth >= 1 is an illegal bin (A_ONE_WR_OUT / A_ONE_RD_OUT also fire; BUG-011).
//   Encoding of the depth points: reads 0.., writes 100.. (one point per port class).
//   opp_out: opposite-direction transactions outstanding at acceptance; xdir_pass: completed
//   while an older opposite-direction transaction of the port was still outstanding.
covergroup nic_out_cg with function sample(int port, bit is_write, int depth, int opp_out, bit xdir_pass);
  option.per_instance = 1;
  cp_depth_direct : coverpoint (is_write ? 100 : 0) + depth iff (port inside {0, 1, 5}) {
    bins rd_none = {0}; bins rd_one = {1}; bins rd_few = {[2:3]}; bins rd_several = {[4:7]}; bins rd_eff_limit = {[8:16]};
    bins wr_none = {100}; bins wr_one = {101}; bins wr_few = {[102:103]}; bins wr_several = {[104:107]}; bins wr_eff_limit = {[108:116]};
    illegal_bins over_accept = {[17:99], [117:$]};          // more than S_ACCEPT = 16 in flight
  }
  cp_depth_adapted : coverpoint (is_write ? 100 : 0) + depth iff (port inside {2, 3, 4}) {
    bins rd_none = {0}; bins wr_none = {100};
    // Any earlier same-direction transaction still open at acceptance breaks "one outstanding
    // write / read" (MAS §8.3: AW held until BRESP, AR held until RLAST; BUG-011). The limit being
    // applied is covered by the SVA covers C_ONE_*_HELD and C_ONE_WR_BPEND / C_ONE_RD_RPEND.
    illegal_bins over_limit = {[1:99], [101:$]};
  }
  cp_dir  : coverpoint is_write { bins rd = {0}; bins wr = {1}; }
  cp_opp  : coverpoint opp_out { bins none = {0}; bins some = {[1:3]}; bins many = {[4:$]}; }
  cp_xdir : coverpoint xdir_pass { bins in_order = {0}; bins passed_older_other_dir = {1}; }
  x_dir_opp  : cross cp_dir, cp_opp;                         // reads issued under writes and vice versa
  x_dir_xdir : cross cp_dir, cp_xdir;                        // a read overtaking a write and a write overtaking a read
endgroup

// COV-RST: what was in flight when reset hit (MAS §5.4), sampled at each reset edge that
// interrupts traffic or follows it. Counts are over all six subordinate ports.
// Intent per point: cp_wr / cp_rd how much was in flight (MAS §12.3 "reset mid-transaction"),
// cp_wmid / cp_rmid whether reset cut a W or an R burst between beats, cp_err whether an error
// response was owed; x_wmid_err / x_rmid_err a cut burst together with a pending error response.
// cp_cls / x_cls_wr / x_cls_rd: which port classes had traffic in flight (direct 512-bit ports
// 0/1/5 vs width-adapted ports 2/3/4, MAS §9: the adapters hold their own FSM state across reset);
// x_wmid_rmid: a W burst and an R burst cut by the same reset.
covergroup nic_reset_cg with function sample(int wr_out, int rd_out, bit w_mid_burst, bit r_mid_burst, bit err_in_flight,
                                             int port_cls);
  option.per_instance = 1;
  cp_wr   : coverpoint wr_out { bins none = {0}; bins few = {[1:3]}; bins many = {[4:$]}; }
  cp_rd   : coverpoint rd_out { bins none = {0}; bins few = {[1:3]}; bins many = {[4:$]}; }
  cp_wmid : coverpoint w_mid_burst { bins between_bursts = {0}; bins mid_w_burst = {1}; }
  cp_rmid : coverpoint r_mid_burst { bins between_bursts = {0}; bins mid_r_burst = {1}; }
  cp_err  : coverpoint err_in_flight { bins no_err = {0}; bins err_pending = {1}; }
  x_wr_rd    : cross cp_wr, cp_rd;
  x_wmid_err : cross cp_wmid, cp_err;
  x_rmid_err : cross cp_rmid, cp_err;
  cp_cls  : coverpoint port_cls { bins idle = {0}; bins direct_only = {1}; bins adapted_only = {2}; bins both = {3}; }
  x_wmid_rmid : cross cp_wmid, cp_rmid;
endgroup


// COV-EXCL (AXI A7.2.4, MAS §8): shape of every exclusive request at a subordinate port. An
// exclusive must be at most 16 beats, at most 128 bytes in total (a power of two) and aligned to
// its total size; the initiators only issue legal ones (nic_txn::excl_ok), so an illegal shape is
// a stimulus bug and the illegal bins end the run. Sampled only for AxLOCK requests (iff lock).
covergroup nic_excl_cg with function sample(bit lock, bit is_write, int beats, int bytes, bit aligned, bit pow2);
  option.per_instance = 1;
  cp_dir   : coverpoint is_write iff (lock) { bins rd = {0}; bins wr = {1}; }
  cp_beats : coverpoint beats iff (lock) { bins single = {1}; bins multi = {[2:16]}; illegal_bins over_16_beats = {[17:$]}; }
  cp_bytes : coverpoint bytes iff (lock) { bins upto_8 = {[1:8]}; bins upto_128 = {[9:128]}; illegal_bins over_128_bytes = {[129:$]}; }
  cp_align : coverpoint aligned iff (lock) { bins aligned_to_total = {1}; illegal_bins misaligned = {0}; }
  cp_pow2  : coverpoint pow2 iff (lock) { bins power_of_two = {1}; illegal_bins not_power_of_two = {0}; }
  x_dir_beats : cross cp_dir, cp_beats;           // single- and multi-beat exclusives in both directions
endgroup

// COV-WSTRB-CHUNK (AXI A3.4.3, MAS §9): WSTRB per 4-lane chunk, by the chunk's position on the
// port's data bus (chunk 0 = lanes 0..3 ... chunk 15 = lanes 60..63), one sample per chunk that
// holds at least one valid lane of the beat. nic_wstrb_cg keeps the beat's worst chunk; this
// group shows that every lane group was seen full, partial and empty, so a lane-steering fault
// confined to one chunk position cannot hide behind a beat classified by another chunk.
covergroup nic_wstrb_chunk_cg with function sample(int port, int chunk, int cls);
  option.per_instance = 1;
  cp_port  : coverpoint port { `NIC_PORT_BINS }
  cp_chunk : coverpoint chunk { bins c0 = {0}; bins c1 = {1}; bins c2 = {2}; bins c3 = {3}; bins c4 = {4}; bins c5 = {5};
                                bins c6 = {6}; bins c7 = {7}; bins c8 = {8}; bins c9 = {9}; bins c10 = {10}; bins c11 = {11};
                                bins c12 = {12}; bins c13 = {13}; bins c14 = {14}; bins c15 = {15}; }
  cp_cls   : coverpoint cls { bins full = {0}; bins partial = {1}; bins none = {2}; }
  x_chunk_cls : cross cp_chunk, cp_cls;   // every chunk position full, partial and empty (64-byte ports reach c4..c15)
  x_port_cls  : cross cp_port, cp_cls;    // every class on every port
endgroup

// One canonical "FCOV <group> samples=<n> pct=<p>" line (all four components).
function automatic void nic_cov_line(string name, int unsigned n, real pct);
  `uvm_info("COV", $sformatf("FCOV %-9s samples=%0d pct=%0.1f", name, n, pct), UVM_NONE)
endfunction

// Shared helpers (package scope, used by nic_wdata_cov).
// Per-4-lane-chunk class of one W beat over its valid lanes [lo, lo + cnt) (see nic_wstrb_cg).
function automatic void nic_chunk_class(bit [63:0] s, int lo, int cnt, output int worst, output bit has_full, output bit has_partial, output bit has_none);
  int nlanes = 0, nset = 0;
  has_full = 0; has_partial = 0; has_none = 0;
  for (int c = lo / 4; c <= (lo + cnt - 1) / 4; c++) begin
    nlanes = 0; nset = 0;
    for (int k = c * 4; k < c * 4 + 4; k++) if (k >= lo && k < lo + cnt) begin nlanes++; if (s[k]) nset++; end
    if (nset == nlanes) has_full = 1; else if (nset == 0) has_none = 1; else has_partial = 1;
  end
  worst = has_partial ? 2 : (has_full && has_none) ? 1 : has_full ? 0 : 3;
endfunction

// WSTRB shape over the port's lanes (see nic_strb_cg).
function automatic int nic_strb_shape(bit [63:0] s, int nb);
  int lo = -1, hi = -1, n = 0;
  for (int k = 0; k < nb; k++) if (s[k]) begin if (lo < 0) lo = k; hi = k; n++; end
  if (n == nb) return 0;
  if (n == 0)  return 1;
  if (n == 1)  return 2;
  if (hi - lo + 1 != n) return 6;
  if (lo == 0) return 3;
  if (hi == nb - 1) return 4;
  return 5;
endfunction

// ------------------------------------------------------------------------------------------
// nic_req_cov: request shape at every subordinate-port request handshake (monitor AW / AR events).
// ------------------------------------------------------------------------------------------
class nic_req_cov extends uvm_subscriber #(nic_beat_evt);
  `uvm_component_utils(nic_req_cov)
  nic_route_cg route_cg;
  nic_burst_cg burst_cg;
  nic_width_cg width_cg;
  nic_attr_cg  attr_cg;
  nic_excl_cg  excl_cg;
  int          prev_burst [2][int];   // [is_write][port]: burst type of the previous request
  int unsigned n_route, n_burst, n_width, n_attr, n_excl;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    route_cg = new(); burst_cg = new(); width_cg = new(); attr_cg = new(); excl_cg = new();
  endfunction

  function void write(nic_beat_evt e);
    bit is_write;
    int mgr, size_rel, pos = 0;
    longint unsigned bytes;
    bit [39:0] last_byte, al_start;
    bit lo, hi, partial, x4k, wunal;
    if (e.kind == EV_RST) begin prev_burst[0].delete(); prev_burst[1].delete(); return; end   // a reset starts a new burst sequence
    if (e.mgr_side || !(e.kind inside {EV_AW, EV_AR})) return;
    is_write  = (e.kind == EV_AW);
    mgr       = route(e.addr);
    bytes     = (longint'(e.len) + 1) << e.size;
    last_byte = e.addr + bytes - 1;
    size_rel  = $clog2(S_BYTES[e.port]) - e.size;
    lo = (mgr >= 0) ? (e.addr == M_BASE[mgr]) : (e.addr == 40'hC0_0000_0000);
    hi = (mgr >= 0) ? (last_byte == M_BASE[mgr] + WIN_SIZE - 1) : (last_byte == 40'hFF_FFFF_FFFF);
    partial  = (e.addr % (1 << e.size)) != 0 || e.burst == B_FIXED;
    al_start = e.addr & ~((40'd1 << e.size) - 1);           // INCR beats are size-aligned after the first
    x4k   = (e.burst == B_INCR) && (al_start >> 12) != ((al_start + bytes - 1) >> 12);
    wunal = (e.burst == B_WRAP) && (e.addr % (1 << e.size)) != 0;
    if (e.burst == B_INCR) begin
      bit s4 = (e.addr[11:0] == 0), e4 = (last_byte[11:0] == 12'hFFF);
      pos = (s4 && e4) ? 3 : s4 ? 1 : e4 ? 2 : 0;
    end
    route_cg.sample(e.port, mgr, is_write, lo, hi); n_route++;
    begin
      int pb = prev_burst[is_write].exists(e.port) ? prev_burst[is_write][e.port] : -1;
      burst_cg.sample(e.port, e.burst, e.len + 1, size_rel, e.cache[1], pos, x4k, wunal, pb); n_burst++;
      prev_burst[is_write][e.port] = int'(e.burst);
    end
    if (S_BYTES[e.port] != M_BYTES) begin
      width_cg.sample(e.port, (e.addr % S_BYTES[e.port]) != 0, partial, e.cache[1], size_rel, e.burst); n_width++;
    end
    attr_cg.sample(e.port, is_write, e.lock, e.prot, e.qos, e.cache); n_attr++;
    if (e.lock) begin
      excl_cg.sample(1'b1, is_write, e.len + 1, int'(bytes), (e.addr % bytes) == 0, (bytes & (bytes - 1)) == 0); n_excl++;
    end
  endfunction

  function void report_phase(uvm_phase phase);
    nic_cov_line("route", n_route, route_cg.get_inst_coverage());
    nic_cov_line("burst", n_burst, burst_cg.get_inst_coverage());
    nic_cov_line("width", n_width, width_cg.get_inst_coverage());
    nic_cov_line("attr",  n_attr,  attr_cg.get_inst_coverage());
    nic_cov_line("excl",  n_excl,  excl_cg.get_inst_coverage());
  endfunction
endclass

// ------------------------------------------------------------------------------------------
// nic_wdata_cov: write strobes of every W beat of every completed, checked write.
// ------------------------------------------------------------------------------------------
class nic_wdata_cov extends uvm_subscriber #(nic_txn);
  `uvm_component_utils(nic_wdata_cov)
  nic_wstrb_cg       wstrb_cg;
  nic_wstrb_chunk_cg chunk_cg;
  nic_strb_cg        strb_cg;
  int unsigned n_wstrb, n_chunk, n_strb;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    wstrb_cg = new(); chunk_cg = new(); strb_cg = new();
  endfunction

  function void write(nic_txn t);
    if (!t.is_write) return;
    foreach (t.obs_strb[i]) begin
      bit [39:0] first; int cnt, worst, lo; bit hf, hp, hn;
      beat_bytes(t.addr, t.len, t.size, t.burst, i, first, cnt);
      lo = int'(first % S_BYTES[t.port]);
      nic_chunk_class(t.obs_strb[i], lo, cnt, worst, hf, hp, hn);
      wstrb_cg.sample(t.port, worst, hf, hp, hn); n_wstrb++;
      // per chunk position: 0 full, 1 partial, 2 none, over the chunk's valid lanes
      for (int c = lo / 4; c <= (lo + cnt - 1) / 4; c++) begin
        int nl = 0, ns = 0;
        for (int k = c * 4; k < c * 4 + 4; k++) if (k >= lo && k < lo + cnt) begin nl++; if (t.obs_strb[i][k]) ns++; end
        chunk_cg.sample(t.port, c, (ns == nl) ? 0 : (ns == 0) ? 2 : 1); n_chunk++;
      end
      if (S_BYTES[t.port] != M_BYTES) begin
        strb_cg.sample(t.port, nic_strb_shape(t.obs_strb[i], S_BYTES[t.port]), i == t.obs_strb.size() - 1); n_strb++;
      end
    end
  endfunction

  function void report_phase(uvm_phase phase);
    nic_cov_line("wstrb", n_wstrb, wstrb_cg.get_inst_coverage());
    nic_cov_line("chunk", n_chunk, chunk_cg.get_inst_coverage());
    nic_cov_line("strb",  n_strb,  strb_cg.get_inst_coverage());
  endfunction
endclass

// ------------------------------------------------------------------------------------------
// nic_rst_cov: what was in flight at every reset edge (scoreboard rst_ap snapshots).
// ------------------------------------------------------------------------------------------
class nic_rst_cov extends uvm_subscriber #(nic_rst_info);
  `uvm_component_utils(nic_rst_cov)
  nic_reset_cg rst_cg;
  int unsigned n_rst;
  function new(string name, uvm_component parent); super.new(name, parent); rst_cg = new(); endfunction
  function void write(nic_rst_info r);
    rst_cg.sample(r.wr_out, r.rd_out, r.w_mid, r.r_mid, r.err_pend, r.port_cls); n_rst++;
  endfunction
  function void report_phase(uvm_phase phase);
    nic_cov_line("reset", n_rst, rst_cg.get_inst_coverage());
  endfunction
endclass

// ------------------------------------------------------------------------------------------
// nic_coverage: completion-time behaviour of every completed, checked transaction, and the
// per-test coverage goals over every group of the four components.
// ------------------------------------------------------------------------------------------
class nic_coverage extends uvm_subscriber #(nic_txn);
  `uvm_component_utils(nic_coverage)
  nic_scoreboard sb;
  nic_env_cfg    cfg;
  nic_req_cov    req_cov;     // set by nic_env: the goal check reads every group
  nic_wdata_cov  wdata_cov;
  nic_rst_cov    rst_cov;
  nic_resp_cg   resp_cg;
  nic_err_cg    err_cg;
  nic_time_cg   time_cg;
  nic_upsize_cg upsize_cg;
  nic_mgr_w_cg  mgrw_cg;
  nic_out_cg    out_cg;
  nic_mgr_time_cg mtime_cg;
  int unsigned n_resp, n_err, n_time, n_upsize, n_mgrw, n_out, n_mtime;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    resp_cg = new(); err_cg = new(); time_cg = new();
    upsize_cg = new(); mgrw_cg = new(); out_cg = new(); mtime_cg = new();
  endfunction

  function void write(nic_txn t);
    if (S_BYTES[t.port] != M_BYTES && t.mgr >= 0 && t.fwd_seen) begin
      upsize_cg.sample(t.port, t.fwd_len != t.len || t.fwd_size != t.size, t.is_write); n_upsize++;
    end
    if (t.is_write && t.mgr >= 0 && t.fwd_seen) begin mgrw_cg.sample(t.mgr, t.mgr_w_early); n_mgrw++; end
    out_cg.sample(t.port, t.is_write, t.depth, t.opp_out, t.xdir_pass); n_out++;
    resp_cg.sample(t.port, t.is_write, t.obs_resp, t.n_same_out, t.n_diff_out, t.n_active, t.mgr, t.n_xport_same,
                   int'(t.id), t.lock, t.n_mgr_req); n_resp++;
    err_cg.sample(t.mgr < 0, t.obs_resp, t.mixed_resp, t.is_write, t.len + 1, t.port, t.mgr); n_err++;
    time_cg.sample(t.is_write, t.done_cycle - t.accept_cycle, t.req_stall, t.max_beat_gap, t.ooo, t.w_order,
                   t.ilv_depth, t.len + 1, t.resp_stall, 2'(t.burst), t.issue_gap); n_time++;
    if (t.mgr >= 0 && t.fwd_seen && t.tgt_rsp_cycle != 0) begin
      mtime_cg.sample(t.mgr, t.is_write, t.mgr_req_stall, t.tgt_rsp_cycle - t.fwd_cycle); n_mtime++;
    end
  endfunction

  function real pct_of(string g);
    case (g)
      "route": return req_cov.route_cg.get_inst_coverage();   "burst": return req_cov.burst_cg.get_inst_coverage();
      "width": return req_cov.width_cg.get_inst_coverage();   "attr":  return req_cov.attr_cg.get_inst_coverage();
      "excl":  return req_cov.excl_cg.get_inst_coverage();
      "wstrb": return wdata_cov.wstrb_cg.get_inst_coverage(); "chunk": return wdata_cov.chunk_cg.get_inst_coverage();
      "strb":  return wdata_cov.strb_cg.get_inst_coverage();
      "reset": return rst_cov.rst_cg.get_inst_coverage();
      "resp":  return resp_cg.get_inst_coverage();   "err":   return err_cg.get_inst_coverage();
      "time":  return time_cg.get_inst_coverage();   "upsize": return upsize_cg.get_inst_coverage();
      "mgrw":  return mgrw_cg.get_inst_coverage();   "out":   return out_cg.get_inst_coverage();
      "mtime": return mtime_cg.get_inst_coverage();
      default: begin `uvm_error("CHK-COV-GOAL", $sformatf("unknown covergroup '%s'", g)) return 0; end
    endcase
  endfunction

  // Each directed test names the groups it targets and the closure it must reach.
  function void check_phase(uvm_phase phase);
    foreach (cfg.cov_goal[g]) begin
      real p = pct_of(g);
      if (p < cfg.cov_goal[g])
        `uvm_error("CHK-COV-GOAL", $sformatf("covergroup %s reached %0.1f%%, test goal %0.1f%%", g, p, cfg.cov_goal[g]))
    end
  endfunction

  function void report_phase(uvm_phase phase);
    nic_cov_line("resp",  n_resp,  resp_cg.get_inst_coverage());
    nic_cov_line("err",   n_err,   err_cg.get_inst_coverage());
    nic_cov_line("time",  n_time,  time_cg.get_inst_coverage());
    nic_cov_line("upsize", n_upsize, upsize_cg.get_inst_coverage());
    nic_cov_line("mgrw",  n_mgrw,  mgrw_cg.get_inst_coverage());
    nic_cov_line("out",   n_out,   out_cg.get_inst_coverage());
    nic_cov_line("mtime", n_mtime, mtime_cg.get_inst_coverage());
  endfunction
endclass
