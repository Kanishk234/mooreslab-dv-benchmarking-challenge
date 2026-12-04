// serial_tests.sv - UVM tests. One test per test-plan scenario (TS-xx).
//
// Pass criteria for every test (self-checking):
//   * zero UVM_ERROR / UVM_FATAL (scoreboard, monitors) and zero SVA failures
//     (SVA $error is counted by the simulator; the regression script also greps for it)
//   * scoreboard compared at least cfg.min_matches bytes (CHK-SB-NONVACUOUS)
//   * no prediction left pending at end of test (CHK-SB-DRAIN)
// The test prints "TEST PASSED" / "TEST FAILED" and ends with $fatal on failure so the
// simulator exit status is non-zero.
`timescale 1ns/1ps
package serial_test_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"
  import serial_pkg::*;
  `include "serial_seq_lib.sv"

  class serial_base_test extends uvm_test;
    `uvm_component_utils(serial_base_test)
    serial_env     env;
    serial_env_cfg cfg;
    bit            failed;

    function new(string name, uvm_component parent); super.new(name, parent); endfunction

    virtual function void configure(serial_env_cfg c); endfunction
    virtual function serial_base_seq make_seq(); return null; endfunction

    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      cfg = serial_env_cfg::type_id::create("cfg");
      configure(cfg);
      uvm_config_db#(serial_env_cfg)::set(this, "env", "cfg", cfg);
      env = serial_env::type_id::create("env", this);
    endfunction

    task run_phase(uvm_phase phase);
      serial_base_seq seq = make_seq();
      phase.raise_objection(this);
      `uvm_info("TEST", $sformatf("running %s with min_matches=%0d", seq.get_type_name(), cfg.min_matches), UVM_NONE)
      seq.start(env.agent.sqr);
      phase.drop_objection(this);
    endtask

    function void report_phase(uvm_phase phase);
      uvm_report_server rs = uvm_report_server::get_server();
      int n_err = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
      failed = (n_err != 0);
      `uvm_info("TEST", $sformatf("%s: %s (uvm errors=%0d, bytes checked=%0d)",
                get_type_name(), failed ? "TEST FAILED" : "TEST PASSED", n_err, env.sb.n_match), UVM_NONE)
    endfunction

    function void final_phase(uvm_phase phase);
      if (failed) $fatal(1, "%s FAILED", get_type_name());
    endfunction
  endclass

  // TS-01
  class serial_smoke_test extends serial_base_test;
    `uvm_component_utils(serial_smoke_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure(serial_env_cfg c); c.min_matches = 3; endfunction
    function serial_base_seq make_seq(); return serial_smoke_seq::type_id::create("seq"); endfunction
  endclass

  // TS-02
  class serial_all_data_test extends serial_base_test;
    `uvm_component_utils(serial_all_data_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure(serial_env_cfg c); c.min_matches = 256; endfunction
    function serial_base_seq make_seq(); return serial_all_data_seq::type_id::create("seq"); endfunction
  endclass

  // TS-03
  class serial_parity_err_test extends serial_base_test;
    `uvm_component_utils(serial_parity_err_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure(serial_env_cfg c); c.min_matches = 256; endfunction
    function serial_base_seq make_seq(); return serial_parity_err_seq::type_id::create("seq"); endfunction
  endclass

  // TS-04
  class serial_stop_err_test extends serial_base_test;
    `uvm_component_utils(serial_stop_err_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure(serial_env_cfg c); c.min_matches = 43; endfunction
    function serial_base_seq make_seq(); return serial_stop_err_seq::type_id::create("seq"); endfunction
  endclass

  // TS-05
  class serial_b2b_test extends serial_base_test;
    `uvm_component_utils(serial_b2b_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure(serial_env_cfg c); c.min_matches = 64; endfunction
    function serial_base_seq make_seq(); return serial_b2b_seq::type_id::create("seq"); endfunction
  endclass

  // TS-06
  class serial_err_recovery_test extends serial_base_test;
    `uvm_component_utils(serial_err_recovery_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure(serial_env_cfg c); c.min_matches = 9; endfunction
    function serial_base_seq make_seq(); return serial_err_recovery_seq::type_id::create("seq"); endfunction
  endclass

  // TS-07
  class serial_reset_test extends serial_base_test;
    `uvm_component_utils(serial_reset_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure(serial_env_cfg c); c.min_matches = 15; endfunction
    function serial_base_seq make_seq(); return serial_reset_seq::type_id::create("seq"); endfunction
  endclass

  // TS-08
  class serial_line_noise_test extends serial_base_test;
    `uvm_component_utils(serial_line_noise_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure(serial_env_cfg c); c.min_matches = 1; endfunction
    function serial_base_seq make_seq(); return serial_line_noise_seq::type_id::create("seq"); endfunction
  endclass

  // TS-09
  class serial_random_test extends serial_base_test;
    `uvm_component_utils(serial_random_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void configure(serial_env_cfg c); c.min_matches = 500; endfunction
    function serial_base_seq make_seq(); return serial_random_seq::type_id::create("seq"); endfunction
  endclass
endpackage
