# BUG-010: The global interrupt `dma_irq` is a one-cycle pulse and ignores pending IRQ_STATUS bits

**Status:** confirmed in simulation, on the shipped RTL and in isolation (mutant M28: every other fix applied, this defect restored); fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-010]`).
**Severity:** high. Interrupts are lost:
- If a channel completes while its IRQ_ENABLE_MASK bit is 0, the interrupt never arrives. IRQ_STATUS still shows the bit pending, but setting the mask bit afterwards does not raise `dma_irq`.
- A level-sensitive interrupt controller sees `dma_irq` high for a single clock only, so it misses the event if it samples on a slower clock or while the line is gated.

## Specification
- Register XML, IRQ_STATUS.CHANNEL_PENDING: *"Sticky pending interrupt bits. Bit i corresponds to channel i and reading the register clears sticky bits back to the current live IRQ state."* The XML block description also says *"IRQ_STATUS is sticky read-to-clear"*.
- Register XML, IRQ_ENABLE_MASK.CHANNEL_MASK: *"Mask bits controlling each channel's contribution to the global IRQ."*
- MAS §8.1: *"Global interrupt can be an OR of per-channel events masked by software-controlled enables."* MAS §11.3: IRQ_STATUS is the *"Aggregated OR of per-channel Done/Error"*, and IRQ_ENABLE_MASK is the *"Mask ... controlling contribution to global IRQ"*.
- MAS §11.4 step 4: *"Poll CHANNEL_STATUS or service interrupt; clear/ack per software policy."* The global interrupt is acknowledged by clearing IRQ_STATUS, which only makes sense if `dma_irq` follows the pending bits.

So `dma_irq = |(IRQ_STATUS & IRQ_ENABLE_MASK)`: a level that rises when a masked-in bit is pending, including when the mask bit is set after the completion, and stays high until software reads IRQ_STATUS (REQ-IRQ-04).

## RTL location
`dma.sv`:
```verilog
assign w_irq_status_ro = (w_done | w_error);                    // one-cycle completion pulses
assign dma_irq = |(w_irq_status_ro & w_irq_enable_mask);        // pulse, not the sticky register
```
`dma_apb_regs.sv` holds the sticky bits in `r_irq_pending_sticky`, which is what IRQ_STATUS reads, but they are never used for `dma_irq`. The global interrupt is the pulse ANDed with the mask in the same cycle.

## Reproduction
Isolated:
```bash
bash scripts/mutate.sh               # M28 killed (CHK-IRQ-LEVEL)
```
Shipped RTL:
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh dma_status_test 1 baseline     # TS-22, step (a)
```
Stimulus (TS-22 step a):
1. IRQ_ENABLE_MASK = 0. Run a 32-byte block transfer on channel 1 and poll CHANNEL_STATUS until DONE.
2. Idle 20 cycles. `dma_irq` must stay low here because the mask bit is 0.
3. Write IRQ_ENABLE_MASK = 0x02. IRQ_STATUS[1] is still pending, so `dma_irq` must rise and hold for the next 40 cycles.
4. Read IRQ_STATUS. `dma_irq` must fall.

Steps 1–4 are repeated with IRQ_ENABLE = 0 and 1 and with an error completion. A further step clears and sets the mask bit while the bit is pending.

First failures on the shipped RTL (seed 1):
```
[CHK-IRQ-LEVEL] dma_irq low at 81 while IRQ_STATUS bits 00000010 are pending under IRQ_ENABLE_MASK=00000010 (global IRQ must hold until IRQ_STATUS is read)
[CHK-IRQ-LEVEL] dma_irq low at 82 while IRQ_STATUS bits 00000010 are pending under IRQ_ENABLE_MASK=00000010 (global IRQ must hold until IRQ_STATUS is read)
```
The shipped RTL fails CHK-IRQ-LEVEL 517 times in this test. Every random test with a masked-in channel also fails it, because `dma_irq` drops one cycle after each completion while IRQ_STATUS is still pending.

## Expected vs actual
| | Expected (REQ-IRQ-04) | Shipped RTL |
|---|---|---|
| Completion with mask bit = 1 | `dma_irq` rises and stays high until IRQ_STATUS is read | high for one cycle, then low while IRQ_STATUS = 1 |
| Mask bit set after the completion (bit pending) | `dma_irq` rises | stays low: the interrupt is lost |
| IRQ_STATUS read | `dma_irq` falls (bits cleared) | no effect on `dma_irq` |

## Checks that catch it
- `CHK-IRQ-LEVEL` (scoreboard, every cycle): `dma_irq` must equal the OR of the predicted IRQ_STATUS bits under IRQ_ENABLE_MASK. The comparison is skipped for the two cycles after an IRQ_STATUS read, a mask write or a reset, and while a pending bit is still settling.
- `CHK-IRQ`: a masked-in completion must raise `dma_irq` in the completion cycle.
- Coverage: `irqpin_cg.cp_dma`, and the TS-22 mask-after-completion steps.

## Fix used for the reference model (`fixed_rtl`)
Export the sticky bits from the register block and drive the global interrupt from them:
```verilog
// dma_apb_regs.sv
assign irq_pending_o = r_irq_pending_sticky;                                   // [FIX BUG-010]
// dma.sv
assign dma_irq = |((w_irq_pending | w_irq_status_ro) & w_irq_enable_mask);     // [FIX BUG-010]
```
The live term covers the completion cycle itself, before the sticky bit sets. The full regression passes on `fixed_rtl`.
