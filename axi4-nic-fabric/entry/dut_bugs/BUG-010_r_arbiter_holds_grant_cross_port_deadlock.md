# BUG-010: Read crossbar deadlocks when targets interleave R beats across subordinate ports

**Status:** confirmed in simulation; fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-010]`), and isolated by mutant M18 (only this fix undone).
**Severity:** high. The fabric hangs for good. Every read in flight on the affected ports stops, and later reads behind them never complete. Only reset recovers it.
**Ports affected:** every subordinate port that receives read data from more than one manager (read crossbar, per-subordinate-port R arbiter).
**Provenance:** inherited unchanged from upstream verilog-axi (`axi_crossbar_rd.v` is identical to upstream commit 516bd5d). The upstream maintainer acknowledges in alexforencich/verilog-axi issue #70 that read-data interleaving between bursts is not supported by the crossbar; the MAS (§7, §8.3) nevertheless promises interleaving by ID, so for this fabric it is a defect against its specification.

## Specification
- AXI A5.3 (IHI0022): a target may interleave read data of transactions with different IDs, and the interconnect must accept it. Ordering is only required within one ID.
- MAS §7 note: flows 3–5 all target M1, and *"the fabric arbitrates them and interleaves their responses by ID."* MAS §8.3: *"Transactions with different IDs, or to different managers, may complete out of order."*
- MAS §1: the fabric *"must neither drop, corrupt, nor re-order transactions beyond what AXI4 permits"*. MAS §8.1: no combinational VALID→READY dependency and no waiting.
- MAS §12.3 verification focus: *"Read/write interleaving to the same manager with reordered completion."*

None of these lets the fabric require a target to finish a burst for one subordinate port before it starts a beat for another port.

## RTL location
`axi_crossbar_rd.v`, per-subordinate-port R arbiter (`s_ifaces[m]`, `r_arb_inst`):
```verilog
arbiter #(.PORTS(M_COUNT_P1), .ARB_TYPE_ROUND_ROBIN(1), .ARB_BLOCK(1), .ARB_BLOCK_ACK(1), ...) r_arb_inst (...);
assign r_request[n]     = int_axi_rvalid[n*S_COUNT+m] && !r_grant[n];
assign r_acknowledge[n] = r_grant[n] && int_axi_rvalid[n*S_COUNT+m] && m_axi_rlast_mux && m_axi_rready_mux;
```
With `ARB_BLOCK_ACK = 1` the arbiter keeps its grant until it is acknowledged, and only the burst's **RLAST** beat acknowledges it. Port *m* therefore stays locked to manager *n* from the first beat of a burst to its RLAST, whatever *n* presents in between.

When *n* interleaves and presents a beat whose RID names another port *p*, port *m* has no beat to take. Its grant can't move, because RLAST for *m* hasn't happened, so it waits for *n* to come back. Meanwhile *n*'s beat can only be taken by port *p*. If *p* is locked the same way to manager *n'*, and *n'* is presenting a beat for port *m*, each port is waiting for a manager that is waiting on the other port. That is a circular wait.

## Reproduction
Isolated (reference RTL with only the BUG-010 fix undone):
```bash
bash scripts/mutate.sh M18
```
On any RTL, the bench's responders interleave R beats across ports by default whenever `m_r_ilv` is set (`m_r_ilv_xport = 1`: TS-05b `nic_ilv_test` and the TS-09 seeds that enable interleaving):
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh nic_ilv_test 1 baseline            # BUG-005 also fires on the shipped RTL
bash scripts/run.sh nic_ilv_test 1 baseline +NIC_R_ILV_SAME_PORT   # same test, interleaving kept within a port: no deadlock
```
Stimulus: two targets each return interleaved R beats for read bursts from two different subordinate ports (TS-05b: six IDs from every port to every manager, `m_r_ilv`). The first time M_a's current beat belongs to port P while P is locked to M_b, and M_b's current beat belongs to the port locked to M_a, both stall.

## Expected vs actual
| | Expected | Actual |
|---|---|---|
| M0 presents a beat for S1 while S0 holds M0's grant mid-burst | S1 takes the beat (when S1 is free or its holder has no beat for it); S0 is re-arbitrated | S0 keeps M0 locked until RLAST for S0 |
| M0 → S1 beat while S1 is locked to M1, and M1 → S0 beat while S0 is locked to M0 | both beats delivered; both bursts complete | both RVALIDs stay high with RREADY low for good (circular wait) |
| Read in flight on S0/S1 | completes | never completes; SEQ-TIMEOUT, CHK-DRAIN |

## Checks that catch it
A_MR_LIVE (manager RVALID waits for RREADY beyond LIVE_MAX), A_R_LIVE (subordinate read data overdue), SEQ-TIMEOUT, CHK-DRAIN (the SB-OUTSTANDING dump lists the stuck reads), in TS-05b and in TS-09 with `m_r_ilv`.

## Fix used for the reference model
Hold a manager's grant at port *m* only while that manager is presenting a beat for *m*. When its current beat belongs to another port, port *m* is free for another manager. A manager streaming beats to *m* keeps the grant, so a single stream gets no bubble.
```verilog
arbiter #(..., .ARB_BLOCK(1), .ARB_BLOCK_ACK(0), ...) r_arb_inst (...);   // hold while requesting
assign r_request[n] = int_axi_rvalid[n*S_COUNT+m];                         // steered RVALID, granted manager included
```
The decode-error source is handled the same way. Beats from different managers then reach port *m* interleaved. AXI allows this because they carry different IDs: the crossbar's ID-thread rule (`axi_crossbar_addr`) sends one ID to only one manager at a time. The scoreboard checks per-ID order and data on every beat (CHK-RDATA, CHK-ORDER, CHK-RLAST), and A_ARB_HOLD / A_ARB_RR_ORDER check the arbiter in this mode (`nic_arb_sva`, `BLOCK_ACK = 0`).

Note: a first attempt that only acknowledged every beat (`ARB_BLOCK_ACK = 1`) still deadlocked. The grant went straight back to the same manager in the cycle of the acknowledge, and stayed there while that manager's next beat went elsewhere. A grant has to be released as soon as its holder stops presenting a beat for the port.
