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
- So the 7th is most likely another inserted edit. Top-level parameters, address map, ID extension and
  every sideband (LOCK/CACHE/PROT/QOS, both directions) were re-checked against MAS §4-§11 and the RM
  on 2026-12-07: all match. Next: a fresh file-by-file diff against an upstream checkout
  (no local copy exists; the earlier comparison cannot be reproduced).

## Not yet tried
- Dynamic corner cases the static diff cannot show: same ID to two managers back to back (thread
  stall), S_ACCEPT=16 limit with DECERR mix, adapter AW accepted while previous B pending.
