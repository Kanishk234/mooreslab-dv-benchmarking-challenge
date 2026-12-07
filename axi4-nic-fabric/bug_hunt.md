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

## Not yet tried
- Dynamic corner cases the static diff cannot show: same ID to two managers back to back (thread
  stall), S_ACCEPT=16 limit with DECERR mix, adapter AW accepted while previous B pending.
