# BUG-003: A zero-length start reports ERROR and then also DONE

**Status:** confirmed in simulation (shipped RTL), fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-003]`), isolated by mutant M03.
**Severity:** medium. Software sees both DONE and ERROR, and a second completion interrupt, for a transfer that is invalid and moves no data.

## Specification
- MAS §6.1, Channel Controller, error policy: *"configuration errors (e.g., zero length) are latched and reported via status/IRQ."*
- MAS §7.1 / §8.2: one completion per descriptor, routed to the originating channel.
- MAS §8.1: DONE and ERROR are status flags for that completion.

A zero-length start is a configuration error. It must complete once, as an error, and must not also be reported as a successful transfer.

## RTL location
- `dma_channel.sv:72-74`: when the channel is granted with `eff_len_bytes == 0`, it raises `error` with code 0x01. This part is correct.
- `dma.sv:97`: the top level pushes the descriptor into the queue on every grant, including the zero-length one (`dq_push = 1'b1`).
- `dma_axi_mm_engine.sv` descriptor lifecycle: the engine pops the length-0 descriptor and, with `cur_len_rem == 0` and nothing outstanding, raises `done_pulse` for the same channel a few cycles later.

## Reproduction
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh dma_zero_test 1 baseline
```
TS-07 programs channel 0 with LENGTH_BYTES = 0, IRQ_ENABLE = 1 and writes START. Then it polls CHANNEL_STATUS.

## Expected vs actual
| | Expected | Shipped RTL |
|---|---|---|
| Completion interrupts on `ch_irq[0]` | one, cycle 20 (error) | two: cycle 20 (error) **and cycle 25 (done)** |
| CHANNEL_STATUS at the first read | 0x0000_0014 or 0x0000_0004 plus ERR_CODE ≠ 0, DONE = 0 | **0x0000_0016**: ERROR = 1 **and DONE = 1** |

```
UVM_INFO  [SB] complete ch0 len=0 ... -> OUT_ZERO_LEN            (first ch_irq pulse, cycle 20)
UVM_ERROR [CHK-IRQ] ch_irq[0] at 25 with no transfer in progress
UVM_ERROR [CHK-REG] read 010 = 00000016, expected 00000004 (checked bits fffff00e)
```
No AXI traffic is produced, which is correct. The only fault is the extra DONE completion.

## Fix used for the reference model (`fixed_rtl`)
`dma.sv`: push the descriptor only when the effective length is non-zero (`dq_push = (ch_eff_len[i] != 0)`). The grant is still accepted, so the channel reports its error and leaves the pending state.
With the fix, `dma_zero_test` passes: one error completion, DONE = 0, ERR_CODE ≠ 0, and the next transfer on the channel completes. Mutant M03 restores the original line and is killed by `dma_zero_test` (CHK-IRQ).
