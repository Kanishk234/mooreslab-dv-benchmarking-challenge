# BUG-005: Unaligned control-block accesses decode as reserved space

| Field | Value |
|---|---|
| Status | **Confirmed** in simulation (Verilator 5.049) |
| Severity | Low/medium: an unaligned read of ID/CTRL/TIMEOUT returns 0 and an unaligned write to CTRL/TIMEOUT is dropped, instead of addressing the register's word |
| Requirement | REQ-ADDR-03 (testplan.md) |
| Spec reference | MAS §5: "All accesses are treated as naturally aligned. The low log2(AXI_DATA_W/8) address bits ... are ignored ... Sub-word selection is expressed solely through WSTRB; the bridge does not reject an access whose low address bits are non-zero and returns OKAY". (The sentence names PADDR explicitly; it applies "all accesses" to the control block too. See AMB-07.) |
| RTL location | `sample/rtl/axi2apb_bridge.sv:141, 148` (`csr_addr = aw_addr[11:0]` / `ar_addr[11:0]`), decoded on all 12 bits in `sample/rtl/bridge_ctrl_blk.sv:96-104, 128-137` |
| Detected by | Scoreboard `CHK-RDATA` (register model reads the aligned word); test TS-09 `br_unaligned_test` |

## Reproduction

```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh br_unaligned_test 1 baseline
```

## Expected vs actual (seed 1)

| Access | Expected | Actual |
|---|---|---|
| read 0x001 | ID = 0xA2B3_0001 | 0x0000_0000 |
| read 0x005 | CTRL = 0x0000_0001 | 0x0000_0000 |
| write 0x009 = 0x0123 (WSTRB 0011), then read 0x008 | 0x0000_0123 | 0x0000_1000 (write dropped) |

```
UVM_ERROR ... [CHK-RDATA] EV_R @38 ... data=00000000 ...: expected RDATA=a2b30001 ... for K_CSR_RD addr=00000001
UVM_ERROR ... [CHK-RDATA] EV_R @42 ... data=00000000 ...: expected RDATA=00000001 ... for K_CSR_RD addr=00000005
UVM_ERROR ... [CHK-RDATA] EV_R @50 ... data=00001000 ...: expected RDATA=00000123 ... for K_CSR_RD addr=00000008
```

## Suggested fix

Decode the control block with the aligned offset: `csr_addr = {aw_addr[11:LSB], {LSB{1'b0}}}` (and `ar_addr`). See `dut_bugs/fixed_rtl/` (`[FIX BUG-005]`).
