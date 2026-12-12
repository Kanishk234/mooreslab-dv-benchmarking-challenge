// nic_agents.sv - initiator agent (subordinate ports), responder agent (manager ports),
// port monitor, shared target memory.
//
// Timing: drives happen 1 ns after a rising edge. Every input the testbench reacts to is
// sampled at the FALLING edge before the rising edge that completes the handshake: between
// those two points nothing changes (the TB drives at posedge + 1 ns, the DUT updates at the
// posedge), so the falling-edge value is exactly what the rising edge captures, independent
// of how the simulator orders DUT updates and testbench threads at the rising edge itself.
//
// Reset (rst high at an edge) flushes all driver and responder state. Every wait in the
// initiator (request delay, W-beat gap, handshake) watches rst and abandons the item, so no
// VALID is raised while rst is sampled high and no beat of a flushed burst is sent after it.
// rst is one shared synchronous reset (MAS §5.4): the port-0 monitor publishes the reset
// event for the whole environment (EV_RST to the scoreboard) and also triggers the global
// uvm_event "reset_asserted", so any other component can hook reset without this monitor. If
// the ports were ever split into separate reset domains, each monitor would publish its own.
//
// READY-after-VALID mode (cfg.rdy_after_valid, MAS §8.1 / AXI A3.2.1): every READY an agent
// drives (BREADY/RREADY in the initiator, AWREADY/WREADY/ARREADY in the responder) stays low
// until its VALID has been high for a full cycle, so every transfer starts with VALID high and
// READY low. A fabric that waited for READY before raising VALID would then hang.

typedef virtual nic_axi_if nic_vif_t;
typedef virtual nic_ctl_if nic_ctl_vif_t;

