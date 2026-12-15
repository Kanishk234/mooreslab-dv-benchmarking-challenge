// serial_rst_monitor.sv - reset-pin monitor of serial_rst_agent
//
// REQ trace: REQ-RST-01..03. Observes only the reset pin (and the line level while it is high),
// at every rising edge through serial_if.mon_cb, independently of the line monitor's framer.
// Publishes one serial_rst_item per sampled reset pulse at its release (ap); a pulse still held
// when the run ends is published by extract_phase, flagged held_at_end. It also checks the
// reset protocol the rest of the bench relies on:
//   CHK-RST-POR    the first known reset sample of the run is 1 (reset applied before any line
//                  activity can be taken; REQ-RST-01) and the power-on pulse is released
//   CHK-RST-X      no X/Z on reset after the power-on reset has been released
//   CHK-RST-AGREE  at the end of the run, the pulses seen here equal the line monitor's
//                  reset_asserted triggers (two independent observers of the same pin)
// Sub-cycle glitches (high and low again between two edges, so no edge samples them) are counted
// from serial_if.rst_hi_seen and are not pulses: a synchronous reset ignores them (MAS §10.2).
class serial_rst_monitor extends uvm_monitor;
  `uvm_component_utils(serial_rst_monitor)
  virtual serial_if vif;
  uvm_analysis_port #(serial_rst_item) ap;
  int unsigned n_pulses, n_glitches, n_x_after_por, n_edges;
  bit          seen_known, por_released, in_pulse;
  serial_rst_item cur;
  // The line monitor of the same bench, set by serial_env::connect_phase (null in a reset-only
  // bench: CHK-RST-AGREE is then skipped and says so).
  serial_in_monitor peer;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap = new("ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual serial_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "serial_rst_monitor: no virtual interface")
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      logic r;
      @(vif.mon_cb);
      n_edges++;
      r = vif.mon_cb.reset;
      if (r !== 1'b0 && r !== 1'b1) begin
        // Before power-on only the SER_LATE_RST flow drives X, on purpose; after it, X is an error.
        if (por_released) begin
          n_x_after_por++;
          `uvm_error("CHK-RST-X", $sformatf("reset=%b at cycle %0d after the power-on reset was released", r, vif.mon_cb.cycle))
        end
        continue;
      end
      if (!seen_known) begin
        seen_known = 1;
        if (r !== 1'b1)
          `uvm_error("CHK-RST-POR", $sformatf("first known reset sample (cycle %0d) is 0: the DUT ran without a power-on reset", vif.mon_cb.cycle))
      end
      if (r === 1'b1) begin
        if (!in_pulse) begin
          cur = serial_rst_item::type_id::create("rst");
          cur.start_cycle = vif.mon_cb.cycle;
          cur.power_on    = !por_released;
          in_pulse = 1;
        end
        cur.width++;
        if (vif.mon_cb.in !== 1'b1) cur.line_low = 1;
      end else begin
        if (vif.mon_cb.rst_hi_seen === 1'b1) n_glitches++;
        if (in_pulse) begin
          in_pulse = 0;
          n_pulses++;
          if (cur.power_on) por_released = 1;
          `uvm_info("RSTMON", cur.convert2string(), UVM_HIGH)
          ap.write(cur);
        end
      end
    end
  endtask

  // A pulse still high when the run ends has no release edge: publish it here, before the
  // check phase, so every sampled pulse reaches the subscribers once (held_at_end = 1).
  int unsigned n_held_end;
  function void extract_phase(uvm_phase phase);
    if (in_pulse) begin
      in_pulse = 0;
      n_pulses++;
      n_held_end++;
      cur.held_at_end = 1;
      `uvm_info("RSTMON", cur.convert2string(), UVM_HIGH)
      ap.write(cur);
    end
  endfunction

  function void check_phase(uvm_phase phase);
    if (!por_released)
      `uvm_error("CHK-RST-POR", "no power-on reset pulse was observed and released on the pin")
    // CHK-RST-AGREE: a pulse still held at the end of the run is counted in n_pulses by
    // extract_phase; the line monitor counted it at its first high sample.
    if (peer == null)
      `uvm_info("CHK-RST-AGREE", "no line monitor connected: pulse-count cross-check skipped", UVM_NONE)
    else if (peer.n_rst_evt != n_pulses + in_pulse)
      `uvm_error("CHK-RST-AGREE", $sformatf("reset monitor saw %0d pulses, line monitor triggered reset_asserted %0d times",
                                            n_pulses + in_pulse, peer.n_rst_evt))
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("RSTMON", $sformatf("RSTMON edges=%0d pulses=%0d (power-on included) glitches=%0d x_after_por=%0d held_at_end=%0d",
                                  n_edges, n_pulses, n_glitches, n_x_after_por, n_held_end), UVM_NONE)
  endfunction
endclass
