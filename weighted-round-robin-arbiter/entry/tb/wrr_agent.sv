// wrr_agent.sv - driver (requestors + priority sideband + reactive ack responder),
// monitor, agent.

typedef virtual wrr_if #(.N(N), .PRIORITY_W(PRIORITY_W), .ID_BITS(ID_BITS)) wrr_vif_t;

class wrr_driver extends uvm_driver #(wrr_item);
  `uvm_component_utils(wrr_driver)
  wrr_vif_t vif;
  int unsigned n_idle_cycles;   // cycles driven idle because no item was ready (reported)
  // Idle-cycle ack policy (configurable responder behaviour between items):
  //   +IDLE_ACK=none   (default) ack = 0: no acceptance without an item's ack decision, so a
  //                    grant shown during an idle cycle is held (implicit back-pressure)
  //   +IDLE_ACK=if_gnt ack follows the grant: the consumer keeps accepting between items
  //   +IDLE_ACK=random ack follows the grant with the probability +IDLE_ACK_PCT=<n> (default 50)
  // The scoreboard and SVA check every cycle whatever the policy; no test depends on idle acks.
  wrr_ack_mode_e idle_ack = ACK_NONE;
  int unsigned   idle_ack_pct = 50;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(wrr_vif_t)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "wrr_driver: no virtual interface")
    begin
      string pol = "none";
      void'($value$plusargs("IDLE_ACK=%s", pol));
      void'($value$plusargs("IDLE_ACK_PCT=%d", idle_ack_pct));
      case (pol)
        "none":   idle_ack = ACK_NONE;
        "if_gnt": idle_ack = ACK_IF_GNT;
        "random": idle_ack = ACK_RANDOM;
        default:  `uvm_fatal("IDLE-ACK", $sformatf("+IDLE_ACK=%s: use none, if_gnt or random", pol))
      endcase
      if (pol != "none") `uvm_info("IDLE-ACK", $sformatf("idle-cycle ack policy: %s (%0d %%)", pol, idle_ack_pct), UVM_NONE)
    end
  endfunction

  task run_phase(uvm_phase phase);
    // Power-on reset (MAS §10.3): 3 cycles, no requests, no updates.
    vif.ack = 0;
    repeat (3) drive_cycle(1, '0, 0, 0, '0, ACK_NONE, 0, 0);
    // One thread owns every pin. Each cycle either drives the next item or, when no item is
    // ready, an explicit idle cycle (drive_idle). try_next_item waits out the zero-time
    // hand-over of a sequence that issues items back to back, so an item that follows
    // immediately is never displaced by an idle cycle, and an idle cycle can never overwrite
    // the strobes of the last cycle of the previous item (the race a separate guard thread
    // had at edge + ACK_DLY_NS).
    forever begin
      seq_item_port.try_next_item(req);
      if (req == null) begin
        drive_idle();
        n_idle_cycles++;
        continue;
      end
      `uvm_info("DRV", req.convert2string(), UVM_HIGH)
      for (int c = 0; c < req.cycles; c++)
        drive_cycle(req.rst, req.req, (c == 0) && req.prio_upt, req.prio_id, req.prio,
                    req.ack_mode, req.ack_pct, (c == 0) && req.rst_glitch);
      seq_item_port.item_done();
    end
  endtask

  // Idle cycle (no item ready): the one-cycle strobes return to idle. prio_upt = 0 (an update
  // must not repeat); ack follows the idle_ack policy (default 0: no acceptance without a
  // responder decision). req and rst keep their last level: a requestor holds its request
  // until it is granted (MAS §6.2).
  // Same timing as drive_cycle: drives 1 ns after the edge, ack at +ACK_DLY_NS.
  // ack (and the glitch rst pulse in drive_cycle) are blocking writes outside drv_cb on
  // purpose: ack must react to the grant shown after this edge, and a glitch must fall
  // strictly between edges. Both are safe only while 1 < ACK_DLY_NS and
  // ACK_DLY_NS + GLITCH_NS < TCLK_NS: TIMING_OK (wrr_pkg, a time-0 fatal in tb_top) and
  // CHK-MON-RACE (wrr_if) enforce that, so any change to TCLK_NS / ACK_DLY_NS / GLITCH_NS
  // must keep those guards true (they fail the run if not).
  task drive_idle();
    @(vif.drv_cb);
    vif.drv_cb.prio_upt <= 1'b0;
    #(ACK_DLY_NS);
    case (idle_ack)
      ACK_IF_GNT: vif.ack = |vif.gnt_w;
      ACK_RANDOM: vif.ack = (|vif.gnt_w) && ($urandom_range(1, 100) <= idle_ack_pct);
      default:    vif.ack = 1'b0;
    endcase
  endtask

  function void report_phase(uvm_phase phase);
    `uvm_info("DRV-IDLE", $sformatf("idle cycles driven between items: %0d", n_idle_cycles), UVM_LOW)
  endfunction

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
      // Sample through the monitor clocking block: #1step inputs at the rising edge, i.e. the
      // values the DUT flops capture at this edge. CHK-MON-CB (wrr_if) cross-checks every
      // sample against the pins, TIMING_OK (wrr_pkg, time 0) proves the bench drives only
      // >= 1 ns after an edge, and CHK-MON-RACE (wrr_if) fails the run if any input changes in
      // an edge's time step. +define+WRR_MON_PINS reads the pins directly instead (same values
      // under those guards; kept for simulators without clocking-block support).
      t = wrr_cycle_item::type_id::create("t");
`ifndef WRR_MON_PINS
      @(vif.mon_cb);
      t.cycle    = vif.mon_cb.cycle;
      t.rst      = vif.mon_cb.rst;
      t.req      = vif.mon_cb.req;
      t.ack      = vif.mon_cb.ack;
      t.prio_upt = vif.mon_cb.prio_upt;
      t.prio_id  = vif.mon_cb.prio_id;
      t.prio     = vif.mon_cb.prio;
      t.gnt_w    = vif.mon_cb.gnt_w;
      t.gnt_id   = vif.mon_cb.gnt_id;
      // rst rose and fell inside the cycle that ends at this edge: the wrr_if detector's pre-edge
      // value, sampled by mon_cb like every other field (the interface clears it at this edge)
      t.rst_glitch = vif.mon_cb.rst_seen_hi && !vif.mon_cb.rst;
`else
      @(posedge vif.clk);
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
`endif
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
  // Passive reuse (UVM_PASSIVE, e.g. at SoC level): only the monitor is built. The driver is
  // also this bench's ack responder, so in passive mode nothing here drives ack; the real
  // consumer of the grant must drive it, and the monitor, scoreboard and SVA then check that
  // consumer's ack exactly as they check this bench's.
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
