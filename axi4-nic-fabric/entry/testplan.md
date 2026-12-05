# AXI4 NIC Fabric (`axi_nic_fabric_top`): Verification Test Plan

Sources of truth:
- **axi_nic_fabric MAS Rev 1.0** (`spec/axi_nic_fabric_MAS.pdf`), referred to below as "MAS §n".
- The register/address-map note `spec/axi_nic_fabric_RM.md` and its IP-XACT form.
- AMBA AXI4 (`IHI0022G`) for protocol rules, referred to as "AXI A…".

Configuration (fixed at elaboration): 6 subordinate ports and 3 manager ports.
- Subordinate ports: 512/512/128/256/256/512-bit data, 4-bit IDs.
- Manager ports: 512-bit data, 14/18/18-bit IDs.
- Addressing: 40-bit addresses, three 256 GB windows; 0xC0_0000_0000 and above unmapped.

Trace direction: **REQ → stimulus (TS) → observation (monitor) → check (CHK / SVA) → coverage (COV)**. Paths are relative to `entry/`.

## 1. Requirements

| ID | Requirement | Source |
|---|---|---|
| REQ-RT-01 | A request is forwarded to the manager whose window contains its address: M0 0x00_0000_0000–0x3F_FFFF_FFFF, M1 0x40_…–0x7F_…, M2 0x80_…–0xBF_…. Every subordinate port reaches every manager. | MAS §6, §2 |
| REQ-RT-02 | A request to 0xC0_0000_0000–0xFF_FFFF_FFFF reaches no manager. The fabric answers it with DECERR (B for writes; R with DECERR on every beat and the right beat count for reads). | MAS §6, §8.4 |
| REQ-RT-03 | Nothing is dropped, duplicated or invented: every request is forwarded exactly once and answered exactly once. | MAS §1 |
| REQ-ATTR-01 | AxADDR, AxBURST, AxLOCK, AxCACHE, AxPROT and AxQOS are forwarded unchanged. AxLEN/AxSIZE are unchanged except for a modifiable full-width INCR burst on an up-sized port, which may be merged. | MAS §8, §9, App. A |
| REQ-ID-01 | Manager-side ID = {zeros, port index[2:0], subordinate ID[3:0]}, zero-extended to the port width (14/18 bits). | MAS §10, RM |
| REQ-ID-02 | B/R responses return to the subordinate port named in ID[6:4], carrying the original 4-bit ID. | MAS §10 |
| REQ-ORD-01 | Transactions with the same ID to the same manager complete in order. Different IDs or managers may complete out of order. | MAS §8.3 |
| REQ-DATA-01 | Write data reaches the target byte-exact (strobed bytes only). Read data returns byte-exact on the correct lanes. This includes the up-sized ports 2/3/4 (aligned and unaligned addresses, partial strobes, narrow sizes). | MAS §1, §9 |
| REQ-RESP-01 | Target responses (OKAY / SLVERR / EXOKAY) pass through unchanged. | MAS §8.4 |
| REQ-BURST-01 | INCR 1–256, WRAP 2/4/8/16 and FIXED 1–16 bursts with any legal AxSIZE are carried. WLAST/RLAST mark the last beat. Bursts presented to a manager are legal (INCR within 4 KB, legal WRAP/FIXED lengths). | MAS §8.2, AXI A3.4 |
| REQ-HS-01 | Every channel follows the VALID/READY rules. Fabric outputs hold their payload while VALID is high and READY is low. | MAS §8.1, AXI A3.2 |
| REQ-OUT-01 | Several outstanding transactions per port are supported. Ports 2/3/4 may limit themselves to one write and one read, applying back-pressure only. | MAS §8.3 |
| REQ-RST-01 | `rst` is synchronous and active-high. While asserted, all VALID outputs are low and no transaction is in flight. After release, traffic works with no orphan responses. | MAS §5.4, §12.3 |
| REQ-ARB-01 | With several sources contending for one manager, all are served (no starvation). | MAS §11, §12.2 |
| REQ-RT-04 | A request to an unmapped address does not disturb later traffic on the same port: mapped requests issued after a DECERR are still accepted, forwarded and answered. | MAS §6 ("an errant access never hangs") |
| REQ-HS-02 | A write response (BVALID) is raised only after the AW handshake and the WLAST handshake of its write, including the fabric's own DECERR responses. Read data (RVALID) is raised only after the AR handshake. | AXI A3.3.1, MAS §6, §8.1 |

