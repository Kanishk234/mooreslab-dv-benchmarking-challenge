// serial_pkg.sv - verification components for serial_dp
`timescale 1ns/1ps
package serial_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"
  `include "serial_study.svh"
  `include "serial_spec_const.svh"

  `include "serial_items.sv"
  `include "serial_env_cfg.sv"
  `include "serial_driver.sv"
  `include "serial_in_monitor.sv"
  `include "serial_in_agent.sv"
  `include "serial_rst_driver.sv"
  `include "serial_rst_monitor.sv"
  `include "serial_rst_agent.sv"
  `include "serial_out_monitor.sv"
  `include "serial_out_agent.sv"
  `include "serial_predictor.sv"
  `include "serial_scoreboard.sv"
  `include "serial_out_checker.sv"
  `include "serial_timing_checker.sv"
  `include "serial_cov_common.svh"  // from ../cov: one file per coverage component
  `include "serial_frame_cov.sv"
  `include "serial_reset_cov.sv"
  `include "serial_glitch_cov.sv"
  `include "serial_out_cov.sv"
  `include "serial_toggle_cov.sv"
  `include "serial_rst_pin_cov.sv"
  `include "serial_env.sv"
endpackage
