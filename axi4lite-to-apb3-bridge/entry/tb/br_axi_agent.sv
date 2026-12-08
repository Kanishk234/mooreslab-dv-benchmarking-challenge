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
//     single-outstanding bridge must back-pressure (MAS §2).
// Timing: every drive happens 1 ns after a rising edge; handshakes are judged on the
// values at the rising edge. VALID is held until its handshake and the payload changes
// only after it; payload pins carry random data while VALID is low.
// Reset awareness: asserting reset (an in-flight reset item or BR_RESET) immediately
// drops every VALID and READY, flushes both response FIFOs and makes all waits return,
// so no VALID is seen at an edge where ARESETn is low (checked by M_NO_VALID_IN_RESET).

typedef virtual axi4lite_if #(.ADDR_WIDTH(32), .DATA_WIDTH(DW)) br_axi_vif_t;
typedef virtual apb3_if     #(.ADDR_WIDTH(32), .DATA_WIDTH(DW)) br_apb_vif_t;
typedef virtual br_ctl_if                                       br_ctl_vif_t;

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

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(br_axi_vif_t)::get(this, "", "axi_vif", vif)) `uvm_fatal("NOVIF", "axi_vif")
    if (!uvm_config_db#(br_ctl_vif_t)::get(this, "", "ctl_vif", ctl)) `uvm_fatal("NOVIF", "ctl_vif")
    if (!uvm_config_db#(br_env_cfg)::get(this, "", "cfg", cfg))       `uvm_fatal("NOCFG", "cfg")
  endfunction

  task run_phase(uvm_phase phase);
    idle_bus();
    ctl.aresetn = 1'b0;                        // power-on reset, 5 edges (MAS §4.1)
    repeat (5) @(posedge ctl.clk);
    #1 ctl.aresetn = 1'b1;
    fork collect(1); collect(0); join_none
    forever begin
      seq_item_port.get_next_item(req);
      `uvm_info("DRV", req.convert2string(), UVM_HIGH)
      do_item(req);
      seq_item_port.item_done();
    end
  endtask

  task tick(); @(posedge ctl.clk); #1; endtask

  function void idle_bus();
    vif.AWVALID = 0; vif.WVALID = 0; vif.ARVALID = 0; vif.BREADY = 0; vif.RREADY = 0;
    vif.AWADDR = $urandom; vif.ARADDR = $urandom; vif.WDATA = {$urandom, $urandom}; vif.WSTRB = $urandom;
  endfunction

  // Assert reset now: bus idle, response FIFOs flushed, collectors released.
  function void assert_reset();
    ctl.aresetn = 1'b0;
    idle_bus();
    b_dly_q.delete(); r_dly_q.delete();
    gen++;
  endfunction

  // FIFO waits poll once per cycle: collectors at edge + 1 ns, issue at edge + 2 ns (after
  // a collector has popped the response taken at that edge), so a blocking master still
  // issues its next request in the cycle after the response handshake.
  task issue_poll(); @(posedge ctl.clk); #2; endtask

  function int unsigned in_flight(); return b_dly_q.size() + r_dly_q.size(); endfunction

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
            if (!abort) case (it.kind)
              BR_WRITE: issue_write(it.addr, it.data, it.strb, it.aw_delay, it.w_delay, it.resp_delay);
              BR_READ:  issue_read(it.addr, it.ar_delay, it.resp_delay);
              BR_RACE:  fork
                          issue_write(it.addr, it.data, it.strb, it.aw_delay, it.w_delay, it.resp_delay);
                          issue_read(it.raddr, it.ar_delay, it.resp_delay);
                        join
              default: ;
            endcase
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

  task drive_aw(bit [31:0] a, int unsigned dly);
    repeat (dly) begin if (abort) return; tick(); end
    if (abort) return;
    vif.AWADDR = a; vif.AWVALID = 1;
    do @(posedge ctl.clk); while (!vif.AWREADY && !abort);
    #1 if (!abort) begin vif.AWVALID = 0; vif.AWADDR = $urandom; end
  endtask

  task drive_w(bit [DW-1:0] d, bit [SW-1:0] s, int unsigned dly);
    repeat (dly) begin if (abort) return; tick(); end
    if (abort) return;
    vif.WDATA = d; vif.WSTRB = s; vif.WVALID = 1;
    do @(posedge ctl.clk); while (!vif.WREADY && !abort);
    #1 if (!abort) begin vif.WVALID = 0; vif.WDATA = {$urandom, $urandom}; vif.WSTRB = $urandom; end
  endtask

  task drive_ar(bit [31:0] a, int unsigned dly);
    repeat (dly) begin if (abort) return; tick(); end
    if (abort) return;
    vif.ARADDR = a; vif.ARVALID = 1;
    do @(posedge ctl.clk); while (!vif.ARREADY && !abort);
    #1 if (!abort) begin vif.ARVALID = 0; vif.ARADDR = $urandom; end
  endtask

  // Response collector for B (is_b = 1) or R. Policy rd < 0: READY high before VALID
  // arrives; rd = n: READY rises n cycles after VALID is first seen (back-pressure).
  task collect(bit is_b);
    forever begin
      int          rd, left;
      int unsigned g;
      // Poll at edge + 2 ns: issue_write/issue_read push at edge + 1 ns (after the handshake
      // edge), so the poll always sees a push from the same cycle and READY for a rd < 0 policy
      // is up before the next edge (no one-cycle-late early READY).
      while ((is_b ? b_dly_q.size() : r_dly_q.size()) == 0) begin @(posedge ctl.clk); #2; end
      g    = gen;
      rd   = is_b ? b_dly_q[0] : r_dly_q[0];
      left = (rd > 0) ? rd : 0;
      if (rd < 0) set_ready(is_b, 1);
      forever begin
        @(posedge ctl.clk);
        if (gen != g || !ctl.aresetn) break;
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
    if (is_b) vif.BREADY = v; else vif.RREADY = v;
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
    bit b_on, r_on, aw_on, w_on, ar_on, mid_seen;
    int unsigned b_start, r_start, aw_start, w_start, ar_start;
    fork
      forever begin                            // reset falling between edges (async assertion)
        @(negedge ctl.aresetn);
        if (ctl.clk == 1'b0) mid_seen = 1;   // second half of the cycle
      end
    join_none
    forever begin
      br_axi_evt e;
      int unsigned c;
      @(posedge ctl.clk);
      c = ctl.cycle;
      if (!ctl.aresetn) begin
        e = mk(EV_RST, c); e.rst_mid = mid_seen; mid_seen = 0;
        ap.write(e);
        b_on = 0; r_on = 0; aw_on = 0; w_on = 0; ar_on = 0;
        continue;
      end
      mid_seen = 0;
      if (vif.AWVALID && !aw_on) begin aw_on = 1; aw_start = c; end
      if (vif.WVALID  && !w_on)  begin w_on  = 1; w_start  = c; end
      if (vif.ARVALID && !ar_on) begin ar_on = 1; ar_start = c; end
      if (vif.AWVALID && vif.AWREADY) begin
        e = mk(EV_AW, c); e.addr = vif.AWADDR; e.valid_cycle = aw_start; ap.write(e); aw_on = 0;
      end
      if (vif.WVALID && vif.WREADY) begin
        e = mk(EV_W, c); e.data = vif.WDATA; e.strb = vif.WSTRB; e.valid_cycle = w_start; ap.write(e); w_on = 0;
      end
      if (vif.ARVALID && vif.ARREADY) begin
        e = mk(EV_AR, c); e.addr = vif.ARADDR; e.valid_cycle = ar_start; ap.write(e); ar_on = 0;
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
