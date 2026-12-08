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
| REQ-RT-04 | A request to an unmapped address does not disturb later traffic on the same port: mapped requests issued after a DECERR are still accepted, forwarded and answered. | MAS §6 ("an errant access never hangs") |
| REQ-RT-05 | The fabric's own DECERR response keeps AXI same-ID ordering: it is not returned while an older transaction with the same ID from the same port is still outstanding at a manager. | AXI A5.3, A6.2; MAS §6, §8.3, §11 |
| REQ-ATTR-01 | AxADDR, AxBURST, AxLOCK, AxCACHE, AxPROT and AxQOS are forwarded unchanged. AxLEN/AxSIZE are unchanged except for a modifiable full-width INCR burst on an up-sized port, which may be merged. | MAS §8, §9, App. A |
| REQ-ID-01 | Manager-side ID = {zeros, port index[2:0], subordinate ID[3:0]}, zero-extended to the port width (14/18 bits). | MAS §10, RM |
| REQ-ID-02 | B/R responses return to the subordinate port named in ID[6:4], carrying the original 4-bit ID. | MAS §10 |
| REQ-ORD-01 | Transactions with the same ID to the same manager complete in order. Different IDs or managers may complete out of order. | MAS §8.3 |
| REQ-ORD-02 | R beats of different IDs that a target interleaves are each routed to the right port with the right ID; beats of one burst stay in order and RLAST closes the right burst. | AXI A5.3, MAS §8.3, §11 |
| REQ-DATA-01 | Write data reaches the target byte-exact (strobed bytes only); bytes with WSTRB low are not modified. Read data returns byte-exact on the correct lanes. This includes the up-sized ports 2/3/4 (aligned and unaligned addresses, partial strobes, narrow sizes). The W data forwarded to the manager is byte-exact for every write, including writes the target answers with SLVERR / DECERR or refuses (exclusive), which never reach memory. | MAS §1, §9, AXI A3.4.3 |
| REQ-RESP-01 | Target responses pass through unchanged: OKAY, SLVERR (whole burst and per R beat), a target-generated DECERR, and EXOKAY. | MAS §8.4, AXI A3.4.4 |
| REQ-EXCL-01 | Exclusive accesses: AxLOCK is forwarded, the target's EXOKAY (granted) or OKAY (refused) is returned unchanged, and the fabric never produces EXOKAY for a normal access. A refused exclusive write leaves memory unchanged. | MAS §8, AXI A7.2 |
| REQ-BURST-01 | INCR 1–256, WRAP 2/4/8/16 and FIXED 1–16 bursts with any legal AxSIZE are carried. WLAST/RLAST mark the last beat. Bursts presented to a manager are legal (INCR within 4 KB, legal WRAP/FIXED lengths, WRAP aligned, AxSIZE ≤ 64 bytes). | MAS §8.2, AXI A3.4 |
| REQ-HS-01 | Every channel follows the VALID/READY rules. Fabric outputs hold their payload while VALID is high and READY is low; payload is never X while VALID is high. | MAS §8.1, AXI A3.2 |
| REQ-HS-02 | A write response (BVALID) is raised only after the AW handshake and the WLAST handshake of its write, including the fabric's own DECERR responses, and only for an ID that has such a write. Read data (RVALID) is raised only after the AR handshake of a read with that ID. | AXI A3.3.1, MAS §6, §8.1 |
| REQ-HS-03 | W data may precede or coincide with its AW at either side of the fabric; the write is still delivered intact. | AXI A3.3.1 |
| REQ-HS-04 | The fabric never waits for READY before asserting VALID on the channels it drives (AW/W/AR at a manager port, B/R at a subordinate port), so it makes progress against agents that raise READY only after seeing VALID. | MAS §8.1 ("never waits on READY to assert VALID"), AXI A3.2.1 |
| REQ-OUT-01 | Outstanding depth per port (MAS §8.3): the direct 512-bit ports 0/1/5 accept multiple outstanding transactions (crossbar defaults: 2 ID threads, up to 16 accepted per subordinate port, 4 issued per manager). The width-adapted ports 2/3/4 are limited to one outstanding write and one outstanding read at a time (AW held until BRESP, AR held until RLAST); a further request is held off by deasserting READY, never dropped. | MAS §8.3, §12.2 |
| REQ-RST-01 | `rst` is synchronous and active-high. While asserted, all VALID outputs are low and no transaction is in flight. After release, traffic works with no orphan responses, and memory outside the interrupted writes is undisturbed. | MAS §5.4, §12.3 |
| REQ-PERF-01 | Back-to-back maximum-length bursts (256 beats) with zero idle cycles are carried on every port without loss or corruption. | MAS §12.3, §12.5 |
| REQ-ARB-01 | Arbitration is per manager (requests) and per subordinate port (responses), round robin (MAS §11). With several sources contending, each is granted within a bounded number of other grants (no starvation), one grant at a time, and a grant is held until its transfer is acknowledged. | MAS §11, §12.2 |

### 1.1 Ambiguities and resolutions

Each ambiguity is closed with a DV decision, so every check has a defined expected value. The MAS author can override any decision. The Status column says which check or test changes if they do. No confirmed RTL bug in `dut_bugs/` depends on an ambiguity below.

