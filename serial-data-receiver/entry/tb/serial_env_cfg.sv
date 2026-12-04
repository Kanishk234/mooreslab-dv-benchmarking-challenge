// serial_env_cfg.sv - per-test configuration of the environment
class serial_env_cfg extends uvm_object;
  `uvm_object_utils(serial_env_cfg)
  int unsigned min_matches = 1;  // CHK-SB-NONVACUOUS threshold, set per test
  function new(string name = "serial_env_cfg"); super.new(name); endfunction
endclass
