// br_sva_bind.sv - attaches the black-box checker br_sva to every axi2apb_bridge instance
// (bind on the module type: no edit to the RTL or to the bench top). The ports are
// connected to the DUT's own interface ports, so the checker sees exactly the pins the
// bridge drives and samples. DATA_WIDTH is taken from the bound instance.
`timescale 1ns/1ps
bind axi2apb_bridge br_sva #(.DW(DATA_WIDTH)) u_br_sva (
  .clk(axi4_lite.ACLK), .aresetn(axi4_lite.ARESETn), .presetn(apb3.PRESETn),
  .awaddr(axi4_lite.AWADDR), .awvalid(axi4_lite.AWVALID), .awready(axi4_lite.AWREADY),
  .wdata(axi4_lite.WDATA), .wstrb(axi4_lite.WSTRB), .wvalid(axi4_lite.WVALID), .wready(axi4_lite.WREADY),
  .bresp(axi4_lite.BRESP), .bvalid(axi4_lite.BVALID), .bready(axi4_lite.BREADY),
  .araddr(axi4_lite.ARADDR), .arvalid(axi4_lite.ARVALID), .arready(axi4_lite.ARREADY),
  .rdata(axi4_lite.RDATA), .rresp(axi4_lite.RRESP), .rvalid(axi4_lite.RVALID), .rready(axi4_lite.RREADY),
  .paddr(apb3.PADDR), .psel(apb3.PSEL), .penable(apb3.PENABLE), .pwrite(apb3.PWRITE),
  .pwdata(apb3.PWDATA), .prdata(apb3.PRDATA), .pready(apb3.PREADY), .pslverr(apb3.PSLVERR)
);
