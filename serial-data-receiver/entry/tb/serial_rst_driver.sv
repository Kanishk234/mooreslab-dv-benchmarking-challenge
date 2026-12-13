// serial_rst_driver.sv - reset driver of serial_rst_agent (power-on reset, MAS §10.2, §10.3)
//
// REQ trace: REQ-RST-01 (reset is active-high and synchronous; the FSM starts in IDLE with done
// low). Owns the reset pin from time 0 until the power-on reset is released, then announces it
// on the global uvm_event "por_done"; serial_driver (the line driver) waits for that event before
// it takes its first item, so no line stimulus can reach the DUT before reset was applied.
//
// Pin ownership after power-on: reset pulses that belong to the line protocol (a reset in place
// of frame bit N, a SER_RESET item, a sub-cycle glitch inside bit N) are driven by serial_driver,
// because their position is defined in frame bits; this driver never touches reset again, so the
// two never drive the pin in the same window. The reset monitor (serial_rst_monitor) observes
// every pulse on the pin, whoever drove it.
class serial_rst_driver extends uvm_component;
  `uvm_component_utils(serial_rst_driver)
  virtual serial_if vif;
  // Power-on reset width in sampled edges (MAS §10.2 gives no minimum, AMB-07: one sampled edge
  // is a full reset; 4 keeps a margin and matches cg_reset's ">= 4" width class).
  int unsigned por_cycles = 4;
  // 4-state sign-off flow (SER_LATE_RST): reset is X for this many edges before power-on, so the
  // outputs really start unknown and the X checks (A_KNOWN_*, the out monitor's === sampling) run.
  int unsigned x_cycles   = 5;
  int unsigned n_por_edges, n_x_edges;
  time         t_released;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual serial_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "serial_rst_driver: no virtual interface")
    void'(uvm_config_db#(int unsigned)::get(this, "", "por_cycles", por_cycles));
    if (por_cycles == 0)
      `uvm_fatal("RST-CFG", "por_cycles = 0: a power-on reset must cover at least one clock edge (REQ-RST-01)")
  endfunction

  task run_phase(uvm_phase phase);
    uvm_event por_done = uvm_event_pool::get_global("por_done");
`ifdef SER_LATE_RST
    repeat (x_cycles) begin @(vif.drv_cb); vif.drv_cb.reset <= 1'bx; n_x_edges++; end
`endif
    // Reset high for por_cycles edges with the line idle-high (the interface's initial level;
    // the line driver drives it from por_done on), then released at the next edge.
    repeat (por_cycles) begin @(vif.drv_cb); vif.drv_cb.reset <= 1'b1; n_por_edges++; end
    @(vif.drv_cb); vif.drv_cb.reset <= 1'b0;
    t_released = $time;
    por_done.trigger();
  endtask

  function void report_phase(uvm_phase phase);
    `uvm_info("RSTDRV", $sformatf("power-on reset: %0d X edges, %0d reset edges, released at %0t",
                                  n_x_edges, n_por_edges, t_released), UVM_NONE)
    if (!uvm_event_pool::get_global("por_done").is_on())
      `uvm_error("RST-POR", "the power-on reset was never released (por_done not triggered)")
  endfunction
endclass
