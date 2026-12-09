// tb_top.sv - clock, interface, DUT, black-box SVA, UVM start-up.
// Both SVA modules attach through `bind weighted_round_robin` (sva/wrr_if_sva.sv, sva/wrr_wb_sva.sv).
`timescale 1ns/1ps
module tb_top;
  import uvm_pkg::*;
  import wrr_pkg::*;
  import wrr_test_pkg::*;

  logic clk = 1'b0;
  always #(wrr_pkg::TCLK_NS / 2.0) clk = ~clk;   // single clock domain (MAS §10.1)
  initial if (!wrr_pkg::TIMING_OK)
    $fatal(1, "wrr_pkg: bench timing constants violate 1 < ACK_DLY_NS and ACK_DLY_NS + GLITCH_NS < TCLK_NS");

  wrr_if #(.N(N), .PRIORITY_W(PRIORITY_W), .ID_BITS(ID_BITS)) vif (clk);

  weighted_round_robin #(.N(N), .PRIORITY_W(PRIORITY_W), .ID_BITS(ID_BITS), .CREDIT_W(CREDIT_W)) dut (
    .clk      (clk),
    .rst      (vif.rst),
    .req      (vif.req),
    .ack      (vif.ack),
    .gnt_w    (vif.gnt_w),
    .gnt_id   (vif.gnt_id),
    .prio     (vif.prio),
    .prio_id  (vif.prio_id),
    .prio_upt (vif.prio_upt)
  );

  // Port SVA (wrr_if_sva) attaches itself with `bind weighted_round_robin` at the end of
  // sva/wrr_if_sva.sv, on the DUT's own port names, so any bench that compiles that file
  // and instantiates the RTL gets the port checks without wiring them here.

  // CHK-PARAM (TS-11, negative): the configuration must be one the MAS allows. Checked at
  // time 0, before any stimulus; scripts/param_neg.sh builds illegal values and expects it.
  initial begin
    if (!(N inside {4, 8, 16, 32, 64}))
      $fatal(1, "%m: CHK-PARAM: N=%0d is not a power of two in 4..64 (MAS §3, §15)", N);
    if (ID_BITS != $clog2(N))
      $fatal(1, "%m: CHK-PARAM: ID_BITS=%0d must equal $clog2(N)=%0d (MAS §15), so every prio_id / gnt_id value names a requestor",
             ID_BITS, $clog2(N));
    // PRIORITY_W = 1 (weights 0/1, CREDIT_MAX = 2) is outside the DV-supported range: the
    // coverage classes (zero / low / high / max weight, credit two / mid / max) need at least
    // four weight values to be distinct. Rejected here and waived in testplan §1.5 (W-07).
    if (PRIORITY_W < 2)
      $fatal(1, "%m: CHK-PARAM: PRIORITY_W=%0d is below the DV-supported minimum of 2 (testplan W-07)", PRIORITY_W);
    if (CREDIT_W <= PRIORITY_W)
      $fatal(1, "%m: CHK-PARAM: CREDIT_W=%0d cannot hold the largest refill 2^PRIORITY_W=%0d (MAS §6.2)",
             CREDIT_W, 2 ** PRIORITY_W);
  end

  initial begin
    vif.rst = 1'b1; vif.req = '0; vif.ack = 1'b0; vif.prio_upt = 1'b0; vif.prio_id = '0; vif.prio = '0;
  end

  initial begin
    string test_name = "wrr_smoke_test";
    void'($value$plusargs("UVM_TESTNAME=%s", test_name));   // UVM_NO_DPI build
    uvm_config_db#(wrr_vif_t)::set(null, "*", "vif", vif);
    run_test(test_name);
  end

  // +TRACE=<n>: print the pins sampled at the first n clock edges (debug / failure triage)
  int unsigned trace_n = 0;
  initial void'($value$plusargs("TRACE=%d", trace_n));
  always @(posedge clk)
    if (vif.cycle < trace_n)
      $display("[TRACE] cyc=%0d rst=%0b req=%h ack=%0b upt=%0b id=%0d prio=%0d | gnt_w=%h gnt_id=%0d",
               vif.cycle, vif.rst, vif.req, vif.ack, vif.prio_upt, vif.prio_id, vif.prio, vif.gnt_w, vif.gnt_id);

  initial begin
    int unsigned max_cycles = 400_000;
    void'($value$plusargs("MAX_CYCLES=%d", max_cycles));
    repeat (max_cycles) @(posedge clk);
    `uvm_fatal("WATCHDOG", $sformatf("simulation exceeded %0d cycles", max_cycles))
  end
  // FCOV lines are also printed from a final block, so they appear even when the UVM
  // report phase is cut short (a $fatal, a timeout); see wrr_coverage::dump_fcov.
  final if (wrr_coverage::inst != null) wrr_coverage::inst.dump_fcov("final");
endmodule
