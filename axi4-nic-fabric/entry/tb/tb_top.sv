// tb_top.sv - axi_nic_fabric_top with nine nic_axi_if ports, UVM environment, port SVA.
// Internal (Tier-2) checkers are attached by the bind statements in sva/nic_xbar_sva.sv.
`timescale 1ns/1ps
module tb_top;
  import uvm_pkg::*;
  import nic_pkg::*;
  import nic_test_pkg::*;

  logic clk = 0;
  always #5 clk = ~clk;                     // 100 MHz

  nic_ctl_if ctl (.clk(clk));
  wire rst = ctl.rst;
  nic_axi_if s_if [S_COUNT] (.clk(clk));
  nic_axi_if m_if [M_COUNT] (.clk(clk));

  for (genvar k = 0; k < S_COUNT; k++) begin : g_s
    assign s_if[k].rst = ctl.rst;
    // narrower ports: unused upper bits read as 0
    if (S_BYTES[k] < 64) begin : g_hi
      assign s_if[k].rdata[511:S_BYTES[k]*8] = '0;
    end
    assign s_if[k].bid[17:4] = '0;
    assign s_if[k].rid[17:4] = '0;
`ifdef NIC_SVA_INST   // alternative: checker on the TB interface (default: sva/nic_sva_bind.sv binds it into the DUT)
    nic_port_sva #(.MGR(0), .IDW(4), .PORT(k), .MAXSIZE($clog2(S_BYTES[k])), .ONE_OUT(S_BYTES[k] < M_BYTES)) u_sva (.p(s_if[k]));
`endif
  end
  for (genvar k = 0; k < M_COUNT; k++) begin : g_m
    assign m_if[k].rst = ctl.rst;
    if (M_IDW[k] < 18) begin : g_hi
      assign m_if[k].awid[17:M_IDW[k]] = '0;
      assign m_if[k].arid[17:M_IDW[k]] = '0;
    end
`ifdef NIC_SVA_INST
    nic_port_sva #(.MGR(1), .IDW(M_IDW[k]), .PORT(k), .MAXSIZE(6)) u_sva (.p(m_if[k]));
`endif
  end

  axi_nic_fabric_top dut (
`include "nic_dut_conn.svh"
  );

  initial ctl.rst = 1;                      // power-on reset, released by the test

  // config_db needs constant indices for interface arrays
  initial begin
    uvm_config_db#(nic_ctl_vif_t)::set(null, "*", "ctl_vif", ctl);
    uvm_config_db#(nic_vif_t)::set(null, "*", "s_vif0", s_if[0]);
    uvm_config_db#(nic_vif_t)::set(null, "*", "s_vif1", s_if[1]);
    uvm_config_db#(nic_vif_t)::set(null, "*", "s_vif2", s_if[2]);
    uvm_config_db#(nic_vif_t)::set(null, "*", "s_vif3", s_if[3]);
    uvm_config_db#(nic_vif_t)::set(null, "*", "s_vif4", s_if[4]);
    uvm_config_db#(nic_vif_t)::set(null, "*", "s_vif5", s_if[5]);
    uvm_config_db#(nic_vif_t)::set(null, "*", "m_vif0", m_if[0]);
    uvm_config_db#(nic_vif_t)::set(null, "*", "m_vif1", m_if[1]);
    uvm_config_db#(nic_vif_t)::set(null, "*", "m_vif2", m_if[2]);
    run_test();
  end

  initial begin                             // watchdog
    #50ms;
    $fatal(1, "watchdog: simulation did not finish within 50 ms");
  end
endmodule