| ID | Ambiguity | Resolution in this entry | Owner | Status |
|---|---|---|---|---|
| AMB-01 | Exact form of a merged (up-sized) burst on ports 2/3/4. | For a modifiable INCR at full narrow width, only the address, burst type and sideband are compared at the manager; byte-exact data is checked end to end. | verification (this entry) | Closed (DV decision). Override (merged form specified): the manager-side check also compares the expected AxLEN/AxSIZE of each merged burst |
| AMB-02 | Whether WRAP/FIXED may be issued modifiable on ports 2/3/4. | No. MAS §9 says they must be non-modifiable, so stimulus keeps AxCACHE[1] = 0 for them. | verification (this entry) | Closed (DV decision; MAS §9 text). Override (modifiable WRAP/FIXED allowed): stimulus adds them and CHK-ATTR accepts a merged form for them |
| AMB-03 | Exclusive accesses (AxLOCK = 1). The MAS says the fabric forwards AxLOCK and passes responses through; it has no exclusive monitor of its own. | The target models contain an exclusive monitor (AXI A7.2): an exclusive read of a legal shape sets a reservation per manager-side ID and answers EXOKAY; an exclusive write with an intact reservation answers EXOKAY and updates memory, otherwise OKAY without update. The scoreboard does not re-model reservations: it checks that the response at the subordinate port equals the target's answer (pass-through), that EXOKAY only answers an exclusive access, and that memory changed only on EXOKAY. | verification (this entry) | Closed (DV decision). Override (fabric must not pass EXOKAY): A_EXOKAY_B/R become 'never EXOKAY' and TS-10 expects OKAY |
| AMB-04 | AXI ordering between transactions with the same ID to different managers. | The MAS allows them to complete out of order. The scoreboard matches each response to the same-ID transaction whose target response started first (`nic_txn.rsp_seq`, stamped on the first manager-side B/R beat; the fabric's own DECERR starts at acceptance), i.e. per-(port, ID) manager response start order. | verification (this entry) | Closed (DV decision; AXI A5.3). Override (same-ID order across managers required): CHK-ORDER pairs strictly in issue order per ID |
| AMB-05 | Reads overlapping writes in flight. | AXI gives no ordering. Bytes with a write in flight between read issue and data return are not compared (counted as skipped). | verification (this entry) | Closed (DV decision; AXI gives no order). Override (read-after-write order required): the skipped bytes are compared |
| AMB-06 | "Primary direction" of ports 2–5 (MAS §5.1). | Taken as typical use. All five channels exist on every port, so both directions are exercised on all of them. | verification (this entry) | Closed (DV decision). Override (ports restricted to one direction): the other direction's traffic becomes a negative test on those ports |
| AMB-07 | W data arriving before or together with its AW. | Legal in AXI4 (A3.3.1). The initiator can present W before AWVALID (knob `w_early_pct`, TS-06 and TS-09). The fabric also sends W ahead of AW at the manager ports. The scoreboard (subordinate side), the responder and the WLAST-framing assertions (manager side) hold early beats until their AW is accepted. Beats that never find an AW are an error (CHK-M-W-ORPHAN, CHK-DRAIN). | verification (this entry) | Closed (DV decision; AXI A3.3.1). Override (W must follow AW): `w_early_pct` = 0 and an assertion forbids W before AW at the manager ports |
| AMB-08 | Two writes from one port overlapping on a byte while both are outstanding (possible in random traffic). | AXI does not order them when their IDs differ. The scoreboard marks such bytes ambiguous: they are not compared, and once both writes complete the reference takes the target value, which CHK-WDATA-AMB first requires to be one of the overlapping writers' values (or the byte's value before them). Counted in `skipped_in_flight`. TS-01 to TS-04 use disjoint addresses, so every byte written there is compared. | verification (this entry) | Closed (DV decision; AXI does not order different IDs). Override (ordering defined): the ambiguous bytes are compared against the defined winner |
| AMB-09 | Whether the fabric may present a request at a manager port before accepting it at the subordinate port. | Allowed. AXI lets a slave wait for VALID before asserting READY, and the initiator must hold the request stable. The scoreboard parks such a request and matches it when the subordinate handshake arrives; unmatched after 4096 cycles or at end of test it is CHK-ROUTE. | verification (this entry) | Closed (DV decision; AXI A3.1.2). Override (request must be accepted first): a new assertion forbids a manager-side request before the subordinate handshake |
| AMB-10 | Error behaviour of the targets (the MAS defines only the fabric). | Testbench convention inside every window, by addr[37:32]: 0x3F SLVERR on B and every R beat; 0x3E SLVERR on B and per-beat SLVERR on R (odd 64-byte lines); 0x3D target DECERR. Erroring writes never update memory. The fabric must pass each code through unchanged, beat by beat. | verification (this entry) | Closed (TB convention; targets are outside the DUT). Override: none for the fabric, which only has to pass codes through unchanged |
| AMB-11 | Bounded wait under round robin (MAS §11 names the policy, not a bound). | Taken from the policy itself: with N requesters, a waiting requester sees at most N−1 grants to others (A_ARB_RR_BOUND, bound into every `arbiter`). The rotation order itself (next grant = first requester after the last granted port, port 0 first after reset) is checked exactly by A_ARB_RR_ORDER. | verification (this entry) | Closed (DV decision; follows from round robin). Override (different bound or QoS): A_ARB_RR_BOUND takes the new bound |
| AMB-12 | Writes interrupted by reset. | They may or may not have reached the target. The scoreboard resynchronises its reference from the target only over the bytes those flushed bursts could touch; every other byte keeps its predicted value. | verification (this entry) | Closed (DV decision). Override (writes in flight at reset must be dropped or must complete): the resync is replaced by a strict compare of those bytes |
| AMB-13 | Reachability of the S_ACCEPT = 16 accept limit (MAS §8.3 "up to 16 accepted per subordinate port", §12.2 "ports 0/1/5 up to 16"). | Not reachable in this configuration: an in-flight transaction occupies one of S_THREADS = 2 ID threads, each bound to one destination (`axi_crossbar_addr`: accept only on `thread_match_dest` or a free thread), and each manager issues at most M_ISSUE = 4, so a port holds at most 2 × 4 = 8 mapped transactions. TS-05c drives the port to that effective limit (C_XB_CNT_EFF_LIMIT, COV-OUT `*_eff_limit`); C_XB_CNT_FULL stays as a cover with this waiver, and A_XB_CNT_OVERFLOW still checks the 16 limit. |
| AMB-14 | What "one outstanding write / read" (MAS §8.3) means at the port of an adapted port, given that the adapter re-opens AWREADY in the cycle it presents BRESP (ARREADY when the last beat is handed to its R output). | A new AW is legal when no write is outstanding or the one outstanding write's BVALID is already high; a new AR likewise with RVALID of the outstanding read. Anything more is a violation (A_ONE_WR_OUT / A_ONE_RD_OUT, mutants M14, M15). |
| AMB-15 | Whether every transaction counted by `axi_crossbar_addr` is booked to an ID thread. | No: a decode-error transaction accepted while both threads hold other IDs is counted by the accept counter only (observed in TS-06/TS-08 on the fixed RTL). A_XB_THR_SUM therefore checks thread counts ≤ accept counter, with cover AC_XB_THR_UNBOOKED for the unbooked case. |
| AMB-16 | May a target interleave R beats of bursts that return to **different** subordinate ports? AXI A5.3 allows interleaving by ID, and MAS §7 says the fabric "interleaves their responses by ID". | Yes. The responders do it by default (`m_r_ilv_xport = 1`). On the shipped RTL it deadlocks the read crossbar, filed as BUG-010. `+NIC_R_ILV_SAME_PORT` limits a part-way burst to bursts for the same port, so the rest of the environment can still run on the shipped RTL. |

### 1.2 Out of scope

| Item | Reason |
|---|---|
| QoS-based arbitration priority | MAS §11 specifies round robin; AxQOS is only forwarded (checked by CHK-ATTR). |
| AXI user signals, regions | Not present on the ports (MAS §5). |
| Power / clock gating | Single clock, no low-power interface (MAS §5). |
| Protocol-illegal input at the subordinate ports (for example VALID dropped before READY, AxLEN beyond 255, a WRAP length other than 2/4/8/16) | The MAS defines behaviour for AXI4-compliant initiators only (§5, §8). The stimulus is held legal: the M_* assertions check handshake stability (M_AW/W/AR_HOLD), AxSIZE (M_SIZE_*), WRAP alignment (M_WRAP_ALIGN_*) and unknown values (M_X_*), and the sequences only generate legal burst lengths. The DUT therefore never sees illegal input, and no response to it is specified. |
| Throughput / latency targets for the MAS §7 flows | The MAS gives no figures, only the method (§12.5). TS-07 checks that every flow completes, with the round-robin bound (A_ARB_RR_BOUND) under contention and no starvation (CHK-DRAIN). The scoreboard also measures delivered throughput the §12.5 way, per subordinate port: bytes completed between the first accepted request and the last completion, against the port ceiling of one beat per cycle (`PERF S<p> ... bytes_per_cycle ... utilisation` line in every log). It is reported, not judged, because no target exists. |

## 2. Environment

