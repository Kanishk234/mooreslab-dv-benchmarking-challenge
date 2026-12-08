// nic_coverage.sv - functional coverage on completed, checked transactions (MAS §12.2).
// Package-scope covergroups with sample() arguments. Every group is sampled by
// nic_coverage::write() when the scoreboard has finished checking a transaction (its B, or
// its last R beat, at the subordinate port), so each bin records a behaviour that was both
// exercised and checked. The reset group (nic_reset_cg, in nic_scoreboard.sv) is sampled at
// each reset edge. report_phase prints one "FCOV <group> samples=<n> pct=<p>" line per group.
// Coverage IDs (COV-*) are the ones used in testplan.md.

// COV-ROUTE: every subordinate port to every manager and to the unmapped region, both
// directions, including the first and last byte of each manager window and of the unmapped
// region (MAS §6).
covergroup nic_route_cg with function sample(int port, int mgr, bit is_write, bit edge_lo, bit edge_hi);
  option.per_instance = 1;
  cp_port : coverpoint port { bins s[] = {[0:5]}; }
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
//   WRAP / FIXED lengths the spec forbids are illegal bins (they would be fabric or stimulus bugs).
covergroup nic_burst_cg with function sample(int port, bit [1:0] burst, int beats, int size_rel, bit modifiable, int pos_4kb);
  option.per_instance = 1;
  cp_port  : coverpoint port { bins s[] = {[0:5]}; }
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
  cp_incr_beats : coverpoint beats iff (burst == 2'b01) { bins one = {1}; bins two = {2}; bins short_incr = {[3:16]};
                                                          bins long_incr = {[17:255]}; bins max_len = {256}; }
  x_port_burst  : cross cp_port, cp_burst;
  x_port_size   : cross cp_port, cp_size;
  x_port_mod    : cross cp_port, cp_mod;
  x_port_4kb    : cross cp_port, cp_4kb;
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
  cp_port  : coverpoint port { bins s[] = {[0:5]}; }
  cp_dir   : coverpoint is_write { bins rd = {0}; bins wr = {1}; }
  cp_lock  : coverpoint lock { bins normal = {0}; bins exclusive = {1}; }
  cp_prot  : coverpoint prot { bins p[] = {[0:7]}; }
  cp_qos   : coverpoint qos { bins zero = {0}; bins low = {[1:7]}; bins high = {[8:14]}; bins max_qos = {15}; }
  cp_cache : coverpoint cache { bins device = {[0:1]}; bins normal_nc = {[2:3]}; bins cacheable = {[4:15]}; }
  x_lock_dir  : cross cp_lock, cp_dir;
  x_port_lock : cross cp_port, cp_lock;
  x_prot_dir  : cross cp_prot, cp_dir;
endgroup

// COV-RESP / COV-ID: response codes per port and direction; transactions issued while other
// transactions with the same or a different ID were outstanding on the port, and while other
// ports were busy (counts taken when the subordinate port accepted the request).
covergroup nic_resp_cg with function sample(int port, bit is_write, bit [1:0] resp, int same_id_out, int other_id_out, int active_ports);
  option.per_instance = 1;
  cp_port : coverpoint port { bins s[] = {[0:5]}; }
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
endgroup

// COV-ERR: response classes as observed at the subordinate port (MAS §6, §8.4, §12.3; AXI A3.4.4,
// A7.2). The class combines where the request went (mapped / unmapped) with the response the
// DUT actually returned. Target responses are passed through, so OKAY, EXOKAY, SLVERR and a
// target-generated DECERR are all legal for a mapped address. The one combination the spec
// rules out is an unmapped address answered with anything but DECERR (illegal bin).
// mixed = a read whose beats carried different responses (per-beat SLVERR).
covergroup nic_err_cg with function sample(bit unmapped, bit [1:0] resp, bit mixed, bit is_write, int beats, int port);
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
  cp_port  : coverpoint port { bins s[] = {[0:5]}; }
  x_class_dir   : cross cp_class, cp_dir;            // every class on both B and R
  // single / multi / long bursts, both directions. EXOKAY needs an exclusive access, and an
  // exclusive burst is at most 16 beats and 128 bytes (AXI A7.2.4), so EXOKAY on a 17+ beat
  // burst cannot be produced by a legal manager: ignore_bins.
  x_class_beats : cross cp_class, cp_dir, cp_beats {
    ignore_bins excl_long = binsof(cp_class.exokay) && binsof(cp_beats.long_burst);
  }
  x_class_port  : cross cp_class, cp_port;           // every port sees each class
endgroup

// COV-TIME: temporal behaviour of each transaction at its subordinate port.
//   latency   : cycles from the request handshake to the B / last R beat
//   req_stall : cycles AxVALID waited for AxREADY
//   beat_gap  : largest gap between consecutive W (writes) or R (reads) beats
//   ooo       : completed ahead of an older outstanding transaction of the same direction
//   w_order   : writes only: first W beat after (0), with (1) or before (2) the AW handshake
//   ilv       : reads only: R beats interleaved with another read (AXI A5.3)
covergroup nic_time_cg with function sample(bit is_write, int latency, int req_stall, int beat_gap, bit ooo, int w_order,
                                            int ilv, int beats);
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
endgroup

