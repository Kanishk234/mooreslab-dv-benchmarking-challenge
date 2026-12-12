// serial_pkg.sv - verification components for serial_dp
`timescale 1ns/1ps
package serial_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"
  `include "serial_study.svh"

  `include "serial_items.sv"
  `include "serial_env_cfg.sv"
  `include "serial_in_agent.sv"
  `include "serial_out_agent.sv"
  `include "serial_predictor.sv"
  `include "serial_scoreboard.sv"
  `include "serial_out_checker.sv"
  `include "serial_coverage.sv"     // from ../cov
  `include "serial_env.sv"
endpackage
