# Mutation results

Reference: `dut_bugs/fixed_rtl` (passes the full regression). Kill tests: `nic_smoke_test nic_arb_test nic_route_test nic_err_test nic_width_test nic_stress_test nic_ilv_test nic_reset_test` (seed 1, stop at first failure).

| Mutant | Fault | Result | Killed by | First check |
|---|---|---|---|---|
| M1 | AWQOS not forwarded to M0 | KILLED | nic_smoke_test | [CHK-ATTR](6) final_phase(1)  |
| M2 | wrong port field in M0 AWID extension | KILLED | nic_smoke_test | [CHK-ROUTE](6) [SEQ-TIMEOUT](3) [CHK-ORDER](3)  |
| M3 | decode-error reads answer SLVERR instead of DECERR | KILLED | nic_route_test | [CHK-RESP](4) sample(1)  |
| M4 | decode-error writes answer OKAY instead of DECERR | KILLED | nic_route_test | sample(1) [CHK-RESP](1)  |
| M5 | round robin degraded to fixed priority | KILLED | nic_err_test | final_phase(1)  |
| M6 | R skid buffer returns the wrong RID after a stall | KILLED | nic_route_test | [SEQ-TIMEOUT](24) [CHK-RDATA](20) [CHK-R](3)  |
| M7 | up-sizer merge path ignores WSTRB (writes every byte lane) | KILLED | nic_err_test | [CHK-M-WSTRB](55) final_phase(1)  |
| M8 | up-sizer (EXPAND branch) inverts AWPROT | KILLED | nic_smoke_test | [CHK-ATTR](9) final_phase(1)  |

**8 / 8 mutants killed.**
