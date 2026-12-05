// tb_top.sv - clock, interface, DUT, black-box SVA, UVM start-up.
// White-box SVA attaches through `bind weighted_round_robin` (sva/wrr_wb_sva.sv).
`timescale 1ns/1ps
module tb_top;
  import uvm_pkg::*;
  import wrr_pkg::*;
  import wrr_test_pkg::*;

  logic clk = 1'b0;
  always #5 clk = ~clk;   // single clock domain (MAS §10.1)

  wrr_if #(.N(N), .PRIORITY_W(PRIORITY_W), .ID_BITS(ID_BITS)) vif (clk);

  weighted_round_robin #(.N(N), .PRIORITY_W(PRIORITY_W), .ID_BITS(ID_BITS), .CREDIT_W(8)) dut (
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

  wrr_if_sva #(.N(N), .PRIORITY_W(PRIORITY_W), .ID_BITS(ID_BITS)) u_if_sva (
    .clk(clk), .rst(vif.rst), .req(vif.req), .ack(vif.ack), .prio(vif.prio), .prio_id(vif.prio_id),
    .prio_upt(vif.prio_upt), .gnt_w(vif.gnt_w), .gnt_id(vif.gnt_id)
  );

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
endmodule
