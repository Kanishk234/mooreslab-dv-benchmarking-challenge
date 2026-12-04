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

  task run_phase(uvm_phase phase);
    // Power-on reset (MAS §10.3): line idle-high, reset held for 4 edges.
    repeat (4) drive_cycle(1'b1, 1'b1);
    drive_cycle(1'b0, 1'b1);
    forever begin
      seq_item_port.get_next_item(req);
      `uvm_info("DRV", req.convert2string(), UVM_HIGH)
      case (req.kind)
        SER_FRAME: drive_frame(req);
        SER_IDLE:  repeat (req.cycles) drive_cycle(1'b0, req.line_level);
        SER_RESET: repeat (req.cycles) drive_cycle(1'b1, req.line_level);
        SER_RAW:   for (int i = 0; i < req.raw_len; i++) drive_cycle(1'b0, req.raw_bits[i]);
      endcase
      seq_item_port.item_done();
    end
  endtask

  // start(0) D0..D7 P stop ; optional reset replacing bit N ; optional break after bad stop
  task drive_frame(serial_item t);
    repeat (t.idle_before) drive_cycle(1'b0, 1'b1);
    for (int i = 0; i <= 10; i++) begin
      if (i == t.reset_at_bit) begin
        repeat (t.reset_cycles) drive_cycle(1'b1, t.frame_bit(i));
        return;  // frame abandoned by reset; line released by the next item
      end
      drive_cycle(1'b0, t.frame_bit(i));
    end
    repeat (t.break_cycles) drive_cycle(1'b0, 1'b0);
  endtask
endclass

//------------------------------------------------------------------------------
// Input monitor: publishes every sampled edge (line_ap) and frames bytes on the
// line for coverage (frame_ap). The framing here is purely observational; the
// predictor implements the spec FSM independently.
//------------------------------------------------------------------------------
class serial_in_monitor extends uvm_monitor;
  `uvm_component_utils(serial_in_monitor)
  virtual serial_if vif;
  uvm_analysis_port #(serial_line_item) line_ap;
  uvm_analysis_port #(serial_frame_obs) frame_ap;

  typedef enum {M_HUNT, M_BITS, M_BREAK} mstate_e;
  mstate_e         st = M_HUNT;
  int              idx;
  int unsigned     gap;
  serial_outcome_e prev_outcome = OUT_NONE;
  serial_frame_obs cur;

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
    if (li.reset) begin
      // Report the frame (or idle line) that reset interrupted: REQ-RST-02 coverage.
      serial_frame_obs ab = serial_frame_obs::type_id::create("ab");
      ab.aborted   = 1;
      ab.abort_in  = li.in;
      ab.abort_bit = (st == M_HUNT) ? SER_BIT_IDLE : (st == M_BREAK) ? SER_BIT_BREAK : idx;
      ab.start_cycle = li.cycle;
      frame_ap.write(ab);
      st = M_HUNT; gap = 0; prev_outcome = OUT_NONE;
      return;
    end
    case (st)
      M_HUNT: begin
        if (!li.in) begin
          cur = serial_frame_obs::type_id::create("cur");
          cur.start_cycle  = li.cycle;
          cur.gap_before   = gap;
          cur.prev_outcome = prev_outcome;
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
    endcase
  endfunction

  function void publish();
    frame_ap.write(cur);
    prev_outcome = cur.outcome;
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

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap = new("ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual serial_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "serial_out_monitor: no virtual interface")
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      @(vif.mon_cb);
      if (vif.mon_cb.reset) seen_done = 0;
      if (vif.mon_cb.done === 1'b1) begin
        serial_out_item o = serial_out_item::type_id::create("o");
        o.cycle   = vif.mon_cb.cycle;
        o.data    = vif.mon_cb.out_byte;
        o.spacing = seen_done ? (o.cycle - last_done_cycle) : 0;
        last_done_cycle = o.cycle;
        seen_done       = 1;
        ap.write(o);
      end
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