| Role | Component | File |
|---|---|---|
| Initiator (×6) | `nic_ini_driver`: independent AW / W / AR threads, back-to-back requests, per-item request delay and W-beat gaps, W allowed to lead AW (`w_early_pct`), random BREADY/RREADY. Every wait is reset-aware: a reset during a delay, gap or handshake drops the item and the rest of its burst. | tb/nic_agents.sv |
| Responder (×3) | `nic_responder`: reactive 512-bit target on a shared memory; random READY and latency; responses to different IDs reordered (`m_reorder`); R beats of different IDs interleaved (`m_r_ilv`); error regions (AMB-10); exclusive monitor (AMB-03); checks WLAST and WSTRB lanes at the manager | tb/nic_agents.sv |
| Monitors (×9) | `nic_monitor`: every handshake on every port with its VALID-wait (stall) count, plus reset | tb/nic_agents.sv |
| Scoreboard | `nic_scoreboard`: per-port outstanding lists, manager-side matching by extended ID, attribute and route checks, reference memory, byte-exact write/read/strobe checks, per-beat response prediction, ordering, drain | tb/nic_scoreboard.sv |
| Port SVA (×9) | `nic_port_sva`, bound into `axi_nic_fabric_top` by `sva/nic_sva_bind.sv` (one bind per port, no testbench or UVM needed): handshake stability, X checks, reset, channel dependencies per ID, RLAST/WLAST framing, ID extension, burst legality, window check, liveness, covers on every channel | sva/nic_port_sva.sv |
| Internal SVA (bound) | `nic_arb_sva` on every `arbiter` (one-hot grant, hold until acknowledge, round-robin bound); `nic_xaddr_sva` on every `axi_crossbar_addr` (accept counter never underflows or exceeds S_ACCEPT) | sva/nic_xbar_sva.sv |
| Coverage | `nic_route_cg`, `nic_burst_cg`, `nic_width_cg`, `nic_strb_cg`, `nic_attr_cg`, `nic_resp_cg`, `nic_err_cg`, `nic_time_cg`, `nic_reset_cg` | cov/nic_coverage.sv, tb/nic_scoreboard.sv |

**Same-cycle events.** The crossbar can forward a request, or return a response, in the same cycle it is accepted. The monitors sample at the falling edge before each rising edge (race-free: the testbench drives 1 ns after the rising edge and the DUT updates at it). The scoreboard buffers each cycle's events and processes them at the rising edge in causal order: subordinate AW/AR, subordinate W, manager AW/AR, manager W, manager B/R, then subordinate B/R. A forwarded request is therefore never checked before the request it came from, and a response at a subordinate port is never checked before the target response it relays.

**Prediction.** The expected target and ID come from the address map and port index only (`route()` in `nic_pkg.sv`). Expected responses come from the address map and AMB-10 (`tgt_b_resp()`, `tgt_r_resp()`), per R beat; EXOKAY is the one response taken from the target's answer at the manager port (AMB-03). Beat byte addresses follow AXI A3.4.1 (`beat_bytes()`).

## 3. Checks

| Check | Fails when | Where |
|---|---|---|
| CHK-ROUTE | A manager-side request has no matching outstanding request from the port its ID names, or matches one meant for another manager | nic_scoreboard.sv |
| CHK-DECERR-FWD | A request to an unmapped address appears on a manager port | nic_scoreboard.sv |
| CHK-ID-EXT | Manager-side ID upper bits non-zero or port index ≥ 6 | nic_scoreboard.sv, A_ID_EXT_AW/AR |
| CHK-ATTR | Forwarded address/burst/lock/cache/prot/qos differ, or length/size changed for an unmerged burst | nic_scoreboard.sv |
| CHK-B / CHK-R | Response on a subordinate port with no outstanding transaction of that ID | nic_scoreboard.sv |
| CHK-B-EARLY | B accepted while its write is still collecting W beats | nic_scoreboard.sv |
| CHK-ORDER | A response arrives before its target responded, or ahead of an older same-ID transaction to the same manager | nic_scoreboard.sv |
| CHK-DECERR-ORDER | A fabric DECERR B, or the first beat of a fabric DECERR R, while an older same-ID transaction from that port is still outstanding at a manager (REQ-RT-05, BUG-009) | nic_scoreboard.sv |
| CHK-RESP | BRESP / each RRESP beat ≠ expected: DECERR (unmapped), else the target's code for that beat (OKAY, SLVERR, per-beat SLVERR, target DECERR, EXOKAY when granted) | nic_scoreboard.sv |
| CHK-EXOKAY | EXOKAY at a subordinate port, or from a target, for a non-exclusive transaction | nic_scoreboard.sv |
| CHK-RLAST | RLAST not on the last beat (subordinate side) | nic_scoreboard.sv |
| CHK-WDATA / CHK-NOWRITE | Target memory ≠ written bytes after a successful B; an erroring or refused-exclusive write changed memory | nic_scoreboard.sv |
| CHK-WDATA-FWD | For every forwarded write, whatever its response (OKAY, EXOKAY, refused exclusive, SLVERR, target DECERR): the bytes strobed in the W beats at the manager port differ from the bytes strobed at the subordinate port (missing, extra or changed), by the beat addressing of the burst as forwarded | nic_scoreboard.sv |
| CHK-RST-RESYNC | At reset, a byte a flushed write could touch holds a value that is neither its value before the flushed writes nor a byte one of them strobed | nic_scoreboard.sv |
| CHK-WDATA-AMB | AMB-08: after overlapping writes to the same byte all complete, the target byte is not one of the overlapping writers' values (or the value before them) | nic_scoreboard.sv |
| CHK-WSTRB-KEEP | A byte of the burst whose WSTRB was low on every beat was changed | nic_scoreboard.sv |
| CHK-RDATA | Read data lane ≠ reference memory (OKAY / EXOKAY beats) | nic_scoreboard.sv |
| CHK-M-WLAST / CHK-M-WSTRB / CHK-M-W-ORPHAN | Manager-side W beat count, strobe lanes outside the beat, or W beats never matched to an AW | nic_agents.sv (responder) |
| CHK-DRAIN / SEQ-TIMEOUT | Transactions never completed; W beats never matched to an AW at a subordinate port | nic_scoreboard.sv, nic_seq_lib.sv |
| CHK-NONVACUOUS | Fewer checked writes/reads/bytes/DECERR/SLVERR/target-DECERR/EXOKAY/refused-exclusive/interleaved/W-early events than the test floor | nic_scoreboard.sv |
| A_RST_BR / A_RST_REQ | VALID outputs high during reset | nic_port_sva.sv |
| A_B_HOLD / A_R_HOLD / A_AW_HOLD / A_W_HOLD / A_AR_HOLD | Payload change or VALID drop before READY (fabric outputs) | nic_port_sva.sv |
| A_KNOWN_S/M, A_X_B, A_X_R, A_X_AW, A_X_AR, A_X_W | X on a handshake or on VALID-qualified payload, WDATA included on its strobed bytes; the failure message prints the sampled operands | nic_port_sva.sv |
| A_B_AFTER_AW / A_B_AFTER_WLAST / A_R_AFTER_AR | Port totals: BVALID with no accepted AW or completed W burst awaiting a response; RVALID with no accepted AR awaiting data | nic_port_sva.sv |
| A_B_ID_ELIG / A_R_ID_ELIG | Per ID: BVALID for an ID with no data-complete write; RVALID for an ID with no outstanding read | nic_port_sva.sv |
| A_RLAST_FRAME | Per ID: RLAST not on beat ARLEN of the oldest outstanding read of that ID | nic_port_sva.sv |
| A_WLAST_FRAME / A_WLEN_EARLY / A_WBEAT_OVF | Manager port: WLAST not on beat AWLEN of the burst's AW (AWLEN queue + beat counter, W-before-AW handled) | nic_port_sva.sv |
| A_EXOKAY_B / A_EXOKAY_R | EXOKAY for an ID with no outstanding exclusive access. Credits are per ID, retired by the exclusive's own response: a refused exclusive (OKAY) gives its credit back as soon as nothing else of that ID is outstanding, so a later invented EXOKAY on a normal access is caught (cover C_XW_REFUSED_RETIRED) | nic_port_sva.sv |
| A_ONE_WR_OUT / A_ONE_RD_OUT | Ports 2/3/4 (MAS §8.3): an AW accepted while a write is outstanding whose BRESP is not yet presented; an AR accepted while a read is outstanding whose data is not being presented (AMB-14; covers C_ONE_*_HELD, C_ONE_*_TAIL) | nic_port_sva.sv |
| A_WSTRB_LANE_W | Manager port: a W beat strobes a byte lane outside the lanes its beat address may write (lane mask from the queued AWADDR/AWSIZE/AWBURST/AWLEN and the beat index; AXI A3.4.3, A3.4.1; covers AC_WSTRB_NARROW, AC_WSTRB_UNALIGNED) | nic_port_sva.sv |
| A_MB_LIVE / A_MR_LIVE | Manager port: a target's BVALID / RVALID waits 30 000 cycles for the fabric's READY (MAS §6, §8.1) | nic_port_sva.sv |
| A_B_LIVE / A_R_LIVE | A due response makes no progress for 30 000 cycles | nic_port_sva.sv |
| A_WRAP_LEN_*, A_FIXED_LEN_*, A_BURST_TYPE_*, A_SIZE_*, A_WRAP_ALIGN_*, A_4KB_*, A_IN_WINDOW_* | Illegal burst or out-of-window request presented to a manager (AW and AR) | nic_port_sva.sv |
| A_ARB_ONEHOT0 / A_ARB_VALID / A_ARB_ENC / A_ARB_HOLD / A_ARB_NEW_REQ / A_ARB_RR_BOUND / A_ARB_RR_ORDER | Arbiter grants more than one port, moves a grant before acknowledge, grants a non-requester, lets a requester wait through more than N−1 other grants, or picks any port other than the first requester after the last granted one in cyclic order (exact rotation; cover C_ARB_RR_PASS) | nic_xbar_sva.sv |
| A_XB_CNT_UNDERFLOW / A_XB_CNT_OVERFLOW | Per-port accept counter decremented at 0, or above S_ACCEPT | nic_xbar_sva.sv |
| A_XB_THR_SUM / A_XB_THR_OVF | The ID-thread counters (`thread_count_reg[n]`) hold more than the accept counter, or one wraps (AMB-15) | nic_xbar_sva.sv |
| A_ARB_RST / A_XB_RST | Live reset checks (`disable iff (1'b0)`): one cycle after an edge that samples rst high, an arbiter's grant / grant_valid, or a port's accept and thread counters, are not zero (MAS §5.4; covers AC_ARB_RST_BUSY, AC_XB_RST_BUSY = reset hit a busy arbiter / counter) | nic_xbar_sva.sv |
| M_* (port SVA) | Stimulus protocol errors: initiator AW/W/AR hold, AxSIZE ≤ port width, WRAP alignment, payload X; responder B/R hold and B/R dependencies | nic_port_sva.sv |