// Memory behind the three manager ports (address regions are disjoint, so one store).
class nic_mem extends uvm_object;
  `uvm_object_utils(nic_mem)
  bit [7:0] m [bit [39:0]];
  function new(string name = "nic_mem"); super.new(name); endfunction
  function bit [7:0] rd(bit [39:0] a); return m.exists(a) ? m[a] : init_byte(a); endfunction
  function void wr(bit [39:0] a, bit [7:0] d); m[a] = d; endfunction
endclass

// ===================================================================== initiator
// AW, W and AR run as independent threads (AXI A3.1). W bursts are sent in AW order (AXI4
// has no write interleaving). A write's W beats start once its AW is presented, or, when
// the item has w_early set, as soon as the item is received: WVALID may then lead AWVALID
// (legal, AXI A3.3.1; AMB-07).
class nic_ini_driver extends uvm_driver #(nic_txn);
  `uvm_component_utils(nic_ini_driver)
  nic_vif_t     vif;
  nic_env_cfg   cfg;
  int           port;
  nic_txn       aw_q[$], ar_q[$], w_q[$];
  int unsigned  n_issued, n_w_early;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void idle_req();
    vif.awvalid = 0; vif.wvalid = 0; vif.arvalid = 0;
    vif.awid = $urandom; vif.awaddr = {$urandom, $urandom}; vif.awlen = $urandom; vif.awsize = $urandom;
    vif.awburst = $urandom; vif.awlock = 0; vif.awcache = 0; vif.awprot = 0; vif.awqos = 0;
    vif.wdata = {16{$urandom}}; vif.wstrb = {$urandom, $urandom}; vif.wlast = 0;
    vif.arid = $urandom; vif.araddr = {$urandom, $urandom}; vif.arlen = $urandom; vif.arsize = $urandom;
    vif.arburst = $urandom; vif.arlock = 0; vif.arcache = 0; vif.arprot = 0; vif.arqos = 0;
  endfunction

  function void flush(); aw_q.delete(); ar_q.delete(); w_q.delete(); endfunction

  // Wait for the rising edge at which the channel handshakes (ch 0 = AW, 1 = W, 2 = AR).
  // READY is sampled at the falling edge before each rising edge; rst_hit = 1 if reset came first.
  task automatic wait_hs(int ch, output bit rst_hit);
    bit rdy;
    do begin
      @(negedge vif.clk);
      rdy = (ch == 0) ? vif.awready : (ch == 1) ? vif.wready : vif.arready;
      rst_hit = vif.rst;
      @(posedge vif.clk);
    end while (!rdy && !rst_hit);
  endtask

  // n idle cycles; stops early (rst_hit = 1) at the first edge that samples rst high.
  task automatic wait_cycles(int unsigned n, output bit rst_hit);
    rst_hit = 0;
    repeat (n) begin
      @(negedge vif.clk); rst_hit = vif.rst;
      @(posedge vif.clk);
      if (rst_hit) return;
    end
  endtask

  task run_phase(uvm_phase phase);
    idle_req(); vif.bready = 0; vif.rready = 0;
    fork
      get_items();
      aw_thread();
      w_thread();
      ar_thread();
      ready_thread();
      forever begin
        @(posedge vif.clk);
        if (vif.rst) begin flush(); #1 vif.awvalid = 0; vif.wvalid = 0; vif.arvalid = 0; vif.wlast = 0; end
      end
      // Event-driven reset watcher: VALIDs drop at the rst edge itself, not one clock later
      // (AXI A3.1.2: a master drives AWVALID / WVALID / ARVALID low while reset is asserted; the
      // deassertion may be asynchronous). The drive tasks never raise VALID while rst is high.
      forever begin
        @(posedge vif.rst);
        vif.awvalid = 0; vif.wvalid = 0; vif.arvalid = 0; vif.wlast = 0;
      end
    join
  endtask

  task get_items();
    forever begin
      seq_item_port.get_next_item(req);
      if (req.is_write) begin
        req.aw_sent = 0;
        if (cfg.w_early_pct && $urandom_range(1, 100) <= cfg.w_early_pct) req.w_early = 1;
        if (req.w_early) n_w_early++;
        aw_q.push_back(req); w_q.push_back(req);
      end else ar_q.push_back(req);
      n_issued++;
      seq_item_port.item_done();
    end
  endtask

  // Address channels: an item with aw_delay = 0 queued behind an accepted one is presented
  // in the very next cycle (back-to-back requests, MAS §12.3).
  task drive_aw(nic_txn t);
    bit rst_hit;
    #1;
    if (vif.rst) return;
    vif.awid = t.id; vif.awaddr = t.addr; vif.awlen = t.len; vif.awsize = t.size; vif.awburst = t.burst;
    vif.awlock = t.lock; vif.awcache = t.cache; vif.awprot = t.prot; vif.awqos = t.qos; vif.awvalid = 1;
    t.aw_sent = 1;          // W beats of this write may start now (AXI A3.3.1: no wait for AWREADY)
    wait_hs(0, rst_hit);
  endtask

  task aw_thread();
    forever begin
      bit rst_hit;
      @(posedge vif.clk);
      if (vif.rst || aw_q.size() == 0) continue;
      wait_cycles(aw_q[0].aw_delay, rst_hit);
      if (rst_hit || vif.rst || aw_q.size() == 0) continue;    // flushed while waiting
      drive_aw(aw_q.pop_front());
      while (!vif.rst && aw_q.size() && aw_q[0].aw_delay == 0) drive_aw(aw_q.pop_front());
      #1 vif.awvalid = 0;
    end
  endtask

  task drive_ar(nic_txn t);
    bit rst_hit;
    #1;
    if (vif.rst) return;
    vif.arid = t.id; vif.araddr = t.addr; vif.arlen = t.len; vif.arsize = t.size; vif.arburst = t.burst;
    vif.arlock = t.lock; vif.arcache = t.cache; vif.arprot = t.prot; vif.arqos = t.qos; vif.arvalid = 1;
    wait_hs(2, rst_hit);
  endtask

  task ar_thread();
    forever begin
      bit rst_hit;
      @(posedge vif.clk);
      if (vif.rst || ar_q.size() == 0) continue;
      wait_cycles(ar_q[0].aw_delay, rst_hit);
      if (rst_hit || vif.rst || ar_q.size() == 0) continue;
      drive_ar(ar_q.pop_front());
      while (!vif.rst && ar_q.size() && ar_q[0].aw_delay == 0) drive_ar(ar_q.pop_front());
      #1 vif.arvalid = 0;
    end
  endtask

  // Write data in AW order, optional gaps between beats. A reset during a gap or a handshake
  // drops the rest of the burst. Bursts stream back to back: when the next burst is ready (its AW
  // presented, or it is a W-before-AW burst) as the previous WLAST is taken, its first beat is
  // driven in the next cycle with WVALID held high (zero idle cycles between bursts, AXI A3.2.1).
  function bit w_ready_next();
    return w_q.size() != 0 && (w_q[0].w_early || w_q[0].aw_sent);
  endfunction

  task w_thread();
    forever begin
      bit rst_hit;
      @(posedge vif.clk);
      if (vif.rst || !w_ready_next()) continue;
      rst_hit = 0;
      while (!rst_hit && !vif.rst && w_ready_next()) begin
        nic_txn t = w_q.pop_front();
        for (int b = 0; b <= t.len; b++) begin
          int g = (b == 0 || t.w_gap_max == 0) ? 0 : $urandom_range(0, t.w_gap_max);
          if (g) begin #1 vif.wvalid = 0; wait_cycles(g, rst_hit); if (rst_hit) break; end
          #1;
          if (vif.rst) begin rst_hit = 1; break; end
          vif.wdata = t.wdata[b]; vif.wstrb = t.wstrb[b]; vif.wlast = (b == t.len); vif.wvalid = 1;
          wait_hs(1, rst_hit);
          if (rst_hit) break;
        end
      end
      #1 vif.wvalid = 0; vif.wlast = 0;
    end
  endtask

  task ready_thread();
    bit b_wait, r_wait;                       // VALID pending (high, not taken) at the coming edge
    forever begin
      @(negedge vif.clk);
      b_wait = vif.bvalid && !vif.bready; r_wait = vif.rvalid && !vif.rready;
      @(posedge vif.clk);
      #1;
      vif.bready = !vif.rst && ($urandom_range(1, 100) <= cfg.bready_pct) && (!cfg.rdy_after_valid || (b_wait && vif.bvalid));
      vif.rready = !vif.rst && ($urandom_range(1, 100) <= cfg.rready_pct) && (!cfg.rdy_after_valid || (r_wait && vif.rvalid));
    end
  endtask
