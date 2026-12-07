# multi-channel-dma-controller: submission log

| Date | Commit | Archive | Scorecard | Score | Notes |
|---|---|---|---|---|---|
| 2026-12-04 22:05 CST | (see git log) | `dist/multi-channel-dma-controller-entry-v1.zip` | `38fd2e31-8b80-4f2a-afb1-716829c9881a` | 76.1 | First entry: UVM + SVA + coverage (with illegal bins), 13 tests; BUG-001..005. Local: fixed RTL 53/53, shipped 1/33, mutation 18/18 |

## Scorecard feedback

### v1 (76.1; testplan 79.1, drv-mon 94.3, sb-pred 79.3, sva 72.2, fcov 61.8, testcases 79.4; known bugs 4/7 matched, BUG-002 in review)

All 42 findings addressed for v2. New since v1: BUG-006 (read outstanding limit counts beats) and BUG-007 (arbiter pointer), mutation 25/25.

| # | Dim | Sev | Finding | Change for v2 |
|---|---|---|---|---|
| 1 | testplan | Major | Saturated 1 MiB transfer never executed | TS-14 `dma_max_test`: LENGTH=0xFFFF_FFFF copies exactly 1 MiB (CHK-COPY, CHK-WR-RANGE); TS-02 reads back 1 MiB-1, 1 MiB, 1 MiB+1 |
| 2 | testplan | Major | Busy-channel re-trigger not planned | `dma_busy_test` re-triggers and reprograms a BUSY channel; in-flight transfer checked intact; policy recorded (AMB-06); M21 killed |
| 3 | testplan | Major | No APB3 slave protocol checks | APB requirement row; `dma_apb_sva` (A_APB_SETUP_ACCESS, A_APB_PENABLE_PSEL, A_APB_STABLE, PREADY/PRDATA checks) with C_APB_* covers incl. back-to-back |
| 4 | testplan | Major | Arbitration fairness only eventual completion | CHK-ARB-WAIT bound plus white-box `A_ARB_RR_ORDER` on every grant (found BUG-007); `dma_arb_cg` waiters x wait length |
| 5 | testplan | Major | Write error with outstanding writes not targeted | TS-16 `dma_errpos_test`: write error at burst k with >=2 outstanding, one-burst SLVERR window; write-error position coverage; M23 killed |
| 6 | testplan | Minor | Interrupt clear semantics unchecked | clear semantics stated (REQ-IRQ-03: IRQ_STATUS read-to-clear and reset-clear; AMB-05 for the pin level); the predictor clears `irq_pend` on the read, so a bit still set on the next IRQ_STATUS read fails CHK-REG |
| 7 | testplan | Minor | Reset not applied during APB access / pending irq | `dma_reset_test` resets during APB ACCESS and with a pending interrupt; `dma_rst_cg` phase x pending x duration |
| 8 | testplan | Minor | Test table schema thin | §4 table has Type, Priority, Spec, REQ, Checks, Coverage columns |
| 9 | testplan | Minor | No weighted random / closure goal | weighted `randcase` stimulus, lengths past 4 KB; §4.1 closure goals with the action on a miss |
| 10 | testplan | Minor | Only default parameters | N_CH = 4 build added to the regression (`regress_fixed_n4.txt`); tie-offs documented |
| 11 | drv-mon | Minor | Host driver not edge aligned | drive point is post-edge (`@(posedge clk); #1`) for PSEL, ch_sync and rstn |
| 12 | drv-mon | Minor | R/B VALID high after ARESETn falls | level-sensitive reset thread `@(negedge ctl.rstn)` drops VALIDs (dma_axi_slave.sv) |
| 13 | drv-mon | Minor | RRESP per burst only | per-beat error map (`dma_env_cfg` regions, per-beat RRESP); C_R_ERR_MID cover |
| 14 | drv-mon | Minor | Unbounded PREADY poll | APB_TIMEOUT per transfer raises `APB-TIMEOUT` uvm_error |
| 15 | drv-mon | Info | Slave ignores AxSIZE/AxBURST/WLAST | kept under REQ-AXI-02; A_WLAST and scoreboard CHK-WLAST/CHK-BURST check them |
| 16 | sb-pred | Major | Same-edge APB write vs external start ordering | sync starts evaluated against the pre-write register snapshot of that edge |
| 17 | sb-pred | Major | DONE/ERROR masked on completing read | completing CHANNEL_STATUS read compared against the predicted outcome before the sticky model |
| 18 | sb-pred | Minor | ERR_CODE zero never compared | ERR_CODE == 0 expected after reset and before an error (M22 killed by CHK-ERRCODE) |
| 19 | sb-pred | Minor | dma_irq tolerance too wide | tolerance restricted to a window around `axi_done_cyc` |
| 20 | sb-pred | Minor | ch_irq assumed one-cycle pulse | per-channel rising-edge detection (`prev_ch_irq`) |
| 21 | sb-pred | Minor | dma_irq derived from observed ch_irq | dma_irq predicted from modelled completions and IRQ_ENABLE_MASK |
| 22 | sb-pred | Info | Header claims an RID check | CHK-ID now checks RID/BID against the channel index |
| 23 | sva | Critical | No WLAST vs AWLEN assertion | A_WLAST with an AWLEN FIFO and beat counter |
| 24 | sva | Critical | Stall/handshake/reset/same-ID antecedents uncovered | C_AW_STALL, C_AR_STALL, C_W_STALL, C_*_HS, C_RST_HELD, C_RST_EXIT, C_SAME_ID |
| 25 | sva | Major | No payload X-check, no liveness | VALID-qualified $isunknown on addr/len/id/wdata/wstrb/wlast; bounded AW to final W liveness (W_LIVE_MAX) |
| 26 | sva | Minor | Messages lack %m/$sampled | every action block prints %m and $sampled operands |
| 27 | sva | Minor | No per-property docs | Intent/Spec/How comment block per property with the MAS/AXI clause |
| 28 | sva | Minor | No APB checker | `dma_apb_sva` bound in tb_top: PRDATA known at read completion, SETUP->ACCESS |
| 29 | fcov | Critical | No per-covergroup FCOV dump | `FCOV <name> samples=<n> pct=<p>` per covergroup; `results/evidence/fcov.txt` |
| 30 | fcov | Major | Read-beat position misattributed | outstanding reads tracked in `rfifo` (push on AR, pop on RLAST) |
| 31 | fcov | Major | No W/WSTRB coverage | `dma_wbeat_cg`: WSTRB shape x WLAST, partial-not-last illegal |
| 32 | fcov | Major | Spec corners unbinned | cp_tail x cp_len, max_1MiB bin, illegal > 1 MiB, `dma_rst_cg`, CTRL/LENGTH/STATUS field coverpoints |
| 33 | fcov | Major | AXI temporal coverage thin | cp_stall, cp_lat, cp_rd_out, rd x wr outstanding (x_dir_other), x_dir_stall |
| 34 | fcov | Minor | cp_beats.more unreachable | `illegal_bins over_16 = {[17:256]}` |
| 35 | fcov | Minor | cp_out samples on AR | `iff (is_write)` / `iff (!is_write)` guards |
| 36 | fcov | Minor | Missing crosses | x_len_out, x_beats_out, x_dir_resp, x_off_ch added |
| 37 | fcov | Minor | Interrupts not covered | irq monitor connected; `dma_irqpin_cg` channel and pending-count coverpoints |
| 38 | fcov | Minor | No APB illegal phase bins | phase legality owned by `dma_apb_sva` (A_APB_SETUP_ACCESS, A_APB_PENABLE_PSEL), documented above `dma_reg_cg` |
| 39 | testcases | Major | Error after partial progress unreachable | `dma_errpos_test` transfers start below the error regions and straddle into them |
| 40 | testcases | Major | 1 MiB transfer never executed | TS-14 `dma_max_test` |
| 41 | testcases | Minor | Only N_CH=8 | N_CH = 4 variant build in `scripts/regress.sh` |
| 42 | testcases | Minor | No run artifacts | `results/evidence/` (per-run verdicts, shipped-RTL failures, SVA covers, FCOV, mutation) from `scripts/collect_evidence.sh` |

