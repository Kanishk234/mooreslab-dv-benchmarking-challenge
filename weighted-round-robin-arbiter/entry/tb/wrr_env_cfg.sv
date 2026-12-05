// wrr_env_cfg.sv - per-test configuration
class wrr_env_cfg extends uvm_object;
  `uvm_object_utils(wrr_env_cfg)
  int unsigned min_grants      = 1;   // CHK-NONVACUOUS: acked grants that must be compared
  int unsigned min_fair_checks = 0;   // CHK-NONVACUOUS for fairness-oriented tests
  // CHK-STARVE bound: worst case is every other requestor at max weight, (N-1)*2^PW grants,
  // plus a refill and margin.
  int unsigned starve_limit    = N * (2 ** PRIORITY_W) + N + 4;
  function new(string name = "wrr_env_cfg"); super.new(name); endfunction
endclass