## 4. Tests

Pass criterion for every test: exit status 0, "TEST PASSED" (no UVM_ERROR/FATAL), no `%Error` (no SVA failure), CHK-DRAIN clean, and the test's CHK-NONVACUOUS floors met.

| TS | Test | Type | Priority | REQ | Spec | Stimulus | Key checks | Coverage | Pass (floors) |
|---|---|---|---|---|---|---|---|---|---|
| TS-01 | `nic_smoke_test` | directed (smoke / bring-up) | P0 | REQ-RT-01, REQ-DATA-01 | MAS §6, §12.1 | Each port writes one 4-beat burst to each manager, then reads it back | CHK-ROUTE, CHK-WDATA, CHK-RDATA | nic_route_cg.x_route_dir | 18 wr, 18 rd, 1152 bytes |
| TS-02 | `nic_route_test` | directed | P0 | REQ-RT-01, REQ-RT-02 | MAS §6, §12.2 | Full 6×3 matrix both directions; first and last address of every window; first and last address of the unmapped region; one port at a time | CHK-ROUTE, CHK-DECERR-FWD, CHK-RESP, A_IN_WINDOW_* | nic_route_cg.x_route_dir, x_mgr_edge | 48 wr, 66 rd, 24 DECERR, 5000 bytes |
| TS-03 | `nic_burst_test` | directed | P0 | REQ-BURST-01, REQ-DATA-01 | MAS §8.2, AXI A3.4 | Per port and per legal AxSIZE: INCR 1/2/16/256 beats (capped at 4 KB), WRAP 2/4/8/16 from mid-span, FIXED 1/16, written then read back; then a WSTRB chunk sweep per port (all-full, full/empty 4-lane chunks, every chunk partial, no strobe; read back) | CHK-RLAST, CHK-M-WLAST, A_WLAST_FRAME, A_RLAST_FRAME, A_WRAP_*, A_4KB_* | nic_burst_cg (all points, incl. INCR-16 and x_burst_size), nic_wstrb_cg.x_port_worst | 200 wr, 200 rd, 20000 bytes |
| TS-04 | `nic_width_test` (+ seeds) | directed + seeded | P0 | REQ-DATA-01, REQ-ATTR-01 | MAS §9 | Ports 2/3/4: unaligned starts, partial strobes, narrow sizes, modifiable and non-modifiable INCR; read back on the same port and through a 512-bit port; partial-strobe beats keep no strobe at all one time in eight (legal, AXI A3.4.3); per port, one directed burst whose last beat has no strobe and one single-beat write with no strobe | CHK-WDATA, CHK-RDATA, CHK-WSTRB-KEEP, CHK-M-WSTRB | nic_width_cg, nic_strb_cg | 200 wr, 400 rd, 10000 bytes |
| TS-05 | `nic_id_test` (+ seeds) | directed + seeded | P0 | REQ-ID-01, REQ-ID-02, REQ-ORD-01, REQ-OUT-01, REQ-ARB-01 | MAS §8.3, §10 | Same ID 5 from all ports to one manager at once; 16 IDs from one port; six outstanding reads with one ID; responder reordering on; then per port two IDs per direction within S_THREADS = 2 / M_ISSUE = 4 (writes: ID 7 two deep, ID 3 four deep; reads: IDs 5 and 9 four deep), so responses return with 0 / 1 / several same-ID and 4+ other-ID transactions open | CHK-ORDER, CHK-ID-EXT, A_B_ID_ELIG, A_R_ID_ELIG | nic_resp_cg.x_same_diff, nic_time_cg.cp_ooo | 150 wr, 150 rd |
| TS-05b | `nic_ilv_test` | directed | P1 | REQ-ORD-02, REQ-ID-02 | AXI A5.3, MAS §8.3 | Responders interleave R beats of different IDs beat by beat; six IDs (and same-ID followers) from every port to one manager at a time | A_RLAST_FRAME, CHK-RLAST, CHK-ORDER, CHK-RDATA | nic_time_cg.cp_ilv, C_R_ILV | 400 rd, 20 interleaved reads |
| TS-05c | `nic_out_test` | directed | P0 | REQ-OUT-01, REQ-ORD-01 | MAS §8.3, §12.2, §12.3 | (a) Ports 0/1/5: 16 back-to-back single-beat requests per direction, two IDs to two managers (both ID threads busy), targets answering late (latency ≤ 40) and BREADY/RREADY 10 %, so the port fills to its effective limit S_THREADS × M_ISSUE = 8 (AMB-13). (b) Ports 2/3/4: six back-to-back requests per direction, so every second one is held off by the one-write / one-read limit. (c) Every port: writes and reads to one manager interleaved, so each direction is accepted under, and overtakes, the other | A_ONE_WR_OUT, A_ONE_RD_OUT, A_XB_CNT_OVERFLOW, A_XB_THR_SUM, CHK-ORDER, CHK-DRAIN | nic_out_cg (depth per port class incl. eff_limit / at_limit, x_dir_opp, x_dir_xdir), C_XB_CNT_EFF_LIMIT, C_ONE_*_HELD | 70 wr, 70 rd; goal: nic_out_cg ≥ 80 % in this test |
| TS-06 | `nic_err_test` | directed | P0 | REQ-RT-02, REQ-RT-04, REQ-RT-05, REQ-RESP-01, REQ-HS-02, REQ-HS-03 | MAS §6, §8.4 | Prologue per port: DECERR write then mapped write + read; a 16-beat mapped read and write each followed back to back by an unmapped access with the same ID (REQ-RT-05); DECERR read then mapped read + write (REQ-RT-04). Then SLVERR, per-beat SLVERR (multi-line reads), target DECERR and fabric DECERR mixed into legal traffic on every port, both directions; W may lead AW (40 %); then a 32-beat target-DECERR read and write per port | CHK-RESP (per beat), CHK-NOWRITE, A_B_AFTER_*, A_XB_CNT_UNDERFLOW | nic_err_cg (all), nic_resp_cg.x_port_resp | 40 wr, 40 rd, 30 DECERR, 40 SLVERR, 20 target DECERR |
| TS-07 | `nic_stress_test` | directed | P1 | REQ-ARB-01, REQ-OUT-01, REQ-RT-03, REQ-PERF-01 | MAS §7, §11 | The six reference flows of MAS §7 together (flows 3–5 contend on M1), back-to-back requests, ideal targets; then TS-07d: four 256-beat INCR bursts per port issued back to back with zero idle (aw_delay 0, no W gaps; AxSIZE = 16 bytes so each burst is one 4 KB page), writes then reads (MAS §12.3) | A_ARB_RR_BOUND, A_ARB_HOLD, CHK-DRAIN, CHK-ORDER | nic_resp_cg.cp_act, C_ARB_CONTEND3, C_XB_CNT_EFF_LIMIT, C_LEN256, nic_time_cg.x_len_stall | 96 wr, 64 rd (the fixed flows; flow 3 and the random tail add more) |
| TS-07b | `nic_bp_test` | directed | P1 | REQ-HS-01, REQ-HS-04, REQ-ARB-01, REQ-RT-03, REQ-PERF-01 | MAS §8.1, §11 | Same traffic with heavy back-pressure: BREADY/RREADY 30 %, responder READY 25 %, latency up to 20, and READY-after-VALID on every agent-driven channel (`rdy_after_valid`: no READY until its VALID has been high a full cycle), so a fabric that waited for READY would hang | A_*_HOLD, M_*_HOLD, A_B_LIVE, A_R_LIVE, A_MB_LIVE, A_MR_LIVE, CHK-DRAIN, A_ARB_RR_BOUND | C_*_STALL, C_*_VFIRST (fabric- and agent-driven), nic_time_cg.cp_stall, cp_latency, x_dir_rsp_stall | 96 wr, 64 rd (the fixed flows; flow 3 and the random tail add more) |
| TS-07c | `nic_arb_test` | directed | P1 | REQ-ARB-01 | MAS §11, AMB-11 | All six subordinate ports issue back-to-back single-beat requests to M1: writes, then reads, then both. Zero-latency, always-ready target and BREADY/RREADY 100 %, so every port keeps requesting while it waits | A_ARB_RR_ORDER (every new grant is the first requester after the last granted port), A_ARB_RR_BOUND (a waiting port sees at most PORTS−1 = 5 acknowledged grants to others), A_ARB_HOLD, A_ARB_NEW_REQ, A_ARB_ONEHOT0, CHK-WDATA, CHK-RDATA | C_ARB_ALL, C_ARB_RR_PASS, C_ARB_CONTEND3, C_ARB_WAITED | 100 wr, 100 rd; a fixed-priority arbiter fails A_ARB_RR_ORDER here (mutant M5). The wait bound alone did not catch M5: the ports' request pipelines drop request for a cycle after each grant, so fixed priority still served everyone within 5 grants. |
| TS-08 | `nic_reset_test` | directed | P0 | REQ-RST-01 | MAS §5.4, §12.3 | Four rounds: random traffic with W gaps, SLVERR writes and DECERR reads in flight on every port, reset 1–4 cycles at a random point, then fresh traffic; then a reset sweep over outstanding writes × reads ∈ {0, 2, 6}² (16-beat bursts, reset 6 cycles after issue) | A_RST_BR, A_RST_REQ, CHK-B/CHK-R (orphans), CHK-DRAIN, later CHK-RDATA (reference kept outside flushed spans) | nic_reset_cg, C_RST_HELD, C_RST_W_MID | 10 wr, 10 rd |
| TS-09 | `nic_random_test` (seeds 1–5) | constrained random | P0 | REQ-RT-01..05, REQ-ATTR-01, REQ-ID-01/02, REQ-ORD-01/02, REQ-DATA-01, REQ-RESP-01, REQ-EXCL-01, REQ-BURST-01, REQ-HS-01..04, REQ-RST-01 | MAS §5.4, §6–§10 | 16 rounds of random port subsets (1–8 transactions per active port) built with `nic_txn::randomize() with {...}` (constraints and weights in §4.2); per seed either per-port pages or one page pool shared by all ports (concurrent overlapping access, AMB-05/08); error regions, delays, back-pressure, reorder and interleave knobs, READY-after-VALID (1 seed in 3), W-before-AW (50 % of seeds), occasional reset with traffic in flight | CHK-ROUTE, CHK-RESP, CHK-WDATA/RDATA, CHK-ORDER, CHK-DRAIN, A_*_ELIG, A_*_FRAME, A_ARB_RR_BOUND | nic_route_cg, nic_burst_cg, nic_attr_cg, nic_resp_cg, nic_err_cg, nic_time_cg, nic_reset_cg | 50 wr, 50 rd, 2000 read bytes compared |
| TS-10 | `nic_excl_test` | directed | P1 | REQ-EXCL-01, REQ-RESP-01, REQ-ATTR-01 | AXI A7.2, MAS §8 | Every port × manager: exclusive read + write (granted, EXOKAY, memory updated), reservation broken by another port's write (refused, OKAY, memory kept), exclusive write without reservation, exclusive to SLVERR and unmapped regions; then concurrent exclusive pairs on all ports | CHK-RESP, CHK-EXOKAY, CHK-NOWRITE, CHK-WDATA, A_EXOKAY_B/R | nic_err_cg.cp_class exokay, nic_attr_cg.x_port_lock, C_EXOKAY_B/R | 100 wr, 100 rd, 30 EXOKAY, 30 refused |

