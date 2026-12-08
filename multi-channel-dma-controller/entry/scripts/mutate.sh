#!/usr/bin/env bash
# Mutation testing: shows the checks catch faults. Each mutant is one edit applied to a
# copy of dut_bugs/fixed_rtl (the shipped RTL and fixed_rtl are never modified). A
# mutant is "killed" when a test in TESTS fails on it through a functional check (CHK-*,
# SEQ-* or an SVA assertion); a failure on the per-test coverage gate alone does not count.
#
#   scripts/mutate.sh            # all mutants
#   MUTANTS="M06 M08" scripts/mutate.sh
#
# M01-M04, M06, M18, M24-M30 undo one bug fix each, so they also show that every reported RTL bug is caught
# on its own, with the others fixed. A file field of "*" applies the edit to every .sv file.
# The table is split on "|", so a literal | inside a pattern is written \x7c.
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${BUILD_ROOT:-$ENTRY/build}/mutants"
TESTS="${TESTS:-dma_smoke_test dma_len_test dma_reg_test dma_err_test dma_zero_test dma_sync_test dma_irq_test dma_4k_test dma_glitch_test dma_multi_test dma_fifo_test dma_busy_test dma_errpos_test dma_arb_test dma_reset_test dma_outs_test dma_status_test dma_dqfull_test}"

