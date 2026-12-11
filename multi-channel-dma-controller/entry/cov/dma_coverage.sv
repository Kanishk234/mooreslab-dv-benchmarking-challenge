// dma_coverage.sv - functional coverage. Package-scope covergroups with sample() arguments,
// sampled by dma_coverage at these events:
//   dma_xfer_cg, dma_irq_cg, dma_arb_cg, dma_err_cg : each checked completion (scoreboard)
//   dma_burst_cg                                     : each AR / AW handshake
//   dma_wbeat_cg                                     : each W handshake
//   dma_resp_cg                                      : each R beat and B handshake
//   dma_timing_cg                                    : each R beat and W handshake (gap / latency)
//   dma_apb_phase_cg (cov/dma_apb_phase_cov.sv)      : every clock edge out of reset (APB phase transitions)
//   dma_reg_cg                                       : each completed APB access
//   dma_irqpin_cg                                    : each rising edge of a ch_irq bit
//   dma_rst_cg                                       : each reset (sampled when it ends)
// report_phase prints one "FCOV <group> samples=<n> pct=<p>" line per covergroup.
// Bins that the DUT must never hit are illegal_bins (an error if sampled).

localparam int unsigned MIB = 1048576;

// Per-channel bins are written out one by one: Verilator 5.049 records an array bin
// "bins ch[] = {[0:N_CH-1]}" as ONE bin (h=...cp_ch.ch), so a cross with it would claim
// every channel after a hit on any one. The verified configuration (N_CH = 8) gets exactly
// ch0..ch7; a variant build (+define+DMA_N_CH=<n>) gets ch0..ch7 plus ch_hi for channels
// 8..14, and cov/fcov_exclusions.txt drops the bins above n-1 for that build. The bin
// count of every per-channel point and cross is checked by scripts/fcov_union.py against
// cov/fcov_expected.txt, so a collapsed or missing channel bin fails the coverage report.
`ifdef DMA_N_CH
`define DMA_CH_BINS bins ch0 = {0}; bins ch1 = {1}; bins ch2 = {2}; bins ch3 = {3}; bins ch4 = {4}; bins ch5 = {5}; bins ch6 = {6}; bins ch7 = {7}; bins ch_hi = {[8:N_CH-1]};
`else
`define DMA_CH_BINS bins ch0 = {0}; bins ch1 = {1}; bins ch2 = {2}; bins ch3 = {3}; bins ch4 = {4}; bins ch5 = {5}; bins ch6 = {6}; bins ch7 = {7};
`endif

// COV-XFER: transfers by length class and tail, mode, start source, channel, outcome, 4 KB
// splits, concurrency, source page offset and end-to-end latency.
// Sampled: once per checked completion (dma_scoreboard::finish -> xfer_ap), with the transfer's
//   observed fields. Vacuity guard: report_phase prints samples=; COV-REQ names (len_1MiB, tail,
//   retrig, dq_full ...) fail a test that should reach them and did not.
// Intent per point: cp_len length classes incl. 0 and exactly 1 MiB (§7.2); cp_tail sub-word
//   remainder (§7.2 strobes); cp_mode packet/block (§11.1); cp_start CTRL/SYNC_LATCH/external
//   (§7.1); cp_ch every channel (explicit bins); cp_out every outcome (§8.3); cp_split a burst
//   cut at a 4 KB end (§6.4); cp_conc other channels in flight (§9); cp_src_off / cp_dst_off
//   page position (§6.4); cp_lat trigger-to-complete latency; cp_retrig AMB-06 latched start;
//   cp_dq_full a request that waited on a full descriptor queue (§6.2).
covergroup dma_xfer_cg with function sample(int unsigned len, bit blk, dma_start_src_e how, int unsigned ch,
                                            dma_outcome_e outcome, bit split4k, int unsigned conc,
                                            int unsigned src_off, int unsigned lat, bit retrig, bit dq_stalled,
                                            int unsigned dst_off);
  option.per_instance = 1;
  cp_len : coverpoint len {
    bins zero = {0}; bins sub_word = {[1:3]}; bins one_word = {4}; bins few_words = {[5:64]};
    bins burst16 = {[65:1024]}; bins big = {[1025:65535]}; bins huge = {[65536:MIB-1]};
    bins max_1MiB = {MIB};                                   // LENGTH_BYTES saturated (MAS §7.2)
    illegal_bins over_max = {[MIB+1:$]};                     // effective length can never exceed 1 MiB
  }
  cp_tail : coverpoint len % 4 iff (len != 0) { bins t0 = {0}; bins t1 = {1}; bins t2 = {2}; bins t3 = {3}; }
  cp_mode : coverpoint blk { bins packet = {0}; bins block = {1}; }
  cp_start : coverpoint how { bins ctrl = {S_CTRL}; bins sync_latch = {S_SYNC_LATCH}; bins ext = {S_EXT}; }
  cp_ch : coverpoint ch { `DMA_CH_BINS }
  cp_out : coverpoint outcome {
    bins done = {OUT_DONE}; bins rd_slverr = {OUT_RD_SLVERR}; bins rd_decerr = {OUT_RD_DECERR};
    bins wr_slverr = {OUT_WR_SLVERR}; bins wr_decerr = {OUT_WR_DECERR}; bins zero_len = {OUT_ZERO_LEN};
  }
  cp_split : coverpoint split4k;
  cp_conc : coverpoint conc { bins alone = {0}; bins one = {1}; bins some = {[2:4]}; bins many = {[5:$]}; }
  cp_src_off : coverpoint src_off { bins page_start = {0}; bins near_start = {[4:252]}; bins mid = {[256:3839]}; bins near_end = {[3840:4092]}; }
  // Intent: DESTINATION position in its 4 KB page (MAS §6.4: write bursts are cut at page ends,
  // so the first write burst's length depends on it). Sampled for word-aligned destinations.
  cp_dst_off : coverpoint dst_off { bins page_start = {0}; bins near_start = {[4:252]}; bins mid = {[256:3839]}; bins near_end = {[3840:4092]}; }
  cp_lat : coverpoint lat { bins fast = {[0:63]}; bins short = {[64:255]}; bins moderate = {[256:1023]};
                            bins long = {[1024:16383]}; bins very_long = {[16384:$]}; }
  cp_retrig : coverpoint retrig { bins normal = {0}; bins latched_while_busy = {1}; }
  // Request that provably waited on a full descriptor queue (MAS §6.2 / §7.3 back-pressure, TS-20)
  cp_dq_full : coverpoint dq_stalled { bins accepted_at_once = {0}; bins waited_queue_full = {1}; }
  x_ch_out    : cross cp_ch, cp_out;
  // ignore_bins below are only cells that cannot occur by construction (a zero-length transfer
  // has no tail and issues no burst, packet mode moves one word), each with its reason. Cells
  // the DUT must not produce are illegal_bins instead.
  x_len_mode  : cross cp_len, cp_mode {
    // len is the predictor's effective length: packet mode always gives one bus word (AMB-03).
    ignore_bins packet_not_4 = binsof(cp_mode) intersect {0} && !binsof(cp_len.one_word); }
  x_len_tail  : cross cp_len, cp_tail {
    // cp_tail is not sampled for len = 0; 4 and 1 MiB are multiples of 4; 1-3 are never multiples of 4.
    ignore_bins zero_len      = binsof(cp_len.zero);
    ignore_bins whole_words   = (binsof(cp_len.one_word) || binsof(cp_len.max_1MiB)) && !binsof(cp_tail.t0);
    ignore_bins sub_word_tail = binsof(cp_len.sub_word) && binsof(cp_tail.t0); }
  x_start_mode: cross cp_start, cp_mode;
  x_start_ch  : cross cp_start, cp_ch;
  x_len_split : cross cp_len, cp_split {
    // A zero-length transfer issues no burst. huge / max_1MiB x unsplit are goals: a transfer of
    // >= 64 KiB that runs to the end always has a burst ending at a page end, so these cells are
    // reached only when an error stops it inside its first page (the engine issues no further
    // AR once a read error is pending: RD_IDLE requires !fault_pending). TS-06 drives that:
    // 64 KiB+ and 1 MiB transfers from the start of the read-error regions.
    ignore_bins zero_split   = binsof(cp_len.zero) && binsof(cp_split) intersect {1}; }
  x_len_out   : cross cp_len, cp_out {
    // OUT_ZERO_LEN is the scoreboard's class for len = 0 and for nothing else; a zero-length transfer
    // has no AXI responses, so it cannot end with a response error. (zero x done is illegal: cp_zero_rule.)
    ignore_bins zero_class   = binsof(cp_len.zero) && !binsof(cp_out.zero_len);
    ignore_bins nonzero_zero = !binsof(cp_len.zero) && binsof(cp_out.zero_len); }
  x_off_ch    : cross cp_src_off, cp_ch;
  // Every destination offset class with every non-zero length class (TS-04 sweep).
  x_dst_off_len : cross cp_dst_off, cp_len { ignore_bins zero = binsof(cp_len.zero); }   // len 0: no write at all
  cp_zero_rule : coverpoint {len == 0, outcome == OUT_DONE} {
    bins nonzero_done = {2'b01}; bins nonzero_error = {2'b00}; bins zero_error = {2'b10};
    illegal_bins zero_reported_done = {2'b11};
  }
endgroup

// COV-ARB: how many other channels were waiting when a descriptor got the engine, how long
// this one waited, and how often one other channel was served while it waited (MAS §9.3).
// Sampled: once per checked completion, from the values the scoreboard recorded at the descriptor's
//   first AR (arb_first_request: waiters, wait time, served-while-waiting).
// Intent: cp_waiters contention depth; cp_wait wait-time class (the round-robin bound of §9.3 is
//   checked by CHK-ARB-WAIT, this records that long waits happened); cp_served how often one other
//   channel was served meanwhile (0/1 legal, 2+ would violate round robin).
covergroup dma_arb_cg with function sample(int unsigned waiters, int unsigned wait_cyc, int unsigned served_max);
  option.per_instance = 1;
  cp_waiters : coverpoint waiters { bins none = {0}; bins one = {1}; bins two_three = {[2:3]}; bins four_plus = {[4:$]}; }
  cp_wait    : coverpoint wait_cyc { bins immediate = {[0:15]}; bins short = {[16:255]}; bins long = {[256:4095]}; bins very_long = {[4096:$]}; }
  cp_served  : coverpoint served_max { bins never_passed = {0}; bins passed_once = {1};
                                       illegal_bins passed_twice = {[2:$]}; }   // round-robin bound (CHK-ARB-WAIT)
  x_waiters_wait : cross cp_waiters, cp_wait;
endgroup

// COV-ERR: where in a transfer the first error response lands (MAS §8.3): write-error burst
// index x write bursts outstanding at that B; read progress before the read error.
// Sampled: once per checked error completion, from the values recorded at the transfer's first error
//   response (R beat or B). Vacuity guard: COV-REQ
//   wr_err_out2 / wr_err_after_progress / rd_err_after_progress in TS-16.
// Intent: cp_wr_burst which write burst errors first; cp_wr_out bursts outstanding at that B (§8.3:
//   drain before ERROR); cp_rd_prog source bytes read with OKAY before the read error.
covergroup dma_err_cg with function sample(bit wr, int unsigned burst_idx, int unsigned outstanding, int unsigned rd_ok_bytes);
  option.per_instance = 1;
  cp_wr_burst : coverpoint burst_idx iff (wr) { bins first = {0}; bins second = {1}; bins early = {[2:7]}; bins late = {[8:$]}; }
  cp_wr_out   : coverpoint outstanding iff (wr) { bins one = {1}; bins two = {2}; bins three_plus = {[3:$]}; }
  x_wr_burst_out : cross cp_wr_burst, cp_wr_out;
  cp_rd_prog  : coverpoint rd_ok_bytes iff (!wr) { bins at_start = {0}; bins after_some = {[4:63]}; bins after_many = {[64:$]}; }
endgroup

// COV-BURST: burst lengths, 4 KB end, outstanding bursts in the same and the other
// direction (read/write concurrency) and address-channel stall length.
// Sampled: every AR / AW handshake (burst_ap from the scoreboard, which adds outstanding counts).
// Intent: cp_beats incl. 1 and 16 (§23.3 BURST_MAX); cp_4k a burst ending on a page end; cp_*_out
//   outstanding bursts up to the limit (§15 MAX_OUTSTANDING_TXNS); cp_other reads vs writes
//   interleaved; cp_stall READY stall on the address channel; cp_type / cp_size / cp_x4k are
//   illegal-only guards (INCR, bus width, no 4 KB crossing).
covergroup dma_burst_cg with function sample(bit is_write, int unsigned beats, bit ends_at_4k, int unsigned same_out,
                                             int unsigned other_out, int unsigned wait_cyc,
                                             bit [1:0] burst, bit [2:0] size, bit crosses_4k);
  option.per_instance = 1;
  cp_dir   : coverpoint is_write { bins rd = {0}; bins wr = {1}; }
  cp_beats : coverpoint beats { bins one = {1}; bins two_to_7 = {[2:7]}; bins eight_to_15 = {[8:15]}; bins sixteen = {16};
                                illegal_bins over_16 = {[17:256]}; }        // MAS §17.2: bursts of at most 16 beats
  cp_4k    : coverpoint ends_at_4k;
  // Bursts of the same direction already outstanding when this one is accepted. With
  // MAX_OUTSTANDING_TXNS = 4 (MAS §15) the most a legal AR / AW can find is 3 (at_limit:
  // this burst fills the last slot); 4 or more means the limit was exceeded (BUG-006 on the
  // shipped read path), so over_limit is illegal (also A_OUTS_RD / A_OUTS_WR, CHK-OUTS).
  cp_wr_out: coverpoint same_out iff (is_write) { bins none = {0}; bins one = {1}; bins two = {2}; bins at_limit = {3};
                                                  illegal_bins over_limit = {[4:$]}; }
  cp_rd_out: coverpoint same_out iff (!is_write) { bins none = {0}; bins one = {1}; bins two = {2}; bins at_limit = {3};
                                                   illegal_bins over_limit = {[4:$]}; }
  cp_other : coverpoint other_out { bins idle = {0}; bins busy = {[1:$]}; }
  cp_stall : coverpoint wait_cyc { bins none = {0}; bins short = {[1:3]}; bins moderate = {[4:15]}; bins long = {[16:$]}; }
  x_dir_beats : cross cp_dir, cp_beats;
  x_dir_4k    : cross cp_dir, cp_4k;
  x_beats_out : cross cp_beats, cp_wr_out;          // burst length x write bursts already outstanding (addendum §24.2)
  x_dir_other : cross cp_dir, cp_other;             // AR while writes outstanding, AW while reads outstanding
  x_dir_stall : cross cp_dir, cp_stall;
  cp_type  : coverpoint burst { bins incr = {2'b01}; illegal_bins not_incr = {2'b00, 2'b10, 2'b11}; }
  cp_size  : coverpoint size  { bins bus_width = {3'd2}; illegal_bins other_size = {[3'd0:3'd1], [3'd3:3'd7]}; }
  cp_x4k   : coverpoint crosses_4k { bins within_4k = {1'b0}; illegal_bins crosses_4k_boundary = {1'b1}; }
endgroup

// COV-WBEAT: write strobe shape x WLAST, beat position, W-channel stall (MAS §7.2: the last
// partial word is strobed; destination is word aligned, so strobes are contiguous from lane 0).
// Sampled: every W beat. Intent: cp_strb strobe shapes (full word, sub-word tails of 1-3 bytes);
//   cp_last and cp_pos beat position; cp_stall WREADY stall per position.
covergroup dma_wbeat_cg with function sample(bit [3:0] strb, bit last, int unsigned beat, int unsigned beats, int unsigned wait_cyc);
  option.per_instance = 1;
  cp_strb : coverpoint strb {
    bins full = {4'b1111}; bins tail_1 = {4'b0001}; bins tail_2 = {4'b0011}; bins tail_3 = {4'b0111};
    illegal_bins non_contiguous = {4'b0101, 4'b1001, 4'b1010, 4'b1011, 4'b1101};
    illegal_bins not_from_lane0 = {4'b0000, 4'b0010, 4'b0100, 4'b0110, 4'b1000, 4'b1100, 4'b1110};
  }
  cp_last : coverpoint last;
  cp_pos  : coverpoint (beats == 1) ? 0 : (beat == 0) ? 1 : (beat == beats - 1) ? 3 : 2 {
    bins single = {0}; bins first = {1}; bins middle = {2}; bins last = {3}; }
  cp_stall : coverpoint wait_cyc { bins none = {0}; bins short = {[1:3]}; bins long = {[4:$]}; }
  x_strb_last : cross cp_strb, cp_last {
    illegal_bins partial_not_last = binsof(cp_strb) intersect {4'b0001, 4'b0011, 4'b0111} && binsof(cp_last) intersect {0}; }
  x_pos_stall : cross cp_pos, cp_stall;
endgroup

// COV-RESP: response classes the DUT receives on R and B (MAS §8.3, §16), the address region
// that produced them, the beat on which a read error arrives, R back-pressure by the DUT,
// B latency and B stall.
// Sampled: every R beat and B response. Intent: cp_resp OKAY/SLVERR/DECERR (EXOKAY illegal); cp_region
//   which error region produced it; cp_pos where in the burst a read error lands; cp_rbp/cp_bstall
//   DUT back-pressure (ignored: the engine is allowed to hold READY low); cp_blat B latency class;
//   cp_ch responses per channel.
covergroup dma_resp_cg with function sample(bit is_write, bit [1:0] resp, int unsigned beat, int unsigned beats,
                                            int unsigned region, int unsigned wait_cyc, int unsigned b_lat, int unsigned ch);
  option.per_instance = 1;
  cp_dir  : coverpoint is_write { bins r = {0}; bins b = {1}; }
  cp_resp : coverpoint resp { bins okay = {2'b00}; bins slverr = {2'b10}; bins decerr = {2'b11};
                              illegal_bins exokay = {2'b01}; }   // the DMA never issues exclusive accesses
  cp_region : coverpoint region { bins normal = {0}; bins rd_slverr_rgn = {1}; bins rd_decerr_rgn = {2};
                                  bins wr_slverr_rgn = {3}; bins wr_decerr_rgn = {4}; }
  cp_pos  : coverpoint (beats == 1) ? 0 : (beat == 0) ? 1 : (beat == beats - 1) ? 3 : 2 {
    bins single = {0}; bins first = {1}; bins middle = {2}; bins last = {3}; }
  // Read-data back-pressure (RVALID high, RREADY low). MAS §6.4 ("issues read bursts while
  // respecting ... buffer headroom") and §9.3 ("buffer headroom checks avoid read-induced
  // overflow"): an AR is only issued when the buffer has room for every beat of it, so a
  // spec-correct engine never has to hold off read data and wait_cyc is always 0. The waits
  // are legal AXI, so they are ignore_bins (not illegal); the shipped RTL can reach them only
  // through BUG-005 (headroom off by the beat in the FIFO write register), which CHK-COMPLETE
  // and CHK-COPY catch on the data side (TS-13, mutant M18).
  cp_rbp  : coverpoint wait_cyc iff (!is_write) { bins none = {0}; ignore_bins headroom_bp = {[1:$]}; }
  // The engine holds BREADY high (it never back-pressures B), so every B is accepted in
  // the cycle it is presented. A stalled B would be legal AXI, so ignore_bins, not illegal;
  // A_B_LIVE bounds it if a revision ever stalls B.
  cp_bstall : coverpoint wait_cyc iff (is_write) { bins none = {0}; ignore_bins stalled = {[1:$]}; }
  cp_blat : coverpoint b_lat iff (is_write) { bins quick = {[0:1]}; bins short = {[2:5]}; bins moderate = {[6:15]}; bins long = {[16:$]}; }
  x_dir_resp   : cross cp_dir, cp_resp;
  // Response class x the error region that produced it (region already filtered by direction, so
  // each bin is one entry of the slave's address map in dma_env_cfg; other combinations are not bins).
  cp_resp_src : coverpoint {region[2:0], resp} {
    bins okay_normal   = {{3'd0, 2'b00}};
    bins rd_slverr_rgn = {{3'd1, 2'b10}}; bins rd_decerr_rgn = {{3'd2, 2'b11}};
    bins wr_slverr_rgn = {{3'd3, 2'b10}}; bins wr_decerr_rgn = {{3'd4, 2'b11}}; }
  x_rd_err_pos : cross cp_resp, cp_pos iff (!is_write);   // read error on the first / middle / last beat
  // Response class x channel (RID / BID): every channel sees OKAY, SLVERR and DECERR.
  cp_ch   : coverpoint ch { `DMA_CH_BINS }
  x_resp_ch : cross cp_resp, cp_ch;
endgroup

// COV-TIMING: data-beat timing on the AXI port, from the coverage component's own burst
// reconstruction (rfifo / wfifo). W timing is driven by the DUT; R timing by the slave model
// (stimulus coverage: the engine must cope with every gap / latency class).
//   gap  : idle cycles between two beats of one burst (VALID low; READY stalls not counted)
//   wlag : cycles from the AW handshake to the first W beat of that burst (DUT)
//   rlat : cycles from the AR handshake to the first R beat of that burst (slave)
// Sampled: every R / W beat (first beat of a burst: lag; later beats: gap). Intent per point above.
covergroup dma_timing_cg with function sample(bit is_write, bit first, int unsigned gap, int unsigned lag);
  option.per_instance = 1;
  cp_dir  : coverpoint is_write { bins r = {0}; bins w = {1}; }
  // R gaps come from the slave (stimulus): every class is a goal.
  cp_rgap : coverpoint gap iff (!first && !is_write) { bins back_to_back = {0}; bins one = {1}; bins short = {[2:3]}; bins long = {[4:$]}; }
  // W gaps come from the DUT. MAS §9.3: "write side avoids underrun by enforcing minimum buffer
  // occupancy before issuing bursts", so a write burst is issued only for data already buffered
  // and WVALID never drops inside a burst. A VALID-low cycle between two beats of one W burst is a
  // buffer underrun: illegal (run.sh fails the test on ILLEGAL BIN HIT).
  cp_wgap : coverpoint gap iff (!first && is_write) { bins back_to_back = {0}; illegal_bins underrun_gap = {[1:$]}; }
  // AW and the first W in the same cycle is legal AXI, but this engine starts the W channel only
  // after the AW handshake (addendum §24.2 pushes AWLEN at AW issue), so the cell is unreachable on
  // this DUT: ignore_bins, not a goal.
  cp_wlag : coverpoint lag iff (first && is_write) { ignore_bins same_cycle = {0}; bins next = {1}; bins short = {[2:7]}; bins long = {[8:$]}; }
  cp_rlat : coverpoint lag iff (first && !is_write) { bins quick = {[1:2]}; bins short = {[3:7]}; bins moderate = {[8:31]}; bins long = {[32:$]}; }
endgroup

// COV-REG: every register read and written per window, register field values written and
// read, and back-to-back APB accesses.
// This group samples one completed transfer per APB access. The signal-level APB phases and
// their transitions are sampled every cycle by dma_apb_phase_cg (cov/dma_apb_phase_cov.sv),
// which has the illegal transitions IDLE -> ACCESS and SETUP -> IDLE as illegal_bins (they
// also fail A_APB_PENABLE_PSEL / A_APB_SETUP_ACCESS in sva/dma_sva.sv).
// Sampled: every completed APB access (reg_ap). Intent: cp_off / cp_goff every register for read and
//   write (x_off_dir); cp_ch every channel window plus unmapped windows; cp_ctrl_* each CTRL bit
//   written 0 and 1, START while disabled (x_en_start); cp_len_wr saturating LENGTH writes (XML);
//   cp_status_rd / cp_errcode / cp_irqst_rd read-back classes; cp_mask_wr mask patterns; cp_gap
//   back-to-back accesses (APB §3).
covergroup dma_reg_cg with function sample(bit [7:0] off, bit is_global, bit is_write, int unsigned ch,
                                           bit [31:0] data, int unsigned gap);
  option.per_instance = 1;
  cp_off : coverpoint off iff (!is_global) {
    bins ctrl = {8'h00}; bins len = {8'h04}; bins src = {8'h08}; bins dst = {8'h0C};
    bins status = {8'h10}; bins sync_latch = {8'h14}; bins reserved = {[8'h18:8'hFC]};
  }
  cp_goff : coverpoint off iff (is_global) { bins irq_status = {8'h00}; bins irq_mask = {8'h04}; bins reserved = {[8'h08:8'hFC]}; }
  cp_dir : coverpoint is_write;
  cp_ch  : coverpoint ch iff (!is_global) { `DMA_CH_BINS bins unmapped = {[N_CH:14]}; }
  x_off_dir : cross cp_off, cp_dir;
  x_goff_dir: cross cp_goff, cp_dir;
  // CHANNEL_CONTROL fields written
  cp_ctrl_en    : coverpoint data[0] iff (!is_global && ch < N_CH && off == 8'h00 && is_write);
  cp_ctrl_irq   : coverpoint data[1] iff (!is_global && ch < N_CH && off == 8'h00 && is_write);
  cp_ctrl_blk   : coverpoint data[2] iff (!is_global && ch < N_CH && off == 8'h00 && is_write);
  cp_ctrl_sync  : coverpoint data[3] iff (!is_global && ch < N_CH && off == 8'h00 && is_write);
  cp_ctrl_start : coverpoint data[4] iff (!is_global && ch < N_CH && off == 8'h00 && is_write);
  x_en_start    : cross cp_ctrl_en, cp_ctrl_start;       // START while disabled must be ignored
  x_blk_irq     : cross cp_ctrl_blk, cp_ctrl_irq;
  // LENGTH_BYTES values written (saturation boundary, MAS §7.2)
  cp_len_wr : coverpoint data iff (!is_global && ch < N_CH && off == 8'h04 && is_write) {
    bins zero = {0}; bins low = {[1:4095]}; bins mid = {[4096:MIB-2]}; bins max_minus_1 = {MIB-1};
    bins max = {MIB}; bins saturating = {[MIB+1:32'hFFFF_FFFE]}; bins all_ones = {32'hFFFF_FFFF};
  }
  // CHANNEL_STATUS values read
  cp_status_rd : coverpoint data[2:0] iff (!is_global && ch < N_CH && off == 8'h10 && !is_write) {
    bins idle = {3'b000}; bins busy = {3'b001}; bins done = {3'b010}; bins error = {3'b100};
    bins busy_done = {3'b011}; bins busy_error = {3'b101}; bins done_and_error = {3'b110};
  }
  cp_errcode : coverpoint (data[11:4] != 0) iff (!is_global && ch < N_CH && off == 8'h10 && !is_write) { bins zero = {0}; bins nonzero = {1}; }
  cp_sync_wr : coverpoint data[0] iff (!is_global && ch < N_CH && off == 8'h14 && is_write) { bins no_request = {0}; bins request = {1}; }
  cp_irqst_rd : coverpoint $countones(data[N_CH-1:0]) iff (is_global && off == 8'h00 && !is_write) {
    bins none = {0}; bins one = {1}; bins several = {[2:N_CH]}; }
  cp_mask_wr : coverpoint data[N_CH-1:0] iff (is_global && off == 8'h04 && is_write) {
    bins none = {0}; bins all = {{N_CH{1'b1}}}; bins partial = {[1:{N_CH{1'b1}}-1]}; }
  // spacing between completed accesses: 2 cycles = back-to-back (SETUP right after ACCESS)
  cp_gap : coverpoint gap { bins back_to_back = {2}; bins one_idle = {3}; bins spaced = {[4:$]}; }
  x_gap_dir : cross cp_gap, cp_dir;
endgroup

// COV-IRQ: completion reporting by per-channel enable, global mask, error and channel (MAS §8.1).
// Sampled: once per completion report. Intent: x_all every IRQ_ENABLE x mask x done/error
//   combination (AMB-02); x_ch_en per-channel enable.
covergroup dma_irq_cg with function sample(bit irq_en, bit masked_in, bit is_err, int unsigned ch);
  option.per_instance = 1;
  cp_en   : coverpoint irq_en;
  cp_mask : coverpoint masked_in;
  cp_err  : coverpoint is_err;
  cp_ch   : coverpoint ch { `DMA_CH_BINS }
  x_all   : cross cp_en, cp_mask, cp_err;
  x_ch_en : cross cp_ch, cp_en;
endgroup

// COV-IRQPIN: interrupt pins as observed: which channel, how many channels together, and
// whether the global interrupt accompanied it.
// Sampled: at each ch_irq rising edge. Intent: cp_ch every channel's pin; cp_n completions in the same
//   cycle (several: ignore, one engine completes one at a time); cp_dma dma_irq high and low with it.
covergroup dma_irqpin_cg with function sample(int unsigned ch, int unsigned n_together, bit dma_irq);
  option.per_instance = 1;
  cp_ch  : coverpoint ch { `DMA_CH_BINS }
  // One engine serves one descriptor at a time (MAS §9.3) and a zero-length error is raised
  // at grant, which also needs the engine, so two channels never complete in the same cycle.
  // Legal by the pin contract, unreachable by architecture: ignore_bins, not illegal.
  cp_n   : coverpoint n_together { bins single = {1}; ignore_bins several = {[2:N_CH]}; }
  cp_dma : coverpoint dma_irq;
  x_n_dma : cross cp_n, cp_dma;
  x_ch_dma: cross cp_ch, cp_dma;
endgroup

// COV-RST: what was in flight when reset hit, and how long it was held (MAS §10).
// Sampled: once per reset, when it ends (close_rst: the first edge after the last reset edge), with
//   the state captured at its first edge. Intent: cp_phase what was in flight (idle,
//   started, reading, writing, both); cp_pend an IRQ_STATUS bit pending; cp_apb reset during an APB
//   access; cp_dur reset length in edges.
covergroup dma_rst_cg with function sample(int unsigned phase, bit irq_pending, bit apb_busy, int unsigned dur);
  option.per_instance = 1;
  cp_phase : coverpoint phase { bins idle = {0}; bins started = {1}; bins reading = {2}; bins writing = {3}; bins read_write = {4}; }
  cp_pend  : coverpoint irq_pending;
  cp_apb   : coverpoint apb_busy { bins apb_idle = {0}; bins apb_in_access = {1}; }
  cp_dur   : coverpoint dur { bins one_edge = {1}; bins two = {2}; bins three_four = {[3:4]}; bins long = {[5:$]}; }
  x_phase_dur : cross cp_phase, cp_dur;
  x_phase_pend: cross cp_phase, cp_pend;
endgroup

class dma_coverage extends uvm_component;
  `uvm_component_utils(dma_coverage)
  uvm_analysis_imp_axi #(dma_axi_evt, dma_coverage) burst_imp;
  uvm_analysis_imp_apb #(dma_apb_evt, dma_coverage) reg_imp;
  uvm_analysis_imp_irq #(dma_irq_evt, dma_coverage) irq_imp;     // host monitor: interrupt pins and reset
  uvm_analysis_imp_state #(dma_state_evt, dma_coverage) state_imp; // scoreboard state at each reset (COV-RST)
  uvm_analysis_export  #(dma_xfer)                  xfer_export;
  uvm_tlm_analysis_fifo #(dma_xfer)                 xfer_fifo;
  bit            rst_state_seen;   // scoreboard state already taken for the current reset
  dma_xfer_cg   xfer_cg;
  dma_arb_cg    arb_cg;
  dma_err_cg    err_cg;
  dma_burst_cg  burst_cg;
  dma_wbeat_cg  wbeat_cg;
  dma_resp_cg   resp_cg;
  dma_reg_cg    reg_cg;
  dma_irq_cg    irq_cg;
  dma_irqpin_cg irqpin_cg;
  dma_rst_cg    rst_cg;
  dma_timing_cg timing_cg;
  int unsigned  n_timing;
  int unsigned  n_xfer, n_arb, n_err, n_burst, n_wbeat, n_resp, n_reg, n_irq, n_irqpin, n_rst;
  // Named spec events hit by this run; each test lists the ones it must reach (cfg.req_cov,
  // checked in check_phase as COV-REQ), so a directed test fails if it misses its target.
  int unsigned  hits[string];
  dma_env_cfg   cfg;
  function void hit(string k); if (hits.exists(k)) hits[k]++; else hits[k] = 1; endfunction

  // Own view of outstanding bursts, so beat positions and regions do not depend on the
  // scoreboard: one entry per accepted AR (popped on RLAST) / AW (popped on B).
  typedef struct { bit [31:0] addr; int unsigned beats; int unsigned got; int unsigned ax_cyc; int unsigned last_cyc; } rburst_t;
  typedef struct { bit [31:0] addr; int unsigned beats; int unsigned wlast_cyc; int unsigned ax_cyc; } wburst_t;
  int unsigned last_w_cyc;    // cycle of the previous W handshake (inter-beat gap)
  rburst_t     rfifo[$];
  wburst_t     wfifo[$];      // AW accepted, B not yet
  int unsigned w_idx;         // index into wfifo of the burst receiving W beats
  int unsigned w_beat;        // beat within that burst
  int unsigned prev_apb_cyc;
  bit [N_CH-1:0] prev_ch_irq;
  int unsigned prev_irq_cyc;
  // reset in progress
  bit          in_rst;
  int unsigned rst_first, rst_last, rst_phase;
  bit          rst_pend, rst_apb;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    burst_imp = new("burst_imp", this); reg_imp = new("reg_imp", this); irq_imp = new("irq_imp", this); state_imp = new("state_imp", this);
    xfer_export = new("xfer_export", this); xfer_fifo = new("xfer_fifo", this);
    xfer_cg = new(); arb_cg = new(); err_cg = new(); burst_cg = new(); wbeat_cg = new(); resp_cg = new();
    reg_cg = new(); irq_cg = new(); irqpin_cg = new(); rst_cg = new(); timing_cg = new();
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(dma_env_cfg)::get(this, "", "cfg", cfg)) `uvm_fatal("NOCFG", "cfg")
  endfunction

  function void connect_phase(uvm_phase phase);
    xfer_export.connect(xfer_fifo.analysis_export);
  endfunction

  static function int unsigned region_of(bit [31:0] a);
    if (a[31:6] == 26'(32'hE400_0000 >> 6)) return 3;   // one-burst write-SLVERR window
    case (a[31:24]) 8'hE0: return 1; 8'hE1: return 2; 8'hE2: return 3; 8'hE3: return 4; default: return 0; endcase
  endfunction
  // Regions that affect each direction (read regions only for R beats, write regions only for B).
  static function int unsigned rd_region(bit [31:0] a); int unsigned r = region_of(a); return (r <= 2) ? r : 0; endfunction
  // Idle (VALID-low) cycles between two handshakes of one burst: cycles between them minus the
  // cycles this beat waited with VALID high.
  static function int unsigned sat_gap(int unsigned cyc, int unsigned prev, int unsigned wait_cyc);
    return (cyc > prev + 1 + wait_cyc) ? cyc - prev - 1 - wait_cyc : 0;
  endfunction
  static function int unsigned wr_region(bit [31:0] a); int unsigned r = region_of(a); return (r >= 3) ? r : 0; endfunction

  task run_phase(uvm_phase phase);
    dma_xfer t;
    forever begin
      xfer_fifo.get(t);
      xfer_cg.sample(t.len, t.block_mode, t.start_src, t.ch, t.outcome, t.crossed_4k_rd || t.crossed_4k_wr, t.concurrent,
                     t.src[11:0], t.complete_cycle - t.trigger_cycle, t.retriggered, t.dq_stalled, t.dst[11:0]);
      if (t.dq_stalled) hit("dq_full");
      n_xfer++;
      if (t.len == MIB) hit("len_1MiB");
      if (t.len % 4 != 0) hit("tail");
      if (t.retriggered) hit("retrig");
      case (t.outcome)
        OUT_RD_SLVERR, OUT_RD_DECERR: hit("rd_err");
        OUT_WR_SLVERR, OUT_WR_DECERR: hit("wr_err");
        OUT_ZERO_LEN: hit("zero_len");
        default: ;
      endcase
      case (t.start_src) S_EXT: hit("start_ext"); S_SYNC_LATCH: hit("start_sync_latch"); default: hit("start_ctrl"); endcase
      irq_cg.sample(t.irq_en_at_done, t.mask_at_done, t.outcome != OUT_DONE, t.ch);
      if (t.irqst_live) hit("irqst_live");
      n_irq++;
      if (t.first_ar_seen) begin
        arb_cg.sample(t.waiters_at_grant, t.first_ar_cycle - t.trigger_cycle, t.max_served_while_waiting);
        n_arb++;
        if (t.waiters_at_grant != 0) hit("arb_wait");
      end
      if (t.outcome == OUT_WR_SLVERR || t.outcome == OUT_WR_DECERR) begin err_cg.sample(1, t.wr_err_burst, t.wr_err_out, 0); n_err++;
        if (t.wr_err_out >= 2) hit("wr_err_out2");
        if (t.b_ok_after_err >= 1) hit("wr_err_then_okay");   // single error burst, later bursts OKAY
        if (t.wr_err_burst != 0) hit("wr_err_after_progress"); end
      if (t.outcome == OUT_RD_SLVERR || t.outcome == OUT_RD_DECERR) begin err_cg.sample(0, 0, 0, t.rd_ok_bytes); n_err++;
        if (t.rd_ok_bytes != 0) hit("rd_err_after_progress"); end
    end
  endtask

  function void close_rst(int unsigned cyc);
    if (in_rst && cyc > rst_last + 1) begin
      rst_cg.sample(rst_phase, rst_pend, rst_apb, rst_last - rst_first + 1);
      n_rst++; in_rst = 0;
      hit("rst");
      if (rst_apb) hit("rst_in_apb");
      if (rst_pend) hit("rst_irq_pending");
      if (rst_phase >= 2) hit("rst_mid_xfer");
    end
  endfunction

  function void write_axi(dma_axi_evt e);
    close_rst(e.cycle);
    case (e.kind)
      AX_AR, AX_AW: begin
        int unsigned end_off = {20'd0, e.addr[11:0]} + (e.len + 1) * 4;
        bit wr = (e.kind == AX_AW);
        burst_cg.sample(wr, e.len + 1, end_off == 4096, wr ? wfifo.size() : rfifo.size(), wr ? rfifo.size() : wfifo.size(),
                        e.wait_cyc, e.burst, e.size, end_off > 4096);
        n_burst++;
        if (end_off == 4096) hit("burst_4k_end");
        if (wr && wfifo.size() != 0) hit("aw_while_b");
        if (e.len == 15) hit("burst_16");
        if (wr) wfifo.push_back('{addr: e.addr, beats: e.len + 1, wlast_cyc: 0, ax_cyc: e.cycle});
        else    rfifo.push_back('{addr: e.addr, beats: e.len + 1, got: 0, ax_cyc: e.cycle, last_cyc: 0});
      end
      AX_R: if (rfifo.size()) begin
        resp_cg.sample(0, e.resp, rfifo[0].got, rfifo[0].beats, rd_region(rfifo[0].addr + rfifo[0].got * 4), e.wait_cyc, 0, e.id);
        n_resp++;
        // R timing: first beat -> latency from AR; later beats -> slave idle cycles since the previous beat
        if (rfifo[0].got == 0) timing_cg.sample(0, 1, 0, e.cycle - rfifo[0].ax_cyc);
        else timing_cg.sample(0, 0, sat_gap(e.cycle, rfifo[0].last_cyc, e.wait_cyc), 0);
        n_timing++;
        rfifo[0].last_cyc = e.cycle;
        if (e.wait_cyc != 0) hit("r_backpressure");
        if (e.resp != 0 && !e.last) hit("rd_err_mid");
        if (++rfifo[0].got == rfifo[0].beats || e.last) void'(rfifo.pop_front());
      end
      AX_W: if (w_idx < wfifo.size()) begin
        wbeat_cg.sample(e.strb, e.last, w_beat, wfifo[w_idx].beats, e.wait_cyc);
        n_wbeat++;
        // W timing (DUT): first beat -> lag from its AW (0 = AW and first W in one cycle);
        // later beats -> WVALID-low cycles since the previous beat of the burst
        if (w_beat == 0) timing_cg.sample(1, 1, 0, (e.cycle >= wfifo[w_idx].ax_cyc) ? e.cycle - wfifo[w_idx].ax_cyc : 0);
        else timing_cg.sample(1, 0, sat_gap(e.cycle, last_w_cyc, e.wait_cyc), 0);
        n_timing++;
        last_w_cyc = e.cycle;
        if (e.strb != 4'hF) hit("strb_tail");
        if (++w_beat == wfifo[w_idx].beats) begin wfifo[w_idx].wlast_cyc = e.cycle; w_idx++; w_beat = 0; end
      end
      AX_B: if (wfifo.size()) begin
        resp_cg.sample(1, e.resp, 0, 1, wr_region(wfifo[0].addr), e.wait_cyc,
                       (wfifo[0].wlast_cyc != 0) ? e.cycle - wfifo[0].wlast_cyc : 0, e.id);
        n_resp++;
        void'(wfifo.pop_front()); if (w_idx) w_idx--;
      end
      default: ;
    endcase
  endfunction

  // Scoreboard state at the first edge of a reset (dma_scoreboard::on_reset). Later reset edges
  // of the same pulse see the already-cleared state and are ignored.
  function void write_state(dma_state_evt s);
    if (!in_rst || rst_state_seen) return;
    rst_state_seen = 1;
    rst_pend = s.irq_pend_any;
    if (s.n_active == 0)          rst_phase = 0;
    else if (s.rd_out && s.wr_out) rst_phase = 4;
    else if (s.wr_out)            rst_phase = 3;
    else if (s.rd_out)            rst_phase = 2;
    else                          rst_phase = 1;
  endfunction

  function void write_apb(dma_apb_evt e);
    close_rst(e.cycle);
    reg_cg.sample(e.addr[7:0], e.addr[11:8] == 4'hF, e.write, e.addr[11:8], e.data, e.cycle - prev_apb_cyc);
    n_reg++;
    if (e.cycle - prev_apb_cyc == 2) hit("apb_b2b");
    if (e.write && e.addr[11:8] < N_CH && e.addr[7:0] == 8'h04 && e.data > MIB) hit("len_saturating");
    if (!e.write && e.addr[11:8] < N_CH && e.addr[7:0] == 8'h10 && e.data[0] && e.data[2:1] != 0) hit("status_busy_and_sticky");
    prev_apb_cyc = e.cycle;
  endfunction

  function void write_irq(dma_irq_evt e);
    bit [N_CH-1:0] rising = e.ch_irq & ~((e.cycle == prev_irq_cyc + 1) ? prev_ch_irq : '0);
    if (e.rst) begin
      if (!in_rst || e.cycle != rst_last + 1) begin
        close_rst(e.cycle);
        // In-flight state arrives from the scoreboard (write_state) when it processes this edge.
        in_rst = 1; rst_first = e.cycle; rst_state_seen = 0;
        rst_pend = 0; rst_phase = 0;
        rst_apb  = e.apb_busy;
        rfifo.delete(); wfifo.delete(); w_idx = 0; w_beat = 0;
      end
      rst_last = e.cycle;
      prev_ch_irq = '0;
      return;
    end
    close_rst(e.cycle);
    for (int c = 0; c < N_CH; c++) if (rising[c]) begin
      irqpin_cg.sample(c, $countones(rising), e.dma_irq);
      n_irqpin++;
      if ($countones(rising) > 1) hit("irq_multi");
      if (e.dma_irq) hit("dma_irq");
    end
    prev_ch_irq = e.ch_irq; prev_irq_cyc = e.cycle;
  endfunction

  function void check_phase(uvm_phase phase);
    foreach (cfg.req_cov[i])
      if (!hits.exists(cfg.req_cov[i]))
        `uvm_error("COV-REQ", $sformatf("required coverage event '%s' was not reached by this test", cfg.req_cov[i]))
  endfunction

  function void line(string name, int unsigned n, real pct);
    `uvm_info("FCOV", $sformatf("FCOV %-14s samples=%0d pct=%0.1f", name, n, pct), UVM_NONE)
  endfunction

  function void report_phase(uvm_phase phase);
    if (in_rst) close_rst(rst_last + 2);
    line("dma_xfer_cg",   n_xfer,   xfer_cg.get_inst_coverage());
    line("dma_arb_cg",    n_arb,    arb_cg.get_inst_coverage());
    line("dma_err_cg",    n_err,    err_cg.get_inst_coverage());
    line("dma_burst_cg",  n_burst,  burst_cg.get_inst_coverage());
    line("dma_wbeat_cg",  n_wbeat,  wbeat_cg.get_inst_coverage());
    line("dma_resp_cg",   n_resp,   resp_cg.get_inst_coverage());
    line("dma_reg_cg",    n_reg,    reg_cg.get_inst_coverage());
    line("dma_irq_cg",    n_irq,    irq_cg.get_inst_coverage());
    line("dma_irqpin_cg", n_irqpin, irqpin_cg.get_inst_coverage());
    line("dma_rst_cg",    n_rst,    rst_cg.get_inst_coverage());
    line("dma_timing_cg", n_timing, timing_cg.get_inst_coverage());
  endfunction
endclass
