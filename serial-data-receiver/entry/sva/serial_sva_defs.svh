// serial_sva_defs.svh - action-block macros shared by the serial SVA checkers.
//
// Default (checker used on its own, e.g. in a formal or another bench): a failure is a
// plain $error with %m and the sampled operands, and a cover hit does nothing extra, so
// the checkers have no package or UVM dependency.
// With +define+SER_SVA_COUNT (set in tb/files.f for the UVM bench): failures and cover hits
// are also counted in serial_sva_pkg, so the UVM test adds SVA failures to its verdict and
// prints the per-cover SVA-COVER table.
`ifndef SERIAL_SVA_DEFS_SVH
`define SERIAL_SVA_DEFS_SVH
`ifdef SER_SVA_COUNT
  `define SER_SVA_FAIL(ID, MSG) begin $error("%m %s: %s", ID, MSG); serial_sva_pkg::fail(ID); end
  `define SER_SVA_HIT(ID) serial_sva_pkg::hit(ID);
`else
  `define SER_SVA_FAIL(ID, MSG) begin $error("%m %s: %s", ID, MSG); end
  `define SER_SVA_HIT(ID) ;
`endif
`endif
