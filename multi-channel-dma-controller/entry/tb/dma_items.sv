// dma_items.sv - stimulus and observation types
//
//   dma_host_item : one host-side operation: APB register access, external start pulse,
//                   wait, reset, reset glitch, wait-for-interrupt, reset during an APB write
//                   (sequence -> host driver)
//   dma_apb_evt   : one completed APB access (host monitor -> scoreboard)
//   dma_irq_evt   : interrupt outputs at an edge where any is high (host monitor -> scoreboard)
//   dma_axi_evt   : one AXI4 handshake or reset edge (AXI monitor -> scoreboard)
//   dma_xfer      : one expected transfer and what was observed for it (scoreboard -> coverage)

typedef enum { H_WRITE, H_READ, H_SYNC, H_WAIT, H_RESET, H_GLITCH, H_WAIT_IRQ, H_RESET_APB } dma_host_kind_e;

class dma_host_item extends uvm_sequence_item;
  dma_host_kind_e   kind;
  bit [11:0]        addr;
  bit [31:0]        data;
  bit [31:0]        rdata;        // H_READ: filled in by the driver
  bit [N_CH-1:0]    sync_mask;    // H_SYNC: channels driven high for `cycles` edges
  bit [N_CH-1:0]    irq_seen;     // H_WAIT_IRQ: which ch_irq bits pulsed (filled in by the driver)
  int unsigned      cycles;       // H_WAIT / H_RESET / H_WAIT_IRQ timeout
  `uvm_object_utils(dma_host_item)
  function new(string name = "dma_host_item"); super.new(name); cycles = 1; endfunction
  function string convert2string();
    return $sformatf("%s addr=%03h data=%08h rdata=%08h sync=%b cycles=%0d", kind.name(), addr, data, rdata, sync_mask, cycles);
  endfunction
endclass

class dma_apb_evt extends uvm_object;
  int unsigned cycle;
  bit          write;
  bit [11:0]   addr;
  bit [31:0]   data;          // write data or read data
  `uvm_object_utils(dma_apb_evt)
  function new(string name = "dma_apb_evt"); super.new(name); endfunction
  function string convert2string();
    return $sformatf("APB %s @%0d addr=%03h data=%08h", write ? "WR" : "RD", cycle, addr, data);
  endfunction
endclass

// Scoreboard state at the first edge of a reset (COV-RST: what was in flight), published on
// dma_scoreboard::state_ap so coverage needs no handle on the scoreboard.
class dma_state_evt extends uvm_object;
  int unsigned cycle;
  int unsigned n_active;          // transfers started and not yet reported complete
  bit          rd_out, wr_out;    // read bursts / write responses outstanding
  bit          irq_pend_any;      // a predicted IRQ_STATUS bit pending
  `uvm_object_utils(dma_state_evt)
  function new(string name = "dma_state_evt"); super.new(name); endfunction
endclass

class dma_irq_evt extends uvm_object;
  int unsigned     cycle;
  bit [N_CH-1:0]   ch_irq;
  bit              dma_irq;
  bit [N_CH-1:0]   sync;      // external start inputs sampled at this edge
  bit              rst;       // rstn low at this edge
  bit              apb_busy;  // an APB transfer (PSEL) was in progress at this edge
  `uvm_object_utils(dma_irq_evt)
  function new(string name = "dma_irq_evt"); super.new(name); endfunction
endclass

typedef enum { AX_AR, AX_AW, AX_W, AX_R, AX_B, AX_RST } dma_axi_kind_e;

