# BUG-008: CHANNEL_STATUS.BUSY clears while the channel's re-triggered transfer is still running

**Status:** confirmed in simulation, on the shipped RTL and in isolation (mutant M26: every other fix applied, this defect restored); fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-008]`).
**Severity:** medium. Software polling BUSY concludes the channel is idle while it is still moving data. It may then reprogram SOURCE/DESTINATION/LENGTH for a "new" transfer, or reuse the destination buffer, while the queued transfer is still reading and writing memory.

## Specification
- Register XML, CHANNEL_STATUS.BUSY: *"1 = channel active."*
- MAS §8.1: per-channel status flags for **busy**, done and error. MAS §11.4 step 4: software polls CHANNEL_STATUS to learn when the channel has finished.
- MAS §7.1 / §9.3: a start request while busy is accepted and queued as a descriptor, and per-channel program order is preserved. The second descriptor runs after the first, so the channel is active from the first descriptor's acceptance until the second completes.

## RTL location
`dma_channel.sv`, sequential block:
```verilog
if (grant && xfer_accept) begin
  pending <= 1'b0; busy <= 1'b1; sync_latched <= 1'b0;
end
if (xfer_done) begin
  busy <= 1'b0; done <= 1'b1;          // clears BUSY on ANY completion
end
if (xfer_error) begin
  busy <= 1'b0; error <= 1'b1; ...
end
```
`busy` is one flag. A re-trigger while the channel is busy queues a second descriptor (its accept sets `busy` again, which is already 1). The **first** descriptor's `xfer_done` then clears `busy`, although the second descriptor is still queued or executing. A `xfer_done` in the same cycle as a new accept also wins over the accept's `busy <= 1`, because it is assigned later in the block.

## Reproduction
Isolated:
```bash
bash scripts/mutate.sh               # M26 killed by dma_busy_test: CHK-REG
```
Shipped RTL:
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh dma_busy_test 1 baseline       # TS-15
```
Stimulus (TS-15): a 2 KB+ block transfer is started. While it is BUSY, LENGTH/SOURCE/DESTINATION are reprogrammed and the channel is re-triggered (START, SYNC_LATCH or external pulse). CHANNEL_STATUS is then polled until completion.

First failures (identical under M26 and on the shipped RTL, seed 1):
```
[CHK-REG] read 010 = 00000002, expected 00000003 (checked bits fffff00f)
[CHK-REG] read 010 = 00000000, expected 00000001 (checked bits fffff00f)
```
The first transfer has completed (DONE = 1), and the re-triggered transfer has issued its first AXI request and is moving data. The DUT reports BUSY = 0 (`0x2`, then `0x0`), where the expected value is BUSY = 1 (`0x3`, then `0x1`).

## Expected vs actual
| | Expected (XML BUSY, MAS §8.1) | Shipped RTL |
|---|---|---|
| BUSY after the first descriptor completes, second still running | 1 | 0 |
| BUSY after the last queued descriptor completes | 0 | 0 |
| DONE / data of both transfers | correct | correct (only BUSY is wrong) |

## Checks that catch it
- `CHK-REG` in `dma_scoreboard.sv`: the CHANNEL_STATUS read value. BUSY is expected to be 1 from the transfer's first AXI request until its last response, for re-triggered transfers too (REQ-STA-01).
- Coverage: `xfer_cg.cp_retrig` together with `reg_cg.cp_status_rd` (status reads during re-triggered transfers).

## Fix used for the reference model (`fixed_rtl`)
Count accepted, not-yet-completed descriptors per channel, and drive BUSY from the count:
```verilog
assign n_inflight_nx = n_inflight + 4'(grant && xfer_accept && (eff_len_bytes != 0)) - 4'(xfer_done || xfer_error);
...
n_inflight <= n_inflight_nx;
busy       <= (n_inflight_nx != 0);      // [FIX BUG-008]
```
A zero-length start is not counted. It is rejected with ERROR at acceptance (BUG-003) and queues nothing. The full regression passes on `fixed_rtl`.
