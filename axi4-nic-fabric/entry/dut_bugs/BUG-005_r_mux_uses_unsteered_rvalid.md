# BUG-005: A subordinate port takes interleaved R beats that belong to another port

**Status:** confirmed in simulation; fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-005]`).
**Severity:** high. Read data and responses are delivered to the wrong initiator with the wrong ID; the real owner never gets them and its read hangs.
**Ports affected:** all six (read crossbar, every subordinate-side R mux).

## Specification
- MAS §1: the fabric *"must neither drop, corrupt, nor re-order transactions beyond what AXI4 permits."*
- MAS §7 note: flows 3–5 target M1 and *"the fabric arbitrates them and interleaves their responses by ID."* MAS §10: responses return to the port named in ID[6:4].
- AXI A5.3 (IHI0022): a target may interleave read data of transactions with different IDs.

## RTL location
`axi_crossbar_rd.v`, per-subordinate R mux (`s_ifaces[m]`):
```verilog
wire m_axi_rvalid_mux = ({decerr_m_axi_rvalid_reg, int_m_axi_rvalid} >> r_grant_encoded) & r_grant_valid;
```
The per-port R arbiter grants manager *n* to port *m* until RLAST, but the mux then qualifies with the manager's **raw** `int_m_axi_rvalid[n]`, not with `int_axi_rvalid[n*S_COUNT+m]`, the valid steered to port *m* by `r_select` (the ID's port field). When the target interleaves a beat for another port while port *m* holds the grant, port *m* raises RVALID with that beat's data and ID[3:0]. Ready is steered by `r_select` to the real owner, so the beat is also counted there.

## Reproduction
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh nic_ilv_test 1 baseline +SB_TRACE   # TS-05b (INCR only, no DECERR: BUG-001..004 not involved)
bash scripts/run.sh nic_random_test 1 baseline          # TS-09 seed 1 enables m_r_ilv
```
Trace (`nic_ilv_test` seed 1, BUG-001..004 fixed):
```
M0 EV_AR @13 id=00 addr=0000701000 len=13      (S0 id 0)
M0 EV_AR @16 id=10 addr=0100703000 len=15      (S1 id 0)
M0 R @16 id=00 last=0   ->  S0 R @17 id=0      (correct)
M0 R @18 id=10 last=0   ->  S0 R @18 id=0      (belongs to S1)
M0 R @19 id=10 last=0   ->  S0 R @19 id=0
UVM_ERROR [CHK-RDATA] S0 RD id=0 addr=0000701000 len=13 ... beat 1 byte 0000701040 = 1b, expected 7a
```

## Expected vs actual
| | Expected | Actual |
|---|---|---|
| Interleaved beat for S1 while S0 holds M0's R grant | delivered to S1 only | also presented to S0 with S0's ID; S0's burst gets foreign data and beat count |

## Checks that catch it
CHK-RDATA, CHK-RLAST / A_RLAST_FRAME, CHK-ORDER, CHK-DRAIN (TS-05b, TS-09 with `m_r_ilv`).

## Related 4-state observation (TS-12 containment, not counted as a separate bug)
`bash scripts/run_x4.sh` (shipped RTL) runs `contain_p0`, `contain_p1` and `contain_p5`: the direct 512-bit port issues a read with AxSIZE = 7 (128 bytes per beat, forbidden by MAS §8.2), and that port's own RVALID goes X (`X4-XERR ... RVALID has X/Z`). The fixed RTL passes all three; the fixed RTL with only `axi_crossbar_rd.v` reverted to the shipped file fails them again, and reverting `axi_crossbar_wr.v` or `axi_crossbar_addr.v` instead does not. The defect therefore sits in the R path this report and BUG-010 change. Because the stimulus is outside the MAS (the response to a forbidden request is undefined), it is recorded here as supporting evidence, and `run_x4.sh` expects FAIL for those three runs on the shipped RTL only.

## Fix used for the reference model
```verilog
wire [M_COUNT-1:0] r_valid_steered;     // r_valid_steered[n] = int_axi_rvalid[n*S_COUNT+m]
wire m_axi_rvalid_mux = ({decerr_m_axi_rvalid_reg, r_valid_steered} >> r_grant_encoded) & r_grant_valid;
```
Because the steered valid now gates the R mux, its steering is also written so that an idle
manager's RID cannot reach it (`m_ifaces`, `axi_crossbar_rd.v`):
```verilog
assign int_axi_rvalid[n*S_COUNT +: S_COUNT] = int_m_axi_rvalid[n] ? ({{(S_COUNT-1){1'b0}}, 1'b1} << r_select) : {S_COUNT{1'b0}};
```
The original `int_m_axi_rvalid[n] << r_select` is the same function in silicon, but on a 4-state
simulator `0 << X` is X, so a target that leaves RID undefined while RVALID is low (legal, AXI A3.2.1)
made the subordinate RVALID X; TS-11 (`scripts/run_x4.sh`) found this in the first version of the fix.

Note: the B path has the same structure, but a B is a single beat held stable until BREADY, so it cannot be overtaken; no failure was observed there.
