# BUG-012: SYNC_LATCH.LATCHED is set by software starts, not only by external start events

**Status:** confirmed in simulation, on the shipped RTL and in isolation (mutant M30: every other fix applied, this defect restored); fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-012]`).
**Severity:** medium. Software cannot use SYNC_LATCH to tell whether the peripheral's external start has arrived. After a software START (or a SYNC_LATCH write), LATCHED reads 1 for as long as the request waits for the descriptor queue. With a busy engine and a full queue, that can be thousands of cycles. During that time it falsely reports a hardware start that never happened.

## Specification
- Register XML, SYNC_LATCH.LATCHED: *"Read 1 when an external start event was latched; write 1 to request a software start pulse."* The register description says: *"Read bit 0 to observe whether an external sync start was latched. Writing bit 0 with a 1 generates a software start pulse."*
- MAS §11.2, SYNC_LATCH (0x14): *"Indicates whether an external start was latched."*
- MAS §5.3: *"Optional per-channel external start inputs"*. CHANNEL_CONTROL.SYNC_ENABLE: *"Enable external sync start behavior."*

The read side reports external starts only. The write side is a separate software-start request that does not set the read value (REQ-START-05).

## RTL location
`dma_channel.sv`:
```verilog
assign sync_event = (sync_en ? ext_sync : 1'b0) | sw_start_pulse;   // external OR software
...
if (enable && sync_event) begin
  ...
  sync_latched   <= 1'b1;            // set for ANY start event
```
`sync_latched` is set by the combined start event, so a software START pulse sets it exactly as an external start does.

## Reproduction
Isolated:
```bash
bash scripts/mutate.sh               # M30 killed (CHK-REG)
```
Shipped RTL:
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh dma_dqfull_test 1 baseline     # TS-20, rep 0
bash scripts/run.sh dma_status_test 1 baseline     # TS-22, step (c)
```
Stimulus:
- **TS-20, rep 0:**
  1. Channel 0 runs a 24 KB transfer, so the engine is busy.
  2. Channels 1–7 and a re-trigger of channel 0 fill the 8-entry descriptor queue.
  3. Channel 1 is started by software (CTRL.START) while the queue is full.
  4. SYNC_LATCH of channel 1 is read three times while its request waits. LATCHED must read 0.

  Rep 1 starts channel 1 with an external pulse instead, and LATCHED must read 1.
- **TS-22 step (c):** while channel 0 keeps the engine busy, channel 7 is started by CTRL.START, then by a SYNC_LATCH write. SYNC_LATCH is read right after each start. LATCHED must read 0.

First failures on the shipped RTL (seed 1):
```
[CHK-REG] read 114 = 00000001, expected 00000000 (checked bits ffffffff)      # TS-20: ch1 software START, queue full
[CHK-REG] read 714 = 00000001, expected 00000000 (checked bits ffffffff)      # TS-22: ch7 software START, engine busy
```

## Expected vs actual
| | Expected (REQ-START-05) | Shipped RTL |
|---|---|---|
| External start, request not yet accepted | LATCHED = 1 | 1 |
| Software START / SYNC_LATCH write, request not yet accepted | LATCHED = 0 | 1 |
| Request accepted, or channel idle | 0 | 0 |

## Checks that catch it
- `CHK-REG` (LATCHED): the scoreboard predicts LATCHED = 0 when the channel is idle, when its newest request has been accepted, or when no external start has arrived since then. It predicts 1 for an external start whose request provably waits on a full queue (`dq_full_proved`).
- Coverage: `xfer_cg.cp_start` × `cp_dq_full`, and TS-20 rep 0 (software) against rep 1 (external).

## Fix used for the reference model (`fixed_rtl`)
Set the latch from the external event only:
```verilog
assign ext_event  = sync_en & ext_sync & ~ext_sync_q;      // [FIX BUG-009] edge
assign sync_event = ext_event | sw_start_pulse;
...
if (ext_event) sync_latched <= 1'b1;                        // [FIX BUG-012]
```
The full regression passes on `fixed_rtl`.
