# BUG-009: A fabric DECERR response overtakes an older transaction with the same ID

**Status:** confirmed in simulation, in isolation (mutant M13: every other fix applied, this guard removed); fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-009]`).
**Severity:** medium. An initiator that pairs responses by ID gets the DECERR of its *second* transaction while its *first* is still outstanding, and attributes the error, and for reads the data, to the wrong transaction.
**Ports affected:** all six subordinate ports, reads and writes.

## Specification
- AXI A5.3 (read ordering) and A6.2 (write response ordering): transactions with the same ID from one master must return their responses in the order they were issued, whichever slave answers them. An interconnect that routes same-ID transactions to different slaves must enforce this order.
- MAS §6: unmapped accesses are "completed by the fabric's internal decode-error responder with `DECERR`". MAS §11 lists that responder as a fabric block. It is not one of the three managers.
- MAS §8.3: "Transactions with the same ID to the same manager complete in order." The allowance for out-of-order completion covers "different IDs, or ... different managers". The internal responder is neither, so the AXI same-ID rule applies.
- The shipped RTL enforces the AXI rule for mapped traffic. `axi_crossbar_addr` keeps per-ID threads and stalls a request whose ID is still active towards a different manager (`thread_match_dest`). The decode-error branch skips this check.

## RTL location
`axi_crossbar_addr.v`, `STATE_IDLE`, decode branch:
```verilog
if (match) begin
    if (!trans_limit && (thread_match_dest || (!(&thread_active) && !thread_match))) begin
        ...                                   // mapped: waits while the ID is active elsewhere
    end else begin
        state_next = STATE_IDLE;
    end
end else begin
    // decode error
    m_axi_avalid_next = 1'b0;
    m_decerr_next = 1'b1;
    m_wc_valid_next = WC_OUTPUT;
    m_rc_valid_next = 1'b1;                   // response command issued at once: no thread_match test
    state_next = STATE_DECODE;
end
```
The response command goes to the internal responder in `axi_crossbar_rd.v` / `axi_crossbar_wr.v` straight away. Those responders answer within a few cycles, while the older same-ID transaction can still be waiting on its target.

A second effect follows. The DECERR completion presents its ID on `s_cpl_id`, so `thread_cpl_match` decrements the *mapped* thread with that ID. The thread then looks idle while its transaction is still outstanding at the target.

## Reproduction
Isolated (fixed RTL with only the BUG-009 guard removed, mutant M13):
```bash
bash scripts/mutate.sh M13           # see results/mutation_results.md for the killing test and first check
```
Shipped RTL:
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh nic_err_test 1 baseline        # TS-06, the same-ID mapped + unmapped pairs (REQ-RT-05)
```
On the shipped RTL, BUG-003 fires first in `nic_err_test` (A_XB_CNT_OVERFLOW / A_XB_CNT_UNDERFLOW). Its uncounted DECERR leaves the accept counter out of balance and masks the ordering failure, so M13 is the clean reproduction.
Stimulus (`nic_err_vseq`, every port, both directions):
1. A 16-beat INCR to a mapped window, with ID *k*.
2. Back to back, a 1-beat access to an unmapped address (`0xC4_0000_0000` read, `0xC8_0000_0000` write), with the **same** ID *k*.

First failures under M13 (`nic_err_test`, seed 1). M13 is killed by CHK-DECERR-ORDER (3) and CHK-RESP (1):
```
[CHK-DECERR-ORDER] S0 B @344 id=5 resp=3: fabric DECERR for S0 WR id=5 addr=c800000000 len=0 ... overtakes the older same-ID write S0 WR id=5 addr=4000201000 len=15 ... still outstanding at M1
[CHK-DECERR-ORDER] S1 R @356 id=1 resp=3 last=1: fabric DECERR for S1 RD id=1 addr=c400000000 len=0 ... overtakes the older same-ID read S1 RD id=1 addr=8100200000 ... still outstanding at M2
[CHK-DECERR-ORDER] S1 B @372 id=1 resp=0: fabric DECERR for S1 WR id=1 addr=c800000000 len=0 ... overtakes the older same-ID write S1 WR id=1 addr=8100201000 len=15 ...
[CHK-RESP] S1 B @372 id=1 resp=0: BRESP=0, expected 3 for S1 WR id=1 addr=c800000000 ... -> DECERR
```
The last two lines show the consequence for an initiator. A second B with the same ID arrives, and an initiator pairing by ID in issue order credits the first B (the DECERR) to the mapped write. The mapped write's OKAY is then credited to the unmapped one, so the error lands on the wrong transaction.

## Expected vs actual
| | Expected (AXI A5.3 / A6.2) | Shipped RTL |
|---|---|---|
| R for the unmapped read | after the last beat (RLAST) of the older same-ID read | DECERR beat returned while the mapped read is still owed by its target |
| B for the unmapped write | after the B of the older same-ID write | DECERR B returned first |
| Thread tracking | the mapped ID stays active until its own response | DECERR completion decrements the mapped thread |

## Checks that catch it
- `CHK-DECERR-ORDER` in `nic_scoreboard.sv` (B and the first R beat): a fabric DECERR whose port and ID still have an older transaction outstanding at a manager.
- Coverage: `nic_err_cg` DECERR bins on every port, together with the `cp_ooo` same-ID bins.

## Fix used for the reference model (`fixed_rtl`)
While a thread with the same ID is active, hold the unmapped request in idle, exactly as the mapped path already does:
```verilog
end else if (thread_match) begin
    state_next = STATE_IDLE;      // [FIX BUG-009] wait for the older same-ID transaction
end else begin
    // decode error ...
```
Together with the BUG-003 fix, which counts the decode-error transaction, the DECERR gets its own thread entry. A later same-ID request therefore also waits for the DECERR to finish. The full regression passes on `fixed_rtl`.
