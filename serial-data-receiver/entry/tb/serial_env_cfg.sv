// serial_env_cfg.sv - per-test configuration of the environment
class serial_env_cfg extends uvm_object;
  `uvm_object_utils(serial_env_cfg)
  int unsigned min_matches = 1;  // CHK-SB-NONVACUOUS threshold (a floor), set per test
  // CHK-SB-GOLDEN: for a fixed directed sequence, the exact list of bytes the DUT must emit,
  // derived by hand from the spec (testplan.md TS-06). Empty = not used. This is an oracle
  // independent of the predictor: it also pins the exact count.
  bit [7:0]    golden_bytes[$];
  function new(string name = "serial_env_cfg"); super.new(name); endfunction
endclass
