# axi4-nic-fabric: submission log

| Date | Commit | Archive | Scorecard | Score | Notes |
|---|---|---|---|---|---|
| 2026-12-05 11:48 CST | (see git log) | `dist/axi4-nic-fabric-entry-v1.zip` | `c111ba20-dd43-42ec-8190-f60e79a9fd9c` | 72.7 | First entry: UVM (6 initiators, 3 reactive targets), scoreboard, per-port SVA, 5 covergroups, 10 tests. 4 RTL bugs (adapter WRAP/FIXED lanes wr/rd, DECERR counter underflow, DECERR B ordering). Local: fixed RTL 22/22, shipped 11/22 |
| 2026-12-11 12:15 CST | dd327bc | `dist/axi4-nic-fabric-entry-v6.zip` (367,349 B) | `8c198af6-2e16-4005-9459-103a2c246a1f` | 96.4 (rank 2 on the sample; known bugs 6/7 matched: BUG-001..005, 009; BUG-006/007/008/010 in review; BUG-011 classed other; no appeal: findings accurate, v7 addresses them) | v6 from the v5 scorecard (94.9): feature model moved to feature_model/, scripts/check_trace.py REQ/test cross-check, testplan trace fixes. Versions v2-v5 are in git history |
| 2026-12-12 11:36 CST | a61d5e2 | `dist/axi4-nic-fabric-entry-v7.zip` (402,051 B) | `6cc3ddbe-f017-4f04-b48a-650c65e91966` | 95.7 (no appeal: the findings were accurate; v8 addresses every one: per-port containment, TS-07d throughput test with floor, coverage split into four components, issue-gap / per-chunk WSTRB / exclusive-shape coverage, ID-tag and age SVA, port-level AMB-13/15 with an RTL appendix, feature priorities and spec anchors) | v7 for the v6 findings: 4-state X and containment runs, crossbar order SVA, 20-seed sweep, overlapping-write byte resolution over the burst span, illegal normal-EXOKAY cell excluded, 22/22 mutants killed. Still 6 of 7 known bugs |

## Scorecard feedback
(paste rater findings here and map each to a code/test change)

### v1 (72.7; known bugs 4/7 matched)

All findings addressed for v2. New since v1: BUG-005 (R mux unsteered RVALID), BUG-006 (W drop not reset); mutation 8/8 with functional checks only.

