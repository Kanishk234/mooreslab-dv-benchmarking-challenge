// serial_out_monitor.sv - output monitor of serial_out_agent
//
// REQ trace: observes `done`/`out_byte` at every edge (REQ-OUT-01..04): one serial_out_item per
// done cycle with its done-to-done spacing (ap: scoreboard, timing checker, coverage) and one
// 4-state port sample per edge (obyte_ap: output checker, scoreboard drain).
//------------------------------------------------------------------------------
// Output monitor: every edge, reports each cycle in which done is high.
//------------------------------------------------------------------------------
class serial_out_monitor extends uvm_monitor;
  `uvm_component_utils(serial_out_monitor)
  virtual serial_if vif;
  uvm_analysis_port #(serial_out_item)   ap;         // one item per done pulse
  uvm_analysis_port #(serial_obyte_item) obyte_ap;   // one output-port sample per edge (hold rule)
  int unsigned last_done_cycle;
  bit          seen_done;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap = new("ap", this);
    obyte_ap = new("obyte_ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual serial_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "serial_out_monitor: no virtual interface")
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      @(vif.mon_cb);
      // The monitor only observes. An X/Z done is not reported here: the 4-state sample is
      // published on obyte_ap below, and serial_out_checker judges it (CHK-SB-XDONE).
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
      // Output-port sample for the hold rule (REQ-OUT-04). The monitor only observes; the
      // output checker judges it (serial_out_checker: CHK-SB-HOLD, against the predictor's byte
      // for the last predicted done). Written after the done item of the same edge.
      begin
        serial_obyte_item s = serial_obyte_item::type_id::create("s");
        s.cycle = vif.mon_cb.cycle; s.data = vif.mon_cb.out_byte;
        s.done  = vif.mon_cb.done;  s.reset = vif.mon_cb.reset;
        obyte_ap.write(s);
      end
      if (vif.mon_cb.reset !== 1'b0) seen_done = 0;
    end
  endtask
endclass
