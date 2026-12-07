# NIC bug hunt (working notes, not part of the entry)

Platform: 7 known bugs. Reported: BUG-001..006. Status 2026-12-07: one still unidentified.

## Cleared by line-by-line comparison with upstream verilog-axi (2026-12-07)
- axi_nic_fabric_top.sv: subordinate/manager wiring, 7->14/18-bit ID zero-extension, low-7-bit response slice, crossbar and adapter parameters (match MAS §4, §9, §11 and RM).
- axi_crossbar.v: parameter and port pass-through to wr/rd halves.
- axi_crossbar_addr.v: decode, thread tracking, trans_count (BUG-003 is the only difference).
- axi_crossbar_wr.v: AW arbitration, W select, B routing, DECERR B (BUG-004, BUG-006 differences only).
- axi_crossbar_rd.v: AR arbitration, R routing, DECERR R responder (BUG-005 only), completion on RLAST.
- axi_register_wr/rd.v: every slice type actually instantiated (S: AW/W/AR bypass, B simple, R skid; M: AW/AR simple, W skid, B/R bypass).
- axi_adapter.v (port pass-through), axi_adapter_wr.v and axi_adapter_rd.v (EXPAND paths, FORWARD_ID, output skid buffers, reset; BUG-001/002 only).
- arbiter.v, priority_encoder.v.

## What the v1 scorecard says (entry c111ba20, read 2026-12-07)
- Known-bug matcher: found 4 / 7. Matched our BUG-001..004 (BUG-005, BUG-006 were written after v1, so v2 should show 6 / 7 if both match).
- The rater's accepted fixes are small edits relative to upstream verilog-axi:
  axi_adapter_wr.v FIXED address hold (l.423/455), axi_adapter_rd.v FIXED address hold (l.375/401/428),
  axi_crossbar_addr.v trans_count no-underflow (l.404-407), axi_crossbar_wr.v DECERR B after WLAST.
- Fresh diff against upstream verilog-axi master (516bd5d, cloned 2026-12-07 and deleted after use):
  the shipped RTL is upstream VERBATIM except a comment and a guarded part-select in the unused
  downsize path of axi_adapter_rd/wr. So the earlier "cleared by comparison" list above was wrong
  about where BUG-001..006 come from: all known bugs are latent upstream defects judged against the
  MAS / AXI spec, not inserted edits. The 7th is another upstream behaviour that violates the MAS.
- Upstream issue tracker, read: #95 = our BUG-004; #70 (author: cycle-by-cycle R interleaving not
  supported) = our BUG-005; #79 (M_*_REG_TYPE not passed to wr/rd) is real but harmless here (same
  default values); #84 needs M_CONNECT_READ=0 (not configured here); #96 is the AXI-Lite crossbar.
- Also cleared 2026-12-07: top-level parameters, address map, ID extension, all sidebands both
  directions, crossbar thread/accept/issue defaults (MAS §8.3), round-robin arbiter configuration
  (MAS §11), and every control register left out of reset (only w_drop_reg matters = BUG-006;
  first_transfer_reg is downsize-only).

## Not yet tried
- Dynamic corner cases the static diff cannot show: same ID to two managers back to back (thread
  stall), S_ACCEPT=16 limit with DECERR mix, adapter AW accepted while previous B pending.
