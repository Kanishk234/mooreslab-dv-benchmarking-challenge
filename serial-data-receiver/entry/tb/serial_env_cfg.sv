// serial_env_cfg.sv - per-test configuration of the environment
class serial_env_cfg extends uvm_object;
  `uvm_object_utils(serial_env_cfg)
  int unsigned min_matches = 1;  // CHK-SB-NONVACUOUS threshold (a floor), set per test
  // CHK-SB-GOLDEN: for a fixed directed sequence, the exact list of bytes the DUT must emit,
  // derived by hand from the spec (testplan.md TS-06). Empty = not used. This is an oracle
  // independent of the predictor: it also pins the exact count.
  bit [7:0]    golden_bytes[$];
  // CHK-SB-FRAMING enable: compare the input monitor's frame outcomes with the DUT FSM's STOP
  // decisions (sva/serial_fsm_probe.sv). On by default; a bench that reuses the scoreboard
  // without the white-box probe sets it to 0 (the check is also skipped, with a notice, when
  // the probe is not bound).
  bit          chk_framing = 1;
  function new(string name = "serial_env_cfg"); super.new(name); endfunction
endclass
