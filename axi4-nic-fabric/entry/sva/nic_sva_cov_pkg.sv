// nic_sva_cov_pkg.sv - cover-hit counters for the checkers in sva/ (no UVM, no other package).
// Every cover property's pass action calls sva_hit("<label>"); hits are summed over all bound
// instances. The UVM base test prints one "SVA-COVER <label> hits=<n>" line per label in
// report_phase, and scripts/collect_evidence.sh takes the union over the regression, so each
// assertion's antecedent cover (AC_*) shows that the assertion was not vacuous. A bench without
// UVM can print the same table from nic_sva_cov_pkg::sva_hits in a final block.
package nic_sva_cov_pkg;
  int unsigned sva_hits[string];
  function automatic void sva_hit(string k); sva_hits[k]++; endfunction
endpackage
