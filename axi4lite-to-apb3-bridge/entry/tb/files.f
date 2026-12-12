// Testbench filelist (paths relative to entry/). The DUT comes from $RTL_DIR/rtl.vf,
// added by scripts/build.sh (it also provides axi4lite_if and apb3_if, which the
// testbench uses directly); UVM comes from $UVM_HOME/src.
+incdir+tb
+incdir+cov
+incdir+tests
tb/br_ctl_if.sv
tb/br_pkg.sv
tests/br_tests.sv
sva/br_sva.sv
sva/axi4lite_proto_sva.sv
sva/apb3_proto_sva.sv
sva/br_sva_bind.sv
tb/tb_top.sv
