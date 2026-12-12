// nic_seq_lib.sv - virtual sequences (started with a null sequencer; each item is sent
// to the initiator sequencer of its subordinate port). One sequence per test scenario.
//
// Address plan: port p uses M_BASE[m] + p * 4 GB (+ offset) in manager m's window, so
// concurrent writes from different ports never overlap. Target error regions inside each
// window (nic_pkg): addr[37:32] = 0x3F SLVERR, 0x3E per-beat SLVERR on reads, 0x3D target
// DECERR; 0xC0_0000_0000 and above are unmapped (fabric DECERR). TS-10 deliberately shares
// addresses between ports, one access at a time.

class nic_base_vseq extends uvm_sequence #(nic_txn);
  `uvm_object_utils(nic_base_vseq)
  nic_env env;
  int unsigned drain_timeout = 200000;

  function new(string name = "nic_base_vseq"); super.new(name); endfunction

  static function int max_size(int p); return $clog2(S_BYTES[p]); endfunction
  static function bit [39:0] rgn(int m, int p); return M_BASE[m] + (40'(p) << 32); endfunction
  static function bit [39:0] unmapped();
    bit [39:0] a = {2'b11, 6'($urandom_range(0, 63)), 32'($urandom)};
    return a & ~40'hFFF;
  endfunction

  // Largest legal INCR length (beats - 1) at addr: no 4 KB crossing, at most 256 beats.
  static function int max_incr_len(bit [39:0] addr, int size);
    longint unsigned nb = 1 << size;
    longint unsigned room = (4096 - ((addr & ~(nb - 1)) % 4096)) / nb;
    return (room > 256) ? 255 : int'(room) - 1;
  endfunction

  // Build a transaction with random data; strobes cover every valid byte unless
  // partial = 1 (random subset; occasionally an all-zero beat).
  function nic_txn mk(int p, bit w, bit [39:0] addr, int len, int size, nic_burst_e burst,
                      bit modifiable = 1, bit partial = 0, int id = -1);
    nic_txn t = nic_txn::type_id::create("t");
    t.port = p; t.is_write = w; t.addr = addr; t.size = size; t.burst = burst;
    if (burst == B_INCR) begin int mx = max_incr_len(addr, size); t.len = (len > mx) ? mx : len; end
    else t.len = len;
    t.id = (id < 0) ? $urandom_range(0, 15) : id;
    t.cache = 4'($urandom);
    t.cache[1] = modifiable;
    // Width-converted ports: WRAP / FIXED must be non-modifiable (MAS §9 constraint)
    if (S_BYTES[p] != M_BYTES && burst != B_INCR) t.cache[1] = 0;
    if (!t.cache[1]) t.cache[3:2] = 2'b00;                 // AXI A4.4: no reserved AxCACHE encodings
    t.prot = $urandom; t.qos = $urandom;
    t.lock = ($urandom_range(0, 15) == 0) && t.excl_ok();  // exclusives only in a legal A7.2.4 shape
    if (t.lock && S_BYTES[p] != M_BYTES) t.cache = {2'b00, 1'b0, t.cache[0]};   // unmerged (see nic_txn::post_randomize)
    t.aw_delay = 0; t.w_gap_max = 0;
    if (w) fill_w(t, partial);
    return t;
  endfunction

  // Random write data; strobes cover every valid byte of each beat unless partial = 1.
  function void fill_w(nic_txn t, bit partial);
    int p = t.port;
    begin
      t.wdata = new[t.len + 1]; t.wstrb = new[t.len + 1];
      for (int b = 0; b <= t.len; b++) begin
        bit [39:0] first; int cnt;
        beat_bytes(t.addr, t.len, t.size, t.burst, b, first, cnt);
        t.wdata[b] = {16{$urandom}};
        t.wstrb[b] = '0;
        for (int k = 0; k < cnt; k++) t.wstrb[b][(first + k) % S_BYTES[p]] = partial ? $urandom_range(0, 1) : 1'b1;
        // A partial beat may keep no strobe at all (legal, AXI A3.4.3: the beat writes nothing);
        // one in eight such beats does, the rest get their first byte back.
        if (t.wstrb[b] == 0 && !(partial && $urandom_range(0, 7) == 0)) t.wstrb[b][first % S_BYTES[p]] = 1'b1;
      end
    end
  endfunction

  // Constrained-random transaction (TS-09): nic_txn's constraint blocks (c_*) give the legal
  // AXI4 shape and the distributions; this adds the direction and the 4 KB page. Pages:
  //   shared = 0: the port's own 4 GB region of manager m (rgn), one of 256 pages
  //   shared = 1: a pool of 8 pages per manager shared by ALL ports, so different ports read and
  //               write the same bytes concurrently (the scoreboard's AMB-05 / AMB-08 rules decide
  //               which values are legal while writes overlap)
  //   m = -1: an unmapped page (DECERR); allow_err: 1 in 10 mapped pages moved to an error region.
  static function bit [39:0] shared_page(int m);
    return M_BASE[m] + 32'h0050_0000 + {$urandom_range(0, 7), 12'h000};
  endfunction
  function nic_txn rand_txn_c(int p, int m, bit w, bit allow_err = 0, bit shared = 0);
    nic_txn t = nic_txn::type_id::create("t");
    bit [39:0] page = (m < 0) ? unmapped() : shared ? shared_page(m) : rgn(m, p) + {$urandom_range(0, 255), 12'h000};
    if (allow_err && m >= 0 && $urandom_range(0, 9) == 0) begin
      int r3 = $urandom_range(0, 2);
      page[37:32] = (r3 == 0) ? RGN_SLVERR : (r3 == 1) ? RGN_BEAT_SLVERR : RGN_TGT_DECERR;
    end
    t.port = p; t.max_sz = max_size(p); t.adapted = (S_BYTES[p] != M_BYTES);
    if (!t.randomize() with { is_write == w; addr[39:12] == page[39:12]; })
      `uvm_fatal("SEQ-RAND", $sformatf("randomize() failed for port %0d page %010h (the constraints are always satisfiable: solver problem)", p, page))
    t.aw_delay = 0; t.w_gap_max = 0;
    if (w) fill_w(t, $urandom_range(0, 4) == 0);
    return t;
  endfunction

  // WSTRB chunk sweep (COV-WSTRB): 4-beat full-width INCR writes on port p whose beats are
  // all-full, full/empty 4-lane chunks (holes), every chunk partial, and no strobe at all,
  // then read back (the unstrobed bytes must keep their value, CHK-WSTRB-KEEP / CHK-RDATA).
  task strb_sweep(int p);
    nic_txn ws[$];
    for (int k = 0; k < 4; k++) begin
      nic_txn t = mk(p, 1, rgn(p % M_COUNT, p) + 32'h0030_0000 + k * 32'h1000, 3, max_size(p), B_INCR);
      foreach (t.wstrb[b]) for (int l = 0; l < S_BYTES[p]; l++)
        t.wstrb[b][l] = (k == 0) ? 1'b1 : (k == 1) ? ((l / 4) % 2 == 0) : (k == 2) ? (l % 4 != 0) : 1'b0;
      ws.push_back(t);
    end
    foreach (ws[i]) send(ws[i]);
    wait_idle();
    foreach (ws[i]) send(mk(p, 0, ws[i].addr, 3, max_size(p), B_INCR));
    wait_idle();
  endtask

  // A random legal transaction from port p to manager m (m = -1: unmapped address).
  function nic_txn rand_txn(int p, int m, bit w, bit allow_err = 0);
    int size = $urandom_range(0, 3) ? max_size(p) : $urandom_range(0, max_size(p));
    nic_burst_e burst;
    int len;
    bit [39:0] a;
    // Weighted picks written out by hand: Verilator 5.049 leaves a dangling internal
    // variable for a randcase nested in a case item and aborts the build.
    begin int w9 = $urandom_range(0, 8); burst = (w9 < 6) ? B_INCR : (w9 < 8) ? B_WRAP : B_FIXED; end   // 6:2:1
    a = (m < 0) ? unmapped() : rgn(m, p) + ({$urandom_range(0, 255), 12'h000}) + $urandom_range(0, 4095);
    if (allow_err && m >= 0 && $urandom_range(0, 9) == 0) begin
      int r3 = $urandom_range(0, 2);
      a[37:32] = (r3 == 0) ? RGN_SLVERR : (r3 == 1) ? RGN_BEAT_SLVERR : RGN_TGT_DECERR;
    end
    case (burst)
      B_WRAP:  begin len = (1 << $urandom_range(1, 4)) - 1; a = a & ~((40'd1 << size) - 1); end
      B_FIXED: len = $urandom_range(0, 15);
      default: begin                                          // 3:3:1:1
        int w8 = $urandom_range(0, 7);
        len = (w8 < 3) ? $urandom_range(0, 3) : (w8 < 6) ? $urandom_range(4, 31) : (w8 == 6) ? 255 : 15;
      end
    endcase
    if (burst != B_INCR || $urandom_range(0, 2) == 0) a = a & ~((40'd1 << size) - 1);
    return mk(p, w, a, len, size, burst, $urandom_range(0, 1), (w && $urandom_range(0, 4) == 0));
  endfunction

  task send(nic_txn t);
    start_item(t, -1, env.ini[t.port].sqr);
    finish_item(t);
  endtask

  task clk(int n = 1); repeat (n) @(posedge env.ctl.clk); endtask

  task wait_idle();
    int unsigned t0 = env.ctl.cycle;
    clk(2);
    while (env.sb.total_outstanding() != 0 || pending_items()) begin
      if (env.ctl.cycle - t0 > drain_timeout) begin
        `uvm_error("SEQ-TIMEOUT", $sformatf("%0d transactions still outstanding after %0d cycles", env.sb.total_outstanding(), drain_timeout))
        env.sb.dump_outstanding();
        return;
      end
      clk();
    end
  endtask

  // Items not yet finished at the subordinate port: still queued in a driver, or popped and
  // being presented (AxVALID / WVALID high, handshake not yet done). The second case matters
  // when the fabric forwards a request before its own AxREADY (AMB-09): the scoreboard parks
  // it, so it is not yet in the outstanding count.
  function bit pending_items();
    foreach (env.ini[p]) if (env.ini[p].drv.aw_q.size() || env.ini[p].drv.ar_q.size() || env.ini[p].drv.w_q.size()) return 1;
    foreach (env.ini[p]) if (env.ini[p].drv.vif.awvalid || env.ini[p].drv.vif.arvalid || env.ini[p].drv.vif.wvalid) return 1;
    return 0;
  endfunction

  task do_reset(int n = 3);
    @(posedge env.ctl.clk); #1 env.ctl.rst = 1;
    clk(n); #1 env.ctl.rst = 0;
    clk(2);
  endtask

  task body(); endtask
endclass

// TS-01 smoke: every port writes one burst to every manager and reads it back.
class nic_smoke_vseq extends nic_base_vseq;
  `uvm_object_utils(nic_smoke_vseq)
  function new(string name = "nic_smoke_vseq"); super.new(name); endfunction
  task body();
    for (int p = 0; p < S_COUNT; p++)
      for (int m = 0; m < M_COUNT; m++) send(mk(p, 1, rgn(m, p) + 32'h1000, 3, max_size(p), B_INCR));
    wait_idle();
    for (int p = 0; p < S_COUNT; p++)
      for (int m = 0; m < M_COUNT; m++) send(mk(p, 0, rgn(m, p) + 32'h1000, 3, max_size(p), B_INCR));
    wait_idle();
  endtask
endclass

// TS-02 routing: the full 6 x 3 matrix in both directions, the first and last address of
// every window, and the unmapped region (DECERR), one port at a time (MAS §6, §12.2).
class nic_route_vseq extends nic_base_vseq;
  `uvm_object_utils(nic_route_vseq)
  function new(string name = "nic_route_vseq"); super.new(name); endfunction
  task body();
    for (int p = 0; p < S_COUNT; p++) begin
      int nb = S_BYTES[p];
      for (int m = 0; m < M_COUNT; m++) begin
        bit [39:0] lo = M_BASE[m], hi = M_BASE[m] + WIN_SIZE - 4 * nb;
        send(mk(p, 1, lo, 3, max_size(p), B_INCR)); send(mk(p, 1, hi, 3, max_size(p), B_INCR));
        wait_idle();
        send(mk(p, 0, lo, 3, max_size(p), B_INCR)); send(mk(p, 0, hi, 3, max_size(p), B_INCR));
        send(mk(p, 0, rgn(m, p) + 32'h40000, $urandom_range(0, 7), max_size(p), B_INCR));
        wait_idle();
      end
      send(mk(p, 1, 40'hC0_0000_0000, 1, max_size(p), B_INCR));
      send(mk(p, 0, 40'hFF_FFFF_FFFF - 4 * nb + 1, 3, max_size(p), B_INCR));
      send(mk(p, 0, 40'hC0_0000_0000, 0, 0, B_INCR));
      send(mk(p, 1, unmapped(), 7, max_size(p), B_INCR));
      wait_idle();
    end
  endtask
endclass

// TS-03 bursts: INCR 1/2/16/256 beats, WRAP 2/4/8/16, FIXED 1/16, every legal AxSIZE,
// written then read back on every port (MAS §8.2, §12.2).
class nic_burst_vseq extends nic_base_vseq;
  `uvm_object_utils(nic_burst_vseq)
  function new(string name = "nic_burst_vseq"); super.new(name); endfunction
  task body();
    int incr_lens[] = '{0, 1, 15, 255};
    int wrap_lens[] = '{1, 3, 7, 15};
    int fixed_lens[] = '{0, 15};
    for (int p = 0; p < S_COUNT; p++) begin
      int m = p % M_COUNT;
      bit [39:0] base = rgn(m, p) + 32'h0010_0000;
      nic_txn ws[$];
      for (int s = 0; s <= max_size(p); s++) begin
        foreach (incr_lens[i])  ws.push_back(mk(p, 1, base + 32'h1000 * (ws.size() + 1), incr_lens[i], s, B_INCR));
        foreach (wrap_lens[i])  ws.push_back(mk(p, 1, base + 32'h1000 * (ws.size() + 1) + ((wrap_lens[i] + 1) << s) / 2, wrap_lens[i], s, B_WRAP, 0));
        foreach (fixed_lens[i]) ws.push_back(mk(p, 1, base + 32'h1000 * (ws.size() + 1), fixed_lens[i], s, B_FIXED, 0));
      end
      foreach (ws[i]) send(ws[i]);
      wait_idle();
      foreach (ws[i]) begin
        nic_txn r = mk(p, 0, ws[i].addr, ws[i].len, ws[i].size, ws[i].burst, ws[i].cache[1]);
        send(r);
      end
      wait_idle();
      strb_sweep(p);
    end
  endtask
endclass

// TS-04 width conversion (ports 2/3/4): unaligned start addresses, partial strobes,
// narrow sizes, modifiable full-width INCR (merged) and non-modifiable bursts (MAS §9).
class nic_width_vseq extends nic_base_vseq;
  `uvm_object_utils(nic_width_vseq)
  function new(string name = "nic_width_vseq"); super.new(name); endfunction
  task body();
    int ports[] = '{2, 3, 4};
    repeat (3) foreach (ports[i]) begin
      int p = ports[i];
      nic_txn ws[$];
      for (int k = 0; k < 24; k++) begin
        int m = $urandom_range(0, M_COUNT - 1);
        int size = (k % 3 == 0) ? $urandom_range(0, max_size(p)) : max_size(p);
        bit [39:0] a = rgn(m, p) + 32'h0020_0000 + 32'h1000 * k + ((k % 2) ? $urandom_range(1, 63) : 0);
        ws.push_back(mk(p, 1, a, $urandom_range(0, 20), size, B_INCR, k % 4 != 3, k % 3 == 1));
      end
      // Directed: a burst whose LAST beat carries no strobe, and a single-beat write with no
      // strobe at all (both legal, AXI A3.4.3: the beat writes nothing). The random partial
      // beats above reach this only by chance; nic_strb_cg.x_shape_last needs none x last.
      for (int k = 24; k < 26; k++) begin
        int m = $urandom_range(0, M_COUNT - 1);
        nic_txn z = mk(p, 1, rgn(m, p) + 32'h0020_0000 + 32'h1000 * k, (k == 24) ? 3 : 0,
                       max_size(p), B_INCR, k == 24);
        z.wstrb[z.len] = '0;
        ws.push_back(z);
      end
      foreach (ws[k]) send(ws[k]);
      wait_idle();
      foreach (ws[k]) send(mk(p, 0, ws[k].addr, ws[k].len, ws[k].size, B_INCR, ws[k].cache[1]));
      wait_idle();
      // the same lines read through a full-width port: data must be byte-exact (§9)
      foreach (ws[k]) send(mk(0, 0, ws[k].addr & ~40'h3F, 1, 6, B_INCR));
      wait_idle();
    end
  endtask
endclass

// TS-05 IDs: the same 4-bit ID from every port to one manager at once; many IDs from one
// port; several outstanding transactions with one ID (MAS §8.3, §10).
class nic_id_vseq extends nic_base_vseq;
  `uvm_object_utils(nic_id_vseq)
  function new(string name = "nic_id_vseq"); super.new(name); endfunction
  task body();
    for (int m = 0; m < M_COUNT; m++) begin
      repeat (4) for (int p = 0; p < S_COUNT; p++) begin
        send(mk(p, 1, rgn(m, p) + 32'h0030_0000 + $urandom_range(0, 255) * 64, $urandom_range(0, 7), max_size(p), B_INCR, 1, 0, 5));
        send(mk(p, 0, rgn(m, p) + 32'h0031_0000 + $urandom_range(0, 255) * 64, $urandom_range(0, 7), max_size(p), B_INCR, 1, 0, 5));
      end
      wait_idle();
    end
    for (int p = 0; p < S_COUNT; p++) begin
      for (int id = 0; id < 16; id++) begin
        send(mk(p, 0, rgn(id % M_COUNT, p) + 32'h0032_0000 + id * 32'h1000, $urandom_range(0, 15), max_size(p), B_INCR, 1, 0, id));
        send(mk(p, 1, rgn(id % M_COUNT, p) + 32'h0033_0000 + id * 32'h1000, $urandom_range(0, 15), max_size(p), B_INCR, 1, 0, id));
      end
      repeat (6) send(mk(p, 0, rgn($urandom_range(0, 2), p) + 32'h0034_0000, $urandom_range(0, 3), max_size(p), B_INCR, 1, 0, 9));
      wait_idle();
    end
    // Same-ID and other-ID transactions outstanding together (COV-RESP x_same_diff *_x_many),
    // within the fabric's limits (two IDs per direction per port, S_THREADS = 2; four per
    // manager and direction, M_ISSUE = 4): per port, two 16-beat writes with ID 7 to one
    // manager and four with ID 3 to another, and four reads with ID 5 and four with ID 9 likewise.
    // Responses return with 0, 1 or 2-3 same-ID and 4+ other-ID transactions still open.
    for (int p = 0; p < S_COUNT; p++) begin
      for (int k = 0; k < 4; k++) begin
        if (k < 2) send(mk(p, 1, rgn(0, p) + 32'h0035_0000 + k * 32'h1000, 15, max_size(p), B_INCR, 1, 0, 7));   // two deep: one same-ID left open
        send(mk(p, 1, rgn(1, p) + 32'h0035_0000 + k * 32'h1000, 15, max_size(p), B_INCR, 1, 0, 3));
        send(mk(p, 0, rgn(2, p) + 32'h0035_0000 + k * 32'h1000, 15, max_size(p), B_INCR, 1, 0, 5));
        send(mk(p, 0, rgn(0, p) + 32'h0038_0000 + k * 32'h1000, 15, max_size(p), B_INCR, 1, 0, 9));
      end
      wait_idle();
    end
  endtask
endclass

// TS-06 errors: target SLVERR and unmapped DECERR mixed into legal streams on all ports;
// only the erroring transaction is affected (MAS §8.4, §12.3).
class nic_err_vseq extends nic_base_vseq;
  `uvm_object_utils(nic_err_vseq)
  function new(string name = "nic_err_vseq"); super.new(name); endfunction
  task body();
    // REQ-RT-04: on every port, a DECERR write and a DECERR read, each followed by mapped
    // traffic once the error has completed. A fabric that mis-counts the DECERR stalls here.
    for (int p = 0; p < S_COUNT; p++) begin
      int m = p % M_COUNT;
      send(mk(p, 1, 40'hC0_0000_0000, 1, max_size(p), B_INCR)); wait_idle();
      send(mk(p, 1, rgn(m, p) + 32'h0010_0000, 1, max_size(p), B_INCR)); send(mk(p, 0, rgn(m, p) + 32'h0010_0000, 1, max_size(p), B_INCR)); wait_idle();
      send(mk(p, 0, 40'hFF_0000_0000, 2, max_size(p), B_INCR)); wait_idle();
      send(mk(p, 0, rgn(m, p) + 32'h0010_0000, 1, max_size(p), B_INCR)); send(mk(p, 1, rgn(m, p) + 32'h0010_0040, 0, max_size(p), B_INCR)); wait_idle();
    end
    // REQ-RT-05 / BUG-009: on every port, a long mapped burst immediately followed by an unmapped
    // access with the SAME ID, both directions. AXI A5.3 / A6.2 keep same-ID responses in issue
    // order, so the fabric's DECERR must wait for the target's response (CHK-DECERR-ORDER).
    for (int p = 0; p < S_COUNT; p++) begin
      int m = (p + 1) % M_COUNT;
      int id = $urandom_range(0, 15);
      send(mk(p, 0, rgn(m, p) + 32'h0020_0000, 15, max_size(p), B_INCR, 1, 0, id));
      send(mk(p, 0, 40'hC4_0000_0000, 0, max_size(p), B_INCR, 1, 0, id));
      send(mk(p, 1, rgn(m, p) + 32'h0020_1000, 15, max_size(p), B_INCR, 1, 0, id));
      send(mk(p, 1, 40'hC8_0000_0000, 0, max_size(p), B_INCR, 1, 0, id));
      wait_idle();
    end
    repeat (6) begin
      for (int p = 0; p < S_COUNT; p++) begin
        int m = $urandom_range(0, 2);
        send(rand_txn(p, m, $urandom_range(0, 1)));
        send(mk(p, $urandom_range(0, 1), rgn(m, p) | (40'(RGN_SLVERR) << 32), $urandom_range(0, 7), max_size(p), B_INCR));     // SLVERR
        send(rand_txn(p, -1, $urandom_range(0, 1)));                                                                           // fabric DECERR
        send(mk(p, $urandom_range(0, 1), rgn(m, p) | (40'(RGN_TGT_DECERR) << 32), $urandom_range(0, 3), max_size(p), B_INCR)); // target DECERR
        // per-beat SLVERR: a read spanning several 64-byte lines, odd lines answer SLVERR
        send(mk(p, 0, (rgn(m, p) | (40'(RGN_BEAT_SLVERR) << 32)) + 32'h1000 * $urandom_range(0, 15),
                (256 / S_BYTES[p]) - 1, max_size(p), B_INCR));
        send(mk(p, 1, (rgn(m, p) | (40'(RGN_BEAT_SLVERR) << 32)) + 32'h1000 * $urandom_range(0, 15), $urandom_range(0, 7), max_size(p), B_INCR));
        send(rand_txn(p, m, $urandom_range(0, 1)));
      end
      wait_idle();
    end
    // Target DECERR on long bursts in both directions (COV-ERR x_class_beats target_decerr x long_burst)
    for (int p = 0; p < S_COUNT; p++) begin
      send(mk(p, 0, rgn(p % M_COUNT, p) | (40'(RGN_TGT_DECERR) << 32), 31, max_size(p), B_INCR));
      send(mk(p, 1, (rgn(p % M_COUNT, p) | (40'(RGN_TGT_DECERR) << 32)) + 32'h1000, 31, max_size(p), B_INCR));
      wait_idle();
    end
  endtask
endclass

// TS-07 concurrency and throughput: all six ports active together, the reference flows of
// MAS §7 (flows 3-5 contend on M1), back-to-back requests with no idle cycles.
class nic_stress_vseq extends nic_base_vseq;
  `uvm_object_utils(nic_stress_vseq)
  int unsigned rounds = 4;
  function new(string name = "nic_stress_vseq"); super.new(name); endfunction
  task body();
    repeat (rounds) begin
      // MAS §7 burst patterns: flows 1/2 "512-byte bursts following a 64-byte transfer" and flow 6
      // "4096-byte bursts following a 64-byte transfer": k = 0 is the leading 64-byte transfer,
      // k = 1..7 the 512-byte (8 x 64 B) / 4096-byte (64 x 64 B) bursts. Flow 3 alternates write
      // and read ("interleaved read/write"), flows 4/5 are 64-byte writes / reads at 256 bits.
      for (int k = 0; k < 8; k++) begin
        send(mk(0, 1, rgn(0, 0) + 32'h0040_0000 + k * 32'h1000, (k == 0) ? 0 : 7, 6, B_INCR));    // flow 1: S0 -> M0
        send(mk(1, 1, rgn(0, 1) + 32'h0040_0000 + k * 32'h1000, (k == 0) ? 0 : 7, 6, B_INCR));    // flow 2: S1 -> M0
        send(mk(2, k % 2 == 0, rgn(1, 2) + 32'h0040_0000 + k * 64, 3, 4, B_INCR));                // flow 3: S2 <-> M1, 64 B
        send(mk(3, 1, rgn(1, 3) + 32'h0040_0000 + k * 64, 1, 5, B_INCR));                         // flow 4: S3 -> M1
        send(mk(4, 0, rgn(1, 4) + 32'h0040_0000 + k * 64, 1, 5, B_INCR));                         // flow 5: S4 <- M1
        send(mk(5, 0, rgn(2, 5) + 32'h0040_0000 + k * 32'h1000, (k == 0) ? 0 : 63, 6, B_INCR));   // flow 6: S5 <- M2
      end
      for (int p = 0; p < S_COUNT; p++) repeat (6) send(rand_txn(p, $urandom_range(0, 2), $urandom_range(0, 1)));
      wait_idle();
    end
  endtask
endclass

// TS-07d throughput (MAS §12.3 "back-to-back max-length bursts with zero idle", §12.5 bandwidth),
// in two phases against ideal targets (nic_tput_test):
//   (a) single port: S0 alone streams eight full-width 4 KB INCR bursts (64 beats x 64 bytes, one
//       4 KB page each, AXI A3.4.1) to M0, four writes then four reads, back to back with zero idle
//       (aw_delay 0, no W gaps): the fabric's best case for one 512-bit port, no contention.
//   (b) all ports: four 256-beat INCR bursts per port (AxSIZE = 4, 16 bytes: one 4 KB page, legal
//       on every port), every port at once, writes then reads: max-length bursts under contention.
// The PERF-PHASE lines report utilisation per phase and port; nic_tput_test's floor (cfg.min_util,
// judged on phase "single") fails the run if port 0 streaming alone falls below the regression floor.
class nic_tput_vseq extends nic_base_vseq;
  `uvm_object_utils(nic_tput_vseq)
  function new(string name = "nic_tput_vseq"); super.new(name); endfunction
  task body();
    env.sb.perf_phase = "single";
    for (int w = 1; w >= 0; w--) begin                          // (a) single port, full width
      for (int k = 0; k < 4; k++) send(mk(0, w, rgn(0, 0) + 32'h0068_0000 + k * 32'h1000, 63, 6, B_INCR));
      wait_idle();
    end
    env.sb.perf_phase = "all_ports";
    for (int w = 1; w >= 0; w--) begin                          // (b) all ports, 256 beats
      for (int k = 0; k < 4; k++)
        for (int p = 0; p < S_COUNT; p++) send(mk(p, w, rgn(p % M_COUNT, p) + 32'h0070_0000 + k * 32'h1000, 255, 4, B_INCR));
      wait_idle();
    end
    env.sb.perf_phase = "";
  endtask
endclass

// TS-07c arbitration: all six subordinate ports issue back-to-back single-beat requests to
// the same manager (M1), first writes, then reads, then both at once, with a zero-latency,
// always-ready target, so every port keeps requesting while it waits. This is the contention
// the round-robin bound needs (MAS §11, REQ-ARB-01, AMB-11): A_ARB_RR_BOUND (nic_xbar_sva)
// fails if any waiting port sees more than PORTS-1 acknowledged grants to other ports, which
// is what a fixed-priority arbiter does to the high-numbered ports here (mutant M5).
// C_ARB_ALL covers all six ports requesting in the same cycle.
class nic_arb_vseq extends nic_base_vseq;
  `uvm_object_utils(nic_arb_vseq)
  int unsigned n_per_port = 24;
  function new(string name = "nic_arb_vseq"); super.new(name); endfunction
  task body();
    for (int phase = 0; phase < 3; phase++) begin
      for (int k = 0; k < n_per_port; k++)
        for (int p = 0; p < S_COUNT; p++) begin
          bit w = (phase == 0) ? 1 : (phase == 1) ? 0 : ((k + p) % 2 == 0);
          send(mk(p, w, rgn(1, p) + 32'h0080_0000 + k * 64, 0, max_size(p), B_INCR));
        end
      wait_idle();
    end
  endtask
endclass

// TS-08 reset: reset asserted with traffic in flight on every port; afterwards no orphan
// responses and normal traffic completes (MAS §5.4, §12.3).
class nic_reset_vseq extends nic_base_vseq;
  `uvm_object_utils(nic_reset_vseq)
  function new(string name = "nic_reset_vseq"); super.new(name); endfunction
  task body();
    repeat (4) begin
      for (int p = 0; p < S_COUNT; p++) begin
        repeat (3) begin
          nic_txn t = rand_txn(p, $urandom_range(0, 7) ? $urandom_range(0, 2) : -1, $urandom_range(0, 1), 1);
          t.w_gap_max = $urandom_range(0, 3);      // long W bursts with gaps: reset lands mid-burst
          send(t);
        end
        send(mk(p, 1, rgn(p % M_COUNT, p) | (40'(RGN_SLVERR) << 32), 7, max_size(p), B_INCR));   // error responses in flight
        send(mk(p, 0, 40'hC0_0000_0000 + (40'(p) << 20), 3, max_size(p), B_INCR));
        send(mk(p, 1, 40'hC0_0008_0000 + (40'(p) << 20), 5, max_size(p), B_INCR));   // DECERR write: W beats dropped in flight (BUG-006)
      end
      clk($urandom_range(3, 60));
      do_reset($urandom_range(1, 4));
      for (int p = 0; p < S_COUNT; p++) repeat (3) send(rand_txn(p, $urandom_range(0, 2), $urandom_range(0, 1)));
      wait_idle();
    end
    // Reset with each mix of outstanding writes and reads (COV-RST x_wr_rd): none / 2 / 6 of
    // each, 16-beat bursts spread over the ports, reset a few cycles after they are issued.
    begin
      int ns[3] = '{0, 2, 6};
      foreach (ns[a]) foreach (ns[b]) if (ns[a] + ns[b] != 0) begin
        for (int i = 0; i < ns[a]; i++)
          send(mk(i % S_COUNT, 1, rgn(i % M_COUNT, i % S_COUNT) + 32'h0036_0000 + i * 32'h1000, 15, max_size(i % S_COUNT), B_INCR));
        for (int i = 0; i < ns[b]; i++)
          send(mk((i + 3) % S_COUNT, 0, rgn(i % M_COUNT, (i + 3) % S_COUNT) + 32'h0037_0000 + i * 32'h1000, 15, max_size((i + 3) % S_COUNT), B_INCR));
        clk(6);
        do_reset(2);
        for (int p = 0; p < S_COUNT; p++) send(rand_txn(p, $urandom_range(0, 2), $urandom_range(0, 1)));
        wait_idle();
      end
    end
    // COV-RST x_rmid_err corners: (a) error responses owed but no read in progress - SLVERR writes
    // only, reset 3 cycles after issue; (b) a read burst cut part-way with no error owed - 64-beat
    // OKAY reads on the 512-bit ports only, reset once their data is streaming.
    for (int p = 0; p < S_COUNT; p++)
      send(mk(p, 1, rgn(p % M_COUNT, p) | (40'(RGN_SLVERR) << 32) | 40'h0038_0000, 3, max_size(p), B_INCR));
    clk(3);
    do_reset(2);
    wait_idle();
    send(mk(0, 0, rgn(0, 0) + 32'h0039_0000, 63, 6, B_INCR));
    send(mk(5, 0, rgn(2, 5) + 32'h0039_0000, 63, 6, B_INCR));
    clk(30);
    do_reset(2);
    for (int p = 0; p < S_COUNT; p++) send(rand_txn(p, $urandom_range(0, 2), $urandom_range(0, 1)));
    wait_idle();
  endtask
endclass

// TS-09 random: random legal traffic on random port subsets, all burst types and sizes,
// errors, random back-pressure on both sides.
class nic_random_vseq extends nic_base_vseq;
  `uvm_object_utils(nic_random_vseq)
  int unsigned rounds = 16;
  bit          resets = 1;          // occasionally assert reset with random traffic in flight
  int unsigned min_margin = 10;     // checked requests per direction above the floor before the rounds may stop
  function new(string name = "nic_random_vseq"); super.new(name); endfunction
  task body();
    bit shared = $urandom_range(0, 1);   // per seed: per-port pages or the cross-port shared pool
    int unsigned r = 0, n_w = 0, n_r = 0;
    `uvm_info("SEQ", $sformatf("TS-09 knobs: rounds=%0d (min) shared_pool=%0b resets=%0b", rounds, shared, resets), UVM_NONE)
    // At least `rounds` rounds, then more until the scoreboard has checked the test's CHK-NONVACUOUS
    // floors plus min_margin in each direction (requests flushed by a reset are never checked), at
    // most 4x rounds. The seed sweep found a seed (10) whose 16 rounds left only 34 writes checked.
    while (r < rounds || ((env.sb.n_wr < env.cfg.min_wr + min_margin || env.sb.n_rd < env.cfg.min_rd + min_margin)
                          && r < 4 * rounds)) begin
      bit [S_COUNT-1:0] act = $urandom_range(1, 63);
      r++;
      for (int p = 0; p < S_COUNT; p++) if (act[p]) repeat ($urandom_range(1, 8)) begin
        nic_txn t = rand_txn_c(p, $urandom_range(0, 9) ? $urandom_range(0, 2) : -1, $urandom_range(0, 1), 1, shared);
        t.aw_delay = $urandom_range(0, 1) ? 0 : $urandom_range(1, 5);
        t.w_gap_max = $urandom_range(0, 2);
        if (t.is_write) n_w++; else n_r++;
        send(t);
      end
      if (resets && $urandom_range(0, 9) == 0) begin clk($urandom_range(1, 30)); do_reset($urandom_range(1, 3)); end
      else if ($urandom_range(0, 1)) wait_idle(); else clk($urandom_range(0, 40));
    end
    `uvm_info("SEQ", $sformatf("TS-09: %0d rounds, %0d writes and %0d reads issued, %0d / %0d checked so far", r, n_w, n_r, env.sb.n_wr, env.sb.n_rd), UVM_NONE)
    wait_idle();
  endtask
endclass

// TS-10 exclusive access (AXI A7.2, MAS §8 pass-through of AxLOCK and of EXOKAY): on every
// port and every manager:
//   a) exclusive read then exclusive write of the same legal shape and ID: both EXOKAY, the
//      write updates memory, read back;
//   b) exclusive read, a normal write to the same bytes from another port, exclusive write:
//      the target refuses (OKAY) and memory keeps the other port's data;
//   c) exclusive write with no reservation: OKAY, no update;
//   d) exclusive accesses to an error region and to the unmapped region: SLVERR / DECERR.
class nic_excl_vseq extends nic_base_vseq;
  `uvm_object_utils(nic_excl_vseq)
  function new(string name = "nic_excl_vseq"); super.new(name); endfunction

  // A legal exclusive shape for port p: power-of-two total of at most 128 bytes, <= 16 beats.
  function nic_txn excl(int p, bit w, bit [39:0] a, int beats, int id);
    nic_txn t = mk(p, w, a, beats - 1, max_size(p), B_INCR, 0, 0, id);
    t.lock = 1;
    return t;
  endfunction

  task body();
    for (int p = 0; p < S_COUNT; p++)
      for (int m = 0; m < M_COUNT; m++) begin
        int beats = (S_BYTES[p] == 64) ? 2 : (S_BYTES[p] == 32) ? 4 : 8;   // 128 bytes
        int id = $urandom_range(0, 15);
        int q = (p + 1) % S_COUNT;
        bit [39:0] a = rgn(m, p) + 32'h0050_0000 + 32'h1000 * $urandom_range(0, 63);
        nic_txn n;
        // a) granted exclusive pair
        send(excl(p, 0, a, beats, id)); wait_idle();
        send(excl(p, 1, a, beats, id)); wait_idle();
        send(mk(p, 0, a, beats - 1, max_size(p), B_INCR)); wait_idle();
        // b) reservation broken by another port's write to the same bytes
        send(excl(p, 0, a, beats, id)); wait_idle();
        n = mk(q, 1, a, (128 / S_BYTES[q]) - 1, max_size(q), B_INCR); n.lock = 0; send(n); wait_idle();
        send(excl(p, 1, a, beats, id)); wait_idle();
        send(mk(p, 0, a, beats - 1, max_size(p), B_INCR)); wait_idle();
        // c) no reservation at all (different ID)
        send(excl(p, 1, a + 32'h80, beats, (id + 1) % 16)); wait_idle();
        // d) exclusive to an error region and to the unmapped region
        send(excl(p, $urandom_range(0, 1), (rgn(m, p) | (40'(RGN_SLVERR) << 32)) + 32'h80, beats, id));
        send(excl(p, $urandom_range(0, 1), 40'hC0_0000_0000 + (40'(p) << 12), beats, id));
        wait_idle();
      end
    // concurrent exclusive pairs on all ports at once, different IDs per port
    repeat (4) begin
      for (int p = 0; p < S_COUNT; p++) begin
        int beats = (S_BYTES[p] == 64) ? 1 : (S_BYTES[p] == 32) ? 2 : 4;   // 64 bytes
        bit [39:0] a = rgn($urandom_range(0, 2), p) + 32'h0060_0000 + 32'h40 * $urandom_range(0, 255);
        send(excl(p, 0, a, beats, p));
        send(excl(p, 1, a, beats, p));       // may be granted or refused: either is checked against the target's answer
      end
      wait_idle();
    end
  endtask
endclass

// TS-05b R interleaving (AXI A5.3): the targets interleave R beats of different IDs beat by
// beat. Several multi-beat reads with distinct IDs from one port to one manager, on every
// port; same-ID reads keep their order, every beat is routed and checked individually.
class nic_ilv_vseq extends nic_base_vseq;
  `uvm_object_utils(nic_ilv_vseq)
  function new(string name = "nic_ilv_vseq"); super.new(name); endfunction
  task body();
    repeat (4)
      for (int m = 0; m < M_COUNT; m++) begin
        for (int p = 0; p < S_COUNT; p++)
          for (int id = 0; id < 6; id++) begin
            bit [39:0] a = rgn(m, p) + 32'h0070_0000 + 32'h1000 * (id * 4 + $urandom_range(0, 3));
            send(mk(p, 0, a, $urandom_range(3, 15), max_size(p), B_INCR, 1, 0, id));
            if (id % 3 == 0) send(mk(p, 0, a + 32'h800, $urandom_range(1, 7), max_size(p), B_INCR, 1, 0, id));   // same ID behind it
          end
        for (int p = 0; p < S_COUNT; p++) send(mk(p, 1, rgn(m, p) + 32'h0078_0000 + 32'h1000 * $urandom_range(0, 23), 3, max_size(p), B_INCR));   // disjoint from the reads
        wait_idle();
      end
  endtask
endclass

// TS-05c outstanding depth (MAS §8.3, §12.2 "max outstanding per port"):
//  a) direct ports 0/1/5: 16 back-to-back single-beat requests per direction with two IDs to two
//     managers (both ID threads busy) while the targets answer late and the initiator holds
//     BREADY / RREADY, so the port fills to its effective limit S_THREADS x M_ISSUE = 8
//     (C_XB_CNT_EFF_LIMIT, COV-OUT rd/wr_eff_limit; AMB-13 explains why S_ACCEPT = 16 is unreachable);
//  b) adapted ports 2/3/4: back-to-back pairs per direction, so the second request is held off by
//     the one-write / one-read limit (A_ONE_WR_OUT / A_ONE_RD_OUT, C_ONE_*_HELD, COV-OUT at_limit);
//  c) every port: writes and reads to one manager interleaved, so reads are accepted under
//     outstanding writes and complete ahead of them and vice versa (COV-OUT x_dir_opp, x_dir_xdir);
//  e) ports 0/1/5: eight writes against held BREADY, then four reads (x_dir_opp rd_x_many).
class nic_out_vseq extends nic_base_vseq;
  `uvm_object_utils(nic_out_vseq)
  function new(string name = "nic_out_vseq"); super.new(name); endfunction
  task body();
    int dp[3] = '{0, 1, 5};
    int ap[3] = '{2, 3, 4};
    env.sb.perf_phase = "out_a";                 // each phase is its own window: nic_out_test judges it
    foreach (dp[i]) for (int w = 1; w >= 0; w--) begin
      for (int k = 0; k < 16; k++)
        send(mk(dp[i], w, rgn(k % 2, dp[i]) + 32'h0060_0000 + k * 64, 0, 6, B_INCR, 1, 0, 1 + k % 2));
      wait_idle();
    end
    env.sb.perf_phase = "out_b";
    foreach (ap[i]) for (int w = 1; w >= 0; w--) begin
      for (int k = 0; k < 6; k++)
        send(mk(ap[i], w, rgn(k % M_COUNT, ap[i]) + 32'h0061_0000 + k * 64, 1, max_size(ap[i]), B_INCR));
      wait_idle();
    end
    env.sb.perf_phase = "out_c";
    for (int p = 0; p < S_COUNT; p++) begin
      for (int k = 0; k < 8; k++) send(mk(p, k % 2, rgn(p % M_COUNT, p) + 32'h0062_0000 + k * 32'h100, 3, max_size(p), B_INCR));
      wait_idle();
    end
    // (d) the S_ACCEPT = 16 accept limit (AMB-13): mapped requests fill both ID threads to the
    // effective limit of 8 (IDs 1/2 to managers 0/1), and decode-error requests with other IDs
    // (unmapped window, no thread booked: AC_XB_THR_UNBOOKED) stack on top, against slow targets
    // and held B/R READY. Attempts C_XB_CNT_FULL; the single DECERR response register serialises the
    // decode errors, so the counter peaks at 9 (C_XB_CNT_LVL_09, AMB-13), exercising A_XB_THR_EQ with
    // unbooked starts and A_XB_CNT_OVERFLOW at the deepest reachable level.
    env.sb.perf_phase = "out_d";
    foreach (dp[i]) for (int w = 1; w >= 0; w--) begin
      for (int k = 0; k < 8; k++)
        send(mk(dp[i], w, rgn(k % 2, dp[i]) + 32'h0063_0000 + k * 64, 0, 6, B_INCR, 1, 0, 1 + k % 2));
      for (int k = 0; k < 10; k++)
        send(mk(dp[i], w, 40'hC0_0000_0000 + 32'h0063_0000 + k * 64, 0, 6, B_INCR, 1, 0, 3 + k % 12));
      wait_idle();
    end
    // (e) reads under a deep write backlog (COV-OUT x_dir_opp rd_x_many): on ports 0/1/5, eight
    // single-beat writes (IDs 1/2 to managers 0/1, both ID threads) against held BREADY, then four
    // reads to other addresses, so each read is accepted with four or more writes still outstanding.
    env.sb.perf_phase = "out_e";
    foreach (dp[i]) begin
      for (int k = 0; k < 8; k++)
        send(mk(dp[i], 1, rgn(k % 2, dp[i]) + 32'h0064_0000 + k * 64, 0, 6, B_INCR, 1, 0, 1 + k % 2));
      for (int k = 0; k < 4; k++)
        send(mk(dp[i], 0, rgn(k % 2, dp[i]) + 32'h0065_0000 + k * 64, 0, 6, B_INCR, 1, 0, 1 + k % 2));
      wait_idle();
    end
    env.sb.perf_phase = "";
  endtask
endclass