### 4.1 Seed budget and closure targets

| Item | Budget / target |
|---|---|
| Regression | 14 directed tests at seed 1 (`tests/directed.list`), plus `nic_random_test`, `nic_width_test`, `nic_id_test` at seeds 2–5 (`tests/random.list`): 26 runs, about 30 min on one core after a 6-minute build |
| Extra random seeds | `SEEDS="2 3 ... 20" bash scripts/regress.sh` for sign-off; any failing seed is rerun with `+SB_TRACE` and kept as a directed reproduction |
| Check closure | 100 % of runs pass on `dut_bugs/fixed_rtl`; every shipped-RTL failure maps to a BUG-00n report |
| Functional coverage | per test, the goals in `nic_tests.sv` (`cov_goal`, CHK-COV-GOAL); merged over the regression: every bin of every group hit, except bins listed as illegal |
| Assertion closure | no assertion fails on the fixed RTL; every assertion's antecedent cover (AC_* / C_*_STALL / C_*_HS) is hit at least once in the regression |
| Non-vacuity | each test's CHK-NONVACUOUS floors (Pass column above) |

### 4.2 Directed or random: why each test is what it is

| TS | Kind | Reason |
|---|---|---|
| TS-01 | directed (smoke / bring-up) | One known burst per port × manager: the first thing to pass after any change; a failure here is a connectivity or reset problem, not a corner case |
| TS-02 | directed | Window edges (first/last byte of every window and of the unmapped region) are single addresses that random traffic almost never hits |
| TS-03 | directed | The MAS §12.2 burst list (INCR 1/2/16/256, WRAP 2/4/8/16, FIXED 1/16) × every legal AxSIZE is a finite list; enumerating it guarantees each cell. The WSTRB chunk classes (holes, all-none) are rare under random strobes |
| TS-04 | directed + seeded | Width conversion needs specific shapes (unaligned starts, narrow sizes, zero-strobe last beat); seeds 2–5 vary data, lengths and managers around them |
| TS-05 / TS-05b | directed + seeded | Same-ID-from-every-port and interleaving need coordinated issue across ports; seeds vary timing |
| TS-05c | directed | Reaching the outstanding limit needs back-to-back issue with two IDs to two managers against slow targets and held READYs; random traffic rarely stacks 8 deep |
| TS-06 | directed | DECERR ordering behind same-ID transactions and per-beat SLVERR need exact request pairs |
| TS-07 / TS-07b / TS-07c | directed | Throughput, back-pressure, READY-after-VALID and round-robin rotation need sustained, controlled contention (MAS §7 flows, all ports on M1) |
| TS-08 | directed | Reset must land at chosen points (mid W burst, mid R burst, with errors owed) and with chosen in-flight mixes ({0, 2, 6}²) |
| TS-09 | constrained random | Interactions nobody enumerates: random port subsets, shapes, IDs, overlaps across ports, knobs and resets, checked by the same scoreboard and SVA |
| TS-10 | directed | Exclusive pass-through needs reservation set / broken / absent sequences across ports |

