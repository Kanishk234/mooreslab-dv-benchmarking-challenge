// tb_top.sv - clock, bundle interfaces, DUT, black-box SVA, UVM start-up.
`timescale 1ns/1ps
module tb_top;
  import uvm_pkg::*;
  import br_pkg::*;
  import br_test_pkg::*;

  logic clk = 1'b0;
  always #5 clk = ~clk;                 // single clock domain: PCLK = ACLK (MAS §4.1)

  br_ctl_if ctl (clk);
  initial ctl.aresetn = 1'b0;

  axi4lite_if #(.ADDR_WIDTH(32), .DATA_WIDTH(DW)) axi (.ACLK(clk), .ARESETn(ctl.aresetn));
  apb3_if     #(.ADDR_WIDTH(32), .DATA_WIDTH(DW)) apb (.PCLK(clk), .PRESETn(ctl.aresetn));

  axi2apb_bridge #(.ADDR_WIDTH(32), .DATA_WIDTH(DW)) dut (.axi4_lite(axi.slave), .apb3(apb.master));

  br_sva #(.DW(DW)) u_sva (
    .clk(clk), .aresetn(ctl.aresetn),
    .awaddr(axi.AWADDR), .awvalid(axi.AWVALID), .awready(axi.AWREADY),
    .wdata(axi.WDATA), .wstrb(axi.WSTRB), .wvalid(axi.WVALID), .wready(axi.WREADY),
    .bresp(axi.BRESP), .bvalid(axi.BVALID), .bready(axi.BREADY),
    .araddr(axi.ARADDR), .arvalid(axi.ARVALID), .arready(axi.ARREADY),
    .rdata(axi.RDATA), .rresp(axi.RRESP), .rvalid(axi.RVALID), .rready(axi.RREADY),
    .paddr(apb.PADDR), .psel(apb.PSEL), .penable(apb.PENABLE), .pwrite(apb.PWRITE),
    .pwdata(apb.PWDATA), .prdata(apb.PRDATA), .pready(apb.PREADY), .pslverr(apb.PSLVERR)
  );

  // +TRACE=<n>: print both buses at the first n edges (failure triage)
  int unsigned trace_n = 0;
  initial void'($value$plusargs("TRACE=%d", trace_n));
  always @(posedge clk)
    if (ctl.cycle < trace_n)
      $display("[TRACE] %0d rstn=%0b AW %0b%0b %h W %0b%0b %h/%b B %0b%0b %0d AR %0b%0b %h R %0b%0b %0d %h | APB sel=%0b en=%0b wr=%0b %h wd=%h rd=%h rdy=%0b err=%0b",
               ctl.cycle, ctl.aresetn, axi.AWVALID, axi.AWREADY, axi.AWADDR, axi.WVALID, axi.WREADY, axi.WDATA, axi.WSTRB,
               axi.BVALID, axi.BREADY, axi.BRESP, axi.ARVALID, axi.ARREADY, axi.ARADDR, axi.RVALID, axi.RREADY, axi.RRESP,
               axi.RDATA, apb.PSEL, apb.PENABLE, apb.PWRITE, apb.PADDR, apb.PWDATA, apb.PRDATA, apb.PREADY, apb.PSLVERR);

  initial begin
    string test_name = "br_smoke_test";
    void'($value$plusargs("UVM_TESTNAME=%s", test_name));   // UVM_NO_DPI build
    uvm_config_db#(br_axi_vif_t)::set(null, "*", "axi_vif", axi);
    uvm_config_db#(br_apb_vif_t)::set(null, "*", "apb_vif", apb);
    uvm_config_db#(br_ctl_vif_t)::set(null, "*", "ctl_vif", ctl);
    run_test(test_name);
  end

  initial begin
    int unsigned max_cycles = 500_000;
    void'($value$plusargs("MAX_CYCLES=%d", max_cycles));
    repeat (max_cycles) @(posedge clk);
    `uvm_fatal("WATCHDOG", $sformatf("simulation exceeded %0d cycles", max_cycles))
  end
endmodule
