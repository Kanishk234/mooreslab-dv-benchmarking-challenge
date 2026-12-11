# BUG-004: The decode-error write response is issued before the AW handshake and before the last W beat

**Status:** confirmed in simulation; fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-004]`).
**Severity:** high. This is an AXI4 protocol violation at the subordinate port. An initiator receives a B for a write it has not yet issued from its own point of view (AWREADY not seen, data not sent). An initiator that matches B to its accepted writes either drops the response or completes the wrong transaction.
**Ports affected:** all six. The subordinate AW channel has no register slice (`S_AW_REG_TYPE = 0`), so the internal ordering shows up directly at the port.
**Provenance:** inherited unchanged from upstream verilog-axi (`axi_crossbar_wr.v` is identical to upstream commit 516bd5d). Reported upstream as alexforencich/verilog-axi issue #95 (DECERR BVALID before WLAST on a multi-beat burst), acknowledged by the maintainer and still open.

## Specification
- AMBA AXI4 A3.3.1 (dependencies between channel handshake signals): *the slave must wait for AWVALID, AWREADY, WVALID and WREADY to be asserted before asserting BVALID*. BVALID must follow the WLAST handshake and the AW handshake of its write.
- MAS §6: an unmapped access is *completed* by the decode-error responder with DECERR on BRESP.
- MAS §8.1: every port follows the AXI4 channel handshakes.

## RTL location
In `axi_crossbar_addr.v`, `STATE_IDLE` → decode error, the response command `m_rc_valid` is raised in the same cycle as the write command. `s_axi_aready` (the port's AWREADY) is only raised in `STATE_DECODE`, once both commands have been taken.

In `axi_crossbar_wr.v`, the decode-error responder takes the response command as soon as it is free, and raises BVALID on the next cycle:
```verilog
assign m_rc_ready = !decerr_m_axi_bvalid_reg;            // no dependency on AW or W progress
...
end else if (m_rc_valid && m_rc_ready) begin
    decerr_m_axi_bid_next = int_s_axi_awid[m*S_ID_WIDTH +: S_ID_WIDTH];
    decerr_m_axi_bvalid_next = 1'b1;                     // BVALID before AWREADY and before WLAST
end
```
The W beats of the failed write are dropped (`w_drop_reg`) independently and may still be arriving.

Separately, the write command (`m_wc_ready = !w_select_valid_reg`) waits for the previous write's W burst. When a DECERR write follows a write whose data is still streaming, the port therefore sees:
1. BVALID for the DECERR write;
2. the data of the earlier write;
3. only then AWREADY for the DECERR write.

## Reproduction
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh nic_route_test 1 baseline     # fires A_B_AFTER_WLAST[S0] at 1675 ns
bash scripts/run.sh nic_random_test 1 baseline    # A_B_AFTER_WLAST on every seed 1-5
bash scripts/run.sh nic_err_test 1 baseline +SB_TRACE   # with BUG-003 fixed only, shows the B-before-AW case below
```
`nic_route_test` seed 1 (shipped RTL):
```
%Error: nic_port_sva.sv:36: Assertion failed in tb_top.g_s[0].u_sva.g_sub.A_B_AFTER_WLAST: A_B_AFTER_WLAST[S0]: BVALID before the last W beat of its burst was accepted (AXI A3.3.1)
```
`nic_err_test` seed 1 with only the BUG-001..003 fixes applied, port S5 (512-bit, no up-sizer):
```
S5 EV_AW @200014 id=a addr=050009d700 len=7 (mapped, M0; W beats streaming @200014..200021)
S5 B     @200019 id=0 resp=3                  <- DECERR response
S5 EV_AW @200023 id=0 addr=f5427d0000 len=1   <- the AW it answers is accepted 4 cycles later
UVM_ERROR [CHK-B] S5 B @200019 id=0 resp=3: no outstanding write with that ID
```
The assertions `A_B_AFTER_AW[S5]` and `A_B_AFTER_WLAST[S5]` (`sva/nic_port_sva.sv`) flag the same cycle.

## Expected vs actual
| | Expected (AXI A3.3.1) | Shipped RTL |
|---|---|---|
| BVALID of a DECERR write | after its AW handshake and its WLAST handshake | can precede both |
| Initiator view | one B per accepted write | a B for a write that has not been accepted; the real write then never gets a response |

## Checks that catch it
- `A_B_AFTER_AW`, `A_B_AFTER_WLAST`: per-port counters of accepted AWs and completed W bursts must exceed the B count while BVALID is high.
- `CHK-B` in the scoreboard: a B with no accepted write of that ID on the port.
- `CHK-DRAIN`: the write accepted afterwards is left without a response.

## Fix used for the reference model (`fixed_rtl`)
The responder takes the response command only after this write's command has been taken and its dropped W burst has finished. It then raises BVALID one cycle after the port's AW handshake:
```verilog
reg decerr_pend_reg;
assign m_rc_ready = !decerr_m_axi_bvalid_reg && !decerr_pend_reg && !m_wc_valid && !w_select_valid_reg;
...
decerr_pend_reg <= (decerr_pend_reg && !int_s_axi_awready[m]) || (m_rc_valid && m_rc_ready);
decerr_m_axi_bvalid_reg <= decerr_m_axi_bvalid_next || (decerr_pend_reg && int_s_axi_awready[m]);
```
The read-side decode-error responder (`axi_crossbar_rd.v`) is not affected. AXI allows R data only after the AR handshake, and that path's ordering was not observed to break the rule. `A_R_AFTER_AR` never fired in the 44 regression runs on both RTLs.