TS-09 stimulus distributions (`nic_txn` constraint blocks, `tb/nic_items.sv`; page choice in `nic_base_vseq::rand_txn_c`):

| Knob | Distribution |
|---|---|
| Burst type (`c_dir_mix`) | INCR : WRAP : FIXED = 6 : 2 : 1 |
| Beat size (`c_size`) | port width : narrower = 3 : 1 (narrower uniform over legal sizes) |
| INCR length (`c_len_cls`, `c_incr_len`) | 1–4 beats : 5–32 : 256 : exactly 16 = 3 : 3 : 1 : 1, then cut to the 4 KB page (`c_4kb`) |
| WRAP / FIXED length | WRAP {2, 4, 8, 16} uniform, start AxSIZE-aligned (`c_wrap_len`, `c_wrap_align`); FIXED 1–16 uniform (`c_fixed_len`) |
| AxLOCK (`c_lock`) | exclusive 1 in 16 |
| AxCACHE / AxPROT / AxQOS / ID | uniform; AxCACHE[1] = 0 for WRAP/FIXED on ports 2/3/4 (`c_mod`, MAS §9) |
| Target | manager 0/1/2 uniform, unmapped 1 in 10; error region (SLVERR / per-beat SLVERR / target DECERR) 1 in 10 mapped pages |
| Page pool | per seed: 256 pages per port and manager, or 8 pages per manager shared by every port |
| Strobes | full on 4 in 5 writes, random per byte on 1 in 5 (an all-zero beat kept 1 in 8 times) |
| Timing | AxVALID delay 0 (1 in 2) or 1–5; W gaps 0–2; BREADY/RREADY/responder READY 30–100 %; latency 0–12; reorder, interleave, W-before-AW 50 % of seeds; READY-after-VALID 1 seed in 3; reset 1 round in 10 |

## 5. Traceability

