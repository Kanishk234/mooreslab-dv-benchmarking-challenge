# axi4lite-to-apb3-bridge: submission log

| Date | Commit | Archive | Scorecard | Score | Notes |
|---|---|---|---|---|---|
| 2026-12-04 22:22 CST | (fill after commit) | `dist/axi4lite-to-apb3-bridge-entry-v1.zip` | `175f6436-68c6-4b7a-9f1a-b718ce25019d` | 81.0 | First entry: UVM + SVA + coverage, 10 tests; BUG-001..005. Local: fixed RTL 26/26, shipped 0/26, mutation 15/15 |
| 2026-12-05 22:53 CST | (see git log) | `dist/axi4lite-to-apb3-bridge-entry-v2.zip` | `d9d20584-c01e-4690-9bae-423c49563881` | 90.6 | v2: scorecard fixes; random PSLVERR read region fixed; DW=64 coverage list corrected. Local: fixed 26/26, DW64 13/13, shipped 0/26 and 0/13, mutation 15/15 |
| 2026-12-08 00:32 CST | (see git log) | `dist/axi4lite-to-apb3-bridge-entry-v3.zip` | `a61ecf43-23fe-4e07-a153-1ad6732e3688` | 93.9 | v3: v2 findings addressed |
| 2026-12-08 12:10 CST | (see git log) | `dist/axi4lite-to-apb3-bridge-entry-v4.zip` | `a7ba5c02-83bc-4f77-b2cb-6216a3e4721c` | 96.6 | v4: known bugs 3/3 matched, BUG-005 in review; rank 2 of 4 on the sample |
| (not yet submitted) | 3d2f540, e1bcc54 | `dist/axi4lite-to-apb3-bridge-entry-v5.zip` | - | - | v5: all v4 findings fixed. Cloud run 48140975687: fixed 34/34, DW64 18/18, shipped 0/34 and 0/18 (local), mutation 21/21, fcov 511/511 and 512/512 |
| 2026-12-11 14:05 CST | dd327bc | `dist/axi4lite-to-apb3-bridge-entry-v7.zip` (1,089,752 B) | `1193e1f3-5c04-4d3e-a4a6-3ae9afd141bc` | 97.0 (rank 2 of 4; testplan 94.3, drv-mon 100, sb 100, sva 100, fcov 95.5 with one Major: ERR_ADDR readback unbinned, tests 94.2; known bugs pending; no appeal: findings accurate) | v7: fixes from the v6 scorecard; feature model in feature_model/ with the traceability cross-check |
| 2026-12-11 23:56 CST | a9f95d2 | `dist/axi4lite-to-apb3-bridge-entry-v8.zip` (1,926,303 B) | `ad5cdfd2-b48a-447c-a0d9-d98017f03b2c` | pending | v8: fixes every v7 scorecard finding (COV-ERRADDR, AR hold-off cause, TO_EN-gated liveness, family tests, TS-11 4-state X/Z bench) |

## Scorecard feedback

### v2 (90.6; testplan 91.8, drv-mon 98.8, sb-pred 93.8, sva 79.2, fcov 68.4, testcases 95.2; known bugs 3/3 matched, BUG-005 in review)

All 28 findings addressed for v3:

| # | Dim | Sev | Finding | Change for v3 |
|---|---|---|---|---|
| 1 | testplan | Minor | MAS / IP-XACT golden constants unverifiable | testplan "Register map" table quoted from `axi2apb_bridge_registers.xml`; RAL field names match the XML |
| 2 | testplan | Minor | TO_CYCLES 0xFFFF not planned | TS-06 adds 0xFFFF at-limit and +1; coverage goal `limit_max_thr` |
| 3 | testplan | Minor | STATUS.BUSY masked | AMB-04 resolved; predictor expects BUSY=1 on AXI STATUS reads, mask removed |
| 4 | testplan | Minor | No resp x back-pressure cross | `cp_resp x cp_bp` cross in COV-TXN |
| 5 | testplan | Minor | No DUT boundary table | testplan §3 port/parameter/clock-reset table with driver and observer |
| 6 | testplan | Minor | TS-10 uses "all" | TS-10 row lists REQ IDs and coverage goals |
| 7 | testplan | Minor | TS-02/TS-05 single seed | added to `tests/random.list` |
| 8 | testplan | Minor | Unaligned ERR_ADDR not exercised | AMB-05 resolved (address as issued); unaligned errored accesses in TS-05 |
| 9 | testplan | Minor | No smoke tag | TS-01 tagged Smoke |
| 10 | drv-mon | Minor | APB memory private to responder | `br_apb_mem` built in `br_env`, shared through `uvm_config_db`, `+MEM_INIT` preload |
| 11 | sb-pred | Minor | BUSY masked; stuck-at uncatchable | same as 3 |
| 12 | sb-pred | Minor | Ad-hoc register model | `uvm_reg` model `br_reg_block`; predictor predicts through the mirror |
| 13 | sb-pred | Info | CHK-DRAIN ignores aw_q/w_q | drain check includes `aw_q`/`w_q` |
| 14 | sb-pred | Info | Wrong-channel response does not retire cur | `cur` retired after the CHK-RESP report |
| 15 | sva | Major | Response order not asserted | `A_RESP_ORDER` with pin-observed acceptance queue; covers `C_ORDER_WR_THEN_RD`, `C_ORDER_RD_THEN_WR`, `C_ORDER_SAME_EDGE` |
| 16 | sva | Minor | Timeout exit relaxed at DW=64 | reset value TO_EN=0 authoritative until a control-block write is seen (`to_en_ok`) |
| 17 | sva | Minor | Messages without sampled operands | `$sampled` operands added to the named action blocks |
| 18 | sva | Minor | M_* assertions undocumented | Intent/Spec/Cover comment per property |
| 19 | sva | Info | Checker depends on uvm_pkg | reporting goes through one `fail()` helper; `+define+BR_SVA_STANDALONE` builds the checker without uvm_pkg (HDL-only `$error` + `n_fail`) for formal or another bench |
| 20 | fcov | Critical | WSTRB blind to upper lanes at DW=64 | `br_strb_cg` samples every 4-lane chunk plus whole-strobe shape (`x_chunk_strb`) |
| 21 | fcov | Major | Unaligned offset hard-coded to addr[1:0] | `cp_low` samples addr[log2(DW/8)-1:0] with explicit offset bins |
| 22 | fcov | Major | No APB phase / wait / b2b coverage | APB-monitor covergroup with phase transitions, illegal_bins for IDLE->ACCESS and SETUP->IDLE, dir x waits x PSLVERR per leg, gap bins |
| 23 | fcov | Minor | Boundary bins span 8 bytes | region bins sized by SW per width |
| 24 | fcov | Minor | x_thr_out zero x below not pruned | `ignore_bins zero_below` with justification |
| 25 | fcov | Minor | Sparse coverpoint documentation | Intent comment per coverpoint |
| 26 | testcases | Minor | No run artifacts | `results/evidence/` from `scripts/collect_evidence.sh` (per-test/seed results, mutation, coverage) |
| 27 | testcases | Minor | Dead rand/constraint declarations | removed from `br_axi_item` |
| 28 | testcases | Minor | Reset-value threshold abort not driven | TS-06 never-ready access under `set_timeout(16'h1000, 1)` |

