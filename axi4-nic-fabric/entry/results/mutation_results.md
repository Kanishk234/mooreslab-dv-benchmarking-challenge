# Mutation results

Reference: `dut_bugs/fixed_rtl` (passes the full regression). Kill tests: `nic_smoke_test nic_arb_test nic_route_test nic_err_test nic_width_test nic_burst_test nic_stress_test nic_ilv_test nic_reset_test nic_out_test` (seed 1, stop at first failure).

| Mutant | Fault | Result | Killed by | First check |
|---|---|---|---|---|
| M1 | AWQOS not forwarded to M0 | KILLED | nic_smoke_test | [CHK-ATTR](6)  |
| M2 | wrong port field in M0 AWID extension | KILLED | nic_smoke_test | [A_XB_THR_SUM](183) [A_XB_THR_EQ](183) A_XB_THR_SUM(93)  |
| M3 | decode-error reads answer SLVERR instead of DECERR | KILLED | nic_route_test | [CHK-RESP](4) sample(1)  |
| M4 | decode-error writes answer OKAY instead of DECERR | KILLED | nic_route_test | sample(1) [CHK-RESP](1)  |
| M5 | round robin degraded to fixed priority | KILLED | nic_arb_test | [A_ARB_RR_BOUND](327) A_ARB_RR_BOUND(164) [A_ARB_RR_ORDER](77)  |
| M6 | R skid buffer returns the wrong RID after a stall | KILLED | nic_route_test | [CHK-RDATA](48) [SEQ-TIMEOUT](24) [A_R_ID_ELIG](14)  |
| M7 | up-sizer merge path ignores WSTRB (writes every byte lane) | KILLED | nic_width_test | [CHK-RDATA](104) [CHK-M-WSTRB](38) [CHK-WSTRB-KEEP](29)  |
| M8 | up-sizer (EXPAND branch) inverts AWPROT | KILLED | nic_smoke_test | [CHK-ATTR](9)  |
| M9 | BUG-001 isolated: FIXED write beats step the lane address | KILLED | nic_err_test | [CHK-M-WSTRB](149) [A_WSTRB_LANE_W](58) A_WSTRB_LANE_W(29)  |
| M10 | BUG-007 isolated: WRAP write beats do not wrap the lane address at the window boundary | KILLED | nic_burst_test | [CHK-M-WSTRB](97) [A_WSTRB_LANE_W](91) A_WSTRB_LANE_W(45)  |
| M11 | BUG-002 isolated: FIXED read beats step the lane address | KILLED | nic_err_test | [CHK-RDATA](48)  |
| M12 | BUG-008 isolated: WRAP read beats do not wrap the lane address at the window boundary | KILLED | nic_burst_test | [CHK-RDATA](159)  |
| M13 | BUG-009 isolated: unmapped request not held behind an older same-ID transaction | KILLED | nic_err_test | [CHK-RDATA](32) [A_RLAST_FRAME](27) A_RLAST_FRAME(14)  |
| M14 | up-sizer keeps AWREADY open after taking an AW: a second write accepted while one is outstanding | KILLED | nic_smoke_test | [A_ONE_WR_OUT](12) A_ONE_WR_OUT(6) [CHK-WSTRB-KEEP](4)  |
| M15 | up-sizer keeps ARREADY open after taking an AR: a second read accepted while one is outstanding | KILLED | nic_smoke_test | [A_ONE_RD_OUT](12) A_ONE_RD_OUT(6) sample(1)  |
| M16 | arbiter grant not cleared by reset | KILLED | nic_reset_test | [A_ARB_RST](74) A_ARB_RST(37) [A_ARB_VALID](34)  |
| M17 | ID-thread counters not cleared by reset | KILLED | nic_reset_test | [A_XB_THR_SUM](210) [A_XB_THR_EQ](210) A_XB_THR_SUM(110)  |
| M18 | BUG-010 isolated: R arbiter holds a manager until it is acknowledged again (stale grant; cross-port interleaving deadlocks) | KILLED | nic_smoke_test | [A_R_LIVE](219) A_R_LIVE(112) [A_MR_LIVE](109)  |
| M19 | BUG-011 isolated (write): AWREADY re-opens while the previous BRESP is still pending at the port | KILLED | nic_smoke_test | [A_ONE_WR_OUT](8) A_ONE_WR_OUT(4) sample(1)  |
| M20 | BUG-011 isolated (read): ARREADY re-opens while the previous read's RLAST is still buffered at the port | KILLED | nic_smoke_test | [A_ONE_RD_OUT](4) A_ONE_RD_OUT(2) sample(1)  |
| M21 | BUG-006 isolated: the W-drop flag of a decode-error write survives reset | KILLED | nic_reset_test | [A_B_LIVE](284) A_B_LIVE(142) [CHK-M-WSTRB](23)  |
| M22 | write up-sizer FSM state not cleared by reset | KILLED | nic_reset_test | [A_AW_ACC_LIVE](214) [A_W_ACC_LIVE](192) A_AW_ACC_LIVE(108)  |

**22 / 22 mutants killed.**