| REQ | Tests | Checks | Coverage |
|---|---|---|---|
| REQ-RT-01 | TS-01, TS-02, TS-09 | CHK-ROUTE, A_IN_WINDOW_AW/AR | nic_route_cg.x_route_dir, x_mgr_edge |
| REQ-RT-02 | TS-02, TS-06, TS-09 | CHK-DECERR-FWD, CHK-RESP, CHK-RLAST, A_RLAST_FRAME | nic_route_cg.cp_mgr unmapped, x_mgr_edge; nic_err_cg.x_class_dir, x_class_beats; C_DECERR_B/R |
| REQ-RT-03 | TS-01, TS-07, TS-07b, TS-09 | CHK-ROUTE (duplicate), CHK-B/CHK-R, CHK-DRAIN | nic_route_cg.x_route_dir |
| REQ-RT-04 | TS-06, TS-09 | CHK-DRAIN, SEQ-TIMEOUT, A_XB_CNT_UNDERFLOW, A_B_LIVE/A_R_LIVE | nic_err_cg.x_class_port; nic_resp_cg.x_port_resp |
| REQ-RT-05 | TS-06, TS-09 | CHK-DECERR-ORDER | nic_resp_cg.cp_decerr_same (behind_older); nic_err_cg.x_class_port |
| REQ-ATTR-01 | TS-02, TS-04, TS-09, TS-10 | CHK-ATTR | nic_attr_cg (cp_lock, cp_prot, cp_qos, cp_cache); nic_burst_cg.x_port_mod; nic_upsize_cg.x_port_merge, x_merge_dir (merged vs passed through, AMB-01) |
| REQ-ID-01 | TS-05, TS-09 | CHK-ID-EXT, A_ID_EXT_AW/AR | nic_resp_cg.cp_port, C_MULTI_SRC |
| REQ-ID-02 | TS-05, TS-05b, TS-09 | CHK-B/CHK-R, CHK-RDATA, A_B_ID_ELIG, A_R_ID_ELIG | nic_resp_cg.x_same_diff |
| REQ-ORD-01 | TS-05, TS-05c, TS-09 | CHK-ORDER, CHK-RDATA | nic_resp_cg.cp_same; nic_time_cg.cp_ooo, x_dir_ooo; nic_out_cg.x_dir_xdir (a read overtaking an older write and vice versa), x_dir_opp |
| REQ-ORD-02 | TS-05b, TS-09 | A_RLAST_FRAME, CHK-RLAST, CHK-ORDER, CHK-RDATA | nic_time_cg.cp_ilv; C_R_ILV (both sides) |
| REQ-DATA-01 | TS-03, TS-04, TS-09 | CHK-WDATA, CHK-WDATA-FWD, CHK-RDATA, CHK-WSTRB-KEEP, CHK-M-WSTRB, A_WSTRB_LANE_W | nic_wstrb_cg.x_port_worst (every port), nic_width_cg (all crosses), nic_strb_cg.x_port_shape, nic_burst_cg.x_port_size |
| REQ-RESP-01 | TS-06, TS-09 | CHK-RESP (per beat), CHK-NOWRITE | nic_resp_cg.x_port_resp, x_dir_resp; nic_err_cg.cp_class, cp_mixed (illegal: unmapped answered ≠ DECERR); C_SLVERR_B/R, C_TDECERR_B |
| REQ-EXCL-01 | TS-10, TS-09 | CHK-RESP, CHK-EXOKAY, CHK-NOWRITE, A_EXOKAY_B/R | nic_err_cg.cp_class exokay; nic_attr_cg.x_lock_dir, x_port_lock; C_XW_REFUSED_RETIRED, C_EXOKAY_B/R, C_EXCL_AR |
| REQ-BURST-01 | TS-03, TS-07, TS-09 | CHK-RLAST, CHK-M-WLAST, A_WLAST_FRAME, A_WLEN_EARLY, A_RLAST_FRAME, A_WRAP_LEN_*, A_FIXED_LEN_*, A_WRAP_ALIGN_*, A_SIZE_*, A_4KB_* | nic_burst_cg.cp_incr_beats, cp_wrap_len, cp_fixed_len, cp_4kb, x_port_4kb |
| REQ-HS-01 | TS-07b, TS-09 | A_*_HOLD, A_KNOWN_*, A_X_* | nic_time_cg.x_dir_rsp_stall; C_<ch>_HS, C_<ch>_STALL (both sides); nic_time_cg.cp_stall |
| REQ-HS-02 | TS-02, TS-06, TS-09 | A_B_AFTER_AW, A_B_AFTER_WLAST, A_B_ID_ELIG, A_R_AFTER_AR, A_R_ID_ELIG, CHK-B, CHK-B-EARLY | C_DECERR_B |
| REQ-HS-03 | TS-06, TS-09 | CHK-WDATA, A_WLEN_EARLY, CHK-M-W-ORPHAN, CHK-DRAIN | nic_time_cg.cp_w_order; nic_mgr_w_cg.x_mgr_order (manager side); C_W_BEFORE_AW (both sides) |
| REQ-HS-04 | TS-07b, TS-09 | A_B_LIVE, A_R_LIVE, A_MB_LIVE, A_MR_LIVE, CHK-DRAIN, SEQ-TIMEOUT (agents in READY-after-VALID mode) | C_AW_VFIRST_FABRIC, C_W_VFIRST_FABRIC, C_AR_VFIRST_FABRIC (manager ports), C_B_VFIRST_FABRIC, C_R_VFIRST_FABRIC (subordinate ports) |
| REQ-OUT-01 | TS-05c, TS-05, TS-07 | A_ONE_WR_OUT, A_ONE_RD_OUT (ports 2/3/4), A_XB_CNT_OVERFLOW, A_XB_THR_SUM, A_XB_THR_OVF, CHK-DRAIN, CHK-ORDER | nic_out_cg.cp_depth_direct (rd/wr up to eff_limit), cp_depth_adapted (at_limit; illegal over_limit); C_ONE_WR_HELD, C_ONE_RD_HELD, C_ONE_*_TAIL, C_XB_CNT_EFF_LIMIT; C_XB_CNT_FULL (waived, AMB-13) |
| REQ-RST-01 | TS-08, TS-09 | A_RST_BR, A_RST_REQ, A_ARB_RST, A_XB_RST, CHK-RST-RESYNC, CHK-B/CHK-R (orphans), CHK-DRAIN, CHK-RDATA after reset | nic_reset_cg (x_wr_rd, cp_wmid, cp_rmid, x_wmid_err, x_rmid_err); C_RST_HELD, C_RST_W_MID, AC_ARB_RST_BUSY, AC_XB_RST_BUSY |
| REQ-PERF-01 | TS-07, TS-07b | CHK-WDATA, CHK-RDATA, CHK-RLAST, A_WLAST_FRAME, CHK-DRAIN; PERF lines (bytes per cycle per port) | C_LEN256; nic_burst_cg.cp_incr_beats max_len; nic_time_cg.x_len_stall (long_len × none), x_len_gap (long_len × back_to_back) |
| REQ-ARB-01 | TS-07c, TS-05, TS-07, TS-07b | A_ARB_RR_ORDER, A_ARB_RR_BOUND, A_ARB_ONEHOT0, A_ARB_HOLD, A_ARB_NEW_REQ, CHK-DRAIN | C_ARB_CONTEND, C_ARB_CONTEND3, C_ARB_ALL, C_ARB_RR_PASS, C_ARB_WAITED; nic_resp_cg.cp_act |

## 6. Coverage model

All transaction groups sample once per completed, checked transaction (B, or last R beat, at the subordinate port). `report_phase` prints one `FCOV <group> samples=<n> pct=<p>` line per group.

| Group (sampling event) | Content | Why |
|---|---|---|
| `nic_route_cg` | port × manager (incl. unmapped) × direction; first/last byte of each window and of the unmapped region | MAS §6, §12.2 routing matrix and boundaries |
| `nic_burst_cg` | burst type; INCR lengths 1 / 2 / 3–15 / 16 / 17–255 / 256 (each MAS §12.2 length has its own bin); burst × relative size (`x_burst_size`); illegal bins for an INCR crossing 4 KB and an unaligned WRAP; WRAP lengths 2/4/8/16 and FIXED 1/2–15/16 with illegal bins for forbidden lengths; size relative to port; 4 KB placement (interior / starts on / ends at / whole page) × port; port × burst, size, modifiable | MAS §8.2, AXI A3.4.1 |
| `nic_width_cg` (ports 2/3/4) | port × unaligned; port × partial strobes; port × modifiable × size; port × burst × size | MAS §9 |
| `nic_strb_cg` (ports 2/3/4, every W beat) | WSTRB shape (full, none, single byte, low/high/middle contiguous, sparse) × port, × last beat | MAS §9 lane steering |
| `nic_attr_cg` | AxLOCK × direction, × port; AxPROT values × direction; AxQOS buckets; AxCACHE classes | MAS §8/§9 pass-through, AXI A7.2 |
| `nic_resp_cg` | port × response (OKAY/EXOKAY/SLVERR/DECERR); direction × response; same-ID × other-ID outstanding; active ports; DECERR issued behind an older same-ID transaction (`cp_decerr_same`, REQ-RT-05) | MAS §8.3, §8.4, §12.2; AXI A5.3, A6.2 |
| `nic_err_cg` | class (OKAY, EXOKAY, target SLVERR, target DECERR, unmapped DECERR) × direction, × beats, × port; per-beat mixed responses; illegal bin: unmapped answered ≠ DECERR; EXOKAY × 17+ beats is an ignore bin (exclusive bursts are at most 16 beats / 128 bytes, AXI A7.2.4; mirrored in `cov/fcov_exclusions.txt`) | MAS §6, §8.4, §12.3 |
| `nic_time_cg` | latency, request stall, inter-beat gap buckets × direction; burst length (single / 2–16 / 17–256) × request stall, multi-beat length × beat gap; response hold (BREADY/RREADY stall: none / 1–3 / 4+) × direction; in-order / out-of-order × direction; W after / with / before AW; interleaved reads; request stall buckets none / 1-7 / 8+ (a hold-off of exactly one cycle does not occur: the input slice accepts at once or waits a full arbitration round) | AXI A3.3, A5.3, MAS §8.3 |
| `nic_reset_cg` (each reset pulse) | writes × reads in flight; reset mid W burst, mid R burst; error responses pending; mid W / mid R × error pending | MAS §5.4, §12.3 |
| `nic_wstrb_cg` (every W beat, every port) | per 4-lane chunk of the beat's valid lanes: full / partial / none; worst chunk (all full, holes, partial chunk, all none) × port; full × partial chunks in one beat | AXI A3.4.3; MAS §9 lane steering on 2/3/4, pass-through on 0/1/5 |
| `nic_upsize_cg` (forwarded bursts of ports 2/3/4) | merged vs passed through × port, × direction (forwarded AW compared with the request) | MAS §9, AMB-01 |
| `nic_mgr_w_cg` (forwarded writes) | first W beat before / after the forwarded AW × manager | AXI A3.3.1, AMB-07 |
| `nic_out_cg` | outstanding depth at acceptance per port class: ports 0/1/5 none / 1 / 2–3 / 4–7 / 8+ (effective limit, AMB-13), illegal above 16; ports 2/3/4 none / at limit (1), illegal above; opposite-direction outstanding × direction; completed ahead of an older opposite-direction transaction × direction | MAS §8.3, §12.2, §12.3 |
| SVA covers | C_<ch>_HS / C_<ch>_STALL / C_<ch>_VFIRST on all five channels of all nine ports; C_ONE_*; AC_WSTRB_*; reset covers of the arbiters and counters; C_RST_HELD; C_W_BEFORE_AW; C_R_ILV; response-code covers; arbiter contention and counter-full covers | handshake and corner-case reachability |

