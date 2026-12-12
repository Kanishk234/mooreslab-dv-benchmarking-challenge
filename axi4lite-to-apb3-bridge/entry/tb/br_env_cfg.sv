// br_env_cfg.sv - environment configuration: APB slave behaviour and test floors.
//
// APB slave address regions (the responder's behaviour is chosen by address, so a
// sequence controls wait states and errors without touching the responder):
//   0xD0xx_xxxx  fixed wait states: waits = addr[15:8] (0..255)      - timeout boundaries
//   0xE0xx_xxxx  PSLVERR on every transfer                           - error mapping
//   0xE1xx_xxxx  PSLVERR on writes only                              - RMW write-leg error
//   0xF0xx_xxxx  never ready (PREADY stays low)                      - timeout / hang
//   0xF1xx_xxxx  never ready on writes, normal on reads              - RMW write-leg timeout
//   0xF2xx_xxxx  reads wait addr[15:8], writes never ready           - per-leg timeout count (AMB-14)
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
  // AXI driver handshake bound: a request VALID not accepted within this many cycles is
  // reported once as DRV-READY-TIMEOUT (UVM_ERROR) and the driver keeps waiting. Far above the
  // longest legal hold-off (one transfer with 0xFFFF wait states, or a 0xFFFF + 1 timeout,
  // plus one queued transaction); +READY_TIMEOUT=<n> overrides it.
  int unsigned ready_timeout = 200000;
  // AXI driver response bound, per channel: a request accepted and not answered (B / R VALID)
  // within this many cycles is reported once as DRV-RESP-TIMEOUT (UVM_ERROR), naming the
  // channel; the driver keeps waiting. Same derivation as ready_timeout (the longest legal
  // service is a partial write of two legs, each up to a 0xFFFF + 1 timeout);
  // +RESP_TIMEOUT=<n> overrides it.
  int unsigned resp_timeout = 200000;
  // What a DRV-READY-TIMEOUT / DRV-RESP-TIMEOUT does: 0 = report and keep waiting (the run
  // still fails on the error; reset or the global watchdog ends the wait), 1 = UVM_FATAL, so
  // the run stops at the first hung handshake (+TIMEOUT_FATAL).
  bit          timeout_fatal = 0;
  // Non-vacuity floors checked at the end of the test (CHK-NONVACUOUS)
  int unsigned min_resp     = 1;    // AXI responses checked
  int unsigned min_apb      = 0;    // APB transfers checked
  int unsigned min_err      = 0;    // error responses checked
  // Target behaviours this test must exercise (names counted by br_coverage::hit),
  // space separated; checked at the end of the test (CHK-COV).
  string       need_cov     = "";
  // Scenario family for the split TS-06 / TS-07 tests (testplan §5, TS-06a..d, TS-07a..e):
  // each family test sets one name and its sequence runs only that family; the default "all"
  // (every family) applies only when a sequence is started without a family test.
  string       ts_case      = "all";
  function new(string name = "br_env_cfg"); super.new(name); endfunction
endclass
