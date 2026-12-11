// wrr_agent.sv - driver (requestors + priority sideband + reset), ack responder (the grant
// consumer), monitor, agent.

typedef virtual wrr_if #(.N(N), .PRIORITY_W(PRIORITY_W), .ID_BITS(ID_BITS)) wrr_vif_t;

// ---------------------------------------------------------------------------------------
// Ack responder: the consumer side of the grant (MAS §5 `ack`). Its own component, so it can
// be used with or without this bench's requestor driver: an active agent builds both; a
// passive agent builds it only when `has_ack_responder` is set in the config DB (a bench
// whose requestors are driven elsewhere but whose consumer is modelled here). Every cycle it
// waits ack_dly_ns after the edge, reads the settled combinational grant and drives ack for
// that same cycle according to the current mode. The requestor driver sets the mode per item
// (the item's ack_mode / ack_pct) and the idle policy between items.
// Timing: ack_dly_ns defaults to ACK_DLY_NS (wrr_pkg) and can be changed at run time with
// +ACK_DLY_NS=<n>; build_phase rejects a value that breaks 1 < ack_dly_ns and
// ack_dly_ns + GLITCH_NS < TCLK_NS (the same rule TIMING_OK states for the default), so the
// decision always falls strictly between edges after the inputs have settled. The responder
// assumes the DUT's grant is combinational and settles within ack_dly_ns - 1 ns of the input
// change (true for a zero-delay RTL; CHK-MON-RACE in wrr_if fails the run if any input moves
// in an edge's time step).
// ---------------------------------------------------------------------------------------
class wrr_ack_responder extends uvm_component;
  `uvm_component_utils(wrr_ack_responder)
  wrr_vif_t      vif;
  wrr_ack_mode_e mode = ACK_NONE;   // set by the driver each cycle
  int unsigned   pct  = 50;         // probability for ACK_RANDOM
  int unsigned   ack_dly_ns = ACK_DLY_NS;
  int unsigned   n_decided;         // cycles whose ack is already driven (the driver waits on it)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(wrr_vif_t)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "wrr_ack_responder: no virtual interface")
    void'($value$plusargs("ACK_DLY_NS=%d", ack_dly_ns));
    if (!(1 < ack_dly_ns && ack_dly_ns + GLITCH_NS < TCLK_NS))
      `uvm_fatal("CHK-TIMING", $sformatf("+ACK_DLY_NS=%0d: need 1 < ACK_DLY_NS and ACK_DLY_NS + GLITCH_NS (%0d) < TCLK_NS (%0d)",
                                         ack_dly_ns, GLITCH_NS, TCLK_NS))
  endfunction
  task run_phase(uvm_phase phase);
    vif.ack = 1'b0;
    forever begin
      @(vif.drv_cb);
      #(ack_dly_ns * 1ns);
      case (mode)
        ACK_IF_GNT: vif.ack = |vif.gnt_w;
        ACK_RANDOM: vif.ack = (|vif.gnt_w) && ($urandom_range(1, 100) <= pct);
        ACK_FORCE:  vif.ack = 1'b1;
        default:    vif.ack = 1'b0;
      endcase
      n_decided++;
    end
  endtask
endclass

