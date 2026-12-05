// nic_env_cfg.sv - initiator/responder behaviour and test floors.
//
// Responder error region: inside every manager window, addresses with
// addr[37:32] == 6'h3F answer SLVERR (writes do not update memory). Unmapped addresses
// (0xC0_0000_0000 and above) must be answered by the fabric itself with DECERR.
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
  // non-vacuity floors (CHK-NONVACUOUS)
  int unsigned min_wr      = 1;    // writes completed and checked
  int unsigned min_rd      = 1;    // reads completed and checked
  int unsigned min_bytes   = 0;    // read-data bytes compared
  int unsigned min_decerr  = 0;
  int unsigned min_slverr  = 0;
  function new(string name = "nic_env_cfg"); super.new(name); endfunction
endclass
