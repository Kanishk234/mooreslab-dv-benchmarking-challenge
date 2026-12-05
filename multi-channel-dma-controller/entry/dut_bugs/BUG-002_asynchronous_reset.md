# BUG-002: Reset is asynchronous; the spec requires a synchronous reset

**Status:** confirmed in simulation. It is isolated by mutant M02 (BUG-002 restored on top of the other fixes) and fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-002]`).
**Severity:** medium. A reset pulse shorter than a clock period, or one between clock edges, resets the design immediately and abandons AXI handshakes in the middle of a transfer. That breaks AXI4 rules and differs from the integration contract in the MAS.

## Specification
- MAS §5.3: *"Core clock and active-low **synchronous** reset."*
- MAS §10: *"Single clock domain and active-low synchronous reset."*
- MAS §4.3 and §9.4: single synchronous clock/reset domain.

With a synchronous reset, `rstn` affects state only at a rising clock edge. A low pulse that does not cover a rising edge has no effect.

## RTL location
Every sequential block is sensitive to the falling edge of reset:

| File | Line | Code |
|---|---|---|
| `dma_apb_regs.sv` | 54, 112 | `always_ff @(posedge apb.Pclk or negedge apb.Presetn)` |
| `dma_axi_mm_engine.sv` | 229, 299, 377 | `always_ff @(posedge clk or negedge rstn)` |
| `dma_channel.sv` | 46 | same |
| `dma_desc_queue.sv` | 24 | same |
| `dma_fifo.sv` | 19 | same |
| `dma_rr_arbiter.sv` | 35 | same |

## Reproduction
```bash
bash scripts/mutate.sh                     # or: MUTANTS="M02" bash scripts/mutate.sh
# shipped RTL (BUG-001 is hit first there, so the mutant is the clean demonstration):
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh dma_glitch_test 1 baseline
```
TS-11 (`dma_glitch_test`) starts transfers on all 8 channels. After a random delay it drives `rstn` low for 2 ns between two rising clock edges (10 ns clock), then checks:
- that the transfers continue and complete;
- that the registers keep their values;
- that AXI handshakes stay legal.

## Expected vs actual
| | Expected (synchronous reset) | RTL with asynchronous reset (mutant M02) |
|---|---|---|
| Effect of a 2 ns pulse between clock edges | none | engine, FIFO, queue, channels and registers reset at once |
| W channel during the pulse | WVALID held until WREADY | **WVALID drops with WREADY low**, so the burst is abandoned |
| Programmed transfers | complete with DONE | lost; channels and registers read back as 0 |

First failing check on mutant M02: `dma_glitch_test`, assertion `A_W_HOLD` (sva/dma_sva.sv): *"W channel changed before WREADY"*. The scoreboard then reports the lost transfers (CHK-REG read-back, CHK-DRAIN).
On the shipped RTL, `dma_glitch_test` also fails, but its first error is BUG-001's CHK-AW-ADDR, which occurs before the glitch.

## Fix used for the reference model (`fixed_rtl`)
Remove `or negedge rstn` / `or negedge apb.Presetn` from every `always_ff`, so each `if (!rstn)` branch becomes a synchronous reset.
`dma_glitch_test` and `dma_reset_test` pass on `fixed_rtl`. In TS-10 the reset is held over several rising edges, and everything is cleared as expected.
`A_RST_VALID` and `A_RST_IRQ` check that outputs are idle from the first edge after reset is sampled.
