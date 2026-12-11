// nic_env_cfg.sv - initiator/responder behaviour and test floors.
//
// Responder error regions (nic_pkg): addr[37:32] == 0x3F SLVERR, 0x3E per-beat SLVERR on
// reads, 0x3D target DECERR. Erroring writes do not update memory. Unmapped addresses
// (0xC0_0000_0000 and above) must be answered by the fabric itself with DECERR.
// The responders contain an exclusive-access monitor (AXI A7.2): an exclusive read sets a
// reservation per manager-side ID and answers EXOKAY; an exclusive write answers EXOKAY and
// updates memory only if its reservation is intact, otherwise OKAY with no update.
class nic_env_cfg extends uvm_object;
  `uvm_object_utils(nic_env_cfg)
  // initiator side
  int unsigned bready_pct  = 80;   // BREADY probability per cycle
  int unsigned rready_pct  = 80;   // RREADY probability per cycle
  // responder side
  int unsigned m_ready_pct = 75;   // AWREADY / WREADY / ARREADY probability per cycle
  int unsigned m_lat_max   = 6;    // cycles before a response starts (0..m_lat_max)
  int unsigned m_gap_max   = 1;    // idle cycles between R beats (0..m_gap_max)
  bit          m_reorder   = 1;    // responders may answer different IDs out of order
  bit          m_r_ilv     = 0;    // responders interleave R beats of different IDs (AXI A5.3)
  bit          m_id_upper_noise = 0;  // responders drive non-zero BID/RID above bit 6 (RM "ID management": the fabric
                                      // routes responses on the low 7 bits only); an off-echo robustness knob, TS-05
  bit          m_r_ilv_xport = 1;  // ... also across bursts to different subordinate ports (AXI A5.3; BUG-010). 0 (+NIC_R_ILV_SAME_PORT):
                                   // a part-way burst interleaves only with bursts to the same port, so the rest of the
                                   // environment can run on the shipped RTL past BUG-010
  // both sides
  bit          rdy_after_valid = 0; // every agent-driven READY waits until its VALID has been seen (MAS §8.1)
  // initiator side
  int unsigned w_early_pct = 0;    // % of writes whose W beats may lead AWVALID (AMB-07)
  // non-vacuity floors (CHK-NONVACUOUS)
  int unsigned min_wr      = 1;    // writes completed and checked
  int unsigned min_rd      = 1;    // reads completed and checked
  int unsigned min_bytes   = 0;    // read-data bytes compared
  int unsigned min_decerr  = 0;
  int unsigned min_slverr  = 0;    // transactions with at least one SLVERR beat
  int unsigned min_tdecerr = 0;    // target-generated DECERR passed through
  int unsigned min_exokay  = 0;    // EXOKAY responses passed through
  int unsigned min_xfail   = 0;    // exclusive writes refused by the target (OKAY, no update)
  int unsigned min_ilv     = 0;    // reads whose R beats interleaved with another burst
  int unsigned min_w_early = 0;    // writes whose first W beat was accepted before their AW
  int unsigned min_req_held = 0;   // transactions whose AxVALID waited >= 4 cycles for AxREADY (back-pressure reached the port)
  int unsigned min_rsp_held = 0;   // transactions whose BVALID / an RVALID waited >= 4 cycles for the initiator's READY
  // Coverage closure goals: minimum pct per covergroup name (as printed on the FCOV lines). A
  // directed test fails (CHK-COV-GOAL) if the behaviour it targets was not covered.
  real         cov_goal [string];
  function new(string name = "nic_env_cfg"); super.new(name); endfunction
endclass
