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
  int unsigned      aw_delay;     // idle cycles before AxVALID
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
  bit [63:0]        obs_strb[$];  // WSTRB of each W beat as accepted at the subordinate port (coverage)
  // timing and concurrency facts gathered by the scoreboard for coverage
  int unsigned      done_cycle;   // B, or the last R beat, at the subordinate port
  int unsigned      req_stall;    // cycles AxVALID waited for AxREADY at the subordinate port
  int unsigned      max_beat_gap; // largest gap (cycles) between consecutive W or R beats of this burst
  int unsigned      last_beat_cyc;
  int               w_order;      // 0: first W after AW, 1: same cycle, 2: before AW (subordinate port)
  int unsigned      ilv_depth;    // other read bursts whose R beats interleaved with this one
  int               last_r_owner; // scoreboard bookkeeping for ilv_depth
  bit               ooo;          // completed while an older transaction on the same port was outstanding
  int unsigned      n_same_out, n_diff_out, n_active;  // outstanding same-ID / other-ID on the port, busy ports

  `uvm_object_utils(nic_txn)
  function new(string name = "nic_txn"); super.new(name); endfunction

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
