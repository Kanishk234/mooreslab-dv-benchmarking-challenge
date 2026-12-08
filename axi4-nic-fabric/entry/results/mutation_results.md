# Mutation results

Reference: `dut_bugs/fixed_rtl` (passes the full regression). Kill tests: `nic_smoke_test nic_arb_test nic_route_test nic_err_test nic_width_test nic_burst_test nic_stress_test nic_ilv_test nic_reset_test nic_out_test` (seed 1, stop at first failure).

| Mutant | Fault | Result | Killed by | First checks (count) |
|---|---|---|---|---|
| M1 | AWQOS not forwarded to M0 | KILLED | nic_smoke_test | CHK-ATTR (6) |
| M2 | wrong port field in M0 AWID extension | KILLED | nic_smoke_test | A_XB_THR_SUM (387), A_B_ID_ELIG (9) |
| M3 | decode-error reads answer SLVERR instead of DECERR | KILLED | nic_route_test | CHK-RESP (4), illegal coverage bin (1) |
| M4 | decode-error writes answer OKAY instead of DECERR | KILLED | nic_route_test | CHK-RESP (1), illegal coverage bin (1) |
| M5 | round robin degraded to fixed priority | KILLED | nic_arb_test | A_ARB_RR_BOUND (325), A_ARB_RR_ORDER (77) |
| M6 | R skid buffer returns the wrong RID after a stall | KILLED | nic_route_test | SEQ-TIMEOUT (24), A_R_ID_ELIG (14), A_RLAST_FRAME (12) |
| M7 | up-sizer merge path ignores WSTRB | KILLED | nic_err_test | CHK-M-WSTRB (19), A_WSTRB_LANE_W (10) |
| M8 | up-sizer EXPAND branch inverts AWPROT | KILLED | nic_smoke_test | CHK-ATTR (9) |
| M9 | BUG-001 restored: FIXED write beats step the lane address | KILLED | nic_err_test | CHK-M-WSTRB (32), CHK-WDATA-AMB (17), CHK-WDATA-FWD (4) |
| M10 | BUG-007 restored: WRAP write beats do not wrap at the window boundary | KILLED | nic_burst_test | CHK-M-WSTRB (97), A_WSTRB_LANE_W (85) |
| M11 | BUG-002 restored: FIXED read beats step the lane address | KILLED | nic_burst_test | CHK-RDATA (204) |
| M12 | BUG-008 restored: WRAP read beats do not wrap at the window boundary | KILLED | nic_burst_test | CHK-RDATA (160) |
| M13 | BUG-009 restored: unmapped request not held behind an older same-ID transaction | KILLED | nic_err_test | CHK-RDATA (32), A_RLAST_FRAME (30) |
| M14 | up-sizer keeps AWREADY open after an AW (second write accepted while one is outstanding) | KILLED | nic_smoke_test | A_ONE_WR_OUT (12), CHK-WSTRB-KEEP (4) |
| M15 | up-sizer keeps ARREADY open after an AR (second read accepted while one is outstanding) | KILLED | nic_smoke_test | A_ONE_RD_OUT (8), illegal coverage bin (1) |
| M16 | arbiter grant not cleared by reset | KILLED | nic_reset_test | A_ARB_RST (74), A_ARB_VALID (32) |
| M17 | ID-thread counters not cleared by reset | KILLED | nic_reset_test | A_XB_THR_SUM (353), A_XB_RST (49) |
| M18 | BUG-010 restored: R arbiter holds a manager's grant until acknowledged (cross-port interleave deadlock) | KILLED | nic_smoke_test | A_R_LIVE (283), A_MR_LIVE (119) |

**18 / 18 mutants killed.**

Source: GitHub Actions run 48119345717, job `nic mutate` (`build/mutate.out`, copied to `results/evidence/mutation.txt`). Every mutant is killed by a functional check (scoreboard `CHK-*`, sequence `SEQ-*` or an `A_*` assertion); the classifier does not count the end-of-test coverage gate (`final_phase`).
