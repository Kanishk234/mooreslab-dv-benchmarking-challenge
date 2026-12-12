// br_axi_agent.sv - AXI4-Lite master driver, AXI monitor, agent.
//
// Driver structure: request issue and response collection are decoupled.
//   * issue: AW, W and AR are independent processes, each with its own launch delay
//     (skew), so any arrival order of AW / W / AR can be produced, including a read
//     presented together with or between the two halves of a write (REQ-ORD-02) and a
//     write presented while a read is in service (REQ-ORD-01, AMB-10).
//   * collect: one process per response channel (B, R) owns BREADY/RREADY. Each issued
//     request pushes its READY policy into that channel's FIFO; the collector answers
//     the responses in order.
//   * depth: cfg.outstanding requests may be in flight (issued, response not yet taken).
//     1 = blocking (the next item starts when the response has been taken); 2-4 = the
//     next request is presented while earlier responses are still pending, which the
//     single-outstanding bridge must back-pressure (MAS §2). In this pipelined mode a
//     write's W beat goes to a per-channel W issue queue (w_issuer) and the item ends at its
//     AW handshake, so the next transaction's AW or AR is presented while earlier W beats
//     are still queued (AW ahead of W across transactions); depth bounds queued W beats too.
// Timing: every drive happens 1-2 ns after a rising edge; handshakes are judged on the
// values at the rising edge. VALID is held until its handshake and the payload changes
// only after it; payload pins carry random data while VALID is low.
// Reset awareness: asserting reset (an in-flight reset item or BR_RESET) immediately
// drops every VALID and READY, flushes both response FIFOs and the W issue queue and makes all waits return,
// so no VALID is seen at an edge where ARESETn is low (checked by M_NO_VALID_IN_RESET).

typedef virtual axi4lite_if #(.ADDR_WIDTH(32), .DATA_WIDTH(DW)) br_axi_vif_t;
typedef virtual apb3_if     #(.ADDR_WIDTH(32), .DATA_WIDTH(DW)) br_apb_vif_t;
typedef virtual br_ctl_if                                       br_ctl_vif_t;

// One write's W beat waiting in the W issue queue (pipelined mode): W is driven by its own
// channel process, so the AW of the next write can be presented while this W is pending.
class br_w_job;
  bit [DW-1:0] d; bit [SW-1:0] s; int unsigned wd; int rdl;
  bit aw_done, w_done;          // both handshakes done -> the write's B policy is queued
  int unsigned g;               // reset generation the job belongs to
endclass

