// br_sva_bind.sv - attaches the black-box checker br_sva to every axi2apb_bridge instance
// (bind on the module type: no edit to the RTL or to the bench top). The ports are
// connected to the DUT's own interface ports, so the checker sees exactly the pins the
// bridge drives and samples. ADDR_WIDTH and DATA_WIDTH are taken from the bound instance.
// ENV_LIVE = 1: this environment's APB responder bounds every wait while TO_EN = 0 (at most
// 255 wait states outside the never-ready regions), so the TO_EN = 0 liveness checks apply.
//
// The interface-level protocol checkers are bound to the interface types, so they check every
// AXI4-Lite and APB3 link built from those interfaces, with that interface's own widths.
`timescale 1ns/1ps
bind axi2apb_bridge br_sva #(.AW(ADDR_WIDTH), .DW(DATA_WIDTH), .ENV_LIVE(1'b1)) u_br_sva (
  .clk(axi4_lite.ACLK), .aresetn(axi4_lite.ARESETn), .presetn(apb3.PRESETn),
  .awaddr_p(axi4_lite.AWADDR), .awvalid(axi4_lite.AWVALID), .awready(axi4_lite.AWREADY),
  .wdata(axi4_lite.WDATA), .wstrb(axi4_lite.WSTRB), .wvalid(axi4_lite.WVALID), .wready(axi4_lite.WREADY),
  .bresp(axi4_lite.BRESP), .bvalid(axi4_lite.BVALID), .bready(axi4_lite.BREADY),
  .araddr_p(axi4_lite.ARADDR), .arvalid(axi4_lite.ARVALID), .arready(axi4_lite.ARREADY),
  .rdata(axi4_lite.RDATA), .rresp(axi4_lite.RRESP), .rvalid(axi4_lite.RVALID), .rready(axi4_lite.RREADY),
  .paddr_p(apb3.PADDR), .psel(apb3.PSEL), .penable(apb3.PENABLE), .pwrite(apb3.PWRITE),
  .pwdata(apb3.PWDATA), .prdata(apb3.PRDATA), .pready(apb3.PREADY), .pslverr(apb3.PSLVERR)
);

bind axi4lite_if axi4lite_proto_sva #(.AW(ADDR_WIDTH), .DW(DATA_WIDTH)) u_proto (
  .clk(ACLK), .aresetn(ARESETn),
  .awaddr(AWADDR), .awvalid(AWVALID), .awready(AWREADY),
  .wdata(WDATA), .wstrb(WSTRB), .wvalid(WVALID), .wready(WREADY),
  .bresp(BRESP), .bvalid(BVALID), .bready(BREADY),
  .araddr(ARADDR), .arvalid(ARVALID), .arready(ARREADY),
  .rdata(RDATA), .rresp(RRESP), .rvalid(RVALID), .rready(RREADY)
);

// QUIET_PSLVERR follows the build: 0 by default (the responder drives legal PSLVERR noise
// outside the completing cycle), 1 in the quiet build (+define+BR_APB_QUIET).
`ifdef BR_APB_QUIET
bind apb3_if apb3_proto_sva #(.AW(ADDR_WIDTH), .DW(DATA_WIDTH), .QUIET_PSLVERR(1'b1)) u_proto (
`else
bind apb3_if apb3_proto_sva #(.AW(ADDR_WIDTH), .DW(DATA_WIDTH), .QUIET_PSLVERR(1'b0)) u_proto (
`endif
  .clk(PCLK), .aresetn(PRESETn),
  .paddr(PADDR), .psel(PSEL), .penable(PENABLE), .pwrite(PWRITE),
  .pwdata(PWDATA), .prdata(PRDATA), .pready(PREADY), .pslverr(PSLVERR)
);
