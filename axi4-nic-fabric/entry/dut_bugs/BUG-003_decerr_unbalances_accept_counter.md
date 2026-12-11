# BUG-003: A decode-error transaction underflows the port's accept counter, so later mapped requests on that port hang

**Status:** confirmed in simulation; fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-003]`).
**Severity:** critical. After a DECERR access, a subordinate port can stop forwarding mapped requests permanently, and only reset clears it.
**Ports affected:** all six, on both the write and the read crossbar, which share `axi_crossbar_addr`.
**Provenance:** inherited unchanged from upstream verilog-axi (`axi_crossbar_addr.v` is identical to upstream commit 516bd5d). The same counter imbalance is reported upstream as alexforencich/verilog-axi issue #84 (a decode error ends a transaction that was never counted, so `trans_count_reg` wraps and the port stalls); the proposed fix there, PR #85, also counts the decode-error transaction, as `[FIX BUG-003]` does.

## Specification
- MAS §6: unmapped accesses *"are completed by the fabric's internal decode-error responder with DECERR ... so an errant access never hangs."*
- MAS §1: the fabric *"must neither drop, corrupt, nor re-order transactions beyond what AXI4 permits."*
- MAS §8.3: ports keep multiple outstanding transactions, with back-pressure only while internal buffering is full.

A DECERR must therefore be self-contained. Requests that follow it on the same port must still be forwarded and answered.

## RTL location
`axi_crossbar_addr.v`, `STATE_IDLE`:
- The decode-error branch sets `m_decerr_next`, `m_wc_valid_next` and `m_rc_valid_next`, but does **not** assert `trans_start`. The mapped branch does.
- The completion input `s_cpl_valid` counts **every** response handshake at the port, including the decode-error responder's B (`axi_crossbar_wr.v:417`) and the last R beat (`axi_crossbar_rd.v:369`).
- So `trans_count_reg`, and the matching `thread_count_reg` when one with that ID is active, is decremented for a transaction that was never counted.

```verilog
end else begin
    // decode error
    m_axi_avalid_next = 1'b0;
    m_decerr_next = 1'b1;
    m_wc_valid_next = WC_OUTPUT;
    m_rc_valid_next = 1'b1;
    state_next = STATE_DECODE;          // trans_start never set on this path
end
...
wire trans_limit = trans_count_reg >= S_ACCEPT && !trans_complete;
```

When `trans_count_reg` is 0 at the time of the DECERR completion, it wraps to all ones. `trans_limit` is then true forever. Every later *mapped* request on that port stays in `STATE_IDLE` ("transaction limit reached; block in idle"), and its AWREADY/ARREADY is never raised.

Further DECERR requests still pass, because that branch does not test `trans_limit`. That matches the traces below, where the port keeps answering unmapped requests but stalls on the first mapped one.

## Reproduction
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh nic_err_test 1 baseline        # TS-06: the directed REQ-RT-04 prologue stalls at S2
bash scripts/run.sh nic_random_test 1 baseline     # TS-09
```

`nic_random_test` seed 1, port S4 (`+SB_TRACE`):
```
S4 EV_AW @61 id=0 addr=f7aeff8000 len=5 size=5   (unmapped -> DECERR)
S4 B     @70 id=0 resp=3                         (DECERR completes)
S4 EV_AW @70 id=b addr=84000ca3bc len=0 size=1   (mapped, M2) -- accepted by the S4 up-sizer
... M2 never sees id=4b ...
UVM_ERROR [SEQ-TIMEOUT] 3 transactions still outstanding after 200000 cycles
UVM_INFO  [SB-OUTSTANDING] S4 WR id=b addr=84000ca3bc len=0 size=1 B_INCR cache=5 -> M2 accepted @70 forwarded=0 target_responded=0
```

`nic_err_test` seed 1 (shipped RTL) stalls in the directed prologue. The mapped write that follows S2's DECERR write is accepted by the S2 up-sizer but never reaches M2:
```
UVM_ERROR [SEQ-TIMEOUT] 1 transactions still outstanding after 200000 cycles
UVM_INFO  [SB-OUTSTANDING] S2 WR id=4 addr=8200100000 len=1 size=4 B_INCR cache=7 -> M2 accepted @83 forwarded=0 target_responded=0
```
Before the prologue was added, the same test showed this pattern on S4. There, a DECERR write completed at cycle 32, and the WRAP write accepted in that cycle (`addr=0400037b80`, M0) is never forwarded. On ports 0/1/5 the stall appears as a request that is never accepted, so the sequence times out with the transaction outstanding.

## Expected vs actual
| | Expected (MAS §6, §8.3) | Shipped RTL |
|---|---|---|
| Mapped request after a completed DECERR on the same port | forwarded and answered | never forwarded; AxREADY held low until reset |
| `trans_count_reg` after one DECERR from idle | 0 | 2^N − 1 (underflow) |
| Unmapped requests after that | DECERR | DECERR (still pass) |

## Checks that catch it
- `SEQ-TIMEOUT` / `CHK-DRAIN`: transactions accepted but never completed. The `SB-OUTSTANDING` dump names each one with `forwarded=0`.
- `CHK-NONVACUOUS`: too few completed transactions.
- The directed REQ-RT-04 prologue of `nic_err_test` (TS-06): a DECERR write, then a mapped write and read; a DECERR read, then a mapped read and write, on each port.

## Fix used for the reference model (`fixed_rtl`)
Count the DECERR transaction like any other, so its completion is balanced:
```verilog
m_rc_valid_next = 1'b1;
trans_start = 1'b1;   // [FIX BUG-003]
state_next = STATE_DECODE;
```
The thread logic then allocates a thread for the DECERR ID. A later same-ID request to a mapped manager waits until the DECERR completes, which is the same rule the crossbar applies to same-ID requests to different managers.
