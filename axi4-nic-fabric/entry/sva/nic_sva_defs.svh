// nic_sva_defs.svh - shared failure action for every assertion in sva/.
// A failing assertion is reported as a simulator error ($error, message "[<assertion>] <instance
// path>: <sampled values>"), which scripts/run.sh counts as a failure (a run passes only with no
// %Error line), and is recorded in nic_sva_cov_pkg (sva_fail: name + message). The checkers depend
// on that small package only (no UVM), so they can be reused in any bench or in formal. The UVM
// bridge lives on the environment side: the base test (tests/nic_tests.sv) turns every recorded
// failure into a uvm_report_error with the assertion name as the report ID, so SVA failures are
// counted in the UVM error total and turn the verdict into TEST FAILED like a scoreboard error.
`ifndef NIC_SVA_DEFS_SVH
`define NIC_SVA_DEFS_SVH
`define NIC_SVA_FAIL(NAME, MSG)   begin $error("[%s] %m: %s", NAME, MSG); nic_sva_cov_pkg::sva_fail(NAME, $sformatf("%m: %s", MSG)); end
`endif
