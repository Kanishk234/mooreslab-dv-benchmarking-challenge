// wrr_sva_pkg.sv - SVA bookkeeping, deliberately free of UVM (no uvm_pkg import), so the
// checkers in sva/ can be reused in any bench (formal, another simulator flow) with only
// this file. Every assertion action block calls sva_fail() before $error; every cover
// property calls sva_hit("<label>") (per-requestor covers in generate loops aggregate under
// one label). wrr_base_test adds n_sva_fail to the UVM verdict and prints one
// "SVA-COVER <label> hits=<n>" line per cover, so antecedent non-vacuity is in every log.
`timescale 1ns/1ps
package wrr_sva_pkg;
  int unsigned n_sva_fail = 0;
  int unsigned sva_hits[string];
  function automatic void sva_fail(); n_sva_fail++; endfunction
  function automatic void sva_hit(string label);
    if (sva_hits.exists(label)) sva_hits[label]++; else sva_hits[label] = 1;
  endfunction
endpackage
