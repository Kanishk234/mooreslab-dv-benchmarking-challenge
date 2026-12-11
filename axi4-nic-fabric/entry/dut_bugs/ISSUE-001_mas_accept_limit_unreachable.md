# ISSUE-001: MAS §8.3 / §12.2 accept limit of 16 cannot be reached in this configuration

**Type:** specification issue raised to the MAS owner (not an RTL bug). Testplan AMB-13.
**Status:** open, awaiting the MAS owner's decision. Until then the entry treats the effective
limit of 8 as correct behaviour (a waiver) and keeps checking the 16 limit as an upper bound.
**Requested from the MAS owner:** confirm the waiver, or correct MAS §12.2.

## What the MAS says
- MAS §8.3: "up to 16 accepted per subordinate port".
- MAS §12.2 (coverage list): "ports 0/1/5 up to 16" outstanding.

## What the RTL configuration allows
The per-port accept counter (`axi_crossbar_addr.trans_count_reg`, S_ACCEPT = 16) is not the
binding limit. Two other parameters of the same configuration bind first:
- **S_THREADS = 2.** Every in-flight mapped transaction is booked to one of two ID threads, and a
  thread is bound to one destination (`axi_crossbar_addr.v`: a request is accepted only on
  `thread_match_dest` or a free thread).
- **M_ISSUE = 4.** Each manager interface issues at most four transactions.

So a port holds at most 2 threads × 4 = 8 mapped transactions (one more can sit in the
manager-side register slice). Decode-error requests do not raise this: they book no thread and
pass one at a time through the crossbar's single DECERR response register
(`m_rc_ready = !decerr_m_axi_bvalid_reg`, `axi_crossbar_wr.v` / `axi_crossbar_rd.v`).

## Evidence
`nic_out_test` (TS-05c) phase (d) drives ports 0/1/5 to the effective limit with 8 mapped requests
(two IDs, two managers, slow targets, BREADY/RREADY 10 %) and then stacks 10 decode-error requests
on top. The deepest accept-counter level reached is 9: SVA cover label `C_XB_CNT_LVL_09` in
`results/evidence/sva_covers.txt`; `C_XB_CNT_FULL` (counter = 16) is never hit, and no assertion
fails.

Reproduce: `bash scripts/build.sh dut_bugs/fixed_rtl fixed && bash scripts/run.sh nic_out_test 1 fixed`,
then `grep C_XB_CNT_LVL build/fixed/logs/nic_out_test_s1.log`.

## Options for the MAS owner
1. **Confirm the waiver:** §8.3 / §12.2 describe the counter's capacity, not a reachable depth.
   The entry stays as it is (C_XB_CNT_FULL remains a cover marked unreachable, A_XB_CNT_OVERFLOW
   still guards the 16 bound).
2. **Correct §12.2** to the effective limit (S_THREADS × M_ISSUE = 8 per port): no RTL change;
   the entry's COV-OUT `*_eff_limit` bins already target 8.
3. **Require 16 reachable:** raise S_THREADS or M_ISSUE in the RTL configuration. Then
   C_XB_CNT_FULL becomes a coverage goal and TS-05c phase (d) is its target; the RTL as shipped
   would not meet the MAS.