class nic_coverage extends uvm_subscriber #(nic_txn);
  `uvm_component_utils(nic_coverage)
  nic_scoreboard sb;
  nic_env_cfg    cfg;
  nic_route_cg route_cg;
  nic_burst_cg burst_cg;
  nic_width_cg width_cg;
  nic_strb_cg  strb_cg;
  nic_attr_cg  attr_cg;
  nic_resp_cg  resp_cg;
  nic_err_cg   err_cg;
  nic_time_cg  time_cg;
  int unsigned n_route, n_burst, n_width, n_strb, n_attr, n_resp, n_err, n_time;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    route_cg = new(); burst_cg = new(); width_cg = new(); strb_cg = new();
    attr_cg = new(); resp_cg = new(); err_cg = new(); time_cg = new();
  endfunction

  // WSTRB shape over the port's lanes (see nic_strb_cg).
  static function int strb_shape(bit [63:0] s, int nb);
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

  function void write(nic_txn t);
    longint unsigned bytes = (longint'(t.len) + 1) << t.size;
    bit [39:0] last_byte = t.addr + bytes - 1;
    int size_rel = $clog2(S_BYTES[t.port]) - t.size;
    bit lo = (t.mgr >= 0) ? (t.addr == M_BASE[t.mgr]) : (t.addr == 40'hC0_0000_0000);
    bit hi = (t.mgr >= 0) ? (last_byte == M_BASE[t.mgr] + WIN_SIZE - 1) : (last_byte == 40'hFF_FFFF_FFFF);
    bit partial = (t.addr % (1 << t.size)) != 0 || t.burst == B_FIXED;
    int pos = 0;
    if (t.burst == B_INCR) begin
      bit s4 = (t.addr[11:0] == 0), e4 = (last_byte[11:0] == 12'hFFF);
      pos = (s4 && e4) ? 3 : s4 ? 1 : e4 ? 2 : 0;
    end
    route_cg.sample(t.port, t.mgr, t.is_write, lo, hi); n_route++;
    burst_cg.sample(t.port, t.burst, t.len + 1, size_rel, t.cache[1], pos); n_burst++;
    if (S_BYTES[t.port] != M_BYTES) begin
      width_cg.sample(t.port, (t.addr % S_BYTES[t.port]) != 0, partial, t.cache[1], size_rel, t.burst); n_width++;
      if (t.is_write) foreach (t.obs_strb[i]) begin
        strb_cg.sample(t.port, strb_shape(t.obs_strb[i], S_BYTES[t.port]), i == t.obs_strb.size() - 1); n_strb++;
      end
    end
    attr_cg.sample(t.port, t.is_write, t.lock, t.prot, t.qos, t.cache); n_attr++;
    resp_cg.sample(t.port, t.is_write, t.obs_resp, t.n_same_out, t.n_diff_out, t.n_active); n_resp++;
    err_cg.sample(t.mgr < 0, t.obs_resp, t.mixed_resp, t.is_write, t.len + 1, t.port); n_err++;
    time_cg.sample(t.is_write, t.done_cycle - t.accept_cycle, t.req_stall, t.max_beat_gap, t.ooo, t.w_order,
                   t.ilv_depth, t.len + 1); n_time++;
  endfunction

  function void line(string name, int unsigned n, real pct);
    `uvm_info("COV", $sformatf("FCOV %-9s samples=%0d pct=%0.1f", name, n, pct), UVM_NONE)
  endfunction

  function real pct_of(string g);
    case (g)
      "route": return route_cg.get_inst_coverage();  "burst": return burst_cg.get_inst_coverage();
      "width": return width_cg.get_inst_coverage();  "strb":  return strb_cg.get_inst_coverage();
      "attr":  return attr_cg.get_inst_coverage();   "resp":  return resp_cg.get_inst_coverage();
      "err":   return err_cg.get_inst_coverage();    "time":  return time_cg.get_inst_coverage();
      "reset": return sb.rst_cg.get_inst_coverage();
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
    line("route", n_route, route_cg.get_inst_coverage());
    line("burst", n_burst, burst_cg.get_inst_coverage());
    line("width", n_width, width_cg.get_inst_coverage());
    line("strb",  n_strb,  strb_cg.get_inst_coverage());
    line("attr",  n_attr,  attr_cg.get_inst_coverage());
    line("resp",  n_resp,  resp_cg.get_inst_coverage());
    line("err",   n_err,   err_cg.get_inst_coverage());
    line("time",  n_time,  time_cg.get_inst_coverage());
    line("reset", sb.n_rst, sb.rst_cg.get_inst_coverage());
  endfunction
endclass