### 1.1 Ambiguities and resolutions

| ID | Ambiguity | Resolution in this entry |
|---|---|---|
| AMB-01 | Exact form of a merged (up-sized) burst on ports 2/3/4. | For a modifiable INCR at full narrow width, only the address, burst type and sideband are compared at the manager; byte-exact data is checked end to end. |
| AMB-02 | Whether WRAP/FIXED may be issued modifiable on ports 2/3/4. | No. MAS §9 says they must be non-modifiable, so stimulus keeps AxCACHE[1] = 0 for them. |
| AMB-03 | Exclusive accesses (AxLOCK = 1). | AxLOCK is forwarded and checked. The target model has no exclusive monitor and answers OKAY, which must pass through. |
| AMB-04 | AXI ordering between transactions with the same ID to different managers. | The MAS allows them to complete out of order. The scoreboard matches each response to the oldest same-ID transaction whose target has responded. |
| AMB-05 | Reads overlapping writes in flight. | AXI gives no ordering. Bytes with a write in flight between read issue and data return are not compared (counted as skipped). |
| AMB-06 | "Primary direction" of ports 2–5 (MAS §5.1). | Taken as typical use. All five channels exist on every port, so both directions are exercised on all of them. |
| AMB-07 | W data arriving before or together with its AW. | Legal in AXI4 (A3.3.1), and both sides do it. The initiator queues W as soon as AW is presented, because a manager must not wait for AWREADY before WVALID and the decode-error path waits for W before accepting AW. The fabric also sends W ahead of AW at the manager ports. The scoreboard (subordinate side) and the responder (manager side) hold early beats until their AW is accepted. Beats that never find an AW are an error (CHK-M-W-ORPHAN). |
| AMB-08 | Two writes from one port overlapping on a byte while both are outstanding (possible in random traffic). | AXI does not order them when their IDs differ. The scoreboard marks such bytes ambiguous: they are not compared, and once both writes complete the reference takes the target value. Counted in `skipped_in_flight`. TS-01 to TS-04 use disjoint addresses, so every byte written there is compared. |
| AMB-09 | Whether the fabric may present a request at a manager port before accepting it at the subordinate port. | Allowed. AXI lets a slave wait for VALID before asserting READY, and the initiator must hold the request stable, so the crossbar may forward it first. Observed in simulation: a write appears at the manager port up to several cycles before AWREADY at the subordinate port. The scoreboard parks such a request and matches it when the subordinate handshake arrives. If no matching request is accepted within 4096 cycles, or by the end of the test, it is a routing error (CHK-ROUTE). |

## 2. Environment

| Role | Component | File |
|---|---|---|
| Initiator (×6) | `nic_ini_driver`: independent AW / W / AR threads, back-to-back requests, optional W gaps, random BREADY/RREADY | tb/nic_agents.sv |
| Responder (×3) | `nic_responder`: reactive 512-bit target on a shared memory, random READY and latency, responses to different IDs reordered, SLVERR region (addr[37:32] = 0x3F); checks WLAST and WSTRB lanes at the manager | tb/nic_agents.sv |
| Monitors (×9) | `nic_monitor`: every handshake on every port, plus reset | tb/nic_agents.sv |
| Scoreboard | `nic_scoreboard`: per-port outstanding lists, manager-side matching by extended ID, attribute and route checks, reference memory, byte-exact write and read checks, ordering, drain | tb/nic_scoreboard.sv |
| SVA (×9) | `nic_port_sva`: handshake stability, reset, ID extension, burst legality, window check, covers | sva/nic_port_sva.sv |
| Coverage | `nic_route_cg`, `nic_burst_cg`, `nic_width_cg`, `nic_resp_cg`, `nic_err_cg` | cov/nic_coverage.sv |

