// serial_driver.sv - input-line driver (BFM) of serial_in_agent
//
// REQ trace: drives the line protocol of MAS §2.1/§5.4 (REQ-FRM-01..04): start bit, D0..D7 LSB
// first, odd parity, stop bit, one bit per clock; power-on and mid-frame reset (REQ-RST-*).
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

  // Drive one clock cycle: values change 1ns after this edge, DUT captures them at the next edge.
  task drive_cycle(bit rst, bit b);
    @(vif.drv_cb);
    vif.drv_cb.reset <= rst;
    vif.drv_cb.in    <= b;
  endtask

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
    vif.drv_cb.reset <= 1'b0;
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
`ifdef SER_LATE_RST
    // 4-state sign-off (testplan TS-10): reset unknown for 5 edges, so the outputs really
    // start as X and A_KNOWN_DONE/DATA / the out monitor's === sampling are exercised.
    repeat (5) begin @(vif.drv_cb); vif.drv_cb.reset <= 1'bx; vif.drv_cb.in <= 1'b1; end
`endif
    // Power-on reset (MAS §10.3): line idle-high, reset held for 4 edges.
    repeat (4) drive_cycle(1'b1, 1'b1);
    drive_cycle(1'b0, 1'b1);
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
        SER_IDLE:  repeat (req.cycles) drive_cycle(1'b0, req.line_level);
        SER_RESET: for (int i = 0; i < req.cycles; i++)    // reset_toggle: line flips every cycle under reset
                     drive_cycle(1'b1, req.reset_toggle ? req.line_level ^ i[0] : req.line_level);
        SER_RAW:   for (int i = 0; i < req.raw_len; i++) drive_cycle(1'b0, req.raw_bits[i]);
      endcase
      seq_item_port.item_done();
    end
  endtask

  function void report_phase(uvm_phase phase);
    `uvm_info("DRV", $sformatf("items driven=%0d, idle-high cycles inserted with no item pending=%0d (end-of-test idle included), sub-cycle reset glitches=%0d, gap-0 frames broken by an inserted idle=%0d",
                               n_items, n_null_idle, n_glitch, n_gap0_broken), UVM_NONE)
  endfunction

  // start(0) D0..D7 P stop ; optional reset replacing bit N ; optional break after bad stop
  task drive_frame(serial_item t);
    for (int k = 0; k < int'(t.idle_before); k++)   // glitch_at_bit 11: pulse in the last idle cycle
      if (t.glitch_at_bit == 11 && k == int'(t.idle_before) - 1) drive_cycle_glitch(1'b1);
      else                                                    drive_cycle(1'b0, 1'b1);
    for (int i = 0; i <= 10; i++) begin
      if (i == t.reset_at_bit) begin
        repeat (t.reset_cycles) drive_cycle(1'b1, t.frame_bit(i));
        return;  // frame abandoned by reset; the next item, or the idle cycle above, releases it
      end
      if (i == t.glitch_at_bit) drive_cycle_glitch(t.frame_bit(i));   // observed by serial_in_monitor (glitch_ap)
      else                      drive_cycle(1'b0, t.frame_bit(i));
    end
    repeat (t.break_cycles) drive_cycle(1'b0, 1'b0);
  endtask
endclass
