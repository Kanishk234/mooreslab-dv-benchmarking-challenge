// dma_env_cfg.sv - AXI memory slave behaviour and test floors.
//
// AXI slave address regions (responses chosen by address, so sequences control errors):
//   0xE000_0000-0xE0FF_FFFF  RRESP = SLVERR on reads
//   0xE100_0000-0xE1FF_FFFF  RRESP = DECERR on reads
//   0xE200_0000-0xE2FF_FFFF  BRESP = SLVERR on writes (memory not updated)
//   0xE300_0000-0xE3FF_FFFF  BRESP = DECERR on writes (memory not updated)
//   anything else: OKAY, memory model
class dma_env_cfg extends uvm_object;
  `uvm_object_utils(dma_env_cfg)
  int unsigned ready_pct   = 70;   // AR/AW/W READY probability per cycle
  int unsigned w_ready_pct = 0;    // WREADY probability; 0 = same as ready_pct (TS-13 throttles the write side)
  int unsigned r_gap_max   = 2;    // idle cycles inserted before each R beat (0..r_gap_max)
  int unsigned b_lat_min   = 0;    // cycles from WLAST to BVALID
  int unsigned b_lat_max   = 6;
  // Non-vacuity floors (CHK-NONVACUOUS)
  int unsigned min_xfers   = 1;    // transfers completed and checked
  int unsigned min_bytes   = 0;    // bytes compared in destination memory
  int unsigned min_reg_rd  = 0;    // register reads compared
  int unsigned min_err     = 0;    // transfers completed with an error
  function new(string name = "dma_env_cfg"); super.new(name); endfunction
endclass
