// wrr_env_cfg.sv - per-test configuration
class wrr_env_cfg extends uvm_object;
  `uvm_object_utils(wrr_env_cfg)
  int unsigned min_grants      = 1;   // CHK-NONVACUOUS: acked grants that must be compared
  int unsigned min_fair_checks = 0;   // CHK-NONVACUOUS for fairness-oriented tests
  // CHK-STARVE bound: the derived worst-case wait STARVE_BOUND (wrr_pkg, testplan.md §1.2),
  // reported when a wait reaches STARVE_BOUND + 1 progressing cycles.
  int unsigned starve_limit    = STARVE_BOUND + 1;
  // CHK-WORST-WAIT (TS-09): when non-zero, the longest progressing wait observed in the test
  // must equal this value exactly. The directed worst-case test constructs it.
  int unsigned expect_max_wait = 0;
  // CHK-COVER: names of coverage events (wrr_coverage::hit) this test must reach at least
  // once. A directed test that misses its target scenario fails instead of passing vacuously.
  string       req_covers[$];
  function void set_covers(string s);
    string w = "";
    for (int i = 0; i <= s.len(); i++)
      if (i == s.len() || s[i] == " ") begin if (w != "") req_covers.push_back(w); w = ""; end
      else w = {w, s[i]};
  endfunction
  function new(string name = "wrr_env_cfg"); super.new(name); endfunction
endclass
