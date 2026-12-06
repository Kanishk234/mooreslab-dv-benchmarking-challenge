// Testbench filelist (paths relative to entry/). The DUT comes from $RTL_DIR/rtl.vf,
// added by scripts/build.sh; UVM comes from $UVM_HOME/src.
+incdir+tb
+incdir+cov
+incdir+tests
+incdir+sva
tb/nic_ctl_if.sv
tb/nic_axi_if.sv
tb/nic_pkg.sv
tests/nic_tests.sv
sva/nic_port_sva.sv
sva/nic_xbar_sva.sv
tb/tb_top.sv
