// Testbench filelist (paths relative to entry/). The DUT comes from $RTL_DIR/rtl.vf,
// added by scripts/build.sh (it also provides AXI4_if and APB_if, which the testbench
// connects directly); UVM comes from $UVM_HOME/src.
+incdir+tb
+incdir+cov
+incdir+tests
tb/dma_ctl_if.sv
tb/dma_pkg.sv
tests/dma_tests.sv
sva/dma_sva.sv
tb/tb_top.sv