**Same-cycle events.** The crossbar can forward a request, or return a response, in the same cycle it is accepted. The subordinate-side and manager-side monitors then report cause and effect at the same clock edge, in an order the simulator does not define. The monitors sample at the falling edge before each rising edge (race-free: the testbench drives 1 ns after the rising edge and the DUT updates at it). The scoreboard buffers each cycle's events and processes them at the rising edge in causal order: subordinate AW/AR, subordinate W, manager AW/AR, manager W, manager B/R, then subordinate B/R. A forwarded request is therefore never checked before the request it came from, and a response at a subordinate port is never checked before the target response it relays.

The expected target and ID come from the address map and port index only (`route()` in `nic_pkg.sv`). Beat byte addresses follow AXI A3.4.1 (`beat_bytes()`), and that same function serves stimulus, the target model and the checks.

## 3. Checks

| Check | Fails when | Where |
|---|---|---|
| CHK-ROUTE | A manager-side request has no matching outstanding request from the port its ID names, or matches one meant for another manager | nic_scoreboard.sv |
| CHK-DECERR-FWD | A request to an unmapped address appears on a manager port | nic_scoreboard.sv |
| CHK-ID-EXT | Manager-side ID upper bits non-zero or port index ≥ 6 | nic_scoreboard.sv, A_ID_EXT_AW/AR |
| CHK-ATTR | Forwarded address/burst/lock/cache/prot/qos differ, or length/size changed for an unmerged burst | nic_scoreboard.sv |
| CHK-B / CHK-R | Response on a subordinate port with no outstanding transaction of that ID | nic_scoreboard.sv |
| CHK-ORDER | A response arrives before its target responded, or ahead of an older same-ID transaction to the same manager | nic_scoreboard.sv |
| CHK-RESP | BRESP/RRESP ≠ expected OKAY / SLVERR / DECERR | nic_scoreboard.sv |
| CHK-RLAST | RLAST not on the last beat (subordinate side) | nic_scoreboard.sv |
| CHK-WDATA / CHK-NOWRITE | Target memory ≠ written bytes after B OKAY; an erroring write changed memory | nic_scoreboard.sv |
| CHK-RDATA | Read data lane ≠ reference memory | nic_scoreboard.sv |
| CHK-M-WLAST / CHK-M-WSTRB / CHK-M-W-ORPHAN | Manager-side W beat count, strobe lanes outside the beat, or W beats never matched to an AW (W ahead of AW is legal and is held, AMB-07) | nic_agents.sv (responder) |
| CHK-DRAIN / SEQ-TIMEOUT | Transactions never completed | nic_scoreboard.sv, nic_seq_lib.sv |
| CHK-NONVACUOUS | Fewer checked writes/reads/bytes/DECERR/SLVERR than the test floor | nic_scoreboard.sv |
| A_RST_BR / A_RST_REQ | VALID outputs high during reset | sva/nic_port_sva.sv |
| A_B_HOLD / A_R_HOLD / A_AW_HOLD / A_W_HOLD / A_AR_HOLD | Payload change or VALID drop before READY (fabric outputs) | sva/nic_port_sva.sv |
| A_B_AFTER_AW / A_B_AFTER_WLAST / A_R_AFTER_AR | BVALID at a subordinate port with no accepted AW, or no completed W burst, still awaiting a response; RVALID with no accepted AR awaiting data | sva/nic_port_sva.sv |
| CHK-B (no outstanding write) | A B response for an ID with no accepted write on that port (orphan, duplicate or early response) | nic_scoreboard.sv |
| A_WRAP_LEN_AW/AR / A_FIXED_LEN_AW/AR / A_BURST_TYPE_AW/AR / A_4KB_AW/AR / A_IN_WINDOW_AW/AR | Illegal burst or out-of-window request presented to a manager | sva/nic_port_sva.sv |
| M_AW_HOLD / M_W_HOLD / M_AR_HOLD | Stimulus protocol errors (environment self-check) | sva/nic_port_sva.sv |

