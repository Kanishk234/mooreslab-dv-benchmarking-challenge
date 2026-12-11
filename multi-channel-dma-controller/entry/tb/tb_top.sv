// tb_top.sv - DUT `dma` with the bundle's AXI4_if / APB_if, UVM environment, SVA binding.
`timescale 1ns/1ps
module tb_top;
  import uvm_pkg::*;
  import dma_pkg::*;
  import dma_test_pkg::*;

  logic clk = 0;
  always #5 clk = ~clk;                         // 100 MHz

  dma_ctl_if #(.N_CH(N_CH)) ctl (.clk(clk));
  AXI4_if #(.ADDR_W(32), .DATA_W(32), .ID_W(4)) axi ();
  APB_if apb ();

  assign axi.ACLK    = clk;
  assign axi.ARESETn = ctl.rstn;
  assign apb.Pclk    = clk;
  assign apb.Presetn = ctl.rstn;

  dma #(.N_CH(N_CH), .AXI_ADDR_W(32), .AXI_DATA_W(32)) dut (
    .clk(clk), .rstn(ctl.rstn), .axi(axi), .apb(apb),
    .ch_sync_i(ctl.ch_sync), .ch_irq(ctl.ch_irq), .dma_irq(ctl.dma_irq)
  );

  dma_sva #(.N_CH(N_CH)) u_sva (
    .clk(clk), .rstn(ctl.rstn),
    .awid(axi.AWID), .awaddr(axi.AWADDR), .awlen(axi.AWLEN), .awsize(axi.AWSIZE), .awburst(axi.AWBURST),
    .awvalid(axi.AWVALID), .awready(axi.AWREADY),
    .wdata(axi.WDATA), .wstrb(axi.WSTRB), .wlast(axi.WLAST), .wvalid(axi.WVALID), .wready(axi.WREADY),
    .bid(axi.BID), .bresp(axi.BRESP), .bvalid(axi.BVALID), .bready(axi.BREADY),
    .arid(axi.ARID), .araddr(axi.ARADDR), .arlen(axi.ARLEN), .arsize(axi.ARSIZE), .arburst(axi.ARBURST),
    .arvalid(axi.ARVALID), .arready(axi.ARREADY),
    .rid(axi.RID), .rdata(axi.RDATA), .rresp(axi.RRESP), .rlast(axi.RLAST), .rvalid(axi.RVALID), .rready(axi.RREADY),
    .ch_irq(ctl.ch_irq), .dma_irq(ctl.dma_irq)
  );

  // Round-robin order checker inside the arbiter (white-box: req/grant/accept are internal,
  // the descriptor queue hides unfair rotation from the AXI port unless it is full).
  bind dma_rr_arbiter dma_arb_sva #(.N(N)) u_arb_sva (.clk(clk), .rstn(rstn), .accept(accept), .req(req), .grant(grant));

  // Tier-2 occupancy checkers inside the data FIFO and the descriptor queue (white-box:
  // overflow / underflow are invisible on the ports until data is lost, BUG-005).
  bind dma_fifo       dma_occ_sva #(.DEPTH(DEPTH), .NAME("data_fifo"))  u_occ_sva (.clk(clk), .rstn(rstn), .push(wr_en), .pop(rd_en), .full(full), .empty(empty), .count(count));
  bind dma_desc_queue dma_occ_sva #(.DEPTH(DEPTH), .NAME("desc_queue")) u_occ_sva (.clk(clk), .rstn(rstn), .push(push),  .pop(pop),   .full(full), .empty(empty), .count(count));

  // APB3 protocol checker on the register port (stimulus legality + DUT PREADY/PRDATA rules)
  dma_apb_sva u_apb_sva (
    .clk(clk), .presetn(ctl.rstn), .psel(apb.Psel), .penable(apb.Penable), .pwrite(apb.Pwrite), .pready(apb.Pready),
    .paddr(apb.Paddr), .pwdata(apb.Pwdata), .prdata(apb.Prdata)
  );

  // Cycle-sampled APB phase-transition coverage (illegal transitions are illegal_bins)
  dma_apb_phase_cov u_apb_phase_cov (.clk(clk), .presetn(ctl.rstn), .psel(apb.Psel), .penable(apb.Penable), .pready(apb.Pready), .pwrite(apb.Pwrite));

  // +TRACE=<n>: print the AXI/IRQ pins for the first n cycles (debug aid)
  int unsigned trace_n = 0;
  initial void'($value$plusargs("TRACE=%d", trace_n));
  always @(posedge clk) if (ctl.cycle < trace_n)
    $display("[%0d] rstn=%0b AR %0b/%0b %08h l%0d id%0d | AW %0b/%0b %08h l%0d | W %0b/%0b %08h %b L%0b | R %0b/%0b L%0b | B %0b/%0b | irq=%b/%0b",
      ctl.cycle, ctl.rstn, axi.ARVALID, axi.ARREADY, axi.ARADDR, axi.ARLEN, axi.ARID,
      axi.AWVALID, axi.AWREADY, axi.AWADDR, axi.AWLEN, axi.WVALID, axi.WREADY, axi.WDATA, axi.WSTRB, axi.WLAST,
      axi.RVALID, axi.RREADY, axi.RLAST, axi.BVALID, axi.BREADY, ctl.ch_irq, ctl.dma_irq);

  initial begin
    uvm_config_db#(dma_axi_vif_t)::set(null, "*", "axi_vif", axi);
    uvm_config_db#(dma_apb_vif_t)::set(null, "*", "apb_vif", apb);
    uvm_config_db#(dma_ctl_vif_t)::set(null, "*", "ctl_vif", ctl);
    run_test();
  end

  // Watchdog (hang guard only; every test also bounds its own polls). 60 ms covers the longest
  // test: TS-04's destination-offset sweep moves four exactly-1 MiB transfers (~5.2 ms each).
  initial begin
    #60ms;
    $fatal(1, "watchdog: simulation did not finish within 60 ms");
  end
endmodule
