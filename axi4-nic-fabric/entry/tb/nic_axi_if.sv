// nic_axi_if.sv - one AXI4 port of the fabric (any of the 9). Declared at the largest
// widths used by the fabric (512-bit data, 18-bit ID); tb_top connects the low bits of
// narrower ports, and each agent knows its port's real data and ID width from its config.
// Cycle numbering: an observation of the handshake at rising edge k carries cycle k (the
// monitor samples it at the falling edge before, when the counter still reads k - 1).
`timescale 1ns/1ps
interface nic_axi_if (input logic clk);
  logic         rst;
  int unsigned  cycle = 0;
  always @(posedge clk) cycle <= cycle + 1;

  logic [17:0]  awid;    logic [39:0] awaddr;  logic [7:0] awlen;   logic [2:0] awsize;
  logic [1:0]   awburst; logic        awlock;  logic [3:0] awcache; logic [2:0] awprot;
  logic [3:0]   awqos;   logic        awvalid; logic       awready;
  logic [511:0] wdata;   logic [63:0] wstrb;   logic       wlast;   logic       wvalid;  logic wready;
  logic [17:0]  bid;     logic [1:0]  bresp;   logic       bvalid;  logic       bready;
  logic [17:0]  arid;    logic [39:0] araddr;  logic [7:0] arlen;   logic [2:0] arsize;
  logic [1:0]   arburst; logic        arlock;  logic [3:0] arcache; logic [2:0] arprot;
  logic [3:0]   arqos;   logic        arvalid; logic       arready;
  logic [17:0]  rid;     logic [511:0] rdata;  logic [1:0] rresp;   logic       rlast;
  logic         rvalid;  logic        rready;
endinterface
