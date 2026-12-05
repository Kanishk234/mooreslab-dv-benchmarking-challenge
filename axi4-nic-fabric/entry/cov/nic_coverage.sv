// nic_coverage.sv - functional coverage on completed, checked transactions (MAS §12.2).
// Package-scope covergroups with sample() arguments.

// COV-ROUTE: every subordinate port to every manager and to the unmapped region, both
// directions, including the first and last address of each window.
covergroup nic_route_cg with function sample(int port, int mgr, bit is_write, bit edge_lo, bit edge_hi);
  option.per_instance = 1;
  cp_port : coverpoint port { bins s[] = {[0:5]}; }
  cp_mgr  : coverpoint mgr  { bins m0 = {0}; bins m1 = {1}; bins m2 = {2}; bins unmapped = {-1}; }
  cp_dir  : coverpoint is_write { bins rd = {0}; bins wr = {1}; }
  cp_edge : coverpoint {edge_hi, edge_lo} { bins interior = {2'b00}; bins window_min = {2'b01}; bins window_max = {2'b10}; }
  x_route     : cross cp_port, cp_mgr;
  x_route_dir : cross cp_port, cp_mgr, cp_dir;
  x_mgr_edge  : cross cp_mgr, cp_edge;
endgroup

// COV-BURST: legal burst types, lengths and sizes per port (MAS §12.2 "Bursts").
covergroup nic_burst_cg with function sample(int port, bit [1:0] burst, int beats, int size_rel, bit modifiable);
  option.per_instance = 1;
  cp_port  : coverpoint port { bins s[] = {[0:5]}; }
  cp_burst : coverpoint burst { bins fixed = {0}; bins incr = {1}; bins wrap = {2}; illegal_bins reserved = {3}; }
  cp_beats : coverpoint beats { bins one = {1}; bins two = {2}; bins four = {4}; bins eight = {8}; bins sixteen = {16};
                                bins mid = {[3:3], [5:7], [9:15]}; bins long_burst = {[17:255]}; bins max_len = {256}; }
  cp_size  : coverpoint size_rel { bins full = {0}; bins half = {1}; bins quarter = {2}; bins narrower = {[3:6]};
                                  illegal_bins wider_than_port = {[-7:-1]}; }   // AxSIZE above the port width (AXI A3.4.1)
  cp_mod   : coverpoint modifiable;
  x_burst_beats : cross cp_burst, cp_beats;
  x_port_burst  : cross cp_port, cp_burst;
  x_port_size   : cross cp_port, cp_size;
  x_port_mod    : cross cp_port, cp_mod;
endgroup

// COV-WIDTH: data-width conversion on the up-sized ports 2/3/4 (MAS §9, §12.2).
covergroup nic_width_cg with function sample(int port, bit unaligned, bit partial_strb, bit modifiable, int size_rel);
  option.per_instance = 1;
  cp_port : coverpoint port { bins p2 = {2}; bins p3 = {3}; bins p4 = {4}; }
  cp_unal : coverpoint unaligned;
  cp_part : coverpoint partial_strb;
  cp_mod  : coverpoint modifiable;
  cp_size : coverpoint size_rel { bins full = {0}; bins narrow = {[1:6]}; }
  x_port_unal : cross cp_port, cp_unal;
  x_port_part : cross cp_port, cp_part;
  x_mod_size  : cross cp_port, cp_mod, cp_size;
endgroup

// COV-RESP / COV-ID: response codes per port and direction; transactions issued while
// other transactions with the same or a different ID were outstanding.
covergroup nic_resp_cg with function sample(int port, bit is_write, bit [1:0] resp, int same_id_out, int other_id_out, int active_ports);
  option.per_instance = 1;
  cp_port : coverpoint port { bins s[] = {[0:5]}; }
  cp_dir  : coverpoint is_write;
  cp_resp : coverpoint resp { bins okay = {0}; bins slverr = {2}; bins decerr = {3}; illegal_bins exokay = {1}; }
  cp_same : coverpoint same_id_out  { bins none = {0}; bins one = {1}; bins several = {[2:$]}; }
  cp_diff : coverpoint other_id_out { bins none = {0}; bins some = {[1:3]}; bins many = {[4:$]}; }
  cp_act  : coverpoint active_ports { bins one = {1}; bins two_three = {[2:3]}; bins four_five = {[4:5]}; bins all = {6}; }
  x_port_resp : cross cp_port, cp_resp;
  x_dir_resp  : cross cp_dir, cp_resp;
  x_same_diff : cross cp_same, cp_diff;
endgroup

// COV-ERR: error classes as observed at the subordinate port (MAS §6, §8.4, §12.3).
// The class is built from where the request went (mapped / unmapped) and the response
// the DUT actually returned. Combinations the spec rules out are illegal bins:
// a mapped address answered DECERR, an unmapped address answered anything but DECERR,
// and EXOKAY (the targets never grant exclusive access, AMB-03).
covergroup nic_err_cg with function sample(bit unmapped, bit [1:0] resp, bit is_write, int beats, int port);
  option.per_instance = 1;
  cp_class : coverpoint {unmapped, resp} {
    bins okay           = {3'b000};
    bins target_slverr  = {3'b010};
    bins unmapped_decerr = {3'b111};
    illegal_bins mapped_decerr       = {3'b011};
    illegal_bins exokay              = {3'b001, 3'b101};
    illegal_bins unmapped_not_decerr = {3'b100, 3'b110};
  }
  cp_dir   : coverpoint is_write { bins rd = {0}; bins wr = {1}; }
  cp_beats : coverpoint beats { bins single = {1}; bins multi = {[2:16]}; bins long_burst = {[17:256]}; }
  cp_port  : coverpoint port { bins s[] = {[0:5]}; }
  x_class_dir   : cross cp_class, cp_dir;     // DECERR / SLVERR on both B and R
  x_class_beats : cross cp_class, cp_dir, cp_beats {
    ignore_bins wr_beats = binsof(cp_dir) intersect {1};   // R-channel beat count only matters for reads
  }
  x_class_port  : cross cp_class, cp_port;    // every port sees each error class
endgroup

class nic_coverage extends uvm_subscriber #(nic_txn);
  `uvm_component_utils(nic_coverage)
  nic_scoreboard sb;
  nic_route_cg route_cg;
  nic_burst_cg burst_cg;
  nic_width_cg width_cg;
  nic_resp_cg  resp_cg;
  nic_err_cg   err_cg;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    route_cg = new(); burst_cg = new(); width_cg = new(); resp_cg = new(); err_cg = new();
  endfunction

  function void write(nic_txn t);
    int same = 0, diff = 0, act = 0;
    bit [39:0] last_byte = t.addr + ((t.len + 1) << t.size) - 1;
    int size_rel = $clog2(S_BYTES[t.port]) - t.size;
    bit lo = (t.mgr >= 0) && (t.addr == M_BASE[t.mgr]);
    bit hi = (t.mgr >= 0) && (last_byte == M_BASE[t.mgr] + WIN_SIZE - 1);
    bit partial = 0;
    for (int p = 0; p < S_COUNT; p++) begin
      if (p != t.port && sb.outstanding(p)) act++;   // other ports busy when this one completed
      if (p == t.port) begin
        foreach (sb.wr_out[p][i]) if (sb.wr_out[p][i].id == t.id) same++; else diff++;
        foreach (sb.rd_out[p][i]) if (sb.rd_out[p][i].id == t.id) same++; else diff++;
      end
    end
    partial = (t.addr % (1 << t.size)) != 0 || t.burst == B_FIXED;
    route_cg.sample(t.port, t.mgr, t.is_write, lo, hi);
    burst_cg.sample(t.port, t.burst, t.len + 1, size_rel, t.cache[1]);
    if (S_BYTES[t.port] != M_BYTES) width_cg.sample(t.port, (t.addr % S_BYTES[t.port]) != 0, partial, t.cache[1], size_rel);
    resp_cg.sample(t.port, t.is_write, t.obs_resp, same, diff, act + 1);
    err_cg.sample(t.mgr < 0, t.obs_resp, t.is_write, t.len + 1, t.port);
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("COV", $sformatf("route=%0.1f%% burst=%0.1f%% width=%0.1f%% resp=%0.1f%% err=%0.1f%% (informational)",
              route_cg.get_inst_coverage(), burst_cg.get_inst_coverage(), width_cg.get_inst_coverage(),
              resp_cg.get_inst_coverage(), err_cg.get_inst_coverage()), UVM_NONE)
  endfunction
endclass
