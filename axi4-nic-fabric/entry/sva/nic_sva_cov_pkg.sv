// nic_sva_cov_pkg.sv - cover-hit counters for the checkers in sva/ (no UVM, no other package).
// Every cover property's pass action calls sva_hit("<label>"); hits are summed over all bound
// instances. The UVM base test prints one "SVA-COVER <label> hits=<n>" line per label in
// report_phase, and scripts/collect_evidence.sh takes the union over the regression, so each
// assertion's antecedent cover (AC_*) shows that the assertion was not vacuous. A bench without
// UVM can print the same table from nic_sva_cov_pkg::sva_hits in a final block.
// Each checker also records the hit per instance (sva_hit_at: "<label> <instance>", the instance
// being S<n> / M<n> for a port checker and the bound arbiter or address stage for the crossbar
// checkers), printed as "SVA-COVER-AT <label> <instance> hits=<n>", so non-vacuity can be read per
// port and per side, not only summed.
package nic_sva_cov_pkg;
  int unsigned sva_hits[string];
  int unsigned sva_hits_at[string];
  function automatic void sva_hit(string k); sva_hits[k]++; endfunction
  function automatic void sva_hit_at(string k, string inst); sva_hits[k]++; sva_hits_at[{k, " ", inst}]++; endfunction
  // Assertion failures (`NIC_SVA_FAIL): name and message in order, for an environment to report.
  string       sva_fail_name[$], sva_fail_msg[$];
  function automatic void sva_fail(string name, string msg); sva_fail_name.push_back(name); sva_fail_msg.push_back(msg); endfunction
endpackage