| # | Dim | Sev | Finding | Change for v2 |
|---|---|---|---|---|
| 1 | testplan | Major | Response pass-through partly planned; EXOKAY/mapped DECERR marked illegal | responder EXOKAY (exclusive monitor), target-DECERR region 0x3D and per-beat SLVERR region 0x3E on every port; illegal bins limited to 'unmapped answered != DECERR' |
| 2 | testplan | Major | Arbitration only 'eventually completes' | MAS §11 policy restated; `nic_xbar_sva` A_ARB_RR_ORDER and A_ARB_RR_BOUND under TS-07c contention (QoS not used for arbitration, MAS App. A) |
| 3 | testplan | Major | R interleaving never generated | responder R-interleave mode (`ilv` knob), TS-05 variant `nic_ilv_test`, interleave-depth coverage |
| 4 | testplan | Major | Test schema thin | §4 table: Type, Priority, REQ, Spec §, Stimulus, Checks, Coverage; smoke and CR tagged; no 'all' |
| 5 | testplan | Minor | Merged-burst AxLEN/AxSIZE unchecked | scoreboard checks merged AxLEN/AxSIZE and total bytes at the manager (CHK-ATTR) |
| 6 | testplan | Minor | Reset never with DECERR in flight | TS-08 adds unmapped and W-early traffic; random resets in `nic_random_test`; reset-phase coverpoint in `nic_reset_cg` |
| 7 | testplan | Minor | No port x burst x size cross | x_port_burst cross in `nic_width_cg` |
| 8 | testplan | Minor | Protocol-illegal input not scoped | explicit scope-out row (§1.1) with the MAS basis; the M_* assertions prove stimulus legality |
| 9 | testplan | Minor | TS-07 throughput without criterion | MAS §7 flows restated; no target in the MAS, so the scoreboard measures delivered throughput per port the MAS §12.5 way (`PERF` lines: bytes per cycle and utilisation against the one-beat-per-cycle ceiling) and reports it |
| 10 | testplan | Minor | B/R SVA with aggregate counters | per-ID outstanding tables in `nic_port_sva` (A_B_ID_ELIG, A_R_ID_ELIG) |
| 11 | drv-mon | Critical | Delay/gap waits ignore reset | every wait forks a reset watcher; queue re-checked before pop_front; in-flight local burst dropped on reset |
| 12 | drv-mon | Critical | No W-before-AW | signed W/AW launch offset (`w_early_pct`), W queued at item receipt |
| 13 | drv-mon | Major | Responder never interleaves R | R-interleave knob re-picks a different-ID burst per beat, same-ID order kept |
| 14 | drv-mon | Minor | Only SLVERR responses | DECERR region and EXOKAY via exclusive monitor |
| 15 | drv-mon | Minor | AxVALID during reset after a wait | covered by the reset-aware waits above |
| 16 | sb-pred | Major | Reference memory reseeded wholesale on reset | on_reset resyncs only the burst_span() bytes of writes flushed by the reset |
| 17 | sb-pred | Major | Extra manager-side strobes not caught | CHK-M-WSTRB compares manager WSTRB with the expected set; CHK-WSTRB-KEEP checks un-strobed bytes at B (M7 killed) |
| 18 | sb-pred | Minor | Same-ID cross-manager pairing by oldest responded | pairing by target response start order (`rsp_seq`, AMB-04) |
| 19 | sb-pred | Minor | AMB-08 bytes adopted unconstrained | CHK-WDATA-AMB: final byte must be one of the overlapping writers' values |
| 20 | sb-pred | Minor | B-before-WLAST and W leftovers unchecked | CHK-B-EARLY; CHK-DRAIN reports non-empty w_early/w_pend in check_phase |
| 21 | sb-pred | Minor | Reset from port-0 monitor | shared synchronous reset assumption documented (nic_agents.sv header, MAS §5.4) |
| 22 | sva | Critical | Stability asserts without stall/handshake covers | C_<ch>_HS for every channel, C_AR_STALL/C_AW_STALL on both sides, C_RST_HELD; hit counts now reported (`SVA-COVER`, results/evidence/sva_covers.txt) |
| 23 | sva | Critical | WLAST framing at manager ports not asserted | AWLEN FIFO + beat counter (A_WLAST_FRAME), AxSIZE, WRAP alignment, payload X-checks |
| 24 | sva | Critical | RLAST framing / per-ID dependency not asserted | per-ID tables with captured ARLEN: A_RLAST_FRAME, A_B_ID_ELIG, A_R_ID_ELIG |
| 25 | sva | Major | Aggregate B/R counters | indexed by ID |
| 26 | sva | Major | No DUT-internal checker | `nic_xbar_sva` bound to the crossbar: counter under/overflow, onehot0 grants, round-robin order and bound, B/R liveness |
| 27 | sva | Major | EXOKAY rule only a covergroup bin | EXOKAY is now legal pass-through: A_EXOKAY_B/A_EXOKAY_R assert it only answers an exclusive access |
| 28 | sva | Minor | X-checks only on handshake bits | $isunknown on VALID-qualified payload |
| 29 | sva | Minor | M_*_HOLD missing fields | size/burst/lock/cache/prot/qos added |
| 30 | sva | Minor | Sparse docs, no %m/$sampled | Intent/Spec/How/Fail/Cover block per property; messages with %m and $sampled |
| 31 | fcov | Critical | No per-covergroup FCOV dump | sample counters, set_inst_name, `FCOV <name> samples=<n> pct=<p>`; results/evidence/fcov.txt |
| 32 | fcov | Critical | Strobe coverage address-derived | per-beat WSTRB carried in the txn; `nic_strb_cg` whole-vector shape per up-sized port |
| 33 | fcov | Major | Reachable write cells excluded | write ignore_bins removed from x_class_beats; only impossible cells pruned |
| 34 | fcov | Major | No 4 KB / LOCK / PROT / QOS / edge bins | cp_4kb (illegal crossing), cp_lock, cp_prot, cp_qos, unmapped min/max edges |
| 35 | fcov | Major | No temporal coverage | cp_lat, cp_stall, cp_gap from monitor cycle stamps, crossed with burst type |
| 36 | fcov | Major | OOO and W-before-AW not covered | cp_ooo (from the scoreboard's txn), cp_w_before_aw |
| 37 | fcov | Minor | Missing illegal WRAP/FIXED/4KB bins | illegal_bins added; EXOKAY bin conditional on AMB-03 |
| 38 | fcov | Minor | Over-claimed traceability, redundant x_route | traces corrected; x_route dropped; coverpoints commented |
| 39 | fcov | Minor | Coverage reads scoreboard internals | outstanding counts passed in the txn; only the reset group is shared for reporting |
| 40 | testcases | Major | EXOKAY unprovokable | responder exclusive monitor; directed exclusive test checks EXOKAY pass-through on every port |
| 41 | testcases | Major | No W-before-AW | initiator knob, enabled in random and err tests |
| 42 | testcases | Minor | Reset never with error traffic | DECERR/SLVERR traffic in reset_vseq; random reset injection |
| 43 | testcases | Minor | Procedural random confined to regions | constrained transaction class with shared-address and window-edge knobs |
| 44 | testcases | Minor | No directed exclusive test | added with the EXOKAY responder mode |
| 45 | testcases | Minor | No run evidence | results/evidence/ (regressions, shipped-RTL failures, SVA cover hits, FCOV, mutation) via scripts/collect_evidence.sh |
