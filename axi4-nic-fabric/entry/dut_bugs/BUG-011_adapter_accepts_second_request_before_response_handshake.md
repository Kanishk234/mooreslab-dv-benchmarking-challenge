# BUG-011: Width-adapted ports accept a second write (read) before the first one's response handshake

**Status:** confirmed in simulation on the shipped RTL; fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-011]`); isolated by mutants M19 (write) and M20 (read), each restoring only this defect on top of every other fix.
**Severity:** medium. Data stays intact, but the documented one-outstanding contract of ports 2/3/4 does not hold. An initiator that depends on it gets a second transaction accepted while the first is still open at its port: for example, a bridge with a single response slot, or a master that pairs each response with "the" outstanding request. The port then has two writes (or two reads) in flight.
**Ports affected:** 2 (`AXI_SLAVE_IFS_NIC_FEACE_AXIM`, 128 b), 3 (`..._BEACE_NIC_M_IF_WR`, 256 b) and 4 (`..._BEACE_NIC_M_IF_RD`, 256 b), the ports behind `axi_adapter`.
**Provenance:** inherited unchanged from upstream verilog-axi (`axi_adapter_wr.v` / `axi_adapter_rd.v`, commit 516bd5d); the MAS states a stricter contract for this fabric.

## Specification
- MAS §8.3: *"The width-adapted ports (2, 3, 4) are limited to one outstanding write and one outstanding read at a time by the adapter FSM (AW held until BRESP, AR held until RLAST)."*
- MAS §12.2 (coverage list): *"max outstanding per port (... ports 2/3/4 → 1 write + 1 read)"*.
- AXI A3.3 / A3.4: a write is outstanding until its B handshake (BVALID && BREADY), and a read until the handshake of its last beat (RVALID && RREADY && RLAST).

Taken together, a port limited to one outstanding write must not accept AW number *n + 1* before the B handshake of write *n*. Likewise, it must not accept AR number *n + 1* before the RLAST handshake of read *n*.

## RTL location
`axi_adapter_wr.v`, EXPAND branch, `STATE_RESP` (line 633 of the shipped file):
```verilog
if (m_axi_bready && m_axi_bvalid) begin
    ...
    s_axi_bvalid_next  = 1'b1;              // BRESP presented to the port ...
    s_axi_awready_next = !m_axi_awvalid;    // ... and AWREADY re-opened in the same cycle
    state_next = STATE_IDLE;
```
`STATE_IDLE` then keeps `s_axi_awready_next = !m_axi_awvalid` whether or not BVALID is still waiting for BREADY. So while the initiator holds BREADY low, it can complete a second AW handshake.

`axi_adapter_rd.v`, EXPAND branch: `STATE_DATA` (line 378, on `m_axi_rlast`), `STATE_DATA_READ` (line 404) and `STATE_DATA_SPLIT` (line 430):
```verilog
if (burst_reg == 0) begin               // last narrow beat handed to the R output buffer
    s_axi_arready_next = !m_axi_arvalid;   // ARREADY re-opened before RLAST is accepted at the port
    s_axi_rlast_int = 1'b1;
    state_next = STATE_IDLE;
```
The last beat goes into the adapter's R output register / skid buffer. While RREADY is low it waits there, but ARREADY is already open, so a second AR is accepted before the first read's RLAST handshake.

## Reproduction
Shipped RTL, directed test TS-05c (`nic_out_test`). Each of ports 2/3/4 issues six back-to-back writes, then six back-to-back reads, with BREADY / RREADY asserted on only 10 % of cycles:
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh nic_out_test 1 baseline   # also nic_smoke_test; nic_ilv_test for the read side
```
Isolated on the reference model, with every other fix applied:
```bash
bash scripts/mutate.sh M19 M20
```
Observed (shipped RTL, seed 1):
```
nic_out_test  @11795000  [A_ONE_WR_OUT] [S2] AW accepted with 1 writes outstanding (BVALID=1)
nic_out_test  @12005000  [A_ONE_WR_OUT] [S2] AW accepted with 1 writes outstanding (BVALID=1)
nic_ilv_test  @305000    [A_ONE_RD_OUT] [S2] AR accepted with 1 reads outstanding (RVALID=1)
```
"BVALID=1" shows the previous BRESP was being presented, not yet accepted (BREADY low), when the
second AW handshake completed; "RVALID=1" likewise for the previous read's buffered last beat.
`A_ONE_WR_OUT` also fires on the shipped RTL in `nic_smoke_test`, `nic_width_test` and
`nic_stress_test` (seed 1). On `dut_bugs/fixed_rtl` all of these pass, and the window covers
show the limit being applied (`nic_out_test`: C_ONE_WR_BPEND 202 hits, C_ONE_RD_RPEND 243 hits).
```
```

## Expected vs actual
| | Expected (MAS §8.3) | Actual (shipped RTL) |
|---|---|---|
| AW presented while the previous write's BVALID waits for BREADY | AWREADY low until the cycle after the B handshake | AWREADY high; second AW accepted, 2 writes outstanding |
| AR presented while the previous read's last beat (RLAST) waits for RREADY | ARREADY low until the cycle after the RLAST handshake | ARREADY high; second AR accepted, 2 reads outstanding |

## Checks that catch it
- `A_ONE_WR_OUT` (`aw_hs |-> n_aw == n_b`) and `A_ONE_RD_OUT` (`ar_hs |-> n_ar == n_rl`) in `sva/nic_port_sva.sv`, bound to ports 2/3/4.
- The illegal COV-OUT bin `cp_depth_adapted.over_limit`, sampled at acceptance with the port's open same-direction count.
- The covers `C_ONE_WR_BPEND` and `C_ONE_RD_RPEND` show the exact window: a second request presented while the previous response waits for READY. On the fixed RTL the request is then held off.

An earlier revision of this entry read MAS §8.3 loosely: AMB-14 allowed the AW while BVALID was high, and allowed a buffered read tail. Under the literal reading the shipped behaviour breaks the stated contract, so the check now follows the MAS text, and AMB-14 records the decision.

## Fix used for the reference model
- **Write adapter:** at the end of the next-state logic, add `if (s_axi_bvalid_next) s_axi_awready_next = 1'b0;`. AWREADY then re-opens the cycle after the B handshake.
- **Read adapter:** add a flag `rlast_pend` that is set when the FSM pushes the last beat into the R output buffer, and cleared at the port's RLAST handshake. ARREADY is held low while the flag is set.

Each fix adds one cycle between a response handshake and the next request's acceptance on ports 2/3/4. The other ports are unchanged.