## 4. Tests

| TS | Test | Stimulus |
|---|---|---|
| TS-01 | `nic_smoke_test` | Each port writes one 4-beat burst to each manager, then reads it back |
| TS-02 | `nic_route_test` | Full 6×3 matrix both directions; first and last address of every window; unmapped min/max addresses (DECERR), one port at a time |
| TS-03 | `nic_burst_test` | Per port and per legal AxSIZE: INCR 1/2/16/256 beats (capped at 4 KB), WRAP 2/4/8/16 from mid-span, FIXED 1/16, written then read back |
| TS-04 | `nic_width_test` | Ports 2/3/4: unaligned starts, partial strobes, narrow sizes, modifiable and non-modifiable INCR; read back on the same port and through a 512-bit port |
| TS-05 | `nic_id_test` | Same ID 5 from all ports to one manager at once; 16 IDs from one port; six outstanding reads with one ID; responder reordering on |
| TS-06 | `nic_err_test` | Directed prologue per port: a DECERR write, then mapped write + read; a DECERR read, then mapped read + write (REQ-RT-04). Then SLVERR and DECERR transactions mixed into legal traffic on every port |
| TS-07 | `nic_stress_test` | The six reference flows of MAS §7 together (flows 3–5 contend on M1), back-to-back requests, ideal targets |
| TS-07b | `nic_bp_test` | Same traffic with heavy back-pressure: initiator BREADY/RREADY 30 %, responder READY 25 %, latency up to 20 cycles |
| TS-08 | `nic_reset_test` | Reset asserted with traffic in flight on all ports, then fresh traffic |
| TS-09 | `nic_random_test` (seeded) | Random port subsets, burst types, sizes, IDs, errors, delays and back-pressure |

## 5. Traceability

| REQ | Tests | Checks | Coverage |
|---|---|---|---|
| REQ-RT-01 | TS-01, TS-02, all | CHK-ROUTE, A_IN_WINDOW_AW/AR | nic_route_cg.x_route_dir, x_mgr_edge |
| REQ-RT-02 | TS-02, TS-06, TS-09 | CHK-DECERR-FWD, CHK-RESP, CHK-RLAST | nic_route_cg.cp_mgr unmapped; nic_err_cg.x_class_dir, x_class_beats; C_DECERR_B/R |
| REQ-RT-03 | all | CHK-ROUTE (duplicate), CHK-B/CHK-R, CHK-DRAIN | — |
| REQ-ATTR-01 | all | CHK-ATTR | nic_burst_cg.x_port_mod |
| REQ-ID-01 | all | CHK-ID-EXT, A_ID_EXT_AW/AR | nic_resp_cg.cp_port |
| REQ-ID-02 | TS-05, all | CHK-B/CHK-R, CHK-RDATA | nic_resp_cg.x_same_diff |
| REQ-ORD-01 | TS-05, TS-09 | CHK-ORDER, CHK-RDATA | nic_resp_cg.cp_same |
| REQ-DATA-01 | TS-03, TS-04, all | CHK-WDATA, CHK-RDATA, CHK-M-WSTRB | nic_width_cg (all crosses), nic_burst_cg.x_port_size |
| REQ-RESP-01 | TS-06, TS-09 | CHK-RESP, CHK-NOWRITE | nic_resp_cg.x_port_resp; nic_err_cg.x_class_port (illegal: mapped_decerr, exokay); C_SLVERR_R |
| REQ-BURST-01 | TS-03, TS-09 | CHK-RLAST, CHK-M-WLAST, A_WRAP_LEN_AW/AR, A_FIXED_LEN_AW/AR, A_4KB_AW/AR | nic_burst_cg.x_burst_beats |
| REQ-HS-01 | all, TS-07b | A_*_HOLD | C_B_STALL, C_R_STALL, C_AW_STALL, C_W_STALL |
| REQ-RT-04 | TS-06, TS-09 | CHK-DRAIN, SEQ-TIMEOUT (SB-OUTSTANDING dump), CHK-ROUTE | nic_err_cg.x_class_port; nic_resp_cg.x_port_resp |
| REQ-HS-02 | TS-02, TS-06, TS-09 | A_B_AFTER_AW, A_B_AFTER_WLAST, A_R_AFTER_AR, CHK-B, CHK-R | C_DECERR_B |
| REQ-OUT-01 | TS-05, TS-07 | CHK-DRAIN, CHK-ORDER | nic_resp_cg.cp_diff, cp_same |
| REQ-RST-01 | TS-08 | A_RST_BR, A_RST_REQ, CHK-B/CHK-R (orphans), CHK-DRAIN | — (directed) |
| REQ-ARB-01 | TS-05, TS-07, TS-07b | CHK-DRAIN, SEQ-TIMEOUT | nic_resp_cg.cp_act, C_MULTI_SRC |

