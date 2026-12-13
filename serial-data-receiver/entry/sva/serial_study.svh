// serial_study.svh - compile-time gate for the study switches.
//
// The switches that relax or replace a check (+SB_ONLY, +AMB01_START, +AMB01_ACK, +AMB04_IDLE,
// +AMB04_ACK, +AMB05_DONTCARE, +AMB05_ACK, +TPUT10_ASWRITTEN) exist only for scripts/mutate.sh and
// scripts/amb_check.sh. They are honoured only in a study build (DEFINES=+define+SER_STUDY,
// which those two scripts pass to scripts/build.sh). In every other build, the sign-off
// build included, `SER_STUDY_ARG reads as 0 whatever the command line says, and tb_top stops
// the run with SIGNOFF-GUARD if one of them is given, so a sign-off binary cannot be relaxed
// at run time.
`ifndef SERIAL_STUDY_SVH
`define SERIAL_STUDY_SVH
`ifdef SER_STUDY
  `define SER_STUDY_ARG(NAME) $test$plusargs(NAME)
`else
  `define SER_STUDY_ARG(NAME) 1'b0
`endif
`endif
