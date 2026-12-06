// nic_sva_defs.svh - shared failure action for every assertion in sva/.
// A failing assertion is reported through UVM (uvm_report_error), so it is counted in the
// UVM error total and turns the test verdict into TEST FAILED, exactly like a scoreboard
// error. The message carries the assertion name as the report ID, the instance path (%m)
// and the sampled values the assertion was evaluated on.
`ifndef NIC_SVA_DEFS_SVH
`define NIC_SVA_DEFS_SVH
`define NIC_SVA_FAIL(NAME, MSG) \
  uvm_pkg::uvm_report_error(NAME, $sformatf("%m: %s", MSG), uvm_pkg::UVM_NONE, `__FILE__, `__LINE__);
`endif
