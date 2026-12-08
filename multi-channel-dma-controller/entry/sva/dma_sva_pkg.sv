// dma_sva_pkg.sv - UVM-free support package for the SVA checkers in sva/dma_sva.sv.
// The checkers only need a failure counter and a cover-hit table, so they depend on this
// package alone and can be reused in a formal or non-UVM bench. The UVM test reads the same
// counters (tests/dma_tests.sv) to fold SVA failures into its verdict and to print the
// per-run cover hits.
package dma_sva_pkg;
  // SVA failure count (incremented by every assertion action block)
  int unsigned sva_errors = 0;
  // SVA cover hit counts per label (incremented by the cover action blocks; printed by the
  // test as "SVA-COVER <label> hits=<n>")
  int unsigned sva_hits[string];
  function automatic void sva_hit(string k); sva_hits[k]++; endfunction
endpackage