# id | file | perl substitution (applied with -0pi) | description
read -r -d '' TABLE <<'TBL'
M01|dma_axi_mm_engine.sv|s/              cur_dst              <= cur_dst \+ \(\(32'\(wr_awlen_reg\) \+ 1\) \* BYTES\);   \/\/ \[FIX BUG-001\]\n//; s/            \/\/ \[FIX BUG-001\] cur_dst now advances at AW issue/            cur_dst   <= cur_dst + ((wrq_len[wrq_rptr] + 1) * BYTES);/|BUG-001 back: write address advances only on B
M02|*|s/always_ff \@\(posedge clk\) begin   \/\/ \[FIX BUG-002\] synchronous reset/always_ff \@(posedge clk or negedge rstn) begin/g; s/always_ff \@\(posedge apb\.Pclk\) begin   \/\/ \[FIX BUG-002\] synchronous reset/always_ff \@(posedge apb.Pclk or negedge apb.Presetn) begin/g|BUG-002 back: asynchronous reset
M03|dma.sv|s/dq_push  = \(ch_eff_len\[i\] != 0\);/dq_push  = 1'b1;/|BUG-003 back: zero-length descriptor also queued
M04|dma_axi_mm_engine.sv|s/axi\.WSTRB   = \(wr_bytes_rem >= BYTES\) \? \{BYTES\{1'b1\}\} : BYTES'\(\(1 << wr_bytes_rem\) - 1\);/axi.WSTRB   = {BYTES{1'b1}};/|BUG-004 back: full strobes on the last partial word
M05|dma_apb_regs.sv|s/if \(status_read && \(status_read_ch == i\[3:0\]\)\) begin/if (1'b0) begin/|DONE/ERROR not cleared by a status read
M06|dma_apb_regs.sv|s/r_len_bytes\[ch\] <= apb\.Pwdata;   \/\/ \[FIX BUG-013\]/r_len_bytes[ch] <= (apb.Pwdata > MAX_BLOCK_BYTES) ? MAX_BLOCK_BYTES : apb.Pwdata;   \/\/ [FIX BUG-013]/|BUG-013 back: LENGTH_BYTES clamped to 1 MiB when written (read-back differs from the written value)
M07|dma_axi_mm_engine.sv|s/wire \[7:0\] _rd_max_capped = [^;]*;/wire [7:0] _rd_max_capped = BURST_MAX[7:0];/|read bursts may cross 4 KB
M08|dma_axi_mm_engine.sv|s/axi\.WLAST  = wr_data_phase && \(wr_beats_left == 8'd1\)/axi.WLAST  = wr_data_phase \&\& (wr_beats_left == 8'd2)/|WLAST one beat early
M09|dma_axi_mm_engine.sv|s/fifo_wdata   <= axi\.RDATA;/fifo_wdata   <= axi.RDATA ^ 32'h100;/|data bit corrupted in the FIFO path
M10|dma_channel.sv|s/assign irq        = irq_en & \(done \x7c error\);/assign irq        = (done \x7c error);/|ch_irq ignores IRQ_ENABLE
M11|dma.sv|s/assign dma_irq = \x7c\(\(w_irq_pending \x7c w_irq_status_ro\) & w_irq_enable_mask\);/assign dma_irq = \x7c(w_irq_pending \x7c w_irq_status_ro);/|dma_irq ignores IRQ_ENABLE_MASK
M12|dma_axi_mm_engine.sv|s/AXI_RESP_SLVERR: map_rresp_to_err_code = ERR_CODE_R_SLVERR;/AXI_RESP_SLVERR: map_rresp_to_err_code = 8'h00;/|ERR_CODE 0 after a read SLVERR
M13|dma_axi_mm_engine.sv|s/ *\(wr_out_bursts == 0\) &&\n *\(wrq_count == 0\) &&\n//|completion without waiting for outstanding B
M14|dma_channel.sv|s/assign ext_event  = sync_en & ext_sync & ~ext_sync_q;/assign ext_event  = ext_sync \& ~ext_sync_q;/|external start ignores SYNC_ENABLE
M15|dma_channel.sv|s/if \(enable && sync_event\) begin/if (sync_event) begin/|start accepted with ENABLE = 0
M16|dma_axi_mm_engine.sv|s/assign axi_id = cur_ch\[AXI_ID_W-1:0\];/assign axi_id = '0;/|AXI ID not the channel index
M17|dma_axi_mm_engine.sv|s/assign read_fault_now  = axi\.RVALID && axi\.RREADY && \(axi\.RRESP != AXI_RESP_OKAY\);/assign read_fault_now  = 1'b0;/|read error responses ignored
M18|dma_axi_mm_engine.sv|s/axi\.RREADY  = \(\(32'\(fifo_count\) \+ 32'\(fifo_wr\)\) < FIFO_D\);/axi.RREADY  = ~fifo_full;/; s/ - 32'\(fifo_wr\) - rd_out_beats;/ - rd_out_beats;/|BUG-005 back: FIFO write register not counted (overflow)
M19|dma_rr_arbiter.sv|s/else if \(accept\) rr_ptr <=/else if (1'b0) rr_ptr <=/|arbiter pointer never rotates (fixed priority)
M20|dma_apb_regs.sv|s/r_error_sticky\[idx\], r_done_sticky\[idx\], ch_busy\[idx\]/r_error_sticky[idx], r_done_sticky[idx] \x7c r_error_sticky[idx], ch_busy[idx]/|CHANNEL_STATUS shows DONE together with ERROR on an error
M21|dma_channel.sv|s/if \(enable && sync_event\) begin/if (enable \&\& sync_event \&\& !busy) begin/|start request while busy dropped
M22|dma_channel.sv|s/error <= 1'b0; last_err_code <= 8'd0; sync_latched <= 1'b0;/error <= 1'b0; last_err_code <= 8'h05; sync_latched <= 1'b0;/|ERR_CODE reset value not 0
M24|dma_axi_mm_engine.sv|s/ \&\& \(rd_out_bursts < OUTS_MAX\)\) begin/) begin/|BUG-006 back: read transactions limited by beats only
M23|dma_axi_mm_engine.sv|s/assign write_fault_now = axi\.BVALID && axi\.BREADY && \(axi\.BRESP != AXI_RESP_OKAY\);/assign write_fault_now = axi.BVALID \&\& axi.BREADY \&\& (axi.BRESP != AXI_RESP_OKAY) \&\& (wr_out_bursts <= 1);/|write error dropped while other write bursts are outstanding
M25|dma_rr_arbiter.sv|s/else if \(accept\) rr_ptr <= \(grant_idx == N-1\) \? '0 : grant_idx \+ 1'b1;/else if (accept) rr_ptr <= (rr_ptr == N-1) ? '0 : rr_ptr + 1'b1;/|BUG-007 back: arbiter pointer advances by one, not past the winner
M26|dma_channel.sv|s/      busy       <= \(n_inflight_nx != 0\);\n//|BUG-008 back: BUSY cleared by the first completion while a re-triggered descriptor is still in flight
M27|dma_channel.sv|s/assign ext_event  = sync_en & ext_sync & ~ext_sync_q;/assign ext_event  = sync_en \& ext_sync;/|BUG-009 back: external start is level-sensitive (a held input relaunches the transfer)
M28|dma.sv|s/assign dma_irq = \x7c\(\(w_irq_pending \x7c w_irq_status_ro\) & w_irq_enable_mask\);/assign dma_irq = \x7c(w_irq_status_ro \& w_irq_enable_mask);/|BUG-010 back: dma_irq is a one-cycle pulse, not held from the sticky IRQ_STATUS
M29|dma_channel.sv|s/\/\/ \[FIX BUG-011\] ERR_CODE keeps the last failure cause across new starts \(was cleared here\)/last_err_code  <= 8'd0;/|BUG-011 back: ERR_CODE cleared when a new start is accepted
M30|dma_channel.sv|s/if \(ext_event\) sync_latched <= 1'b1;/sync_latched <= 1'b1;/|BUG-012 back: SYNC_LATCH set by software starts too
TBL

mkdir -p "$WORK"
killed=0; total=0; rows=()
while IFS='|' read -r id file sub desc; do
  [[ -z "$id" ]] && continue
  [[ -n "${MUTANTS:-}" && " $MUTANTS " != *" $id "* ]] && continue
  total=$((total+1))
  MD="${WORK:?}/${id:?}"
  D="$MD/rtl"; rm -rf "$MD"; mkdir -p "$D"
  cp "$ENTRY"/dut_bugs/fixed_rtl/* "$D/"
  if [[ "$file" == "*" ]]; then perl -0pi -e "$sub" "$D"/*.sv; else perl -0pi -e "$sub" "$D/$file"; fi
  if diff -rq "$ENTRY/dut_bugs/fixed_rtl" "$D" > /dev/null; then
    rows+=("| $id | $desc | NOT APPLIED (substitution matched nothing) | |"); continue
  fi
  if ! BUILD_ROOT="$MD" bash "$ENTRY/scripts/build.sh" "$D" sim > "$MD/build.out" 2>&1; then
    rows+=("| $id | $desc | build failed | |"); continue
  fi
  first=""
  for t in $TESTS; do
    if ! BUILD_ROOT="$MD" bash "$ENTRY/scripts/run.sh" "$t" 1 sim > "$MD/$t.out" 2>&1; then
      # Only a functional check counts as a kill: a scoreboard/sequence CHK-*/SEQ-* error or an
      # SVA failure. A test that fails only on its coverage gate (COV-REQ, reported through the
      # final_phase $fatal) did not detect the fault, so the next test is tried.
      chk=$(grep -a -oE 'Assertion failed in [^:]*|\[(CHK|SEQ)-[A-Z0-9-]+\]' "$MD/sim/logs/${t}_s1.log" |
            grep -v 'final_phase' | head -1 | sed 's/.*\.//')
      if [[ -n "$chk" ]]; then first="$t ($chk)"; break; fi
      echo "  $id: $t failed on its coverage gate only (not counted as a kill)"
    fi
  done
  if [[ -n "$first" ]]; then killed=$((killed+1)); rows+=("| $id | $desc | **killed** | $first |")
  else rows+=("| $id | $desc | survived | |"); fi
  echo "${rows[-1]}"
  rm -rf "$MD/sim/obj"     # keep disk use down; logs stay
done <<< "$TABLE"

echo
echo "| Mutant | Fault | Result | First failing test (check) |"
echo "|---|---|---|---|"
printf '%s\n' "${rows[@]}"
echo
echo "MUTATION SCORE: $killed / $total killed"
[[ $killed -eq $total ]]
