// br_env_cfg.sv - environment configuration: APB slave behaviour and test floors.
//
// APB slave address regions (the responder's behaviour is chosen by address, so a
// sequence controls wait states and errors without touching the responder):
//   0xD0xx_xxxx  fixed wait states: waits = addr[15:8] (0..255)      - timeout boundaries
//   0xE0xx_xxxx  PSLVERR on every transfer                           - error mapping
//   0xE1xx_xxxx  PSLVERR on writes only                              - RMW write-leg error
//   0xF0xx_xxxx  never ready (PREADY stays low)                      - timeout / hang
//   0xF1xx_xxxx  never ready on writes, normal on reads              - RMW write-leg timeout
//   anything else: random waits 0..max_wait, PSLVERR with probability err_pct
class br_env_cfg extends uvm_object;
  `uvm_object_utils(br_env_cfg)
  int unsigned max_wait     = 3;    // random wait states in the normal region
  int unsigned zero_wait_pct = 50;  // share of normal-region transfers with no wait state
  int unsigned err_pct      = 0;    // random PSLVERR probability in the normal region
  bit          noise        = 1;    // drive random PRDATA/PREADY/PSLVERR outside ACCESS
  // AXI driver: requests in flight (issued, response not yet taken). 1 = blocking; 2-4 =
  // the next request is presented while earlier responses are pending (the bridge, being
  // single-outstanding, must hold it off with READY). Sequences may change it at any time.
  int unsigned outstanding  = 1;
  // Non-vacuity floors checked at the end of the test (CHK-NONVACUOUS)
  int unsigned min_resp     = 1;    // AXI responses checked
  int unsigned min_apb      = 0;    // APB transfers checked
  int unsigned min_err      = 0;    // error responses checked
  // Target behaviours this test must exercise (names counted by br_coverage::hit),
  // space separated; checked at the end of the test (CHK-COV).
  string       need_cov     = "";
  function new(string name = "br_env_cfg"); super.new(name); endfunction
endclass
