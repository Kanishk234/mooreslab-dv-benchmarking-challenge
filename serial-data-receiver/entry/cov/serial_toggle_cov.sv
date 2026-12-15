// serial_toggle_cov.sv - output-byte toggle coverage: serial_toggle_cg and the
//   serial_toggle_cov subscriber (COV-OUT-TOGGLE)

// COV-OUT-TOGGLE: every bit of out_byte has been seen rising (0 -> 1) and falling (1 -> 0)
// between two consecutive delivered bytes (MAS §3.2, §7.1: out_byte is loaded with the new
// byte at each done). The data corners of cg_frame say which values were offered; this says
// that the output register really moved in both directions on every bit, so an out_byte bit
// stuck at 0 or 1, or a bit that cannot fall once set, has had the chance to show. One sample
// per toggled bit; bins written out one by one (Verilator 5.049 can merge array bins).
covergroup serial_toggle_cg with function sample(int unsigned bit_idx, bit rise);
  option.per_instance = 1;
  cp_rise: coverpoint bit_idx iff (rise) {
    bins b0 = {0}; bins b1 = {1}; bins b2 = {2}; bins b3 = {3};
    bins b4 = {4}; bins b5 = {5}; bins b6 = {6}; bins b7 = {7};
    illegal_bins bad_bit = {[8:$]};
  }
  cp_fall: coverpoint bit_idx iff (!rise) {
    bins b0 = {0}; bins b1 = {1}; bins b2 = {2}; bins b3 = {3};
    bins b4 = {4}; bins b5 = {5}; bins b6 = {6}; bins b7 = {7};
    illegal_bins bad_bit = {[8:$]};
  }
endgroup

// COV-OUT-TOGGLE: sampling event is the output monitor's done item (one per observed done),
// compared with the previous done's byte. The first done of a run has no predecessor and is
// not sampled. The comparison restarts after a reset (the output monitor gives the first done
// after a reset spacing 0): a reset may clear out_byte (its reset value is unspecified, AMB-05),
// so a bit change across a reset is not credited to a done load. Data correctness is CHK-SB-DATA's job; this only records which
// transitions the delivered stream exercised.
class serial_toggle_cov extends uvm_subscriber #(serial_out_item) implements serial_fcov_src;
  `uvm_component_utils(serial_toggle_cov)
  serial_toggle_cg cg_toggle;
  int unsigned     n_dones, n_toggles;
  bit              have_prev;
  bit [7:0]        prev;
  bit sb_only = `SER_STUDY_ARG("SB_ONLY");

  function new(string name, uvm_component parent);
    super.new(name, parent);
    fcov_idx = serial_fcov_registry::add(this);
    cg_toggle = new();
    cg_toggle.set_inst_name({get_full_name(), ".cg_toggle"});
  endfunction

  function void write(serial_out_item t);
    bit [7:0] cur;
    if (sb_only) return;
    cur = t.data;
    n_dones++;
    if (t.spacing == 0) have_prev = 0;   // first done since reset: no predecessor
    if (have_prev)
      for (int i = 0; i < 8; i++)
        if (cur[i] != prev[i]) begin
          n_toggles++;
          cg_toggle.sample(i, cur[i]);
        end
    prev = cur; have_prev = 1;
  endfunction

  int fcov_idx = -1;   // serial_fcov_registry entry (FCOV-FINAL fallback)
  virtual function string fcov_line();
    return $sformatf("FCOV %s.cg_toggle samples=%0d pct=%0.1f dones=%0d", get_full_name(), n_toggles, cg_toggle.get_inst_coverage(), n_dones);
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("FCOV", fcov_line(), UVM_NONE)
    serial_fcov_registry::printed(fcov_idx);
    if (n_toggles == 0) `uvm_info("FCOV-VACUOUS", "cg_toggle never sampled (no two dones without a reset between them, or every such pair carried the same byte)", UVM_NONE)
  endfunction
endclass
