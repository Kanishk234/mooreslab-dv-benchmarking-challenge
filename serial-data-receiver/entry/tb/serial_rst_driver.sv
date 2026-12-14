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
// two never drive the pin in the same window, and serial_driver checks that at every edge
// (RST-OWN). With +RST_EXTERNAL on the line driver and +RST_EXT_PULSES=<n> here, this driver keeps
// the pin instead and applies n mid-run pulses unrelated to the frames. The reset monitor (serial_rst_monitor) observes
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
  int unsigned n_ext_pulses, n_ext_driven, n_ext_aimed;
  bit          ext_by_cfg;                    // external-reset mode set through the config DB (TS-07d)   // +RST_EXT_PULSES: mid-run pulses requested / driven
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
    // +RST_EXT_PULSES=<n> (with +RST_EXTERNAL on the line driver): this driver keeps ownership of
    // reset after power-on and applies n mid-run pulses (1-3 edges wide, 40-160 cycles apart) at
    // times unrelated to the frames, the way another block would (TS-07d aims only its first pulse,
    // see below). The line driver then abandons
    // the frame in flight (serial_driver ext_hold) and the predictor and scoreboard follow the pins.
    // The pulse count comes from the config DB ("rst_ext_pulses", set by serial_ext_reset_test,
    // TS-07d, which also hands reset ownership over) or, by hand, from +RST_EXT_PULSES with
    // +RST_EXTERNAL on the line driver.
    begin
      int unsigned n_cfg_pulses = 0;
      void'(uvm_config_db#(int unsigned)::get(this, "", "rst_ext_pulses", n_cfg_pulses));
      if (n_cfg_pulses > 0) begin n_ext_pulses = n_cfg_pulses; ext_by_cfg = 1'b1; end
      else void'($value$plusargs("RST_EXT_PULSES=%d", n_ext_pulses));
    end
    if (n_ext_pulses > 0) begin
      // RST-OWN: mid-run pulses need the line driver to have given up the pin (+RST_EXTERNAL or
      // the config DB), otherwise both would drive reset at the same edge and one would mask the other.
      if (!ext_by_cfg && !$test$plusargs("RST_EXTERNAL")) begin
        `uvm_error("RST-OWN", "+RST_EXT_PULSES needs +RST_EXTERNAL: the line driver owns reset after power-on")
        n_ext_pulses = 0;
        return;
      end
      phase.raise_objection(this, "mid-run reset pulses");
      for (int unsigned k = 0; k < n_ext_pulses; k++) begin
        // TS-07d (config-driven) aims its first pulse at a frame's stop-bit edge: the line driver
        // signals just before it drives the parity bit, this driver drives reset after the next
        // edge, so reset is first seen at the edge that starts the stop bit, the item's last
        // cycle. That is the case where a stale reset flag could abort the next item (B9). The
        // other pulses keep the random spacing. The aimed pulse still waits the random spacing
        // first, so it lands on a later frame, never on the first ones a test may require
        // (TS-07d's all-data sequence starts with 0x00, a required C_DONE_DATA_00 cover).
        if (k == 0 && ext_by_cfg) begin
          repeat ($urandom_range(40, 160)) @(vif.drv_cb);
          uvm_event_pool::get_global("ser_line_parity_next").wait_trigger();
          @(vif.drv_cb);
          n_ext_aimed++;
        end else
          repeat ($urandom_range(40, 160)) @(vif.drv_cb);
        repeat ($urandom_range(1, 3)) begin
          vif.drv_cb.reset <= 1'b1; @(vif.drv_cb);
          // the drive landed (DRV_SKEW_NS after the previous edge): nobody else overrode the pin
          if (vif.reset !== 1'b1)
            `uvm_error("RST-OWN", $sformatf("reset=%b after this driver drove 1: another block is writing the reset pin", vif.reset))
        end
        vif.drv_cb.reset <= 1'b0;
        n_ext_driven++;
      end
      repeat (20) @(vif.drv_cb);   // let the frame after the last pulse complete
      phase.drop_objection(this, "mid-run reset pulses");
    end
  endtask

  function void report_phase(uvm_phase phase);
    `uvm_info("RSTDRV", $sformatf("power-on reset: %0d X edges, %0d reset edges, released at %0t; mid-run pulses driven=%0d",
                                  n_x_edges, n_por_edges, t_released, n_ext_driven), UVM_NONE)
    if (n_ext_driven != n_ext_pulses)
      `uvm_error("RST-EXT", $sformatf("+RST_EXT_PULSES=%0d but only %0d were driven before the end of the run", n_ext_pulses, n_ext_driven))
    if (!uvm_event_pool::get_global("por_done").is_on())
      `uvm_error("RST-POR", "the power-on reset was never released (por_done not triggered)")
  endfunction
endclass
