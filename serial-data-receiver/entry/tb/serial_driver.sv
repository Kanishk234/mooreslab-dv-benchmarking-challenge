// serial_driver.sv - input-line driver (BFM) of serial_in_agent
//
// REQ trace: drives the line protocol of MAS §2.1/§5.4 (REQ-FRM-01..04): start bit, D0..D7 LSB
// first, odd parity, stop bit, one bit per clock; mid-frame resets and sub-cycle reset glitches
// placed by frame bit (REQ-RST-*). The power-on reset is serial_rst_driver's (reset agent).
//------------------------------------------------------------------------------
// Driver: one serial bit per clock, LSB first, driven after the edge (drv_cb).
//------------------------------------------------------------------------------
class serial_driver extends uvm_driver #(serial_item);
  `uvm_component_utils(serial_driver)
  virtual serial_if vif;
  // Idle-high cycles the driver inserted because no item was pending (try_next_item null).
  // Reported in report_phase, so a sequence that breaks the zero-time contract below (and
  // so turns an intended gap-0 pair into gap 1) is visible in the log, not silent.
  int unsigned n_null_idle, n_items;
  int unsigned n_glitch;  // sub-cycle reset pulses driven (TS-07 requires them, CHK-GLITCH-STIM)
  bit          in_seq;   // an item has been driven and the sequence has not gone idle yet
  bit          null_since_item;  // an idle cycle was inserted (no item pending) since the last item
  int unsigned n_gap0_broken;    // DRV-GAP0: gap-0 frames that the inserted idle turned into gap >= 1

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual serial_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "serial_driver: no virtual interface")
  endfunction

  // Reset pin ownership (RST-OWN). By default this driver owns reset after the reset agent's
  // power-on reset (por_done) and drives every mid-frame reset itself; the pin must then hold, at
  // each edge, the value this driver put on it in the previous cycle (drv_rst_last), otherwise a
  // second writer is on the pin and the run fails. With +RST_EXTERNAL another block owns reset
  // after power-on (here: serial_rst_driver's +RST_EXT_PULSES pulses): this driver never writes
  // reset, and when it sees reset high at an edge it abandons the item in flight and holds the
  // line idle-high until reset is released (n_ext_abort), since a reset cancels the frame anyway.
  bit          own_reset = 1'b1;
  bit          drv_rst_last;      // reset value this driver drove in the previous cycle
  bit          ext_rst_seen;      // external mode: reset seen high at the last edge
  int unsigned n_ext_abort, n_own_err, n_ext_tail, n_ext_idle;   // n_ext_tail: resets caught at an item's end; n_ext_idle: in an inserted idle cycle
  uvm_event    por_done;
  // +AMB01_START (study only, see serial_predictor): the start bit is driven for two clocks, the
  // stimulus a separate START clock that ignores the line needs (AMB-01 alternative reading).
  bit          amb01_start = `SER_STUDY_ARG("AMB01_START");

  // Drive one clock cycle: values change 1ns after this edge, DUT captures them at the next edge.
  task drive_cycle(bit rst, bit b);
    @(vif.drv_cb);
    check_reset_owner();
    if (own_reset) begin
      vif.drv_cb.reset <= rst;
      drv_rst_last = rst;
    end else if (rst)
      `uvm_error("RST-OWN", "an item asks for a reset, but reset is owned by another block (+RST_EXTERNAL)")
    // External mode: from the edge that sees reset high, the line is idle-high at once. The item's
    // bit is not presented, so after a 1-edge pulse the DUT never samples a stale frame bit (a
    // stale 0 would read as a start bit); the caller then abandons the item (ext_abort).
    vif.drv_cb.in    <= ext_abort() ? 1'b1 : b;
  endtask

  // At an edge (before this cycle's drive lands, DRV_SKEW_NS later): no line stimulus before the
  // power-on reset was released, and the pin holds what its owner drove.
  function void check_reset_owner();
    if (!por_done.is_on())
      `uvm_fatal("RST-OWN", "line driver active before the reset agent released the power-on reset (por_done)")
    if (own_reset) begin
      if (vif.reset !== drv_rst_last) begin
        n_own_err++;
        `uvm_error("RST-OWN", $sformatf("reset=%b at the edge, but this driver drove %b: another block is writing the reset pin",
                                        vif.reset, drv_rst_last))
      end
    end else ext_rst_seen = (vif.reset !== 1'b0);
  endfunction

  // Clock period, measured from two rising edges by a background process started at the top
  // of run_phase (it does not delay the stimulus). The reset glitch below is placed from it.
  realtime clk_period;

  task measure_clk_period();
    realtime t0;
    @(posedge vif.clk); t0 = $realtime;
    @(posedge vif.clk); clk_period = $realtime - t0;
  endtask

  // REQ-RST-01: one cycle in which reset rises at 30 % of the clock period after the edge and
  // falls at 70 %, so it lies strictly between two rising edges and no edge ever samples it
  // high, whatever the clock period (it also stays clear of the drv_cb output skew,
  // serial_if.DRV_SKEW_NS). A synchronous reset (MAS §5.2 "synchronous reset", §10.2) must ignore it: the frame
  // in flight completes, and the predictor (which models reset only as sampled at an edge)
  // expects exactly that.
  // The pulse is written to vif.reset directly, with blocking assignments, on purpose: a
  // clocking-block drive (vif.drv_cb.reset <= ...) only takes effect at a clock edge, so it
  // cannot place a pulse between two edges. This is the one off-edge drive in the bench; every
  // other input change goes through drv_cb.
  task drive_cycle_glitch(bit b);
    @(vif.drv_cb);
    check_reset_owner();
    if (!own_reset)
      `uvm_fatal("RST-OWN", "a sub-cycle reset glitch was requested, but reset is owned by another block (+RST_EXTERNAL)")
    vif.drv_cb.reset <= 1'b0;
    drv_rst_last = 1'b0;
    vif.drv_cb.in    <= b;
    if (clk_period <= 0)
      `uvm_fatal("GLITCH-PERIOD", "reset glitch requested before the clock period was measured")
    if (0.3 * clk_period <= vif.DRV_SKEW_NS)
      `uvm_fatal("GLITCH-PERIOD", $sformatf("clock period %0t too short to place a glitch after the drv_cb skew (%0.1f ns)", clk_period, vif.DRV_SKEW_NS))
    #(0.3 * clk_period);
    // GLITCH-WINDOW: the drv_cb drive of reset=0 above has landed (it is applied DRV_SKEW_NS
    // after the edge, before this point), so no clocking-block reset drive is pending inside
    // the pulse and nothing but this task touches reset until the next edge.
    if (vif.reset !== 1'b0)
      `uvm_error("GLITCH-WINDOW", $sformatf("reset=%b at the start of the glitch window: a drv_cb drive is still pending", vif.reset))
    vif.reset = 1'b1;
    #(0.4 * clk_period) vif.reset = 1'b0;
    n_glitch++;
  endtask

  task run_phase(uvm_phase phase);
    fork measure_clk_period(); join_none
    // Power-on reset (MAS §10.3) is the reset agent's job (tb/serial_rst_driver.sv): it holds
    // reset for 4 edges with the line idle-high (the interface's initial level) and releases it.
    // No item is taken before that release, which serial_rst_driver announces as "por_done".
    // External reset owner: +RST_EXTERNAL, or a test that sets "rst_ext_pulses" > 0 in the
    // config DB (serial_ext_reset_test, TS-07d), which gives reset to the reset agent.
    begin
      int unsigned n_cfg_pulses = 0;
      void'(uvm_config_db#(int unsigned)::get(this, "", "rst_ext_pulses", n_cfg_pulses));
      own_reset = !$test$plusargs("RST_EXTERNAL") && n_cfg_pulses == 0;
    end
    por_done  = uvm_event_pool::get_global("por_done");
    // Local bound on the wait (the global WATCHDOG in tb_top is the backstop): the reset agent
    // releases power-on reset after 4 edges, so 1000 edges without por_done means it never will.
    // The inner fork isolates disable fork from measure_clk_period above.
    fork begin
      fork
        por_done.wait_on();
        begin
          repeat (1000) @(vif.drv_cb);
          `uvm_fatal("POR-TIMEOUT", "no por_done from the reset agent within 1000 clock edges: power-on reset was never released")
        end
      join_any
      disable fork;
    end join
    forever begin
      // Pins are never left holding an item's last level: when no item is pending at a clock,
      // the driver releases reset and drives the idle-high line for that cycle. So a
      // mid-frame reset lasts exactly reset_cycles, and a stalled sequence sees an idle line.
      // Sequence contract: sequences generate items in zero simulation time (no delays inside
      // body() between items), so try_next_item returns null only when the sequence is done or
      // deliberately idle. Back-to-back items are then driven on consecutive cycles, and a null
      // costs exactly one idle-high cycle (never a held level).
      seq_item_port.try_next_item(req);
      if (req == null) begin
        if (in_seq)
          `uvm_info("DRV-IDLE", "no item pending: one idle-high cycle inserted", UVM_HIGH)
        n_null_idle++;
        if (in_seq) null_since_item = 1;
        drive_cycle(1'b0, 1'b1);
        // An external reset sampled during this inserted idle cycle must not reach the next
        // item as a stale flag (it would abandon that item before it drives a bit): hold the
        // line idle-high until release here, as the item-tail path below does.
        if (ext_abort()) begin
          n_ext_idle++;
          wait_ext_release();
        end
        continue;
      end
      // DRV-GAP0 (sequence contract above, enforced): a frame requested back-to-back
      // (idle_before == 0) after the driver had to insert an idle cycle was not delivered at
      // gap 0, so the scenario it was written for did not happen. The predictor still models
      // the line as driven, so this is a stimulus error, not a DUT error, and it fails the run.
      if (req.kind == SER_FRAME && req.idle_before == 0 && null_since_item) begin
        n_gap0_broken++;
        `uvm_error("DRV-GAP0", "a gap-0 frame was preceded by an inserted idle cycle: the sequence did not produce it in zero time")
      end
      null_since_item = 0;
      n_items++; in_seq = 1;
      `uvm_info("DRV", req.convert2string(), UVM_HIGH)
      case (req.kind)
        SER_FRAME: drive_frame(req);
        // Every item kind stops at an external reset (ext_abort, +RST_EXTERNAL only): the rest of
        // the item is dropped and the line is held idle-high until release (ext_hold).
        SER_IDLE:  for (int i = 0; i < req.cycles; i++) begin
                     if (ext_abort()) begin ext_hold(); break; end
                     drive_cycle(1'b0, req.line_level);
                   end
        SER_RESET: for (int i = 0; i < req.cycles; i++)    // reset_toggle: line flips every cycle under reset
                     drive_cycle(1'b1, req.reset_toggle ? req.line_level ^ i[0] : req.line_level);
        SER_RAW:   for (int i = 0; i < req.raw_len; i++) begin
                     if (ext_abort()) begin ext_hold(); break; end
                     drive_cycle(1'b0, req.raw_bits[i]);
                   end
      endcase
      // An external reset sampled on the item's last cycle (or during a SER_RESET item) leaves
      // ext_rst_seen set after the item has been driven in full. Hold the line idle-high until
      // release here, before item_done, so the stale flag can never abort the next item before
      // it drives a single bit. Not counted as an abandoned item: this one was driven completely.
      if (ext_abort()) begin
        n_ext_tail++;
        wait_ext_release();
      end
      seq_item_port.item_done();
    end
  endtask

  function void report_phase(uvm_phase phase);
    `uvm_info("DRV", $sformatf("items driven=%0d, idle-high cycles inserted with no item pending=%0d (end-of-test idle included), sub-cycle reset glitches=%0d, gap-0 frames broken by an inserted idle=%0d, reset owner=%s, external-reset aborts=%0d, reset ownership errors=%0d",
                               n_items, n_null_idle, n_glitch, n_gap0_broken, own_reset ? string'("line driver") : string'("external"), n_ext_abort, n_own_err), UVM_NONE)
    `uvm_info("DRV", $sformatf("external resets sampled on an item's last cycle, held before the next item=%0d; in an inserted idle cycle, held before the next item=%0d", n_ext_tail, n_ext_idle), UVM_NONE)
  endfunction

  // start(0) D0..D7 P stop ; optional reset replacing bit N ; optional break after bad stop
  task drive_frame(serial_item t);
    for (int k = 0; k < int'(t.idle_before); k++) begin  // glitch_at_bit 11: pulse in the last idle cycle
      if (ext_abort()) begin ext_hold(); return; end
      if (t.glitch_at_bit == 11 && k == int'(t.idle_before) - 1) drive_cycle_glitch(1'b1);
      else                                                    drive_cycle(1'b0, 1'b1);
    end
    for (int i = 0; i <= 10; i++) begin
      if (ext_abort()) begin ext_hold(); return; end
      if (i == t.reset_at_bit) begin
        repeat (t.reset_cycles) drive_cycle(1'b1, t.frame_bit(i));
        return;  // frame abandoned by reset; the next item, or the idle cycle above, releases it
      end
      // ser_line_parity_next: the parity bit is driven next and the stop bit is this item's last
      // cycle. serial_rst_driver aims TS-07d's first external pulse at it, so the pulse is first
      // seen on the stop-bit edge (the end-of-item hold, n_ext_tail, is then exercised every run).
      if (i == 9) uvm_event_pool::get_global("ser_line_parity_next").trigger();
      if (i == 0 && amb01_start) drive_cycle(1'b0, 1'b0);   // AMB-01 study only: first of two start-bit clocks
      if (i == t.glitch_at_bit) drive_cycle_glitch(t.frame_bit(i));   // observed by serial_in_monitor (glitch_ap)
      else                      drive_cycle(1'b0, t.frame_bit(i));
    end
    for (int k = 0; k < int'(t.break_cycles); k++) begin
      if (ext_abort()) begin ext_hold(); return; end
      if (t.glitch_at_bit == 12 && k == 0) drive_cycle_glitch(1'b0);   // glitch code 12: WAIT_STOP, line break
      else                                 drive_cycle(1'b0, 1'b0);
    end
    // glitch code 13: one idle-high cycle after a parity-error frame's good stop bit, which is the
    // cycle the spec FSM spends in WAIT_STOP (MAS §6) before that high sample returns it to IDLE
    if (t.glitch_at_bit == 13) begin
      if (ext_abort()) begin ext_hold(); return; end
      drive_cycle_glitch(1'b1);
    end
  endtask

  // External-reset mode (+RST_EXTERNAL): reset seen high at the last edge abandons the frame in
  // flight; the line is held idle-high until reset is released, then the next item starts.
  task automatic ext_hold();
    n_ext_abort++;
    `uvm_info("DRV-EXTRST", "reset asserted by another block: frame abandoned, line held idle-high", UVM_HIGH)
    wait_ext_release();
  endtask

  // Hold the line idle-high until the external reset is released, with a local bound: a reset
  // owner that never releases fails here (DRV-EXTHOLD) instead of waiting for the global
  // watchdog. The bound is far above any pulse the reset agent drives (1-3 cycles).
  localparam int unsigned EXT_HOLD_MAX = 10000;
  task automatic wait_ext_release();
    int unsigned n = 0;
    while (ext_rst_seen) begin
      drive_cycle(1'b0, 1'b1);
      if (++n > EXT_HOLD_MAX)
        `uvm_fatal("DRV-EXTHOLD", $sformatf("external reset held for more than %0d edges: the reset owner never released it", EXT_HOLD_MAX))
    end
  endtask
  function bit ext_abort();
    return !own_reset && ext_rst_seen;
  endfunction
endclass
