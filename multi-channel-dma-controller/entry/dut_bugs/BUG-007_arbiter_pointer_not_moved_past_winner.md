# BUG-007: The round-robin pointer advances by one position per grant instead of moving past the channel just served

**Status:** confirmed in simulation (shipped RTL) by the white-box assertion `A_ARB_RR_ORDER` (sva/dma_sva.sv, module `dma_arb_sva`, bound into `dma_rr_arbiter`). Mutant M25 restores the defect on the reference-fixed RTL and is killed by the same assertion. Fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-007]`).
**Severity:** medium. Arbitration is not round-robin. When the descriptor queue is full and several channels wait, a channel numbered just above the pointer is served repeatedly while a lower-numbered channel waits; with channels 0 and 7 both requesting, channel 7 wins 7 of every 8 grants.

## Specification
- MAS §6.3: arbitration *"Ensures fair service among requesting channels. Priority rotates only when a request is accepted, preventing starvation under sustained load."*
- MAS §14: *"Round-robin service with rotation on accept ensures fairness and bounded wait time."*
- MAS §19: the arbitration is *"Fixed round-robin"*.

Round-robin means the channel just served gets the lowest priority for the next decision: after channel g is accepted, the search for the next grant starts at g + 1. That is the reading this environment checks (testplan AMB-10). Under it, while a channel waits, every other channel is served at most once before it.

## RTL location
`sample/rtl/dma_rr_arbiter.sv`:
- line 39: `else if (accept) rr_ptr <= (rr_ptr == N-1) ? '0 : rr_ptr + 1'b1;`. The pointer moves one position on each accept, whoever won.
- lines 31-34 compute `grant_idx`, the index of the winner, but nothing uses it, inside the arbiter or in `dma.sv`.

Example (N = 8): pointer 0, channels 3 and 5 request. Channel 3 wins and the pointer becomes 1. If channel 3 requests again before channel 5 is served, the next search starts at 1 and picks channel 3 again. Correct round-robin starts at 4 and picks channel 5.

## When it happens
The arbiter decides only when channel requests overlap in time. A channel's request is accepted as soon as it is granted and the descriptor queue (depth 8) has room, so most overlaps are two or more starts in the same cycle. Externally, the wrong rotation changes which channel's descriptor enters the queue (and runs) first. Once the queue is full, the same rotation lets one channel be served repeatedly while another waits.

## Reproduce
```
bash scripts/build.sh ../sample/rtl shipped
bash scripts/run.sh dma_sync_test 1 shipped     # A_ARB_RR_ORDER fails (TEST FAILED)
bash scripts/build.sh dut_bugs/fixed_rtl fixed && bash scripts/run.sh dma_sync_test 1 fixed   # passes
MUTANTS=M25 bash scripts/mutate.sh              # the fix removed again: killed by dma_sync_test (A_ARB_RR_ORDER)
```
Stimulus: TS-08 `dma_sync_test` starts several channels with the same external pulse after earlier grants have moved the pointer, so two or more channels request at one accept and the winner differs between the two rotations.

## Expected vs actual
Seed 1, `dma_sync_test` on the shipped RTL (the first failure; the run ends TEST FAILED):

```
[3655000] %Error: dma_sva.sv:369: Assertion failed in tb_top.dut.u_arb.u_arb_sva.A_ARB_RR_ORDER:
  A_ARB_RR_ORDER: req=01011010 last served ch7 -> grant=00010000, expected 00000010
```

| | Expected (round-robin, MAS §6.3) | Shipped RTL |
|---|---|---|
| Channels requesting | 1, 3, 4, 6 | 1, 3, 4, 6 |
| Last channel served | 7 | 7 |
| Next grant | channel 1 (first requester after 7) | channel 4 (the pointer had advanced one position per accept to 4) |

The same test passes on `dut_bugs/fixed_rtl`. (The shipped run also reports 198 scoreboard errors from the other shipped-RTL bugs; A_ARB_RR_ORDER fails once and is the only arbitration failure. Mutant M25, which restores only this defect on the fixed RTL, isolates it.)

## Suggested fix
Move the pointer past the winner: `else if (accept) rr_ptr <= (grant_idx == N-1) ? '0 : grant_idx + 1'b1;`. `dut_bugs/fixed_rtl/dma_rr_arbiter.sv` does this (`[FIX BUG-007]`). With the fix, all tests pass and A_ARB_RR_ORDER holds.

## Why the black-box checks did not see it
CHK-ARB-WAIT (scoreboard) checks the round-robin bound at the AXI port: no channel starts two descriptors while another started channel waits. With eight channels and one modelled start per channel, the queue never fills, so no channel waits at the arbiter and that bound cannot break. A_ARB_RR_ORDER checks every accepted grant inside the arbiter instead. The white-box check is documented in the testplan (§6, AMB-10).
