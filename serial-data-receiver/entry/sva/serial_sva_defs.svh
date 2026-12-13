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
`include "serial_study.svh"
`ifdef SER_SVA_COUNT
  // serial_if_sva also prints a time-0 $warning from the SVA layer when +SB_ONLY is active,
  // so the relaxed verdict is announced even before any failure is suppressed.
  // +SB_ONLY (scripts/mutate.sh scoreboard-only rerun) keeps SVA failures out of the verdict so
  // that it comes from the black-box scoreboard alone; it is never used for a sign-off run. A
  // suppressed failure is not silent: each one is still printed, as a $warning tagged
  // SB_ONLY-SUPPRESSED, and the test prints a NOT A SIGN-OFF RUN banner. scripts/regress.sh
  // (the sign-off regression) fails if any log carries that banner, SB_ONLY-SUPPRESSED, or an
  // AMB04-ALT / AMB05-ALT tag (SIGNOFF-GUARD), and accepts no plusargs in its test lists.
  `define SER_SVA_FAIL(ID, MSG) begin if (!serial_sva_pkg::sb_only) begin $error("%m %s: %s", ID, MSG); serial_sva_pkg::fail(ID); end \
                                      else $warning("%m SB_ONLY-SUPPRESSED %s: %s", ID, MSG); end
  `define SER_SVA_HIT(ID) serial_sva_pkg::hit(ID);
  // Instance registration: one call per elaborated checker instance (CHK-SVA-BOUND).
  `define SER_SVA_BOUND(NAME) initial serial_sva_pkg::bound(NAME);
`else
  `define SER_SVA_FAIL(ID, MSG) begin $error("%m %s: %s", ID, MSG); end
  `define SER_SVA_HIT(ID) ;
  `define SER_SVA_BOUND(NAME)
`endif
`endif