## 6. Coverage model

| Group (sampling event) | Content | Why |
|---|---|---|
| `nic_route_cg` (each completed transaction) | port × manager (incl. unmapped) × direction; window min/max per manager | MAS §12.2 routing matrix and window boundaries |
| `nic_burst_cg` (each completed transaction) | burst type × beats (1, 2, 4, 8, 16, other, 17–255, 256); port × burst type; port × AxSIZE relative to port width; port × modifiable | MAS §12.2 legal burst list per port |
| `nic_width_cg` (ports 2/3/4) | port × unaligned start; port × partial strobes/FIXED; port × modifiable × full/narrow size | MAS §9 verification focus |
| `nic_resp_cg` (each completed transaction) | port × response; direction × response; same-ID and other-ID transactions outstanding; number of active ports | MAS §12.2 responses, IDs, concurrency |
| `nic_err_cg` (each completed transaction, observed response) | error class (OKAY, target SLVERR, unmapped DECERR) × direction, × read beat count, × port; illegal bins for DECERR from a mapped address, a non-DECERR answer to an unmapped address, and EXOKAY | MAS §6, §8.4, §12.3 error handling; the illegal bins flag a wrong response class even where no test expects it |

## 7. What could go wrong, and what catches it

| Failure mode | Caught by |
|---|---|
| Wrong address decode / window base or size | CHK-ROUTE, A_IN_WINDOW_AW/AR (TS-02 window edges) |
| Unmapped access forwarded, or DECERR missing / wrong beat count | CHK-DECERR-FWD, CHK-RESP, CHK-RLAST |
| ID prefix wrong, or upper ID bits not zero | CHK-ID-EXT, A_ID_EXT_AW/AR, CHK-B/CHK-R |
| Response routed to the wrong port or with the wrong ID | CHK-B/CHK-R, CHK-RDATA |
| Same-ID responses reordered | CHK-ORDER, CHK-RDATA |
| Lane steering / strobe errors in the up-sizers | CHK-WDATA, CHK-RDATA, CHK-M-WSTRB (TS-04) |
| Burst length or WLAST corrupted | CHK-M-WLAST, CHK-RLAST, CHK-ATTR |
| Sideband (PROT/QOS/LOCK/CACHE) not forwarded | CHK-ATTR |
| Target error code altered | CHK-RESP |
| Transaction dropped or duplicated under back-pressure | CHK-DRAIN, CHK-ROUTE, A_*_HOLD (TS-07b) |
| VALID asserted during reset / orphan responses after reset | A_RST_*, CHK-B/CHK-R (TS-08) |
| DECERR corrupts the per-port accept or thread counters, so later mapped requests stall | CHK-DRAIN, SEQ-TIMEOUT with the SB-OUTSTANDING dump (TS-06, TS-09); see BUG-003 |
| DECERR write response issued before the address or the last data beat is accepted | A_B_AFTER_AW, A_B_AFTER_WLAST, CHK-B (TS-06, TS-09); see BUG-004 |
| WRAP/FIXED lane address stepped as INCR in the up-sizers | CHK-M-WSTRB, CHK-RDATA (TS-03, TS-07); see BUG-001, BUG-002 |
