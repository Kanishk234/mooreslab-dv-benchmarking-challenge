// serial_agent.sv - driver, input-line monitor, output monitor, agent
//
// REQ trace: driver implements the line protocol of MAS §2.1/§5.4 (REQ-FRM-01..04);
// in monitor observes `in`/`reset` every edge (feeds predictor, REQ-* all);
// out monitor observes `done`/`out_byte` every edge (REQ-OUT-01..03).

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

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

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
  // high, whatever the clock period (it also stays clear of the 1-time-unit drv_cb output
  // skew). A synchronous reset (MAS §5.2 "synchronous reset", §10.2) must ignore it: the frame
  // in flight completes, and the predictor (which models reset only as sampled at an edge)
  // expects exactly that.
  task drive_cycle_glitch(bit b);
    @(vif.drv_cb);
    vif.drv_cb.reset <= 1'b0;
    vif.drv_cb.in    <= b;
    if (clk_period <= 0)
      `uvm_fatal("GLITCH-PERIOD", "reset glitch requested before the clock period was measured")
    if (0.3 * clk_period <= 1.0)
      `uvm_fatal("GLITCH-PERIOD", $sformatf("clock period %0t too short to place a glitch after the drv_cb skew", clk_period))
    #(0.3 * clk_period) vif.reset = 1'b1;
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
    repeat (t.idle_before) drive_cycle(1'b0, 1'b1);
    for (int i = 0; i <= 10; i++) begin
      if (i == t.reset_at_bit) begin
        repeat (t.reset_cycles) drive_cycle(1'b1, t.frame_bit(i));
        return;  // frame abandoned by reset; the next item, or the idle cycle above, releases it
      end
      if (i == t.glitch_at_bit) drive_cycle_glitch(t.frame_bit(i));
      else                      drive_cycle(1'b0, t.frame_bit(i));
    end
    repeat (t.break_cycles) drive_cycle(1'b0, 1'b0);
  endtask
endclass

//------------------------------------------------------------------------------
// Input monitor: publishes every sampled edge (line_ap) and frames bytes on the
// line for coverage (frame_ap). The framing here is purely observational; the
// predictor implements the spec FSM independently. The framer follows the MAS §6 line
// discipline so that coverage only counts frames a spec-correct receiver actually frames:
// after any invalid frame it waits for the line to go high (WAIT_STOP) before hunting for
// the next start bit. In particular, after a parity error with a good stop bit (AMB-04) a
// start bit that follows with no idle bit is swallowed exactly as the spec FSM swallows it,
// and the next framed byte is whatever the line holds after the first high sample.
//------------------------------------------------------------------------------
class serial_in_monitor extends uvm_monitor;
  `uvm_component_utils(serial_in_monitor)
  virtual serial_if vif;
  uvm_analysis_port #(serial_line_item) line_ap;
  uvm_analysis_port #(serial_frame_obs) frame_ap;

  typedef enum {M_HUNT, M_BITS, M_BREAK, M_WAIT_PE} mstate_e;   // M_WAIT_PE: WAIT_STOP after a parity error
  mstate_e         st = M_HUNT;
  int              idx;
  int unsigned     gap;
  serial_outcome_e prev_outcome = OUT_NONE;
  int              prev_break   = -1;
  int              prev_wait_low = -1;  // low samples spent in WAIT_STOP after a parity error (-1: n/a)
  int unsigned     wait_low;
  serial_frame_obs cur;
  serial_frame_obs rst_rec;        // reset record being built while reset stays high
  bit              in_rst;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    line_ap  = new("line_ap", this);
    frame_ap = new("frame_ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual serial_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "serial_in_monitor: no virtual interface")
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      serial_line_item li;
      @(vif.mon_cb);
      li       = serial_line_item::type_id::create("li");
      li.cycle = vif.mon_cb.cycle;
      li.reset = vif.mon_cb.reset;
      li.in    = vif.mon_cb.in;
      line_ap.write(li);
      frame(li);
    end
  endtask

  function void frame(serial_line_item li);
    // An X/Z reset (4-state simulators) is treated as a reset: no frame is built on a cycle
    // whose reset state is unknown. The predictor (CHK-SB-XIN) and the output monitor apply
    // the same rule, so all three resynchronise identically after such a cycle.
    if (li.reset !== 1'b0) begin
      if (!in_rst) begin
        // First reset sample: record where reset hit (REQ-RST-02 coverage). A frame that
        // already completed with a bad stop bit and is only waiting out its line break is
        // a finished frame: publish it before the reset record so coverage keeps it.
        rst_rec = serial_frame_obs::type_id::create("rst_rec");
        rst_rec.aborted     = 1;
        rst_rec.abort_in    = li.in;
        rst_rec.abort_bit   = (st == M_HUNT) ? SER_BIT_IDLE : (st == M_BREAK || st == M_WAIT_PE) ? SER_BIT_BREAK : idx;
        rst_rec.start_cycle = li.cycle;
        rst_rec.rst_len     = 1;
        if (st == M_BREAK) publish();
        in_rst = 1;
      end else begin
        rst_rec.rst_len++;
      end
      st = M_HUNT; gap = 0; prev_outcome = OUT_NONE; prev_break = -1; prev_wait_low = -1;
      return;
    end
    if (in_rst) begin
      // Reset released: the record now carries the reset width (cg_reset cp_rst_len).
      frame_ap.write(rst_rec);
      in_rst = 0;
    end
    case (st)
      M_HUNT: begin
        if (!li.in) begin
          cur = serial_frame_obs::type_id::create("cur");
          cur.start_cycle  = li.cycle;
          cur.gap_before   = gap;
          cur.prev_outcome = prev_outcome;
          cur.prev_break   = prev_break;
          cur.prev_wait_low = prev_wait_low;
          idx = 1;
          st  = M_BITS;
        end else gap++;
      end
      M_BITS: begin
        if (idx <= 8)                 cur.data[idx-1] = li.in;
        else if (idx == SER_BIT_PARITY) cur.parity_bit = li.in;
        else begin
          cur.stop_bit  = li.in;
          cur.parity_ok = ^{cur.data, cur.parity_bit};
          cur.outcome   = cur.parity_ok ? (li.in ? OUT_VALID : OUT_STOP_ERR)
                                        : (li.in ? OUT_PARITY_ERR : OUT_BOTH_ERR);
          if (li.in) begin
            publish();
            if (cur.outcome == OUT_PARITY_ERR) begin   // MAS §6: STOP -> WAIT_STOP on odd_parity == 0
              st = M_WAIT_PE; wait_low = 0;
            end
          end else begin
            cur.break_len = 0;
            st = M_BREAK;
          end
        end
        idx++;
      end
      M_BREAK: begin
        if (!li.in) cur.break_len++;
        else begin publish(); gap = 1; end
      end
      M_WAIT_PE: begin
        // WAIT_STOP after a parity error: leave on the first high sample (it counts as idle)
        if (!li.in) wait_low++;
        else begin st = M_HUNT; gap = 1; prev_wait_low = int'(wait_low); end
      end
    endcase
  endfunction

  function void publish();
    frame_ap.write(cur);
    prev_outcome = cur.outcome;
    prev_break   = (cur.outcome == OUT_STOP_ERR || cur.outcome == OUT_BOTH_ERR) ? int'(cur.break_len) : -1;
    prev_wait_low = -1;
    gap = 0;
    st  = M_HUNT;
  endfunction
endclass

//------------------------------------------------------------------------------
// Output monitor: every edge, reports each cycle in which done is high.
//------------------------------------------------------------------------------
class serial_out_monitor extends uvm_monitor;
  `uvm_component_utils(serial_out_monitor)
  virtual serial_if vif;
  uvm_analysis_port #(serial_out_item) ap;
  int unsigned last_done_cycle;
  bit          seen_done;
  bit [7:0]    held;            // CHK-SB-HOLD: out_byte value that must hold until the next done
  bit          hold_valid;
  bit          amb05_dontcare = $test$plusargs("AMB05_DONTCARE");
  // +AMB05_ACK acknowledges that a +AMB05_DONTCARE run is an ambiguity study (scripts/amb_check.sh
  // case F). Without it, +AMB05_DONTCARE is a uvm_error, so a run with CHK-SB-HOLD and
  // A_OUT_STABLE switched off can never pass (same guard as +AMB04_IDLE / +AMB04_ACK).
  bit          amb05_ack      = $test$plusargs("AMB05_ACK");

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap = new("ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (amb05_dontcare && !amb05_ack)
      `uvm_error("AMB05-ALT", "+AMB05_DONTCARE active without +AMB05_ACK: CHK-SB-HOLD and A_OUT_STABLE are off (MAS §17-only reading of out_byte). This run cannot pass; the spec-default verdict needs a run without +AMB05_DONTCARE.")
    else if (amb05_dontcare)
      `uvm_warning("AMB05-ALT", "+AMB05_DONTCARE +AMB05_ACK: ambiguity study with the out_byte hold rule (REQ-OUT-04) off. NOT a sign-off run.")
    if (!uvm_config_db#(virtual serial_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "serial_out_monitor: no virtual interface")
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      @(vif.mon_cb);
      // CHK-SB-XDONE (REQ-OUT-03): done must be 0/1 out of reset. On a 4-state simulator an
      // X/Z done would otherwise be skipped silently by the === test below (A_KNOWN_DONE/DATA covers it
      // at the SVA level as well; Verilator is 2-state, so this is structural locally).
      if (!vif.mon_cb.reset && $isunknown(vif.mon_cb.done))
        `uvm_error("CHK-SB-XDONE", $sformatf("cycle %0d: done=%b out of reset", vif.mon_cb.cycle, vif.mon_cb.done))
      if (vif.mon_cb.done === 1'b1) begin
        serial_out_item o = serial_out_item::type_id::create("o");
        o.cycle   = vif.mon_cb.cycle;
        o.data    = vif.mon_cb.out_byte;
        o.spacing = seen_done ? (o.cycle - last_done_cycle) : 0;
        last_done_cycle = o.cycle;
        seen_done       = 1;
        ap.write(o);
      end
      // A reset sampled at this edge restarts the spacing count for the next done. It is
      // applied after the done above, which was registered before the reset took effect
      // (same rule as the predictor: the done of this cycle keeps its spacing).
      // An X/Z reset restarts it as well, matching the predictor, which clears have_last on
      // any unknown input (CHK-SB-XIN), so both sides keep the same spacing reference.
      // CHK-SB-HOLD (REQ-OUT-04, MAS §7.1): out_byte changes only together with done. The first
      // out-of-reset value is taken as the reference (the reset value is not specified, AMB-05).
      if (vif.mon_cb.reset !== 1'b0) hold_valid = 0;
      else if (vif.mon_cb.done === 1'b1 || !hold_valid) begin held = vif.mon_cb.out_byte; hold_valid = 1; end
      else if (vif.mon_cb.out_byte !== held && !amb05_dontcare) begin
        `uvm_error("CHK-SB-HOLD", $sformatf("cycle %0d: out_byte changed %02h -> %02h without done (MAS §7.1)",
                                            vif.mon_cb.cycle, held, vif.mon_cb.out_byte))
        held = vif.mon_cb.out_byte;   // one error per change, not one per cycle
      end
      if (vif.mon_cb.reset !== 1'b0) seen_done = 0;
    end
  endtask
endclass

//------------------------------------------------------------------------------
class serial_agent extends uvm_agent;
  `uvm_component_utils(serial_agent)
  uvm_sequencer #(serial_item) sqr;
  serial_driver                drv;
  serial_in_monitor            in_mon;
  serial_out_monitor           out_mon;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    in_mon  = serial_in_monitor::type_id::create("in_mon", this);
    out_mon = serial_out_monitor::type_id::create("out_mon", this);
    if (get_is_active() == UVM_ACTIVE) begin
      sqr = uvm_sequencer#(serial_item)::type_id::create("sqr", this);
      drv = serial_driver::type_id::create("drv", this);
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    if (get_is_active() == UVM_ACTIVE) drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction
endclass