endclass

// ===================================================================== monitor
// Publishes every handshake on one port, and a reset event per reset edge. Each event
// carries the number of cycles its VALID waited for READY (temporal coverage).
class nic_monitor extends uvm_monitor;
  `uvm_component_utils(nic_monitor)
  nic_vif_t vif;
  int       port;
  bit       mgr_side;
  uvm_analysis_port #(nic_beat_evt) ap;
  int unsigned st_aw, st_w, st_b, st_ar, st_r;   // running VALID-without-READY counts

  function new(string name, uvm_component parent); super.new(name, parent); ap = new("ap", this); endfunction

  function nic_beat_evt mk(nic_ev_kind_e k, int unsigned stall);
    nic_beat_evt e = nic_beat_evt::type_id::create("e");
    e.kind = k; e.port = port; e.mgr_side = mgr_side; e.cycle = vif.cycle + 1;   // the rising edge this sample belongs to
    e.stall = stall;
    return e;
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      nic_beat_evt e;
      @(negedge vif.clk);                     // values the next rising edge captures (see top of file)
      if (vif.rst) begin
        st_aw = 0; st_w = 0; st_b = 0; st_ar = 0; st_r = 0;
        if (port == 0 && !mgr_side) begin ap.write(mk(EV_RST, 0)); uvm_event_pool::get_global("reset_asserted").trigger(); end
        continue;
      end
      if (vif.awvalid && vif.awready) begin
        e = mk(EV_AW, st_aw); st_aw = 0;
        e.id = vif.awid; e.addr = vif.awaddr; e.len = vif.awlen; e.size = vif.awsize; e.burst = vif.awburst;
        e.lock = vif.awlock; e.cache = vif.awcache; e.prot = vif.awprot; e.qos = vif.awqos; ap.write(e);
      end else if (vif.awvalid) st_aw++;
      if (vif.wvalid && vif.wready) begin
        e = mk(EV_W, st_w); st_w = 0; e.data = vif.wdata; e.strb = vif.wstrb; e.last = vif.wlast; ap.write(e);
      end else if (vif.wvalid) st_w++;
      if (vif.bvalid && vif.bready) begin
        e = mk(EV_B, st_b); st_b = 0; e.id = vif.bid; e.resp = vif.bresp; ap.write(e);
      end else if (vif.bvalid) st_b++;
      if (vif.arvalid && vif.arready) begin
        e = mk(EV_AR, st_ar); st_ar = 0;
        e.id = vif.arid; e.addr = vif.araddr; e.len = vif.arlen; e.size = vif.arsize; e.burst = vif.arburst;
        e.lock = vif.arlock; e.cache = vif.arcache; e.prot = vif.arprot; e.qos = vif.arqos; ap.write(e);
      end else if (vif.arvalid) st_ar++;
      if (vif.rvalid && vif.rready) begin
        e = mk(EV_R, st_r); st_r = 0; e.id = vif.rid; e.data = vif.rdata; e.resp = vif.rresp; e.last = vif.rlast; ap.write(e);
      end else if (vif.rvalid) st_r++;
    end
  endtask
endclass

class nic_ini_agent extends uvm_agent;
  `uvm_component_utils(nic_ini_agent)
  uvm_sequencer #(nic_txn) sqr;
  nic_ini_driver           drv;
  nic_monitor              mon;
  int                      port;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    sqr = uvm_sequencer#(nic_txn)::type_id::create("sqr", this);
    drv = nic_ini_driver::type_id::create("drv", this);
    mon = nic_monitor::type_id::create("mon", this);
  endfunction
  function void connect_phase(uvm_phase phase);
    drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction
