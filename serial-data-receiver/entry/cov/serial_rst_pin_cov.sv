// serial_rst_pin_cov.sv - reset recurrence coverage on the pin: serial_rst_pin_cg and the
//   serial_rst_pin_cov subscriber (COV-RST-RECUR)

// COV-RST-RECUR: how soon a reset pulse follows the release of the previous one (MAS §10.3:
// after reset the receiver accepts the next frame normally, REQ-RST-03). cg_reset records where
// in a frame a reset lands and how long it is; this records the recovery window it cut short:
// a reset re-asserted on the very next edge, one that arrives before an 11-cycle frame could
// have completed since the last release (the post-reset frame is abandoned too), one after one
// to three frame times, and one after a long run. Sampled from the reset agent's monitor, which
// sees the pin only (tb/serial_rst_monitor.sv), so it does not depend on the line framer.
covergroup serial_rst_pin_cg with function sample(int unsigned since_release, bit power_on);
  option.per_instance = 1;
  cp_kind: coverpoint power_on { bins power_on = {1'b1}; bins mid_run = {1'b0}; }
  // Edges from the previous release (first low sample) to this pulse's first high sample.
  // 0 cannot occur: a pulse ends at a low sample, so the next one starts at least one edge later.
  cp_since_release: coverpoint since_release iff (!power_on) {
    bins next_edge     = {1};
    bins within_frame  = {[2:10]};
    bins one_to_three  = {[11:33]};
    bins long_run      = {[34:$]};
    illegal_bins zero  = {0};
  }
endgroup

// COV-RST-RECUR: one sample per reset pulse, at its release (serial_rst_item from rst_agt.mon.ap).
class serial_rst_pin_cov extends uvm_subscriber #(serial_rst_item) implements serial_fcov_src;
  `uvm_component_utils(serial_rst_pin_cov)
  serial_rst_pin_cg cg_rst_pin;
  int unsigned      n_pulses;
  int unsigned      last_release;   // cycle of the first low sample after the previous pulse
  bit sb_only = `SER_STUDY_ARG("SB_ONLY");

  function new(string name, uvm_component parent);
    super.new(name, parent);
    fcov_idx = serial_fcov_registry::add(this);
    cg_rst_pin = new();
    cg_rst_pin.set_inst_name({get_full_name(), ".cg_rst_pin"});
  endfunction

  function void write(serial_rst_item t);
    if (sb_only) return;
    n_pulses++;
    cg_rst_pin.sample(t.power_on ? 0 : t.start_cycle - last_release, t.power_on);
    last_release = t.start_cycle + t.width;
  endfunction

  int fcov_idx = -1;   // serial_fcov_registry entry (FCOV-FINAL fallback)
  virtual function string fcov_line();
    return $sformatf("FCOV %s.cg_rst_pin samples=%0d pct=%0.1f", get_full_name(), n_pulses, cg_rst_pin.get_inst_coverage());
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("FCOV", fcov_line(), UVM_NONE)
    serial_fcov_registry::printed(fcov_idx);
    if (n_pulses == 0) `uvm_warning("FCOV-VACUOUS", "cg_rst_pin never sampled (not even the power-on reset)")
  endfunction
endclass
