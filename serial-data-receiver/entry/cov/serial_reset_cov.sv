// serial_reset_cov.sv - reset coverage: serial_reset_cg and the serial_reset_cov subscriber
//   (COV-RST-*; shared exclusions in cov/serial_cov_common.svh)

// COV-RST: reset arriving in every phase of reception (MAS §10.2/10.3)
covergroup serial_reset_cg with function sample(int abort_bit, bit abort_in, int unsigned rst_len);
  option.per_instance = 1;
  cp_where: coverpoint abort_bit {
    bins idle        = {SER_BIT_IDLE};
    bins d0 = {1}; bins d1 = {2}; bins d2 = {3}; bins d3 = {4};   // data bits written out, as the
    bins d4 = {5}; bins d5 = {6}; bins d6 = {7}; bins d7 = {8};   // 5.049 simulator merges data_bit[] = {[1:8]}
    bins parity_bit  = {SER_BIT_PARITY};
    bins stop_bit    = {SER_BIT_STOP};
    // WAIT_STOP entered two ways (MAS §6): a bad stop bit (line break, framer M_BREAK) or a
    // parity error with a good stop bit (framer M_WAIT_PE, AMB-04). Separate bins, so a reset
    // in each kind of WAIT_STOP dwell is shown on its own.
    bins wait_stop_break  = {SER_BIT_BREAK};
    bins wait_stop_parity = {SER_BIT_WAIT_PE};
    illegal_bins start_bit = {0};    // MAS §10.3: reset wins over a start bit in the same cycle, so the
                                     // frame never begins; a reset there is a reset in idle, never bit 0
    // Range guard: the framer only reports -1 (idle), 1..10 (frame bits) and 11/12 (WAIT_STOP);
    // any other code is a framer bug and must not fall silently outside every bin.
    illegal_bins out_of_range = {[-2147483648:-2], [13:2147483647]};
  }
  // COV-RST-LINE: line level in the cycle the reset landed (MAS §10.3: reset wins over
  // a start bit, and over a high line in WAIT_STOP)
  cp_line: coverpoint abort_in { bins line_low = {1'b0}; bins line_high = {1'b1}; }   // explicit named bins
  // COV-RST-LEN: reset width (MAS §10.2 gives no minimum; one sampled edge is enough)
  cp_rst_len: coverpoint rst_len {
    bins one_cycle = {1};
    bins two_three = {[2:3]};
    bins long_rst  = {[4:$]};
  }
  // COV-X-RST-LINE: every phase with both line levels. wait_stop_* x high is reachable: reset lands on the
  // first high sample of the WAIT_STOP dwell, after a bad stop bit or after a parity error
  // (TS-07 and TS-07b drive both directly).
  x_where_line: cross cp_where, cp_line;
  // COV-X-RST-LEN: every phase hit by short and long resets
  x_where_len: cross cp_where, cp_rst_len;
endgroup

// COV-RST-*: every reset pulse that was sampled by a clock edge (where in the frame it landed,
// line level, width). Sampling event: the frame record the input monitor closes with an abort.
class serial_reset_cov extends uvm_subscriber #(serial_frame_obs) implements serial_fcov_src;
  `uvm_component_utils(serial_reset_cov)
  serial_reset_cg  cg_reset;
  int unsigned     n_resets;
  bit sb_only = `SER_STUDY_ARG("SB_ONLY");

  function new(string name, uvm_component parent);
    super.new(name, parent);
    fcov_idx = serial_fcov_registry::add(this);
    cg_reset = new();
    cg_reset.set_inst_name({get_full_name(), ".cg_reset"});
  endfunction

  function void write(serial_frame_obs t);
    if (sb_only || !t.aborted) return;
    n_resets++;
    cg_reset.sample(t.abort_bit, t.abort_in, t.rst_len);
  endfunction

  int fcov_idx = -1;   // serial_fcov_registry entry (FCOV-FINAL fallback)
  virtual function string fcov_line();
    return $sformatf("FCOV %s.cg_reset samples=%0d pct=%0.1f", get_full_name(), n_resets, cg_reset.get_inst_coverage());
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("FCOV", fcov_line(), UVM_NONE)
    serial_fcov_registry::printed(fcov_idx);
    if (n_resets == 0) `uvm_info("FCOV-VACUOUS", "cg_reset never sampled (this test applies no mid-run reset)", UVM_NONE)
  endfunction
endclass