class br_axi_driver extends uvm_driver #(br_axi_item);
  `uvm_component_utils(br_axi_driver)
  br_axi_vif_t vif;
  br_ctl_vif_t ctl;
  br_env_cfg   cfg;
  bit          abort;          // reset asserted while the current item was in flight
  bit          txn_done;
  int          b_dly_q[$];     // READY policy of each issued write, oldest first
  int          r_dly_q[$];     // READY policy of each issued read, oldest first
  int unsigned gen;            // incremented by every reset: stale collector work is dropped
  br_w_job     w_jobs[$];      // pipelined mode: per-channel W issue queue, oldest first

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(br_axi_vif_t)::get(this, "", "axi_vif", vif)) `uvm_fatal("NOVIF", "axi_vif")
    if (!uvm_config_db#(br_ctl_vif_t)::get(this, "", "ctl_vif", ctl)) `uvm_fatal("NOVIF", "ctl_vif")
    if (!uvm_config_db#(br_env_cfg)::get(this, "", "cfg", cfg))       `uvm_fatal("NOCFG", "cfg")
    void'($value$plusargs("READY_TIMEOUT=%d", cfg.ready_timeout));
    void'($value$plusargs("RESP_TIMEOUT=%d", cfg.resp_timeout));
    if ($test$plusargs("TIMEOUT_FATAL")) cfg.timeout_fatal = 1;
  endfunction

  task run_phase(uvm_phase phase);
    idle_bus();
    ctl.aresetn = 1'b0;                        // power-on reset, 5 edges (MAS §4.1)
    repeat (5) @(posedge ctl.clk);
    #1 ctl.aresetn = 1'b1;
    fork collect(1); collect(0); w_issuer(); join_none
    forever begin
      seq_item_port.get_next_item(req);
      `uvm_info("DRV", req.convert2string(), UVM_HIGH)
      do_item(req);
      seq_item_port.item_done();
    end
  endtask

  task tick(); @(posedge ctl.clk); #1; endtask

  function void idle_bus();
    vif.AWVALID <= 0; vif.WVALID <= 0; vif.ARVALID <= 0; vif.BREADY <= 0; vif.RREADY <= 0;
    vif.AWADDR <= $urandom; vif.ARADDR <= $urandom; vif.WDATA <= {$urandom, $urandom}; vif.WSTRB <= $urandom;
  endfunction

  // Assert reset now: bus idle, response FIFOs flushed, collectors released.
  function void assert_reset();
    ctl.aresetn = 1'b0;
    idle_bus();
    b_dly_q.delete(); r_dly_q.delete(); w_jobs.delete();
    gen++;
  endfunction

  // FIFO waits poll once per cycle: collectors at edge + 1 ns, issue at edge + 2 ns (after
  // a collector has popped the response taken at that edge), so a blocking master still
  // issues its next request in the cycle after the response handshake.
  task issue_poll(); @(posedge ctl.clk); #2; endtask

  // Requests issued and not yet answered, plus W beats still queued (pipelined mode).
  function int unsigned in_flight(); return b_dly_q.size() + r_dly_q.size() + w_jobs.size(); endfunction

  // Wait until every issued request has been answered (end of test, blocking mode).
  task drain(); while (in_flight() != 0) issue_poll(); endtask

  task do_item(br_axi_item it);
    case (it.kind)
      BR_IDLE:  repeat (it.idle_cycles) tick();
      BR_RESET: begin
        if (it.rst_mid) #5;                    // falls 6 ns after the edge (clock low), mid-cycle
        else            #1;                    // 2 ns after the edge: after any drive at +1 ns
        assert_reset();
        repeat (it.rst_cycles) @(posedge ctl.clk);
        #1 ctl.aresetn = 1'b1;
      end
      default: begin
        abort = 0; txn_done = 0;
        fork
          begin
            int unsigned depth;
            depth = (cfg.outstanding < 1) ? 1 : cfg.outstanding;
            while (!abort && in_flight() >= depth) issue_poll();   // issue only below the depth limit
            // Pipelined mode (cfg.outstanding > 1): per-channel issue. A write's W beat goes to
            // the W issue queue (driven by w_issuer) and the item ends when its AW handshake
            // completes, so the next item's AW / AR is presented while this W may still be
            // pending (AW-ahead-of-W across transactions, AXI A3.3). Bounded by the same depth.
            if (!abort && depth > 1 && it.kind == BR_WRITE && it.rst_at < 0) begin
              br_w_job j = new();
              j.d = it.data; j.s = it.strb; j.wd = it.w_delay; j.rdl = it.resp_delay; j.g = gen;
              w_jobs.push_back(j);
              drive_aw(it.addr, it.aw_delay);
              if (!abort && gen == j.g) begin j.aw_done = 1; if (j.w_done) b_dly_q.push_back(j.rdl); end
            end else if (!abort) begin
              // Any other item that drives W itself (a race, or a write carrying a reset point)
              // waits until the W issue queue is empty, so only one process owns the W pins.
              if (it.kind != BR_READ) while (!abort && w_jobs.size() != 0) issue_poll();
              if (!abort) case (it.kind)
              BR_WRITE: issue_write(it.addr, it.data, it.strb, it.aw_delay, it.w_delay, it.resp_delay);
              BR_READ:  issue_read(it.addr, it.ar_delay, it.resp_delay);
              BR_RACE:  fork
                          issue_write(it.addr, it.data, it.strb, it.aw_delay, it.w_delay, it.resp_delay);
                          issue_read(it.raddr, it.ar_delay, it.resp_delay);
                        join
              // Sustained write contention (AMB-17): the AR stays VALID while idle_cycles full
              // writes are issued back to back, each AW / W presented right after the previous
              // write's handshakes, so a write is presented in every IDLE cycle of the stream.
              BR_STORM: fork
                          issue_read(it.raddr, it.ar_delay, it.resp_delay);
                          for (int k = 0; k < int'(it.idle_cycles) && !abort; k++)
                            issue_write(it.addr + 32'(k * SW), {DW/32{$urandom}}, '1, 0, 0, it.resp_delay);
                        join
              default: ;
              endcase
            end
            if (depth == 1) while (!abort && in_flight() != 0) issue_poll();   // blocking: response taken
            txn_done = 1;
          end
          begin                                 // optional reset while the transaction is in flight
            if (it.rst_at >= 0) begin
              int n = 0;
              while (n <= it.rst_at && !txn_done) begin @(posedge ctl.clk); n++; end
              if (!txn_done) begin
                #(it.rst_mid ? 6 : 2);
                abort = 1; assert_reset();
              end
            end
          end
        join
        if (abort) begin
          repeat (it.rst_cycles) @(posedge ctl.clk);
          #1 ctl.aresetn = 1'b1;
          abort = 0;
        end else
          #1;   // the reset-watch thread may end the item exactly at a posedge: move off the edge so
                // the next item's zero-delay drive never lands at posedge+0 (races the DUT sampling)
      end
    endcase
  endtask

  task issue_write(bit [31:0] a, bit [DW-1:0] d, bit [SW-1:0] s, int unsigned awd, int unsigned wd, int rdl);
    fork
      drive_aw(a, awd);
      drive_w(d, s, wd);
    join
    if (!abort) b_dly_q.push_back(rdl);
  endtask

  task issue_read(bit [31:0] a, int unsigned ard, int rdl);
    drive_ar(a, ard);
    if (!abort) r_dly_q.push_back(rdl);
  endtask

  // Bounded handshake wait: counts the cycles a VALID has waited for its READY and reports
  // once when cfg.ready_timeout is reached (a hung DUT then fails with a named error instead
  // of the global UVM timeout). Returns 0, so the waits themselves are unchanged.
  // Timeout report: an error by default, a fatal (stop now) with cfg.timeout_fatal.
  function void timeout_report(string id, string msg);
    if (cfg.timeout_fatal) `uvm_fatal(id, msg)
    else                   `uvm_error(id, msg)
  endfunction

  function bit ready_overdue(string ch, ref int unsigned n);
    n++;
    if (n == cfg.ready_timeout) timeout_report("DRV-READY-TIMEOUT", $sformatf("%s: VALID held %0d cycles without READY (cfg.ready_timeout)", ch, n));
    return 0;
  endfunction

  task drive_aw(bit [31:0] a, int unsigned dly);
    int unsigned n = 0;
    repeat (dly) begin if (abort) return; tick(); end
    if (abort) return;
    vif.AWADDR <= a; vif.AWVALID <= 1;
    do @(posedge ctl.clk); while (!vif.AWREADY && !abort && !ready_overdue("AWVALID", n));
    #1 if (!abort) begin vif.AWVALID <= 0; vif.AWADDR <= $urandom; end
  endtask

  task drive_w(bit [DW-1:0] d, bit [SW-1:0] s, int unsigned dly);
    int unsigned n = 0;
    repeat (dly) begin if (abort) return; tick(); end
    if (abort) return;
    vif.WDATA <= d; vif.WSTRB <= s; vif.WVALID <= 1;
    do @(posedge ctl.clk); while (!vif.WREADY && !abort && !ready_overdue("WVALID", n));
    #1 if (!abort) begin vif.WVALID <= 0; vif.WDATA <= {$urandom, $urandom}; vif.WSTRB <= $urandom; end
  endtask

  // W channel issue process (pipelined mode): drives the queued W beats in order, each after
  // its own W delay, independent of the AW channel. A reset drops the queue and the beat in
  // progress (generation check).
  task w_issuer();
    forever begin
      br_w_job j;
      while (w_jobs.size() == 0) issue_poll();
      j = w_jobs[0];
      if (j.g == gen) begin
        repeat (j.wd) if (j.g == gen) tick();
        if (j.g == gen) begin
          int unsigned n = 0;
          vif.WDATA <= j.d; vif.WSTRB <= j.s; vif.WVALID <= 1;
          do @(posedge ctl.clk); while (!vif.WREADY && j.g == gen && !ready_overdue("WVALID (pipelined)", n));
          #1 if (j.g == gen) begin
            vif.WVALID <= 0; vif.WDATA <= {$urandom, $urandom}; vif.WSTRB <= $urandom;
            j.w_done = 1;
            if (j.aw_done) b_dly_q.push_back(j.rdl);
          end
        end
      end
      if (w_jobs.size() != 0 && w_jobs[0] == j) void'(w_jobs.pop_front());
    end
  endtask

  task drive_ar(bit [31:0] a, int unsigned dly);
    int unsigned n = 0;
    repeat (dly) begin if (abort) return; tick(); end
    if (abort) return;
    vif.ARADDR <= a; vif.ARVALID <= 1;
    do @(posedge ctl.clk); while (!vif.ARREADY && !abort && !ready_overdue("ARVALID", n));
    #1 if (!abort) begin vif.ARVALID <= 0; vif.ARADDR <= $urandom; end
  endtask

  // Response collector for B (is_b = 1) or R. Policy rd < 0: READY high before VALID
  // arrives; rd = n: READY rises n cycles after VALID is first seen (back-pressure).
  task collect(bit is_b);
    forever begin
      int          rd, left;
      int unsigned g, waited;
      // Poll at edge + 2 ns: issue_write/issue_read push at edge + 1 ns (after the handshake
      // edge), so the poll always sees a push from the same cycle and READY for a rd < 0 policy
      // is up before the next edge (no one-cycle-late early READY).
      while ((is_b ? b_dly_q.size() : r_dly_q.size()) == 0) begin @(posedge ctl.clk); #2; end
      g    = gen;
      rd   = is_b ? b_dly_q[0] : r_dly_q[0];
      left = (rd > 0) ? rd : 0;
      if (rd < 0) set_ready(is_b, 1);
      waited = 0;
      forever begin
        @(posedge ctl.clk);
        if (gen != g || !ctl.aresetn) break;
        // DRV-RESP-TIMEOUT: the response this collector waits for has not arrived within
        // cfg.resp_timeout edges of the request's handshake (reported once, per channel)
        if (!(is_b ? vif.BVALID : vif.RVALID) && ++waited == cfg.resp_timeout)
          timeout_report("DRV-RESP-TIMEOUT", $sformatf("%s: request accepted, no %s within %0d cycles (cfg.resp_timeout)",
                                                       is_b ? "B" : "R", is_b ? "BVALID" : "RVALID", waited));
        if (is_b ? (vif.BVALID && vif.BREADY) : (vif.RVALID && vif.RREADY)) break;
        if (is_b ? vif.BVALID : vif.RVALID) begin
          if (left == 0) begin #1 if (gen == g) set_ready(is_b, 1); end
          else left--;
        end
      end
      #1;
      if (gen == g) begin
        set_ready(is_b, 0);
        if (is_b) void'(b_dly_q.pop_front()); else void'(r_dly_q.pop_front());
      end
    end
  endtask

  function void set_ready(bit is_b, bit v);
    if (is_b) vif.BREADY <= v; else vif.RREADY <= v;
  endfunction
endclass

// Publishes every AXI handshake (sampled at the rising edge, the DUT's view) and
// every edge at which ARESETn is low. Every event carries the edge at which its VALID
// was first seen: for B/R the scoreboard checks response latency and back-pressure,
// for AW/W/AR coverage measures how long the bridge stalled the request.
class br_axi_monitor extends uvm_monitor;
  `uvm_component_utils(br_axi_monitor)
  br_axi_vif_t vif;
  br_ctl_vif_t ctl;
  uvm_analysis_port #(br_axi_evt) ap;

  function new(string name, uvm_component parent); super.new(name, parent); ap = new("ap", this); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(br_axi_vif_t)::get(this, "", "axi_vif", vif)) `uvm_fatal("NOVIF", "axi_vif")
    if (!uvm_config_db#(br_ctl_vif_t)::get(this, "", "ctl_vif", ctl)) `uvm_fatal("NOVIF", "ctl_vif")
  endfunction

  function br_axi_evt mk(br_evt_kind_e k, int unsigned c);
    br_axi_evt e = br_axi_evt::type_id::create("e");
    e.kind = k; e.cycle = c;
    return e;
  endfunction

  task run_phase(uvm_phase phase);
    bit b_on, r_on, aw_on, w_on, ar_on, mid_seen, ar_wr0;
    bit rst_edge_seen = 1;   // the current reset pulse has been sampled low on a clock edge
    int unsigned b_start, r_start, aw_start, w_start, ar_start;
    fork
      forever begin                            // reset falling between edges (async assertion)
        @(negedge ctl.aresetn);
        rst_edge_seen = 0;
        if (ctl.clk == 1'b0) mid_seen = 1;   // second half of the cycle
      end
      // MON-RST-PULSE: reset reaches the scoreboard and coverage in-stream, as an EV_RST at each
      // clock edge that samples ARESETn low. A pulse released before any edge sampled it would
      // reset the DUT asynchronously (§4.1) with no EV_RST, leaving the scoreboard's model stale;
      // this environment only drives edge-spanning pulses, and this check enforces it.
      forever begin
        @(posedge ctl.aresetn);
        if (!rst_edge_seen)
          `uvm_error("MON-RST-PULSE", "ARESETn pulse released before any clock edge sampled it: no EV_RST was published for it")
        rst_edge_seen = 1;
      end
    join_none
    forever begin
      br_axi_evt e;
      int unsigned c;
      @(posedge ctl.clk);
      c = ctl.cycle;
      if (!ctl.aresetn) begin
        rst_edge_seen = 1;
        e = mk(EV_RST, c); e.rst_mid = mid_seen; mid_seen = 0;
        ap.write(e);
        b_on = 0; r_on = 0; aw_on = 0; w_on = 0; ar_on = 0;
        continue;
      end
      mid_seen = 0;
      if (vif.AWVALID && !aw_on) begin aw_on = 1; aw_start = c; end
      if (vif.WVALID  && !w_on)  begin w_on  = 1; w_start  = c; end
      if (vif.ARVALID && !ar_on) begin ar_on = 1; ar_start = c; ar_wr0 = vif.AWVALID || vif.WVALID; end
      if (vif.AWVALID && vif.AWREADY) begin
        e = mk(EV_AW, c); e.addr = vif.AWADDR; e.valid_cycle = aw_start; ap.write(e); aw_on = 0;
      end
      if (vif.WVALID && vif.WREADY) begin
        e = mk(EV_W, c); e.data = vif.WDATA; e.strb = vif.WSTRB; e.valid_cycle = w_start; ap.write(e); w_on = 0;
      end
      if (vif.ARVALID && vif.ARREADY) begin
        e = mk(EV_AR, c); e.addr = vif.ARADDR; e.valid_cycle = ar_start;
        e.wr_pending = vif.AWVALID || vif.WVALID;   // same-edge write request (write-first, MAS §8.2)
        // hold-off cause (COV-REQ cp_ar_cause): a write presented on the AR's first VALID edge
        // wins arbitration (MAS §7.3, §8.2, AMB-15); otherwise a transaction was in service (§2)
        e.ar_cause = (c == ar_start) ? 0 : ar_wr0 ? 2 : 1;
        ap.write(e); ar_on = 0;
      end
      if (vif.BVALID && !b_on) begin b_on = 1; b_start = c; end
      if (vif.RVALID && !r_on) begin r_on = 1; r_start = c; end
      if (vif.BVALID && vif.BREADY) begin
        e = mk(EV_B, c); e.resp = vif.BRESP; e.valid_cycle = b_start; ap.write(e); b_on = 0;
      end
      if (vif.RVALID && vif.RREADY) begin
        e = mk(EV_R, c); e.resp = vif.RRESP; e.data = vif.RDATA; e.valid_cycle = r_start; ap.write(e); r_on = 0;
      end
    end
  endtask
endclass

class br_axi_agent extends uvm_agent;
  `uvm_component_utils(br_axi_agent)
  uvm_sequencer #(br_axi_item) sqr;
  br_axi_driver                drv;
  br_axi_monitor               mon;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = br_axi_monitor::type_id::create("mon", this);
    sqr = uvm_sequencer#(br_axi_item)::type_id::create("sqr", this);
    drv = br_axi_driver::type_id::create("drv", this);
  endfunction
  function void connect_phase(uvm_phase phase);
    drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction
endclass
