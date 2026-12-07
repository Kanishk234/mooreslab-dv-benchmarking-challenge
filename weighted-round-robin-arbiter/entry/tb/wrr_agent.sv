// wrr_agent.sv - driver (requestors + priority sideband + reactive ack responder),
// monitor, agent.

typedef virtual wrr_if #(.N(N), .PRIORITY_W(PRIORITY_W), .ID_BITS(ID_BITS)) wrr_vif_t;

class wrr_driver extends uvm_driver #(wrr_item);
  `uvm_component_utils(wrr_driver)
  wrr_vif_t vif;
  bit       busy;   // an item is being driven (set from get_next_item to item_done)

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(wrr_vif_t)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "wrr_driver: no virtual interface")
  endfunction

  task run_phase(uvm_phase phase);
    // Power-on reset (MAS §10.3): 3 cycles, no requests, no updates.
    vif.ack = 0;
    repeat (3) drive_cycle(1, '0, 0, 0, '0, ACK_NONE, 0, 0);
    fork idle_guard(); join_none
    forever begin
      seq_item_port.get_next_item(req);
      busy = 1;
      `uvm_info("DRV", req.convert2string(), UVM_HIGH)
      for (int c = 0; c < req.cycles; c++)
        drive_cycle(req.rst, req.req, (c == 0) && req.prio_upt, req.prio_id, req.prio,
                    req.ack_mode, req.ack_pct, (c == 0) && req.rst_glitch);
      seq_item_port.item_done();
      busy = 0;
    end
  endtask

  // Idle between items. Sequences hand over the next item in zero time, so busy is normally
  // set again before the next edge and this thread does nothing. If no item is being driven
  // in a cycle (a sequence that consumes time between items, or the end of the run), the
  // one-cycle strobes return to idle: prio_upt = 0 (an update must not repeat) and ack = 0
  // (no acceptance without a responder decision). req and rst keep their last level: a
  // requestor holds its request until it is granted (MAS §6.2). The check runs at
  // +ACK_DLY_NS, after drive_cycle has issued that cycle's drives, so it never races them.
  task idle_guard();
    forever begin
      @(vif.drv_cb);
      #(ACK_DLY_NS);
      if (!busy) begin
        vif.prio_upt = 1'b0;
        vif.ack      = 1'b0;
      end
    end
  endtask

  // One clock: inputs change 1 ns after the edge (drv_cb skew); the responder reads the
  // settled combinational grant at +ACK_DLY_NS and drives ack for this same cycle.
  task drive_cycle(bit r, bit [N-1:0] rq, bit upt, bit [ID_BITS-1:0] id, bit [PRIORITY_W-1:0] p,
                   wrr_ack_mode_e am, int unsigned pct, bit glitch);
    @(vif.drv_cb);
    vif.drv_cb.rst      <= r;
    vif.drv_cb.req      <= rq;
    vif.drv_cb.prio_upt <= upt;
    vif.drv_cb.prio_id  <= id;
    vif.drv_cb.prio     <= p;
    #(ACK_DLY_NS);
    case (am)
      ACK_IF_GNT: vif.ack = |vif.gnt_w;
      ACK_NONE:   vif.ack = 1'b0;
      ACK_RANDOM: vif.ack = (|vif.gnt_w) && ($urandom_range(1, 100) <= pct);
      ACK_FORCE:  vif.ack = 1'b1;
    endcase
    if (glitch && !r) begin
      // A 2 ns reset pulse that covers no rising edge. A synchronous reset (MAS §10.2)
      // never sees it; any state change it causes is a bug. The pulse ends by restoring the
      // commanded level r, and is skipped when a real reset is commanded (it would be a no-op
      // and must never cancel the commanded reset).
      vif.rst = 1'b1; #(GLITCH_NS); vif.rst = r;
    end
  endtask
endclass

class wrr_monitor extends uvm_monitor;
  `uvm_component_utils(wrr_monitor)
  wrr_vif_t vif;
  uvm_analysis_port #(wrr_cycle_item) ap;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap = new("ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(wrr_vif_t)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "wrr_monitor: no virtual interface")
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      wrr_cycle_item t;
      // Sample at the rising edge, in the active region: DUT flops update in the NBA
      // region and every testbench drive happens >= 1 ns after the edge, so these are
      // the values the DUT captures at this edge (same as a #1step clocking input).
      // The local simulator (v5.049) returned zeros for mon_cb inputs of this parameterized virtual
      // interface, so the pins are read directly (see README "Simulator notes").
      @(posedge vif.clk);
      t = wrr_cycle_item::type_id::create("t");
      t.cycle    = vif.cycle;
      t.rst      = vif.rst;
      t.req      = vif.req;
      t.ack      = vif.ack;
      t.prio_upt = vif.prio_upt;
      t.prio_id  = vif.prio_id;
      t.prio     = vif.prio;
      t.gnt_w    = vif.gnt_w;    // 4-state copy (wrr_cycle_item fields are logic)
      t.gnt_id   = vif.gnt_id;
      // rst rose and fell inside the cycle that ends at this edge (wrr_if detector, read
      // before the interface clears it in the NBA region of this edge)
      t.rst_glitch = vif.rst_seen_hi && !vif.rst;
      ap.write(t);
    end
  endtask
endclass

class wrr_agent extends uvm_agent;
  `uvm_component_utils(wrr_agent)
  uvm_sequencer #(wrr_item) sqr;
  wrr_driver                drv;
  wrr_monitor               mon;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = wrr_monitor::type_id::create("mon", this);
    if (get_is_active() == UVM_ACTIVE) begin
      sqr = uvm_sequencer#(wrr_item)::type_id::create("sqr", this);
      drv = wrr_driver::type_id::create("drv", this);
    end
  endfunction
  function void connect_phase(uvm_phase phase);
    if (get_is_active() == UVM_ACTIVE) drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction
endclass
