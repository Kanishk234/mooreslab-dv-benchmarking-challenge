// dma_env_cfg.sv - AXI memory slave behaviour and test floors.
//
// AXI slave address regions (responses chosen by address, so sequences control errors):
//   0xE000_0000-0xE0FF_FFFF  RRESP = SLVERR on reads (decided per beat address, so a transfer whose
//                            source starts below 0xE000_0000 reads OKAY data first, then errors)
//   0xE100_0000-0xE1FF_FFFF  RRESP = DECERR on reads
//   0xE200_0000-0xE2FF_FFFF  BRESP = SLVERR on writes (memory not updated)
//   0xE300_0000-0xE3FF_FFFF  BRESP = DECERR on writes (memory not updated)
//   0xE400_0000-0xE400_003F  BRESP = SLVERR for a write burst whose address is in this 64-byte
//                            window only; the rest of 0xE4xx_xxxx is normal memory. A 4 KB
//                            boundary sits at 0xE400_0000, so exactly one burst of a transfer
//                            across it errors while the later bursts get OKAY (TS-16, M23)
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
  int unsigned min_retrig  = 0;    // starts accepted while the channel was busy (AMB-06 path)
  bit          chk_stream  = 0;    // CHK-THROUGHPUT (TS-14, MAS §12.1) on each clean transfer of >= 64 KiB; needs a
                                   // full-rate slave (READY 100 %, no R gaps); 0 = not checked
  int unsigned min_dq_full = 0;    // SYNC_LATCH reads with the descriptor queue provably full (TS-20, LATCHED = 1 checked)
  int unsigned min_arb     = 0;    // arbitration-wait observations (a descriptor granted while another channel waited)
  // Negative test TS-19 (MAS addendum §24.3): number of R beats / B responses the slave
  // returns with a wrong RID / BID (0 = never). The slave counts the faults that completed a
  // handshake in id_inj_r / id_inj_b; the scoreboard expects exactly those mismatches, and
  // scripts/run.sh requires the RTL's design-time ID assertion to flag each one.
  int unsigned id_fault_r  = 0;
  int unsigned id_fault_b  = 0;
  int unsigned id_inj_r, id_inj_b;
  int unsigned n_rst_glitch_restore;   // rstn pulses that ended between edges (AXI slave restored its outputs, TS-11)
  string       req_cov[$];         // named coverage events this test must reach (COV-REQ, cov/dma_coverage.sv)
  function new(string name = "dma_env_cfg"); super.new(name); endfunction
endclass
