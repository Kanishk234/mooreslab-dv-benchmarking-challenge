// nic_items.sv - transaction and observation types
//
//   nic_txn     : one AXI4 transaction issued by an initiator on a subordinate port
//                 (sequence -> initiator driver), also used by the scoreboard as the
//                 expected-transaction record
//   nic_beat_evt: one handshake on any of the nine ports (monitors -> scoreboard / coverage)

typedef enum bit [1:0] { B_FIXED = 2'b00, B_INCR = 2'b01, B_WRAP = 2'b10 } nic_burst_e;
typedef enum { EV_AW, EV_W, EV_B, EV_AR, EV_R, EV_RST } nic_ev_kind_e;

class nic_txn extends uvm_sequence_item;
  rand bit          is_write;
  rand bit [3:0]    id;
  rand bit [39:0]   addr;
  rand bit [7:0]    len;          // beats - 1
  rand bit [2:0]    size;         // log2(bytes per beat)
  rand nic_burst_e  burst;
  rand bit          lock;
  rand bit [3:0]    cache;
  rand bit [2:0]    prot;
  rand bit [3:0]    qos;
  bit [511:0]       wdata[];      // per beat, port-width lanes in the low bits
  bit [63:0]        wstrb[];
  int unsigned      aw_delay;     // idle cycles before AxVALID: AWVALID for a write, ARVALID for a read (one field serves both address channels)
  int unsigned      w_gap_max;    // random idle cycles between W beats (0..w_gap_max)
  bit               w_early;      // W beats may be presented before AWVALID (AXI A3.3.1, AMB-07)
  bit               aw_sent;      // driver: AWVALID has been raised for this write
  // scoreboard bookkeeping
  int               port;         // subordinate port 0..5
  int               mgr;          // target manager 0..2, -1 = unmapped (DECERR)
  int unsigned      accept_cycle;
  bit               fwd_seen;     // matching AW/AR seen at the manager port
  bit               responded;    // manager has started its response (or DECERR)
  int unsigned      rsp_seq;      // order in which target responses started (scoreboard counter); pairs same-ID responses
  int unsigned      beats_done;   // R beats returned at the subordinate port
  bit [1:0]         exp_resp;     // expected response: DECERR if unmapped, else the target's own response (pass-through)
  bit [1:0]         obs_resp;     // response seen at the subordinate port (B, or the first erroring R beat)
  bit               mixed_resp;   // read whose beats carried different responses (per-beat SLVERR)
  bit [1:0]         tgt_bresp;    // B response the target returned at the manager port
  bit [1:0]         tgt_rresp[$]; // R responses the target returned, one per manager-side beat
  int unsigned      mgr_rbeats;   // R beats of this read seen at the manager port
  bit [7:0]         fwd_len;      // AxLEN / AxSIZE / AxBURST as forwarded to the manager (merged bursts differ)
  bit [2:0]         fwd_size;
  bit [1:0]         fwd_burst;
  bit [7:0]         wb [bit [39:0]];  // bytes written by this write, collected from its W beats (last beat wins)
  bit [7:0]         wb_all [bit [39:0]][$];  // every value its W beats strobed per byte (FIXED bursts rewrite a byte; reset resync)
  bit [63:0]        obs_strb[$];  // WSTRB of each W beat as accepted at the subordinate port (coverage)
  // timing and concurrency facts gathered by the scoreboard for coverage
  int unsigned      done_cycle;   // B, or the last R beat, at the subordinate port
  int unsigned      req_stall;    // cycles AxVALID waited for AxREADY at the subordinate port
  int unsigned      issue_gap;    // cycles since the previous same-direction request on this port (0: first since reset)
  int unsigned      mgr_req_stall;   // cycles the forwarded AxVALID waited for the target's AxREADY (manager port)
  int unsigned      fwd_cycle;       // cycle of the forwarded AW/AR handshake at the manager port
  int unsigned      tgt_rsp_cycle;   // cycle of the target's first B / R beat at the manager port (0: none yet)
  int unsigned      max_beat_gap; // largest gap (cycles) between consecutive W or R beats of this burst
  int unsigned      last_beat_cyc;
  int               w_order;      // 0: first W after AW, 1: same cycle, 2: before AW (subordinate port)
  int unsigned      ilv_depth;    // other read bursts whose R beats interleaved with this one
  int               last_r_owner; // scoreboard bookkeeping for ilv_depth
  bit               ooo;          // completed while an older transaction on the same port was outstanding
  int unsigned      n_same_out, n_diff_out, n_active;  // outstanding same-ID / other-ID on the port, busy ports
  int unsigned      n_mgr_req;     // ports with a transaction outstanding to the same manager at acceptance (incl. this one)
  int unsigned      n_xport_same;  // outstanding on OTHER ports with the same 4-bit ID to the same manager (MAS §10)
  int unsigned      depth;        // same-direction transactions outstanding on the port when this one was accepted
  int unsigned      opp_out;      // opposite-direction transactions outstanding on the port at acceptance
  bit               xdir_pass;    // completed while an older opposite-direction transaction on the port was outstanding
  int unsigned      resp_stall;   // cycles BVALID (largest over the R beats: RVALID) waited for BREADY / RREADY
  bit [7:0]         mwb [bit [39:0]];  // bytes this write strobed at the manager port (forwarded W beats, last beat wins)
  int unsigned      mgr_wbeat;    // forwarded W beats seen so far at the manager port
  bit               mgr_w_early;  // the first forwarded W beat reached the manager port before the forwarded AW

  // ---- constrained-random generation (nic_base_vseq::rand_txn_c: randomize() with { ... }) ----
  // The sequence sets max_sz / adapted from the port, then constrains direction and the 4 KB page.
  int               max_sz  = 6;  // log2(port data bytes)
  bit               adapted = 0;  // width-adapted port 2/3/4 (MAS §9)
  rand bit          sz_full;      // beat size = port width (3:1 against a narrower beat)
  rand int unsigned len_cls;      // INCR length class: 0 short 1..4 beats, 1 medium 5..32, 2 max 256, 3 exactly 16
  constraint c_dir_mix    { burst dist {B_INCR := 6, B_WRAP := 2, B_FIXED := 1}; }                // INCR : WRAP : FIXED = 6:2:1
  constraint c_size       { size <= max_sz; sz_full dist {1'b1 := 3, 1'b0 := 1}; sz_full -> size == max_sz; }
  constraint c_len_cls    { len_cls dist {0 := 3, 1 := 3, 2 := 1, 3 := 1}; }                   // 3:3:1:1
  constraint c_incr_len   { burst == B_INCR -> ((len_cls == 0 && len <= 3) || (len_cls == 1 && len inside {[4:31]}) ||
                                                (len_cls == 2 && len == 255) || (len_cls == 3 && len == 15)); }
  constraint c_wrap_len   { burst == B_WRAP -> len inside {1, 3, 7, 15}; }                     // AXI A3.4.1
  constraint c_fixed_len  { burst == B_FIXED -> len <= 15; }                                    // AXI A3.4.1
  // Page-offset arithmetic in 16 bits (only addr[11:0] matters; 256 beats x 64 bytes = 16 KB fits),
  // which keeps the solver problem small.
  constraint c_wrap_align { burst == B_WRAP -> (16'(addr[5:0]) & ((16'd1 << size) - 16'd1)) == 16'd0; }   // AXI A3.4.1
  constraint c_4kb        { burst == B_INCR -> ((16'(addr[11:0]) & ~((16'd1 << size) - 16'd1)) + ((16'(len) + 16'd1) << size)) <= 16'd4096; }
  constraint c_lock       { lock dist {1'b0 := 15, 1'b1 := 1}; }                                // 1 in 16 exclusive
  constraint c_mod        { (adapted && burst != B_INCR) -> cache[1] == 1'b0; }                // MAS §9: WRAP/FIXED non-modifiable on 2/3/4
  constraint c_cache_rsvd { cache[1] == 1'b0 -> cache[3:2] == 2'b00; }                          // AXI A4.4: non-modifiable with allocate bits is reserved

  `uvm_object_utils(nic_txn)
  function new(string name = "nic_txn"); super.new(name); endfunction

  // AXI A7.2.4 exclusive shape: at most 16 beats, a power-of-two total of at most 128 bytes, and
  // the start address aligned to that total. Asserted on the forwarded request (A_EXCL_SHAPE_*).
  function bit excl_ok();
    int unsigned bytes = (int'(len) + 1) << size;
    return len < 16 && bytes <= 128 && (bytes & (bytes - 1)) == 0 && (addr % bytes) == 0;
  endfunction
  // An exclusive the constraints drew in an illegal shape is sent as a normal access instead
  // (the shape rule needs a variable modulus, kept out of the solver).
  function void post_randomize();
    if (lock && !excl_ok()) lock = 0;
    // An exclusive on an up-sized port is issued non-modifiable: a merge would change its burst
    // shape at the manager port, and A_EXCL_SHAPE_* checks the shape there.
    if (lock && adapted) cache = {2'b00, 1'b0, cache[0]};
  endfunction

  function string convert2string();
    return $sformatf("S%0d %s id=%0h addr=%010h len=%0d size=%0d %s cache=%0h -> %s", port, is_write ? "WR" : "RD",
                     id, addr, len, size, burst.name(), cache, (mgr < 0) ? "DECERR" : $sformatf("M%0d", mgr));
  endfunction
endclass

class nic_beat_evt extends uvm_object;
  nic_ev_kind_e kind;
  bit           mgr_side;       // 0: subordinate port, 1: manager port
  int           port;
  int unsigned  cycle;
  bit [17:0]    id;
  bit [39:0]    addr;
  bit [7:0]     len;
  bit [2:0]     size;
  bit [1:0]     burst;
  bit           lock;
  bit [3:0]     cache;
  bit [2:0]     prot;
  bit [3:0]     qos;
  bit [511:0]   data;
  bit [63:0]    strb;
  bit           last;
  bit [1:0]     resp;
  int unsigned  stall;          // cycles VALID was high without READY before this handshake
  `uvm_object_utils(nic_beat_evt)
  function new(string name = "nic_beat_evt"); super.new(name); endfunction
  function string convert2string();
    string w = mgr_side ? $sformatf("M%0d", port) : $sformatf("S%0d", port);
    case (kind)
      EV_AW, EV_AR: return $sformatf("%s %s @%0d id=%0h addr=%010h len=%0d size=%0d burst=%0d lock=%0b cache=%0h prot=%0h qos=%0h",
                                     w, kind.name(), cycle, id, addr, len, size, burst, lock, cache, prot, qos);
      EV_W:  return $sformatf("%s W @%0d strb=%016h last=%0b", w, cycle, strb, last);
      EV_B:  return $sformatf("%s B @%0d id=%0h resp=%0d", w, cycle, id, resp);
      EV_R:  return $sformatf("%s R @%0d id=%0h resp=%0d last=%0b", w, cycle, id, resp, last);
      default: return $sformatf("%s RST @%0d", w, cycle);
    endcase
  endfunction
endclass

// Snapshot of what was in flight at a reset edge (scoreboard -> coverage, nic_reset_cg).
class nic_rst_info extends uvm_object;
  `uvm_object_utils(nic_rst_info)
  int unsigned wr_out, rd_out;
  bit w_mid, r_mid, err_pend;
  int port_cls;
  function new(string name = "nic_rst_info"); super.new(name); endfunction
endclass
