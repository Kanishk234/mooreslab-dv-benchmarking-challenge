// Testbench filelist (paths relative to entry/). The DUT comes from $RTL_DIR/rtl.vf,
// added by scripts/build.sh; UVM comes from $UVM_HOME/src.
+incdir+tb
+incdir+cov
+incdir+tests
+incdir+sva
+define+SER_SVA_COUNT
tb/serial_sva_pkg.sv
tb/serial_if.sv
tb/serial_pkg.sv
tests/serial_tests.sv
sva/serial_spec_ref.sv
sva/serial_if_sva.sv
sva/serial_rst_sva.sv
sva/serial_out_sva.sv
sva/serial_dp_wb_sva.sv
sva/serial_dp_err_sva.sv
sva/serial_dp_datapath_sva.sv
sva/serial_x_sva.sv
sva/serial_fsm_probe.sv
cov/serial_fsm_cov.sv
tb/tb_top.sv
