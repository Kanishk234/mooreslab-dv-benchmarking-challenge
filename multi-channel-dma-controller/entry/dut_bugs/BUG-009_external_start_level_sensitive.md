# BUG-009: The external start input is level-sensitive, so a held input relaunches the transfer over and over

**Status:** confirmed in simulation, on the shipped RTL and in isolation (mutant M27: every other fix applied, this defect restored); fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-009]`).
**Severity:** high. A peripheral that holds its DMA request line high, for example until it is serviced or for its whole active period, gets the same block copied again and again. Each relaunch re-reads SOURCE and overwrites DESTINATION, raises DONE/IRQ and takes arbitration slots from the other channels, until software clears SYNC_ENABLE.

## Specification
- MAS §6.1, channel controller: *"Captures start conditions"*. MAS §7.1: a channel becomes eligible on *enabled + start condition*, and the descriptor is emitted once on grant.
- Register XML, SYNC_LATCH.LATCHED: *"Read 1 when an external start **event** was latched."* The CHANNEL_CONTROL description refers to *"external sync start behavior"*. A start is an event that is latched once, not a level that is re-sampled.
- MAS §5.3: *"Optional per-channel external start inputs."* MAS §11.4 step 3: *"Trigger start via write-one pulse (or assert external sync)."* The software start is a self-clearing pulse (XML START: *"Write-one pulse ... (self-clears)"*), and the external start is its hardware equivalent.

So one assertion of `ch_sync_i[c]` (one rising edge) starts at most one transfer (REQ-START-04, AMB-04).

## RTL location
`dma_channel.sv`:
```verilog
assign sync_event = (sync_en ? ext_sync : 1'b0) | sw_start_pulse;   // the LEVEL of ext_sync
...
if (enable && sync_event) begin
  pending <= 1'b1;  ...                                            // re-armed on every cycle ext_sync is 1
```
`sync_event` is the input level, with no edge detection and no history. While `ch_sync_i[c]` stays high, `pending` is set again on every clock. As soon as the running descriptor is accepted (`pending <= 0`), it is set again on the next cycle, the channel re-requests arbitration, and a new descriptor with the same SOURCE/DESTINATION/LENGTH is queued. This repeats for as long as the input is high.

## Reproduction
Isolated:
```bash
bash scripts/mutate.sh               # M27 killed by dma_sync_test: CHK-AXI-UNEXPECTED
```
Shipped RTL:
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh dma_sync_test 1 baseline       # TS-08, held-input phase
```
Stimulus (TS-08, REQ-START-04): channels 2–5 are programmed with short block transfers (16–40 bytes), ENABLE = SYNC_ENABLE = 1. Then `ch_sync_i[5:2]` is held high for 400 cycles, which is one rising edge per channel.

First failures under M27 (seed 1):
```
[CHK-AXI-UNEXPECTED] AX_AR @833 id=2 addr=10200000 len=7 size=2 burst=1: no transfer started on that channel
[CHK-AXI-UNEXPECTED] R @835 id=2 data=612db301 resp=0 last=0 with no outstanding read
```
Channel 2 finished its one transfer, then issued a new read burst at the same SOURCE (`0x1020_0000`) with no new start event. On the shipped RTL the same phase produces 489 `CHK-AXI-UNEXPECTED` errors: every held channel relaunches repeatedly for the whole 400 cycles.

## Expected vs actual
| | Expected (REQ-START-04) | Shipped RTL |
|---|---|---|
| Transfers per rising edge of `ch_sync_i[c]` | 1 | one after another while the input stays high |
| DONE / IRQ events | 1 | one per relaunch |
| DESTINATION | written once | rewritten by every relaunch |

## Checks that catch it
- `CHK-AXI-UNEXPECTED`: AXI traffic for a channel with no started transfer. The scoreboard starts one transfer per **rising edge** of the external input.
- `CHK-IRQ`: a completion interrupt with no transfer in progress.
- Coverage: `xfer_cg.cp_start` (S_EXT) in the held-input phase.

## Fix used for the reference model (`fixed_rtl`)
Detect the rising edge:
```verilog
ext_sync_q <= ext_sync;                                                        // [FIX BUG-009]
assign sync_event = (sync_en ? (ext_sync & ~ext_sync_q) : 1'b0) | sw_start_pulse;
```
One-cycle pulses behave exactly as before, so every other test is unchanged. The full regression passes on `fixed_rtl`.