## 7. What could go wrong, and what catches it

| Failure mode | Caught by |
|---|---|
| Wrong address decode / window base or size | CHK-ROUTE, A_IN_WINDOW_AW/AR (TS-02 window edges) |
| Unmapped access forwarded, or DECERR missing / wrong beat count | CHK-DECERR-FWD, CHK-RESP, CHK-RLAST, A_RLAST_FRAME |
| ID prefix wrong, or upper ID bits not zero | CHK-ID-EXT, A_ID_EXT_AW/AR, CHK-B/CHK-R |
| Response routed to the wrong port or with the wrong ID | CHK-B/CHK-R, CHK-RDATA, A_B_ID_ELIG, A_R_ID_ELIG |
| Same-ID responses reordered; interleaved R beats mis-steered | CHK-ORDER, CHK-RDATA, A_RLAST_FRAME (TS-05, TS-05b) |
| Lane steering / strobe errors in the up-sizers | CHK-WDATA, CHK-RDATA, CHK-WSTRB-KEEP, CHK-M-WSTRB (TS-04) |
| Burst length or WLAST corrupted | A_WLAST_FRAME, CHK-M-WLAST, CHK-RLAST, CHK-ATTR |
| Sideband (PROT/QOS/LOCK/CACHE) not forwarded | CHK-ATTR |
| Target error code altered, EXOKAY dropped or invented, per-beat error smeared | CHK-RESP (per beat), CHK-EXOKAY, A_EXOKAY_B/R (TS-06, TS-10) |
| Transaction dropped or duplicated under back-pressure | CHK-DRAIN, CHK-ROUTE, A_*_HOLD, A_B_LIVE/A_R_LIVE (TS-07b) |
| Arbiter starvation, wrong rotation (fixed priority), double grant, grant moved mid-burst | A_ARB_RR_ORDER, A_ARB_RR_BOUND, A_ARB_ONEHOT0, A_ARB_HOLD (TS-07c, TS-07) |
| VALID asserted during reset / orphan responses after reset / memory disturbed | A_RST_*, CHK-B/CHK-R, CHK-RDATA (TS-08) |
| DECERR corrupts the per-port accept or thread counters, so later mapped requests stall | A_XB_CNT_UNDERFLOW, CHK-DRAIN, SEQ-TIMEOUT (TS-06, TS-09); see BUG-003 |
| DECERR write response issued before the address or the last data beat is accepted | A_B_AFTER_AW, A_B_AFTER_WLAST, A_B_ID_ELIG, CHK-B (TS-06, TS-09); see BUG-004 |
| FIXED lane address stepped as INCR in the up-sizers | CHK-M-WSTRB, CHK-RDATA (TS-03, TS-07); see BUG-001 (write), BUG-002 (read); isolated by mutants M9, M11 |
| WRAP lane address not wrapped at the window boundary in the up-sizers | CHK-M-WSTRB, CHK-WDATA, CHK-RDATA (TS-03); see BUG-007 (write), BUG-008 (read); isolated by mutants M10, M12 |
| Fabric DECERR overtakes an older same-ID transaction still owed by a target | CHK-DECERR-ORDER (TS-06, TS-09); see BUG-009 |
| Interleaved R beat for one port presented to another port that holds the R grant | CHK-RDATA, A_RLAST_FRAME, CHK-DRAIN (TS-05b, TS-09 with `m_r_ilv`); see BUG-005 |
| Fabric waits for READY before raising VALID (hangs against READY-after-VALID agents) | A_B_LIVE, A_R_LIVE, A_MB_LIVE, A_MR_LIVE, CHK-DRAIN (TS-07b, TS-09) |
| An adapted port accepts a second write or read while one is outstanding | A_ONE_WR_OUT, A_ONE_RD_OUT (TS-05c); mutants M14, M15 |
| Write data corrupted on the way to a target that answers with an error (never reaches memory) | CHK-WDATA-FWD (TS-06, TS-10, TS-09) |
| Strobes driven on lanes outside the beat at a manager port | A_WSTRB_LANE_W, CHK-M-WSTRB (TS-03, TS-04) |
| Stale arbiter grant or counter survives reset | A_ARB_RST, A_XB_RST (TS-08); mutants M16, M17 |
| Reset leaves a flushed write's bytes with a value no writer produced | CHK-RST-RESYNC (TS-08) |
| Invented EXOKAY after a refused exclusive of the same ID | A_EXOKAY_B / A_EXOKAY_R (per-ID credits retired on refusal), CHK-EXOKAY (TS-10) |
| Read crossbar holds a target until RLAST, so cross-port R interleaving by two targets deadlocks (BUG-010) | A_R_LIVE, A_MR_LIVE, SEQ-TIMEOUT, CHK-DRAIN (TS-05b, TS-09 with `m_r_ilv`); mutant M18 |
| Decode-error W-drop state survives reset and swallows the next write's data | A_B_LIVE, SEQ-TIMEOUT / CHK-DRAIN (TS-08, TS-09 reset injection); see BUG-006 |

### 7.1 Check-strength evidence (mutation)

`scripts/mutate.sh` injects one fault at a time into a copy of `dut_bugs/fixed_rtl` (M1–M8: QoS not forwarded, wrong ID extension, DECERR replaced on R and on B, fixed-priority arbitration, R skid-buffer ID corruption, up-sizer ignoring WSTRB, up-sizer inverting AWPROT; M9–M13 and M18: one reported bug restored each, BUG-001/007/002/008/009/010; M14–M17: up-sizer accepting a second AW / AR while one is outstanding, arbiter grant and ID-thread counters not reset) and runs the kill tests. Latest result (GitHub Actions run 48119345717): **18 / 18 killed**, each by a functional check rather than the end-of-test coverage gate. M5 (fixed priority) is caught by `A_ARB_RR_BOUND` and `A_ARB_RR_ORDER` in `nic_arb_test`; M18 (BUG-010) by `A_R_LIVE` / `A_MR_LIVE`. Per-mutant table: `results/mutation_results.md`.

### 7.2 Parameters and negative testing

The fabric is configured at elaboration with one fixed parameter set (MAS §4, §11); the testbench verifies that configuration and its port widths are derived from `nic_pkg` (S_BYTES, M_IDW). Negative stimulus is driven where the spec defines the response: unmapped addresses (both region edges), target error regions, exclusive accesses without reservation, W before AW, reset in the middle of bursts. Stimulus that AXI forbids (illegal WRAP lengths, 4 KB crossings, AxSIZE above the port width) is not driven; the M_* assertions prove the stimulus stays legal, and the illegal coverage bins would flag any such transaction.
