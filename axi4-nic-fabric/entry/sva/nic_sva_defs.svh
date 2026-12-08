// nic_sva_defs.svh - shared failure action for every assertion in sva/.
// The checkers are standalone by default: a failing assertion is reported as a simulator error
// ($error, message "[<assertion>] <instance path>: <sampled values>"), which scripts/run.sh
// counts as a failure (a run passes only with no %Error line). No package is needed, so the
// checkers can be reused in any bench or in formal.
// The UVM bench opts in with +define+NIC_SVA_UVM (scripts/build.sh): each failure is then also
// a uvm_report_error with the assertion name as the report ID, so it is counted in the UVM
// error total and turns the test verdict into TEST FAILED, exactly like a scoreboard error.
`ifndef NIC_SVA_DEFS_SVH
`define NIC_SVA_DEFS_SVH
`ifdef NIC_SVA_UVM
`define NIC_SVA_FAIL(NAME, MSG) \
  begin $error("[%s] %m: %s", NAME, MSG); uvm_pkg::uvm_report_error(NAME, $sformatf("%m: %s", MSG), uvm_pkg::UVM_NONE, `__FILE__, `__LINE__); end
`else
`define NIC_SVA_FAIL(NAME, MSG) \
  $error("[%s] %m: %s", NAME, MSG);
`endif
`endif
