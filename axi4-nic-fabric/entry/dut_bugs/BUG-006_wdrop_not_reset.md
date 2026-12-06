# BUG-006: Reset during a decode-error write leaves the port dropping the next write's data

**Status:** confirmed in simulation; fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-006]`).
**Severity:** high. After a reset, the first mapped write on that port loses its W data; the write never completes and the port hangs until the next reset.
**Ports affected:** all six (write crossbar, per-subordinate W path).

## Specification
- MAS §5.4: `rst` is synchronous; reset returns the fabric to idle.
- MAS §12.3: *"Reset asserted mid-transaction -- confirm clean recovery with no orphaned responses."*

## RTL location
`axi_crossbar_wr.v`, `s_ifaces[m]`:
```verilog
if (rst) begin
    w_select_valid_reg <= 1'b0;
end else begin
    w_select_valid_reg <= w_select_valid_next;
end
w_select_reg <= w_select_next;
w_drop_reg   <= w_drop_next;          // not reset
...
assign int_s_axi_wready[m] = int_axi_wready[w_select_reg*S_COUNT+m] || w_drop_reg;
```
`w_drop_reg` is set while the W beats of a DECERR write are being discarded and is cleared only by that burst's WLAST. A reset in the middle of such a burst leaves it at 1, so after reset the port accepts (WREADY = 1) and discards W beats of the next write up to its WLAST.

## Reproduction
```bash
bash scripts/run.sh nic_reset_test 1 <tag> +SB_TRACE    # TS-08; DECERR writes in flight at reset
```
Trace (seed 1, BUG-001..005 fixed):
```
S2 EV_AW @1021 id=4 addr=d6e6821000 len=6 (unmapped: W beats dropped)
S2 W @1022..1025 (mid burst)
reset @1026-1027
S2 EV_AW @1031 id=d addr=020003d510 len=0 -> M0 EV_AW @1040 id=2d
S2 W @1032 last=1                        <- accepted and discarded; M0 never sees a W beat
UVM_ERROR [A_B_LIVE] S2: a write response has been due for 30000 cycles
UVM_ERROR [SEQ-TIMEOUT] ... S2 WR id=d addr=020003d510 ... forwarded=1 target_responded=0
```

## Expected vs actual
| | Expected | Actual |
|---|---|---|
| First mapped write after a reset that interrupted a DECERR write | W data forwarded, B returned | W data discarded, no B, port hangs |

## Checks that catch it
A_B_LIVE, SEQ-TIMEOUT / CHK-DRAIN (TS-08, TS-09 with reset injection).

## Fix used for the reference model
Reset `w_drop_reg` with `w_select_valid_reg`.