endclass

// ===================================================================== responder
// Reactive AXI4 target on a manager port (512-bit). Random READY; W beats applied to the
// oldest accepted AW (AXI4 has no write interleaving); responses after a random latency.
//   m_reorder : responses to different IDs may be returned out of order (same ID: in order)
//   m_r_ilv   : R beats of different IDs are interleaved beat by beat (AXI A5.3); the bursts
//               of one ID are still returned whole and in order. While a burst is part-way through,
//               bursts returning to any subordinate port may interleave with it (m_r_ilv_xport = 1,
//               default; on the shipped RTL this deadlocks the crossbar R path, BUG-010), or only bursts
//               to the same port (m_r_ilv_xport = 0)
// Responses: OKAY, the error regions of nic_pkg (SLVERR, per-beat SLVERR, target DECERR),
// and EXOKAY from an exclusive-access monitor (AXI A7.2):
//   - an exclusive read of a legal exclusive shape (<= 16 beats, power-of-two total of at
//     most 128 bytes, address aligned to the total) records a reservation for its
//     manager-side ID and answers EXOKAY on every beat; any other exclusive read is a
//     normal read (OKAY);
//   - an exclusive write answers EXOKAY and updates memory only if a reservation with the
//     same ID, address, length and size is intact; otherwise OKAY and no update. Either way
//     the ID's reservation is then cleared;
//   - any successful write to a reserved byte clears that reservation.
class nic_responder extends uvm_component;
  `uvm_component_utils(nic_responder)
  nic_vif_t    vif;
  nic_env_cfg  cfg;
  nic_mem      mem;
  int          port;

  typedef struct { bit [17:0] id; bit [39:0] addr; bit [7:0] len; bit [2:0] size; bit [1:0] burst; bit lock;
                   int unsigned due; int beat; bit xok; bit [1:0] resp;
                   bit [10:0] up; } req_t;   // up: BID/RID[17:7] driven back (cfg.m_id_upper_noise)
  req_t aw_q[$];          // accepted AW waiting for W beats
  req_t b_q[$];           // complete writes waiting for B
  req_t r_q[$];           // reads waiting for / in R
  int   r_cur = -1;       // index in r_q of the burst being returned
  int   b_cur = -1;
  int unsigned r_gap;
  bit          r_hold;

  typedef struct { bit [39:0] lo; bit [39:0] hi; bit [7:0] len; bit [2:0] size; } resv_t;
  resv_t resv [bit [17:0]];   // exclusive reservations by manager-side ID
  int unsigned n_exokay_w, n_exokay_r, n_xfail;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  typedef struct { bit [511:0] data; bit [63:0] strb; bit last; } wbeat_t;
  wbeat_t w_buf[$];       // W beats accepted before their AW (legal in AXI4)

  function void flush();
    aw_q.delete(); b_q.delete(); r_q.delete(); w_buf.delete(); resv.delete(); r_cur = -1; b_cur = -1; r_gap = 0;
  endfunction

  static function bit excl_shape(bit [39:0] a, bit [7:0] len, bit [2:0] size);
    longint unsigned tot = (longint'(len) + 1) << size;
    return len < 16 && tot <= 128 && (tot & (tot - 1)) == 0 && (a % tot) == 0;
  endfunction

  function bit resv_match(req_t r);
    return resv.exists(r.id) && resv[r.id].lo == r.addr && resv[r.id].len == r.len && resv[r.id].size == r.size;
  endfunction

  // A successful write to [lo, lo+cnt) clears every reservation it overlaps.
  function void resv_snoop(bit [39:0] lo, int cnt);
    bit [17:0] kill[$];
    foreach (resv[id]) if (lo < resv[id].hi && lo + cnt > resv[id].lo) kill.push_back(id);
    foreach (kill[i]) resv.delete(kill[i]);
  endfunction

  // One W beat applied to the oldest accepted AW: strobes must stay inside the beat's valid
  // bytes (CHK-M-WSTRB) and WLAST must mark exactly the last beat (CHK-M-WLAST).
  function void apply_w(wbeat_t w);
    bit [39:0] first; int cnt;
    bit do_wr;
    if (aw_q[0].beat == 0) begin
      // Response decided once, at the first beat: error regions first, then exclusive.
      aw_q[0].resp = tgt_b_resp(aw_q[0].addr);
      if (aw_q[0].resp == 2'b00 && aw_q[0].lock) begin
        aw_q[0].xok = resv_match(aw_q[0]);
        aw_q[0].resp = aw_q[0].xok ? 2'b01 : 2'b00;
        if (aw_q[0].xok) n_exokay_w++; else n_xfail++;
        resv.delete(aw_q[0].id);
      end
    end
    do_wr = (aw_q[0].resp == 2'b00 && !aw_q[0].lock) || aw_q[0].resp == 2'b01;
    beat_bytes(aw_q[0].addr, aw_q[0].len, aw_q[0].size, aw_q[0].burst, aw_q[0].beat, first, cnt);
    for (int k = 0; k < M_BYTES; k++) if (w.strb[k]) begin
      bit [39:0] a = {first[39:6], 6'd0} + k;
      if (a < first || a >= first + cnt)
        `uvm_error("CHK-M-WSTRB", $sformatf("M%0d: WSTRB lane %0d is outside the valid bytes of beat %0d (addr %010h, %0d bytes)",
                   port, k, aw_q[0].beat, first, cnt))
      else if (do_wr) mem.wr(a, w.data[k*8 +: 8]);
    end
    if (do_wr && w.strb != 0) resv_snoop(first, cnt);
    if (w.last != (aw_q[0].beat == aw_q[0].len))
      `uvm_error("CHK-M-WLAST", $sformatf("M%0d: WLAST=%0b on beat %0d of a %0d-beat burst (id %0h)", port, w.last,
                 aw_q[0].beat, aw_q[0].len + 1, aw_q[0].id))
    if (aw_q[0].beat == aw_q[0].len) begin
      req_t r = aw_q.pop_front();
      r.due = vif.cycle + $urandom_range(0, cfg.m_lat_max);
      r.up  = cfg.m_id_upper_noise ? 11'($urandom_range(1, 2047)) : 11'd0;
      b_q.push_back(r);
    end else aw_q[0].beat++;
  endfunction

  // W data whose AW never arrived (CHK-M-W-ORPHAN).
  function void check_phase(uvm_phase phase);
    if (w_buf.size())
      `uvm_error("CHK-M-W-ORPHAN", $sformatf("M%0d: %0d W beats were never matched to an AW", port, w_buf.size()))
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("RSP", $sformatf("M%0d: exclusive EXOKAY writes=%0d reads=%0d refused writes=%0d", port, n_exokay_w, n_exokay_r, n_xfail), UVM_LOW)
  endfunction

  function bit coin(); return $urandom_range(1, 100) <= cfg.m_ready_pct; endfunction

  // Pick the next response. m_reorder = 1: the oldest entry of a randomly chosen ID that is due.
  // m_reorder = 0: strictly in acceptance order - only the head of the queue may answer, and only
  // once it is due (a later, already-due entry waits behind it).
  // port_lock >= 0 (R interleaving): only bursts returning to that subordinate port (ID[6:4]) may
  // be picked - see m_r_ilv_xport / BUG-010.
  function int pick(ref req_t q[$], input int port_lock = -1);
    int cand[$];
    if (!cfg.m_reorder) return (q.size() && vif.cycle >= q[0].due) ? 0 : -1;
    foreach (q[i]) begin
      bit older_same = 0;
      if (port_lock >= 0 && q[i].id[6:4] != port_lock) continue;
      for (int j = 0; j < i; j++) if (q[j].id == q[i].id) older_same = 1;
      if (!older_same && vif.cycle >= q[i].due) cand.push_back(i);
      if (!cfg.m_reorder && cand.size()) break;
    end
    if (cand.size() == 0) return -1;
    return cfg.m_reorder ? cand[$urandom_range(0, cand.size() - 1)] : cand[0];
  endfunction

  task run_phase(uvm_phase phase);
    vif.awready = 0; vif.wready = 0; vif.arready = 0; vif.bvalid = 0; vif.rvalid = 0;
    // Event-driven reset watcher (same form as the initiator's): BVALID / RVALID and the READYs
    // drop at the rst edge itself, not at the next clock (AXI A3.1.2: a subordinate drives BVALID
    // and RVALID low while reset is asserted). The loop below never drives them high while rst is high.
    fork
      forever begin
        @(posedge vif.rst);
        vif.awready = 0; vif.wready = 0; vif.arready = 0; vif.bvalid = 0; vif.rvalid = 0;
      end
    join_none
    forever begin
      // Snapshot at the falling edge: the values the coming rising edge captures (see top of file).
      bit s_rst, aw_hs, ar_hs, w_hs, b_hs, r_hs, s_wlast, s_awlock, s_arlock;
      bit [17:0] s_awid, s_arid;
      bit [39:0] s_awaddr, s_araddr;
      bit [7:0] s_awlen, s_arlen;
      bit [2:0] s_awsize, s_arsize;
      bit [1:0] s_awburst, s_arburst;
      bit [511:0] s_wdata;
      bit [63:0] s_wstrb;
      bit aw_wait, w_wait, ar_wait;          // VALID pending at the coming edge (READY-after-VALID)
      @(negedge vif.clk);
      s_rst = vif.rst;
      aw_wait = vif.awvalid && !vif.awready; w_wait = vif.wvalid && !vif.wready; ar_wait = vif.arvalid && !vif.arready;
      aw_hs = vif.awvalid && vif.awready; ar_hs = vif.arvalid && vif.arready; w_hs = vif.wvalid && vif.wready;
      b_hs  = vif.bvalid && vif.bready;   r_hs  = vif.rvalid && vif.rready;
      r_hold = vif.rvalid && !vif.rready;   // beat presented but not taken at this edge: hold it
      s_awid = vif.awid; s_awaddr = vif.awaddr; s_awlen = vif.awlen; s_awsize = vif.awsize; s_awburst = vif.awburst; s_awlock = vif.awlock;
      s_arid = vif.arid; s_araddr = vif.araddr; s_arlen = vif.arlen; s_arsize = vif.arsize; s_arburst = vif.arburst; s_arlock = vif.arlock;
      s_wdata = vif.wdata; s_wstrb = vif.wstrb; s_wlast = vif.wlast;
      @(posedge vif.clk);
      if (s_rst) begin flush(); #1; vif.awready = 0; vif.wready = 0; vif.arready = 0; vif.bvalid = 0; vif.rvalid = 0; continue; end
      // ---- handshakes at this edge ----
      if (aw_hs)
        aw_q.push_back('{id: s_awid, addr: s_awaddr, len: s_awlen, size: s_awsize, burst: s_awburst, lock: s_awlock,
                         due: 0, beat: 0, xok: 0, resp: 0, up: 0});
      if (ar_hs) begin
        req_t r = '{id: s_arid, addr: s_araddr, len: s_arlen, size: s_arsize, burst: s_arburst, lock: s_arlock,
                    due: vif.cycle + $urandom_range(0, cfg.m_lat_max), beat: 0, xok: 0, resp: 0, up: 0};
        if (s_arlock && tgt_b_resp(s_araddr) == 2'b00 && excl_shape(s_araddr, s_arlen, s_arsize)) begin
          longint unsigned tot = (longint'(s_arlen) + 1) << s_arsize;
          resv[s_arid] = '{lo: s_araddr, hi: s_araddr + tot, len: s_arlen, size: s_arsize};
          r.xok = 1; n_exokay_r++;
        end
        r.up = cfg.m_id_upper_noise ? 11'($urandom_range(1, 2047)) : 11'd0;
        r_q.push_back(r);
      end
      // AXI4 (A3.3.1) lets a manager send write data before its address, and the crossbar
      // does so: W beats wait in w_buf until their AW has been accepted (AW order, no
      // interleaving), then each beat is checked against that burst.
      if (w_hs) w_buf.push_back('{data: s_wdata, strb: s_wstrb, last: s_wlast});
      while (w_buf.size() && aw_q.size()) apply_w(w_buf.pop_front());
      if (b_hs) begin b_q.delete(b_cur); b_cur = -1; end
      if (r_hs) begin
        if (r_q[r_cur].beat == r_q[r_cur].len) begin r_q.delete(r_cur); r_cur = -1; end
        else begin
          r_q[r_cur].beat++;
          if (cfg.m_r_ilv) r_cur = -1;       // re-pick: another ID's burst may take the next beat
        end
        r_gap = $urandom_range(0, cfg.m_gap_max);
      end
      // ---- drive next cycle ----
      #1;
      if (vif.rst) begin vif.awready = 0; vif.wready = 0; vif.arready = 0; vif.bvalid = 0; vif.rvalid = 0; continue; end
      vif.awready = coin() && (!cfg.rdy_after_valid || (aw_wait && vif.awvalid));
      vif.wready  = coin() && (!cfg.rdy_after_valid || (w_wait && vif.wvalid));
      vif.arready = coin() && (!cfg.rdy_after_valid || (ar_wait && vif.arvalid));
      if (b_cur < 0) b_cur = pick(b_q);
      vif.bvalid = (b_cur >= 0);
      if (b_cur >= 0) begin vif.bid = {b_q[b_cur].up, b_q[b_cur].id[6:0]}; vif.bresp = b_q[b_cur].resp; end
      if (r_hold) ;                            // hold the current beat
      else if (r_gap > 0) begin r_gap--; vif.rvalid = 0; end
      else begin
        if (r_cur < 0) begin
          // m_r_ilv_xport = 0: while a burst of this target is part-way through, interleave only with
          // bursts to the same subordinate port (avoids BUG-010 on the shipped RTL).
          int lock = -1;
          if (cfg.m_r_ilv && !cfg.m_r_ilv_xport) foreach (r_q[i]) if (r_q[i].beat > 0) lock = r_q[i].id[6:4];
          r_cur = pick(r_q, lock);
        end
        vif.rvalid = (r_cur >= 0);
        if (r_cur >= 0) begin
          bit [39:0] first; int cnt;
          req_t r = r_q[r_cur];
          bit [1:0] rr;
          beat_bytes(r.addr, r.len, r.size, r.burst, r.beat, first, cnt);
          rr = tgt_r_resp(r.addr, first);
          if (rr == 2'b00 && r.xok) rr = 2'b01;
          vif.rid = {r.up, r.id[6:0]}; vif.rlast = (r.beat == r.len); vif.rresp = rr;
          vif.rdata = {16{$urandom}};
          for (int k = 0; k < cnt; k++) begin
            bit [39:0] a = first + k;
            vif.rdata[a[5:0]*8 +: 8] = mem.rd(a);
          end
        end
      end
    end
  endtask
endclass

class nic_rsp_agent extends uvm_agent;
  `uvm_component_utils(nic_rsp_agent)
  nic_responder rsp;
  nic_monitor   mon;
  int           port;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    rsp = nic_responder::type_id::create("rsp", this);
    mon = nic_monitor::type_id::create("mon", this);
  endfunction
endclass
