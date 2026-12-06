# Mutation results

Reference: `dut_bugs/fixed_rtl` (passes the full regression). Kill tests: `nic_smoke_test nic_route_test nic_err_test nic_width_test nic_stress_test nic_ilv_test nic_reset_test` (seed 1, stop at first failure).

| Mutant | Fault | Result | Killed by | First check |
|---|---|---|---|---|
| M1 | AWQOS not forwarded to M0 | KILLED | nic_smoke_test | [CHK-ATTR] |
| M2 | wrong port field in M0 AWID extension | KILLED | nic_smoke_test | [A_B_ID_ELIG] |
| M3 | decode-error reads answer SLVERR instead of DECERR | KILLED | nic_route_test | [CHK-RESP] |
| M4 | decode-error writes answer OKAY instead of DECERR | KILLED | nic_route_test | [CHK-RESP] |
| M5 | round robin degraded to fixed priority | KILLED | nic_width_test | [CHK-COV-GOAL] |
| M6 | R skid buffer returns the wrong RID after a stall | KILLED | nic_route_test | [A_R_ID_ELIG] |
| M7 | up-sizer ignores WSTRB | KILLED | nic_width_test | [CHK-COV-GOAL] |
| M8 | up-sizer inverts AWPROT | KILLED | nic_width_test | [CHK-COV-GOAL] |

**8 / 8 mutants killed.**
