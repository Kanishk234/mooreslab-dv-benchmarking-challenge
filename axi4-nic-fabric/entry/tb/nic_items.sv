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
  // scoreboard bookkeeping
  int               port;         // subordinate port 0..5
  int               mgr;          // target manager 0..2, -1 = unmapped (DECERR)
  int unsigned      accept_cycle;
  bit               fwd_seen;     // matching AW/AR seen at the manager port
  bit               responded;    // manager has started its response (or DECERR)
  int unsigned      beats_done;   // R beats returned at the subordinate port
  bit [1:0]         exp_resp;     // OKAY / SLVERR / DECERR
  bit [1:0]         obs_resp;     // response seen at the subordinate port (B, or the first mismatching R beat)
  bit [7:0]         wb [bit [39:0]];  // bytes written by this write, collected from its W beats (last beat wins)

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
