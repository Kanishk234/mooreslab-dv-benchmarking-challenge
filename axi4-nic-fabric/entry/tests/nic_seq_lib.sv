// nic_seq_lib.sv - virtual sequences (started with a null sequencer; each item is sent
// to the initiator sequencer of its subordinate port). One sequence per test scenario.
//
// Address plan: port p uses M_BASE[m] + p * 4 GB (+ offset) in manager m's window, so
// concurrent writes from different ports never overlap. The SLVERR region is
// addr[37:32] = 0x3F inside each window; 0xC0_0000_0000 and above are unmapped.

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
  // partial = 1 (random subset, at least one byte per beat).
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
    t.prot = $urandom; t.qos = $urandom; t.lock = ($urandom_range(0, 15) == 0);
    t.aw_delay = 0; t.w_gap_max = 0;
    if (w) begin
      t.wdata = new[t.len + 1]; t.wstrb = new[t.len + 1];
      for (int b = 0; b <= t.len; b++) begin
        bit [39:0] first; int cnt;
        beat_bytes(t.addr, t.len, t.size, t.burst, b, first, cnt);
        t.wdata[b] = {16{$urandom}};
        t.wstrb[b] = '0;
        for (int k = 0; k < cnt; k++) t.wstrb[b][(first + k) % S_BYTES[p]] = partial ? $urandom_range(0, 1) : 1'b1;
        if (t.wstrb[b] == 0) t.wstrb[b][first % S_BYTES[p]] = 1'b1;
      end
    end
    return t;
  endfunction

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
    if (allow_err && m >= 0 && $urandom_range(0, 9) == 0) a[37:32] = 6'h3F;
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

  function bit pending_items();
    foreach (env.ini[p]) if (env.ini[p].drv.aw_q.size() || env.ini[p].drv.ar_q.size() || env.ini[p].drv.w_q.size()) return 1;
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
    repeat (6) begin
      for (int p = 0; p < S_COUNT; p++) begin
        int m = $urandom_range(0, 2);
        send(rand_txn(p, m, $urandom_range(0, 1)));
        send(mk(p, $urandom_range(0, 1), rgn(m, p) | (40'h3F << 32), $urandom_range(0, 7), max_size(p), B_INCR));   // SLVERR
        send(rand_txn(p, -1, $urandom_range(0, 1)));                                                                // DECERR
        send(rand_txn(p, m, $urandom_range(0, 1)));
      end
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
      for (int k = 0; k < 8; k++) begin
        send(mk(0, 1, rgn(0, 0) + 32'h0040_0000 + k * 32'h1000, 0, 6, B_INCR));                  // flow 1: S0 -> M0, 64 B writes
        send(mk(1, 1, rgn(0, 1) + 32'h0040_0000 + k * 32'h1000, 0, 6, B_INCR));                  // flow 2: S1 -> M0
        send(mk(2, $urandom_range(0, 1), rgn(1, 2) + 32'h0040_0000 + k * 64, 3, 4, B_INCR));      // flow 3: S2 <-> M1, 64 B
        send(mk(3, 1, rgn(1, 3) + 32'h0040_0000 + k * 64, 1, 5, B_INCR));                         // flow 4: S3 -> M1
        send(mk(4, 0, rgn(1, 4) + 32'h0040_0000 + k * 64, 1, 5, B_INCR));                         // flow 5: S4 <- M1
        send(mk(5, 0, rgn(2, 5) + 32'h0040_0000 + k * 32'h1000, 63, 6, B_INCR));                  // flow 6: S5 <- M2, 4 KB
      end
      for (int p = 0; p < S_COUNT; p++) repeat (6) send(rand_txn(p, $urandom_range(0, 2), $urandom_range(0, 1)));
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
    repeat (3) begin
      for (int p = 0; p < S_COUNT; p++) repeat (4) send(rand_txn(p, $urandom_range(0, 2), $urandom_range(0, 1)));
      clk($urandom_range(5, 60));
      do_reset($urandom_range(1, 4));
      for (int p = 0; p < S_COUNT; p++) repeat (3) send(rand_txn(p, $urandom_range(0, 2), $urandom_range(0, 1)));
      wait_idle();
    end
  endtask
endclass

// TS-09 random: random legal traffic on random port subsets, all burst types and sizes,
// errors, random back-pressure on both sides.
class nic_random_vseq extends nic_base_vseq;
  `uvm_object_utils(nic_random_vseq)
  int unsigned rounds = 10;
  function new(string name = "nic_random_vseq"); super.new(name); endfunction
  task body();
    repeat (rounds) begin
      bit [S_COUNT-1:0] act = $urandom_range(1, 63);
      for (int p = 0; p < S_COUNT; p++) if (act[p]) repeat ($urandom_range(1, 8)) begin
        nic_txn t = rand_txn(p, $urandom_range(0, 9) ? $urandom_range(0, 2) : -1, $urandom_range(0, 1), 1);
        t.aw_delay = $urandom_range(0, 1) ? 0 : $urandom_range(1, 5);
        t.w_gap_max = $urandom_range(0, 2);
        send(t);
      end
      if ($urandom_range(0, 1)) wait_idle(); else clk($urandom_range(0, 40));
    end
    wait_idle();
  endtask
endclass
