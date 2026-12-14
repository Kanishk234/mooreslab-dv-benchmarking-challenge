// serial_glitch_cov.sv - sub-cycle reset glitch coverage: serial_glitch_cg and the
//   serial_glitch_cov subscriber (COV-RST-GLITCH)

// COV-RST-GLITCH: where in the frame a sub-cycle reset glitch landed (MAS §10.2: a pulse that
// covers no clock edge must not reset the receiver). One bin per frame bit, written out one by
// one (Verilator 5.049 can merge array bins). Sampled from the input monitor, which observes the
// pulse on the pins (serial_if rst_hi_seen), so it works the same in a passive agent.
covergroup serial_glitch_cg with function sample(int unsigned glitch_bit);
  option.per_instance = 1;
  cp_glitch_bit: coverpoint glitch_bit {
    bins start_bit = {0};
    bins d0 = {1}; bins d1 = {2}; bins d2 = {3}; bins d3 = {4};
    bins d4 = {5}; bins d5 = {6}; bins d6 = {7}; bins d7 = {8};
    bins parity = {9};
    bins stop   = {10};
    // Outside a frame, split by the receiver state the pulse lands in (the same split as
    // cg_reset.cp_where): 11 = idle line before a start bit, 12 = WAIT_STOP during the line
    // break after a bad stop bit, 13 = WAIT_STOP after a parity error with a good stop bit
    // (its one-cycle dwell, AMB-04). TS-07c drives one of each. 14+ cannot occur.
    bins outside_idle         = {11};
    bins outside_wait_break   = {12};
    bins outside_wait_parity  = {13};
    illegal_bins bad_code = {[14:$]};
  }
endgroup

// COV-RST-GLITCH: every sub-cycle reset pulse (high and low again between two rising edges, so no
// edge samples it; REQ-RST-01 synchronous reset), by the frame bit it landed in or outside a
// frame. Sampling event: the input monitor's pin observation (serial_if.rst_hi_seen), not the
// driver's intent, so a glitch that never reached the pins is not counted.
class serial_glitch_cov extends uvm_subscriber #(int unsigned) implements serial_fcov_src;
  `uvm_component_utils(serial_glitch_cov)
  serial_glitch_cg cg_glitch;
  int unsigned     n_glitches;
  bit sb_only = `SER_STUDY_ARG("SB_ONLY");

  function new(string name, uvm_component parent);
    super.new(name, parent);
    fcov_idx = serial_fcov_registry::add(this);
    cg_glitch = new();
    cg_glitch.set_inst_name({get_full_name(), ".cg_glitch"});
  endfunction

  function void write(int unsigned t);
    if (sb_only) return;
    n_glitches++;
    cg_glitch.sample(t);
  endfunction

  int fcov_idx = -1;   // serial_fcov_registry entry (FCOV-FINAL fallback)
  virtual function string fcov_line();
    return $sformatf("FCOV %s.cg_glitch samples=%0d pct=%0.1f", get_full_name(), n_glitches, cg_glitch.get_inst_coverage());
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("FCOV", fcov_line(), UVM_NONE)
    serial_fcov_registry::printed(fcov_idx);
    if (n_glitches == 0) `uvm_info("FCOV-VACUOUS", "cg_glitch never sampled (this test drives no sub-cycle reset pulse)", UVM_NONE)
  endfunction
endclass