class dma_axi_evt extends uvm_object;
  dma_axi_kind_e kind;
  int unsigned   cycle;
  bit [31:0]     addr;
  bit [7:0]      len;
  bit [2:0]      size;
  bit [1:0]      burst;
  bit [3:0]      id;
  bit [31:0]     data;
  bit [3:0]      strb;
  bit            last;
  bit [1:0]      resp;
  int unsigned   wait_cyc;      // cycles VALID was high before this handshake (READY low / DUT back-pressure)
  `uvm_object_utils(dma_axi_evt)
  function new(string name = "dma_axi_evt"); super.new(name); endfunction
  function string convert2string();
    case (kind)
      AX_AR, AX_AW: return $sformatf("%s @%0d id=%0d addr=%08h len=%0d size=%0d burst=%0d", kind.name(), cycle, id, addr, len, size, burst);
      AX_W:         return $sformatf("W @%0d data=%08h strb=%b last=%0b", cycle, data, strb, last);
      AX_R:         return $sformatf("R @%0d id=%0d data=%08h resp=%0d last=%0b", cycle, id, data, resp, last);
      AX_B:         return $sformatf("B @%0d id=%0d resp=%0d", cycle, id, resp);
      default:      return $sformatf("RST @%0d", cycle);
    endcase
  endfunction
endclass

typedef enum { S_CTRL, S_SYNC_LATCH, S_EXT } dma_start_src_e;
typedef enum { OUT_DONE, OUT_RD_SLVERR, OUT_RD_DECERR, OUT_WR_SLVERR, OUT_WR_DECERR, OUT_ZERO_LEN } dma_outcome_e;

typedef struct {
  bit [31:0] addr;
  int unsigned beats;     // AxLEN + 1
  int unsigned seen;      // W beats received so far
} dma_burst_t;

class dma_xfer extends uvm_object;
  int unsigned     ch;
  bit [31:0]       len;           // effective length in bytes
  bit [31:0]       src, dst;
  bit              block_mode;
  dma_start_src_e  start_src;
  int unsigned     trigger_cycle;
  int unsigned     concurrent;    // other channels with a transfer in progress at trigger
  bit [7:0]        snap[];        // source bytes at trigger
  // observed progress
  bit [31:0]       ar_next, aw_next;
  int unsigned     rd_beats_req, rd_beats_got;
  dma_burst_t      wbursts[$];    // AW bursts still expecting W beats
  int unsigned     aw_count, b_count;
  int unsigned     bytes_written;
  bit              first_ar_seen;
  bit              crossed_4k_rd, crossed_4k_wr;   // split at a 4 KB boundary was required
  int unsigned     max_burst, max_outstanding_w, max_outstanding_r;
  int unsigned     n_bad_wdata;   // CHK-WDATA mismatches (first 8 reported individually)
  bit              rd_err, wr_err;
  bit [1:0]        rd_err_resp, wr_err_resp;
  dma_outcome_e    outcome;
  // arbitration, latency and error-position observations (coverage + CHK-ARB-WAIT)
  int unsigned     first_ar_cycle, complete_cycle;
  int unsigned     first_w_cycle, last_w_cycle, n_wbeats;   // W beats of this transfer (CHK-THROUGHPUT, TS-14)
  int unsigned     w_inburst_idle;     // cycles with WVALID low between two beats of the same burst
  int unsigned     w_between_idle;     // cycles with WVALID low between the last beat of a burst and the next burst
  int unsigned     first_r_cycle, last_r_cycle, n_rbeats;   // R beats of this transfer
  int unsigned     r_inburst_idle;     // cycles with RVALID low between two beats of the same burst (slave side)
  int unsigned     r_stall;            // cycles RVALID waited on RREADY low (DUT back-pressure)
  int unsigned     waiters_at_grant;   // other started transfers still waiting for their first AR
  int unsigned     max_served_while_waiting;  // most descriptors one other channel started while this one waited
  int unsigned     served_by[N_CH];    // descriptors each other channel started while this one waited
  int unsigned     rd_ok_bytes;        // source bytes read with OKAY before the first read error
  int unsigned     wr_err_burst;       // index (0-based) of the write burst whose B carried the first error
  int unsigned     wr_err_out;         // write bursts still outstanding when that error B arrived
  int unsigned     b_ok_after_err;     // OKAY B responses received after the first error B
  bit              retriggered;        // started by a request made while the previous transfer was busy
  bit              dq_stalled;         // its request provably waited on a full descriptor queue (SYNC_LATCH read)
  bit              early;              // re-trigger made before the active transfer's first AR: replaces
                                       // its parameters if the descriptor was not yet accepted (AMB-06)
  bit              irq_en_at_done;     // CTRL.IRQ_ENABLE when the completion was reported (COV-IRQ)
  bit              mask_at_done;       // IRQ_ENABLE_MASK bit of the channel then (COV-IRQ)
  bit              irqst_live;         // an IRQ_STATUS read met this completion's live event (REQ-IRQ-03)
  bit              irq_booked;         // IRQ_ENABLE = 0: IRQ_STATUS bit booked at AXI end + STATUS_WIN (before the status read)
  bit              src_tie;            // early re-trigger with the same SOURCE: the first AW decides (AMB-06)
  bit              len_tie;            // same SOURCE and DESTINATION, other LENGTH: the byte count decides
  bit              optional;           // identical parameters: replacement and latching look alike until a
                                       // second transfer runs, so the scoreboard does not require one
  `uvm_object_utils(dma_xfer)
  function new(string name = "dma_xfer"); super.new(name); endfunction
  function string convert2string();
    return $sformatf("ch%0d len=%0d src=%08h dst=%08h %s start=%s @%0d", ch, len, src, dst,
                     block_mode ? "block" : "packet", start_src.name(), trigger_cycle);
  endfunction
endclass