class wrr_driver extends uvm_driver #(wrr_item);
  `uvm_component_utils(wrr_driver)
  wrr_vif_t         vif;
  wrr_ack_responder rsp;          // set by the agent; null when no responder is built
  int unsigned n_idle_cycles;     // cycles driven idle because no item was ready (reported)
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
    repeat (3) drive_cycle(1, '0, 0, 0, '0, ACK_NONE, 0, 0);
    // One thread owns every requestor-side pin. Each cycle either drives the next item or,
    // when no item is ready, an explicit idle cycle (drive_idle). try_next_item waits out the
    // zero-time hand-over of a sequence that issues items back to back, so an item that
    // follows immediately is never displaced by an idle cycle, and an idle cycle can never
    // overwrite the strobes of the last cycle of the previous item.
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

  // Hand this cycle's ack decision to the responder (same time step as the edge, before the
  // responder reads it at +ack_dly_ns).
  function void set_ack(wrr_ack_mode_e am, int unsigned pct);
    if (rsp != null) begin rsp.mode = am; rsp.pct = pct; end
  endfunction

  // Idle cycle (no item ready): the one-cycle strobes return to idle. prio_upt = 0 (an update
  // must not repeat); ack follows the idle_ack policy (default 0: no acceptance without a
  // responder decision). req and rst deliberately keep their last level: a requestor holds its
  // request until it is granted (MAS §6.2), and a reset commanded by the last item stays
  // asserted until the next item says otherwise (a sequence that wants req or rst released
  // between items sends an item that releases it).
  // Same timing as drive_cycle: drives 1 ns after the edge (drv_cb skew).
  task drive_idle();
    @(vif.drv_cb);
    set_ack(idle_ack, idle_ack_pct);
    vif.drv_cb.prio_upt <= 1'b0;
  endtask

  function void report_phase(uvm_phase phase);
    `uvm_info("DRV-IDLE", $sformatf("idle cycles driven between items: %0d", n_idle_cycles), UVM_LOW)
  endfunction

  // One clock: inputs change 1 ns after the edge (drv_cb skew); the responder reads the
  // settled combinational grant at +ack_dly_ns and drives ack for this same cycle. The reset
  // glitch pulse is a blocking write outside drv_cb on purpose (it must fall strictly between
  // edges). It starts only after the responder has driven this cycle's ack, so the ack
  // decision always sees the pre-glitch grant: safe while ack_dly_ns + GLITCH_NS < TCLK_NS,
  // which the responder's build_phase and TIMING_OK (wrr_pkg, a time-0 fatal in tb_top) check.
  task drive_cycle(bit r, bit [N-1:0] rq, bit upt, bit [ID_BITS-1:0] id, bit [PRIORITY_W-1:0] p,
                   wrr_ack_mode_e am, int unsigned pct, bit glitch);
    int unsigned decided;
    @(vif.drv_cb);
    set_ack(am, pct);
    decided = (rsp != null) ? rsp.n_decided : 0;
    vif.drv_cb.rst      <= r;
    vif.drv_cb.req      <= rq;
    vif.drv_cb.prio_upt <= upt;
    vif.drv_cb.prio_id  <= id;
    vif.drv_cb.prio     <= p;
    if (glitch) begin
      // A 2 ns pulse on rst that covers no rising edge. With r = 0 it goes high (a reset
      // glitch); with r = 1 it goes low inside an asserted reset (a dropout). A synchronous
      // reset (MAS §10.2) sees neither: the first must change no state, the second must not
      // end or restart the reset. The pulse always ends by restoring the commanded level r.
      if (rsp != null) wait (rsp.n_decided != decided);
      else             #(ACK_DLY_NS * 1ns);
      vif.rst = !r; #(GLITCH_NS * 1ns); vif.rst = r;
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
      t.rst_lo_glitch = vif.mon_cb.rst_seen_lo && vif.mon_cb.rst;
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
      t.rst_lo_glitch = vif.rst_seen_lo && vif.rst;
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
  wrr_ack_responder         rsp;
  // Build the ack responder: always in an active agent; in a passive agent only when the
  // config DB sets has_ack_responder (requestors driven elsewhere, consumer modelled here).
  bit                       has_ack_responder = 0;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  // Passive reuse (UVM_PASSIVE, e.g. at SoC level): only the monitor is built, plus the ack
  // responder if has_ack_responder is set. Without it nothing here drives ack; the real
  // consumer of the grant drives it, and the monitor, scoreboard and SVA then check that
  // consumer's ack exactly as they check this bench's.
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = wrr_monitor::type_id::create("mon", this);
    void'(uvm_config_db#(bit)::get(this, "", "has_ack_responder", has_ack_responder));
    if (get_is_active() == UVM_ACTIVE || has_ack_responder)
      rsp = wrr_ack_responder::type_id::create("rsp", this);
    if (get_is_active() == UVM_ACTIVE) begin
      sqr = uvm_sequencer#(wrr_item)::type_id::create("sqr", this);
      drv = wrr_driver::type_id::create("drv", this);
    end
  endfunction
  function void connect_phase(uvm_phase phase);
    if (get_is_active() == UVM_ACTIVE) begin
      drv.seq_item_port.connect(sqr.seq_item_export);
      drv.rsp = rsp;
    end
  endfunction
endclass
