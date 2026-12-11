// dma_seq_lib.sv - host sequences (run on env.host.sqr). One sequence per test-plan scenario.
//
// Buffer map used by the sequences (each channel has its own windows, so concurrent
// transfers never overlap):
//   source      0x1000_0000 + ch * 0x0010_0000
//   destination 0x2000_0000 + ch * 0x0010_0000
//   error regions 0xE0..0xE3 (see dma_env_cfg)

localparam bit [11:0] R_CTRL = 12'h000, R_LEN = 12'h004, R_SRC = 12'h008, R_DST = 12'h00C,
                      R_STATUS = 12'h010, R_SYNC = 12'h014, R_IRQ_STATUS = 12'hF00, R_IRQ_MASK = 12'hF04;
localparam bit [31:0] C_EN = 32'h1, C_IRQ = 32'h2, C_BLK = 32'h4, C_SYNC = 32'h8, C_START = 32'h10;

class dma_base_seq extends uvm_sequence #(dma_host_item);
  `uvm_object_utils(dma_base_seq)
  dma_env env;
  int unsigned poll_timeout = 200000;   // cycles

  function new(string name = "dma_base_seq"); super.new(name); endfunction

  static function bit [11:0] ra(int c, bit [11:0] off); return {c[3:0], off[7:0]}; endfunction
  // Channel index folded onto the channels that exist: sequences written for N_CH = 8 name fixed
  // channels (1, 2, 3, 6 ...); a variant build (+define+DMA_N_CH=<n>) runs them on c mod N_CH.
  static function int ch(int c); return c % N_CH; endfunction
  // Every even-numbered channel that exists (8'h55 when N_CH = 8).
  static function bit [N_CH-1:0] even_mask();
    even_mask = '0;
    for (int c = 0; c < N_CH; c += 2) even_mask[c] = 1'b1;
  endfunction
  static function bit [31:0] src_base(int c); return 32'h1000_0000 + c * 32'h0010_0000; endfunction
  static function bit [31:0] dst_base(int c); return 32'h2000_0000 + c * 32'h0010_0000; endfunction

  task op(dma_host_kind_e k, bit [11:0] a = 0, bit [31:0] d = 0, int unsigned cyc = 1, bit [N_CH-1:0] m = 0,
          output dma_host_item it);
    it = dma_host_item::type_id::create("it");
    it.kind = k; it.addr = a; it.data = d; it.cycles = cyc; it.sync_mask = m;
    start_item(it); finish_item(it);
  endtask
  task wr(bit [11:0] a, bit [31:0] d); dma_host_item it; op(H_WRITE, a, d, 1, 0, it); endtask
  task rd(bit [11:0] a, output bit [31:0] d); dma_host_item it; op(H_READ, a, 0, 1, 0, it); d = it.rdata; endtask
  task rd_(bit [11:0] a); bit [31:0] d; rd(a, d); endtask
  task idle(int unsigned n); dma_host_item it; if (n) op(H_WAIT, 0, 0, n, 0, it); endtask
  task pulse_sync(bit [N_CH-1:0] m); dma_host_item it; op(H_SYNC, 0, 0, 1, m, it); endtask
  // AMB-04 / BUG-009: hold the external start inputs high for n cycles (one rising edge = one start)
  task hold_sync(bit [N_CH-1:0] m, int unsigned n); dma_host_item it; op(H_SYNC, 0, 0, n, m, it); endtask
  task do_reset(int unsigned n = 3); dma_host_item it; op(H_RESET, 0, 0, n, 0, it); endtask
  task glitch(); dma_host_item it; op(H_GLITCH, 0, 0, 1, 0, it); endtask
  task reset_in_apb_write(bit [11:0] a, bit [31:0] d, int unsigned n = 3); dma_host_item it; op(H_RESET_APB, a, d, n, 0, it); endtask
  task wait_irq(int unsigned timeout, output bit [N_CH-1:0] seen);
    dma_host_item it; op(H_WAIT_IRQ, 0, 0, timeout, 0, it); seen = it.irq_seen;
  endtask

  // Fill a source buffer with random bytes (memory backdoor).
  function void fill(bit [31:0] a, int unsigned n);
    for (int unsigned i = 0; i < n; i++) env.mem.wr_byte(a + i, $urandom);
  endfunction

  // Program the channel registers (no start).
  task prog_ch(int c, bit [31:0] src, bit [31:0] dst, bit [31:0] len, bit [31:0] ctrl);
    wr(ra(c, R_LEN), len); wr(ra(c, R_SRC), src); wr(ra(c, R_DST), dst);
    wr(ra(c, R_CTRL), ctrl & ~C_START);
  endtask

  // Program, fill and start one transfer through CHANNEL_CONTROL.START.
  task xfer(int c, bit [31:0] src, bit [31:0] dst, bit [31:0] len, bit [31:0] ctrl = C_EN | C_IRQ | C_BLK);
    fill(src, (len > 4) ? len : 4);
    prog_ch(c, src, dst, len, ctrl);
    wr(ra(c, R_CTRL), ctrl | C_START);
  endtask

  // Poll CHANNEL_STATUS of every channel in m until each has shown DONE or ERROR.
  task wait_done(bit [N_CH-1:0] m, output bit [N_CH-1:0] errs);
    bit [N_CH-1:0] left = m;
    int unsigned t0 = env.host.drv.ctl.cycle;
    errs = '0;
    while (left != 0) begin
      for (int c = 0; c < N_CH; c++) if (left[c]) begin
        bit [31:0] s;
        rd(ra(c, R_STATUS), s);
        if (s[1] || s[2]) begin left[c] = 0; errs[c] = s[2]; end
      end
      if (left != 0) begin
        if (env.host.drv.ctl.cycle - t0 > poll_timeout) begin
          `uvm_error("SEQ-TIMEOUT", $sformatf("channels %b did not report DONE/ERROR within %0d cycles", left, poll_timeout))
          return;
        end
        idle($urandom_range(2, 12));
      end
    end
  endtask
  task wait_all(bit [N_CH-1:0] m); bit [N_CH-1:0] e; wait_done(m, e); endtask

  task body(); endtask
endclass

// TS-01 smoke: one 64-byte block transfer on channel 0 with its interrupt enabled.
class dma_smoke_seq extends dma_base_seq;
  `uvm_object_utils(dma_smoke_seq)
  function new(string name = "dma_smoke_seq"); super.new(name); endfunction
  task body();
    wr(R_IRQ_MASK, 32'h1);
    xfer(0, src_base(0), dst_base(0), 64);
    wait_all(1);
    rd_(R_IRQ_STATUS); rd_(R_IRQ_STATUS);
    xfer(ch(1), src_base(ch(1)) + 4, dst_base(ch(1)) + 8, 20, C_EN | C_BLK);
    wait_all(1 << ch(1));
  endtask
endclass

// TS-02 registers: reset values, read/write of every field in every channel window and
// the global window, LENGTH saturation, reserved offsets and unmapped windows read 0.
class dma_reg_seq extends dma_base_seq;
  `uvm_object_utils(dma_reg_seq)
  function new(string name = "dma_reg_seq"); super.new(name); endfunction
  task body();
    bit [11:0] offs[] = '{R_CTRL, R_LEN, R_SRC, R_DST, R_STATUS, R_SYNC, 12'h018, 12'h01C, 12'h0FC};
    for (int c = 0; c < 16; c++) foreach (offs[i]) if (c < N_CH || i < 3) rd_(ra(c, offs[i]));
    rd_(R_IRQ_STATUS); rd_(R_IRQ_MASK); rd_(12'hF08); rd_(12'hFFC);
    repeat (3) for (int c = 0; c < N_CH; c++) begin
      wr(ra(c, R_CTRL), $urandom & ~(C_EN | C_START));   // ENABLE kept 0: no transfer can start
      randcase
        1: wr(ra(c, R_LEN), $urandom_range(0, 1048576));
        1: wr(ra(c, R_LEN), 32'd1048576 + $urandom_range(1, 1000));    // saturates
        1: wr(ra(c, R_LEN), 32'hFFFF_FFFF);                             // saturates
      endcase
      wr(ra(c, R_SRC), $urandom); wr(ra(c, R_DST), $urandom);
      wr(ra(c, 12'h018), $urandom);                                     // reserved: ignored
      foreach (offs[i]) rd_(ra(c, offs[i]));
    end
    for (int c = 0; c < N_CH; c++) begin                               // saturation boundary: kept as written
      wr(ra(c, R_LEN), 32'd1048576);     rd_(ra(c, R_LEN));
      wr(ra(c, R_LEN), 32'd1048575);     rd_(ra(c, R_LEN));
      wr(ra(c, R_LEN), 32'd1048577);     rd_(ra(c, R_LEN));             // first saturating value
    end
    for (int c = N_CH; c < 15; c++) begin wr(ra(c, R_SRC), $urandom); rd_(ra(c, R_SRC)); end   // unmapped windows
    repeat (4) begin wr(R_IRQ_MASK, $urandom); rd_(R_IRQ_MASK); end
    wr(12'hF08, $urandom); rd_(12'hF08);
    wr(R_IRQ_STATUS, '1); rd_(R_IRQ_STATUS);                             // read-only
    for (int c = 0; c < N_CH; c++) begin
      wr(ra(c, R_STATUS), '1); rd_(ra(c, R_STATUS));                   // CHANNEL_STATUS is read-only
      wr(ra(c, R_SYNC), 0);    rd_(ra(c, R_SYNC));                     // bit 0 = 0: no software start
    end
    wr(R_IRQ_MASK, 0);
    for (int c = 0; c < N_CH; c++) wr(ra(c, R_CTRL), 0);
  endtask
endclass

// TS-21 sticky status (split from TS-02 so the register-map test has no datapath traffic):
// read-to-clear DONE / ERROR seen together with BUSY and with each other.
class dma_sticky_seq extends dma_base_seq;
  `uvm_object_utils(dma_sticky_seq)
  function new(string name = "dma_sticky_seq"); super.new(name); endfunction
  task body();
    // Sticky read-to-clear DONE/ERROR seen together with BUSY and with each other (COV-REG
    // cp_status_rd busy_done / busy_error / done_and_error): STATUS is not read between the
    // end of one transfer and the read, so the sticky bit is still set.
    begin
      bit [31:0] s;
      xfer(ch(1), src_base(ch(1)), dst_base(ch(1)), 128);                 idle(2500);   // DONE, unread
      xfer(ch(1), src_base(ch(1)), dst_base(ch(1)) + 32'h1000, 8192);     idle(30); rd(ra(ch(1), R_STATUS), s);   // BUSY + DONE
      wait_all(1 << ch(1));
      xfer(ch(2), 32'hE000_0000, dst_base(ch(2)), 64);                idle(1500);   // ERROR, unread
      xfer(ch(2), src_base(ch(2)), dst_base(ch(2)), 8192);                idle(30); rd(ra(ch(2), R_STATUS), s);   // BUSY + ERROR
      wait_all(1 << ch(2));
      xfer(ch(3), src_base(ch(3)), dst_base(ch(3)), 128);                 idle(2500);   // DONE, unread
      xfer(ch(3), 32'hE100_0000, dst_base(ch(3)), 64);                idle(1500);   // then ERROR, unread
      rd(ra(ch(3), R_STATUS), s);                                               // DONE + ERROR
      rd_(ra(ch(3), R_STATUS));                                                 // cleared by the read
      for (int c = 1; c < 4; c++) wr(ra(ch(c), R_CTRL), 0);
    end
  endtask
endclass

// TS-03 lengths and alignment: byte lengths around word and burst boundaries, including
// lengths that are not a multiple of 4 (MAS §7.2) and transfers that cross 4 KB pages.
class dma_len_seq extends dma_base_seq;
  `uvm_object_utils(dma_len_seq)
  function new(string name = "dma_len_seq"); super.new(name); endfunction
  task body();
    int unsigned lens[] = '{1, 2, 3, 4, 5, 6, 7, 8, 12, 60, 63, 64, 65, 66, 67, 68, 124, 128, 132, 256, 1020, 1024, 1028, 4096, 4100, 6000};
    wr(R_IRQ_MASK, '1);
    foreach (lens[i]) begin
      int c = i % N_CH;
      xfer(c, src_base(c) + 4 * $urandom_range(0, 64), dst_base(c) + 4 * $urandom_range(0, 64), lens[i]);
      wait_all(1 << c);
    end
  endtask
endclass

// TS-04 4 KB boundaries: source and destination placed just below a 4 KB page with
// different offsets, so read and write bursts are split at different points (MAS §6.4).
class dma_4k_seq extends dma_base_seq;
  `uvm_object_utils(dma_4k_seq)
  function new(string name = "dma_4k_seq"); super.new(name); endfunction
  task body();
    int unsigned offs[] = '{4, 8, 60, 64, 68, 128, 252};
    wr(R_IRQ_MASK, '1);
    foreach (offs[i]) begin
      int c = i % N_CH;
      bit [31:0] s = src_base(c) + 32'h1000 - offs[i];
      bit [31:0] d = dst_base(c) + 32'h2000 - offs[(i + 3) % offs.size()];
      xfer(c, s, d, offs[i] + 4 * $urandom_range(1, 40));
      wait_all(1 << c);
    end
    xfer(ch(2), src_base(ch(2)) + 32'h0FC0, dst_base(ch(2)) + 32'h1FF8, 8192 + 12);      // several pages
    wait_all(1 << ch(2));
    // DESTINATION page offset x length class (COV-XFER x_dst_off_len, MAS §6.4): every offset
    // class (page start, 4-252, 256-3839, 3840-4092) with every non-zero length class, sub-word
    // to exactly 1 MiB. Source at a page start, so the destination side sets the burst cuts.
    begin
      int unsigned doffs[4] = '{0, 4 * $urandom_range(1, 63), 4 * $urandom_range(64, 959), 4 * $urandom_range(960, 1023)};
      int unsigned lens[7]  = '{$urandom_range(1, 3), 4, $urandom_range(5, 64), $urandom_range(65, 1024),
                                $urandom_range(1025, 65535), 65536 + 4 * $urandom_range(0, 256), 1048576};
      int k = 0;
      poll_timeout = 1_500_000;
      foreach (doffs[o]) foreach (lens[l]) begin
        int c = k % N_CH;
        xfer(c, src_base(c), dst_base(c) + doffs[o], lens[l]);
        wait_all(1 << c);
        k++;
      end
      poll_timeout = 200000;
    end
  endtask
endclass

// TS-18 outstanding-transaction limit (MAS §15 MAX_OUTSTANDING_TXNS, §9.1): the source is
// placed 4, 16 or 60 bytes below a 4 KB page, so the first read burst is short (1, 4 or 15
// beats), and the length leaves a short tail. With slow read data (test cfg r_gap_max) the
// FIFO headroom alone would allow a fifth read burst while four are outstanding; CHK-OUTS
// requires the engine to wait for a burst to retire first.
class dma_outs_seq extends dma_base_seq;
  `uvm_object_utils(dma_outs_seq)
  function new(string name = "dma_outs_seq"); super.new(name); endfunction
  task body();
    int unsigned offs[] = '{4, 16, 60, 4, 16, 60};
    int unsigned lens[] = '{256, 240, 300, 4 + 192 + 44, 16 + 192 + 20, 60 + 192 + 4};
    wr(R_IRQ_MASK, '1);
    foreach (offs[i]) begin
      int c = i % N_CH;
      xfer(c, src_base(c) + 32'h1000 - offs[i], dst_base(c) + 32'h4000, lens[i]);
      wait_all(1 << c);
    end
  endtask
endclass

// TS-05 concurrency: all channels started back to back, several rounds; arbitration
// order is not predicted, only end-to-end results and per-channel order (MAS §9.3, §12.2).
class dma_multi_seq extends dma_base_seq;
  `uvm_object_utils(dma_multi_seq)
  int unsigned rounds = 4;
  function new(string name = "dma_multi_seq"); super.new(name); endfunction
  task body();
    wr(R_IRQ_MASK, '1);
    repeat (rounds) begin
      for (int c = 0; c < N_CH; c++)
        xfer(c, src_base(c) + 4 * $urandom_range(0, 1000), dst_base(c) + 4 * $urandom_range(0, 1000),
             $urandom_range(1, 600), C_EN | C_BLK | ($urandom_range(0, 1) ? C_IRQ : 0));
      wait_all('1);
    end
  endtask
endclass

// TS-06 AXI errors: SLVERR / DECERR on reads and on writes; the channel reports ERROR
// with a non-zero ERR_CODE after all outstanding responses (MAS §8.3), then recovers.
class dma_err_seq extends dma_base_seq;
  `uvm_object_utils(dma_err_seq)
  function new(string name = "dma_err_seq"); super.new(name); endfunction
  task body();
    bit [N_CH-1:0] e;
    wr(R_IRQ_MASK, '1);
    for (int k = 0; k < 4; k++) repeat (3) begin
      int c = $urandom_range(0, N_CH - 1);
      int unsigned len = 4 * $urandom_range(1, 100);
      case (k)
        0: xfer(c, 32'hE000_0000 + 4 * $urandom_range(0, 255), dst_base(c), len);
        1: xfer(c, 32'hE100_0000 + 4 * $urandom_range(0, 255), dst_base(c), len);
        2: xfer(c, src_base(c), 32'hE200_0000 + 4 * $urandom_range(0, 255), len);
        3: xfer(c, src_base(c), 32'hE300_0000 + 4 * $urandom_range(0, 255), len);
      endcase
      wait_done(1 << c, e);
      if (!e[c]) `uvm_error("SEQ-ERR", $sformatf("ch%0d: error transfer reported DONE without ERROR", c))
      xfer(c, src_base(c), dst_base(c) + 32'h100, 4 * $urandom_range(1, 40));   // recovery
      wait_all(1 << c);
    end
    // Each error kind at the length extremes (COV-XFER x_len_out): a 1-3 byte transfer, a
    // single word, a 1025..65535-byte one, a >= 64 KiB one, and a saturated 1 MiB length
    // (all four kinds).
    poll_timeout = 1_500_000;                            // a long transfer that does not stop at the error still ends
    for (int k = 0; k < 4; k++) begin
      int unsigned lens[4] = '{$urandom_range(1, 3), 4, 2000 + $urandom_range(0, 3), 65536 + 4 * $urandom_range(0, 64) + k};
      foreach (lens[i]) begin
        int c = (k + i) % N_CH;
        case (k)
          0: xfer(c, 32'hE000_0000, dst_base(c), lens[i]);
          1: xfer(c, 32'hE100_0000, dst_base(c), lens[i]);
          2: xfer(c, src_base(c), 32'hE200_0000, lens[i]);
          3: xfer(c, src_base(c), 32'hE300_0000, lens[i]);
        endcase
        wait_done(1 << c, e);
        if (!e[c]) `uvm_error("SEQ-ERR", $sformatf("ch%0d: error transfer of %0d bytes reported DONE without ERROR", c, lens[i]))
      end
      begin                                               // LENGTH saturates to 1 MiB; no fill (unwritten bytes read as the pattern)
        int q = ch(k);
        bit [31:0] srcs[4] = '{32'hE000_0000, 32'hE100_0000, src_base(q), src_base(q)};
        bit [31:0] dsts[4] = '{dst_base(q), dst_base(q), 32'hE200_0000, 32'hE300_0000};
        prog_ch(q, srcs[k], dsts[k], 32'hFFFF_FFFF, C_EN | C_IRQ | C_BLK);
        wr(ra(q, R_CTRL), C_EN | C_IRQ | C_BLK | C_START);
        wait_done(1 << q, e);
        if (!e[q]) `uvm_error("SEQ-ERR", $sformatf("ch%0d: 1 MiB error transfer (kind %0d) reported DONE without ERROR", q, k))
      end
    end
    poll_timeout = 200000;
    // a read DECERR on every channel (COV-XFER x_ch_out: each channel x rd_decerr), so the error
    // path is proven per channel, not only on the channels the length sweep above lands on
    for (int c = 0; c < N_CH; c++) begin
      xfer(c, 32'hE100_0000 + 32'h100 * c, dst_base(c), 16);
      wait_done(1 << c, e);
      if (!e[c]) `uvm_error("SEQ-ERR", $sformatf("ch%0d: read DECERR transfer reported DONE without ERROR", c))
    end
    // error on one channel while others run normally
    for (int c = 0; c < N_CH; c++)
      if (c == ch(3)) xfer(c, 32'hE000_0000, dst_base(c), 256);
      else        xfer(c, src_base(c), dst_base(c), $urandom_range(4, 300));
    wait_all('1);
  endtask
endclass

// TS-07 zero length: a start with LENGTH_BYTES = 0 is reported as an error and moves no
// data (MAS §6.1); the channel then runs a normal transfer.
class dma_zero_seq extends dma_base_seq;
  `uvm_object_utils(dma_zero_seq)
  function new(string name = "dma_zero_seq"); super.new(name); endfunction
  task body();
    bit [N_CH-1:0] e;
    wr(R_IRQ_MASK, '1);
    for (int k = 0; k < 4; k++) begin
      int c = ch(k);
      xfer(c, src_base(c), dst_base(c), 0);
      wait_done(1 << c, e);
      if (!e[c]) `uvm_error("SEQ-ZERO", $sformatf("ch%0d: zero-length start did not report ERROR", c))
      idle(200);
      rd_(ra(c, R_STATUS)); rd_(R_IRQ_STATUS);
      xfer(c, src_base(c), dst_base(c), 32);
      wait_all(1 << c);
    end
  endtask
endclass

// TS-08 start sources and modes: external start with SYNC_ENABLE, software start via
// SYNC_LATCH, packet mode (one bus word), and starts that must be ignored (ENABLE = 0,
// or external start with SYNC_ENABLE = 0) (MAS §7.1, §11.4).
class dma_sync_seq extends dma_base_seq;
  `uvm_object_utils(dma_sync_seq)
  function new(string name = "dma_sync_seq"); super.new(name); endfunction
  task body();
    int cp = (N_CH > 6) ? 4 : 0, cd = (N_CH > 6) ? 5 : 1, cn = (N_CH > 6) ? 6 : 2;
    wr(R_IRQ_MASK, '1);
    // external start
    for (int c = 0; c < N_CH; c++) begin
      fill(src_base(c), 200);
      prog_ch(c, src_base(c), dst_base(c), 4 * $urandom_range(1, 50), C_EN | C_IRQ | C_BLK | C_SYNC);
    end
    pulse_sync(8'b1010_0101); wait_all(8'b1010_0101);
    pulse_sync(8'b0101_1010); wait_all(8'b0101_1010);
    // REQ-START-04 / BUG-009: an external start held high for 400 cycles is ONE start event (rising
    // edge). Short transfers (16-40 bytes) finish well inside the hold, so a level-sensitive input
    // would relaunch them; the scoreboard models one transfer per rising edge (CHK-AXI-UNEXPECTED,
    // CHK-IRQ catch a relaunch).
    for (int c = 0; c < N_CH; c++)
      prog_ch(c, src_base(c), dst_base(c) + 32'h0800, 4 * $urandom_range(4, 10), C_EN | C_IRQ | C_BLK | C_SYNC);
    hold_sync(8'b0011_1100, 400); wait_all(8'b0011_1100);
    idle(200);
    // software start through SYNC_LATCH, block and packet mode
    for (int c = 0; c < N_CH; c++) begin
      fill(src_base(c) + 32'h1000, 64);
      prog_ch(c, src_base(c) + 32'h1000, dst_base(c) + 32'h1000, 40, C_EN | C_IRQ | (c[0] ? C_BLK : 0));
      wr(ra(c, R_SYNC), 1);
      rd_(ra(c, R_SYNC));
    end
    wait_all('1);
    // packet mode through START (channels 4, 5, 6 at N_CH = 8; 0, 1, 2 in a smaller variant)
    xfer(cp, src_base(cp) + 32'h2000, dst_base(cp) + 32'h2000, 100, C_EN | C_IRQ);
    wait_all(1 << cp);
    // ignored starts: ENABLE = 0 (START, SYNC_LATCH, external), SYNC_ENABLE = 0 (external)
    prog_ch(cd, src_base(cd), dst_base(cd), 64, C_IRQ | C_BLK | C_SYNC);
    wr(ra(cd, R_CTRL), C_IRQ | C_BLK | C_SYNC | C_START);
    wr(ra(cd, R_SYNC), 1);
    pulse_sync(1 << cd);
    prog_ch(cn, src_base(cn), dst_base(cn), 64, C_EN | C_IRQ | C_BLK);
    pulse_sync(1 << cn);
    idle(300);
    rd_(ra(cd, R_STATUS)); rd_(ra(cn, R_STATUS)); rd_(ra(cd, R_SYNC)); rd_(ra(cn, R_SYNC)); rd_(R_IRQ_STATUS);
  endtask
endclass

// TS-09 interrupts: per-channel IRQ_ENABLE x IRQ_ENABLE_MASK x done/error, IRQ_STATUS
// read-to-clear, global interrupt masking (MAS §8.1).
class dma_irq_seq extends dma_base_seq;
  `uvm_object_utils(dma_irq_seq)
  function new(string name = "dma_irq_seq"); super.new(name); endfunction
  task body();
    for (int k = 0; k < 8; k++) begin
      int c = $urandom_range(0, N_CH - 1);
      bit ie = k[0], mk = k[1], er = k[2];
      wr(R_IRQ_MASK, mk ? (1 << c) : ~(1 << c) & ((1 << N_CH) - 1));
      xfer(c, er ? 32'hE000_0000 : src_base(c), dst_base(c), 4 * $urandom_range(1, 30), C_EN | C_BLK | (ie ? C_IRQ : 0));
      idle(400);
      rd_(R_IRQ_STATUS); rd_(R_IRQ_STATUS);
      wait_all(1 << c);
    end
    // several channels completing close together
    wr(R_IRQ_MASK, even_mask());
    for (int c = 0; c < N_CH; c++) xfer(c, src_base(c), dst_base(c), 8, C_EN | C_BLK | C_IRQ);
    idle(500);
    rd_(R_IRQ_STATUS);
    wait_all('1);
    rd_(R_IRQ_STATUS);
    // Every channel's interrupt with its own global-mask bit clear and nothing else pending:
    // ch_irq rises while dma_irq stays low (COV-IRQPIN x_ch_dma, dma_irq = 0 for each channel).
    for (int c = 0; c < N_CH; c++) begin
      rd_(R_IRQ_STATUS);
      wr(R_IRQ_MASK, ~(1 << c) & ((1 << N_CH) - 1));
      xfer(c, src_base(c), dst_base(c), 8, C_EN | C_BLK | C_IRQ);
      wait_all(1 << c);
      rd_(R_IRQ_STATUS);
    end
    // REQ-IRQ-03 live case (XML: reading IRQ_STATUS "clears sticky bits back to the current live
    // IRQ state"): IRQ_STATUS is read back to back while a short transfer completes, so reads land
    // on the completion edge; the bit must survive such a read and show on the next one.
    wr(R_IRQ_MASK, '1);
    for (int k = 0; k < 8; k++) begin
      int c = k % N_CH;
      xfer(c, src_base(c), dst_base(c), 4 * (1 + k), C_EN | C_BLK | C_IRQ);
      repeat (60) rd_(R_IRQ_STATUS);
      wait_all(1 << c);
      rd_(R_IRQ_STATUS);
    end
  endtask
endclass

// TS-10 reset: reset in the middle of transfers on several channels; afterwards all
// registers read their reset values and new transfers complete (MAS §10).
class dma_reset_seq extends dma_base_seq;
  `uvm_object_utils(dma_reset_seq)
  function new(string name = "dma_reset_seq"); super.new(name); endfunction
  task body();
    repeat (4) begin
      wr(R_IRQ_MASK, '1);
      for (int c = 0; c < N_CH; c++) xfer(c, src_base(c), dst_base(c) + 32'h4000, $urandom_range(100, 2000));
      idle($urandom_range(20, 400));
      do_reset($urandom_range(1, 4));
      for (int c = 0; c < N_CH; c++) begin rd_(ra(c, R_CTRL)); rd_(ra(c, R_STATUS)); rd_(ra(c, R_LEN)); rd_(ra(c, R_SYNC)); end
      rd_(R_IRQ_STATUS); rd_(R_IRQ_MASK);
      wr(R_IRQ_MASK, '1);
      for (int c = 0; c < N_CH; c += 2) xfer(c, src_base(c), dst_base(c), $urandom_range(1, 300));
      wait_all(even_mask());
    end
    // Phase sweep (COV-RST x_phase_dur / x_phase_pend): one 64-byte transfer, reset 0-47 cycles
    // after START so the reset lands before the first AR (started), with only reads out
    // (reading), with only write responses out (writing) and with both; reset length walks
    // 1, 2, 3 and 6 edges independently of the delay. On odd steps a completed channel-1 transfer is left with its
    // interrupt pending first, so each phase is also hit with irq_pending = 1.
    for (int d = 0; d < 48; d++) begin
      bit [N_CH-1:0] seen;
      int unsigned rst_len[4] = '{1, 2, 3, 6};
      wr(R_IRQ_MASK, '1);
      if (d % 2) begin
        xfer(ch(1), src_base(ch(1)), dst_base(ch(1)), 16);
        wait_irq(4000, seen);                             // channel 1 done, IRQ_STATUS left set
      end
      xfer(0, src_base(0), dst_base(0) + 32'h100, 64);
      idle(d);
      do_reset(rst_len[(d + d / 8) % 4]);                  // every phase meets every reset length
      rd_(ra(0, R_STATUS));
    end
    do_reset(1); idle(5); do_reset(7);                      // reset while idle: one edge and long
    // Reset with completions pending: IRQ_STATUS and DONE set but never read. After reset
    // both read 0 (sticky state is cleared by reset, MAS §10).
    wr(R_IRQ_MASK, '1);
    for (int c = 0; c < N_CH; c += 3) xfer(c, src_base(c), dst_base(c), $urandom_range(8, 64));
    idle(800);                                            // completions happen; nothing read
    do_reset(2);
    rd_(R_IRQ_STATUS);
    for (int c = 0; c < N_CH; c += 3) rd_(ra(c, R_STATUS));
    // Reset in the ACCESS cycle of an APB write: the write is lost (reset wins at that edge).
    // A lost LENGTH write reads back 0; a lost ENABLE|START write must not start a transfer
    // (CHK-AXI-UNEXPECTED if the DUT issues AXI requests).
    reset_in_apb_write(ra(ch(1), R_LEN), 32'h0000_1234, 3);
    rd_(ra(ch(1), R_LEN));
    prog_ch(ch(2), src_base(ch(2)), dst_base(ch(2)), 64, C_IRQ | C_BLK);
    reset_in_apb_write(ra(ch(2), R_CTRL), C_EN | C_IRQ | C_BLK | C_START, 2);
    idle(200);
    rd_(ra(ch(2), R_CTRL)); rd_(ra(ch(2), R_STATUS)); rd_(ra(ch(2), R_LEN));
    // Reset in an APB write while a transfer runs.
    xfer(ch(3), src_base(ch(3)), dst_base(ch(3)), 1500);
    idle($urandom_range(20, 200));
    reset_in_apb_write(ra(ch(3), R_DST), 32'h2FFF_0000, 1);
    rd_(ra(ch(3), R_DST)); rd_(ra(ch(3), R_STATUS));
    wr(R_IRQ_MASK, '1);
    xfer(ch(3), src_base(ch(3)), dst_base(ch(3)), 100);     // channel works after reset
    wait_all(1 << ch(3));
  endtask
endclass

// TS-11 synchronous reset: a reset pulse that covers no rising clock edge must not
// disturb transfers in progress or register contents (MAS §5.3, §10: synchronous reset).
class dma_glitch_seq extends dma_base_seq;
  `uvm_object_utils(dma_glitch_seq)
  function new(string name = "dma_glitch_seq"); super.new(name); endfunction
  task body();
    wr(R_IRQ_MASK, '1);
    repeat (3) begin
      for (int c = 0; c < N_CH; c++) xfer(c, src_base(c), dst_base(c), $urandom_range(64, 800));
      idle($urandom_range(10, 200));
      glitch();
      for (int c = 0; c < N_CH; c++) rd_(ra(c, R_CTRL));
      rd_(R_IRQ_MASK);
      wait_all('1);
    end
  endtask
endclass

// TS-12 random: mixed lengths, alignments, start sources, modes, interrupt settings and
// error regions across all channels, with random AXI back-pressure.
// One random transfer of TS-12, as a constrained-random item: length class and length,
// error region, start path, mode, interrupt enable, buffer offsets, and whether the channel is
// re-triggered while busy (AMB-06). Weights come from uniform selector fields (w_*) mapped to
// the choices by implications: Verilator 5.049 accepts dist but does not apply its weights
// (measured: error transfers came out uniform), so the weights are written this way. An
// implication keeps a re-trigger on long, error-free, START-launched block transfers so BUSY
// is observable before it; the sequence asks for one per round with an inline constraint.
class dma_rand_xfer extends uvm_object;
  `uvm_object_utils(dma_rand_xfer)
  typedef enum int { LEN_SHORT, LEN_MID, LEN_LONG, LEN_PAGES, LEN_ZERO } len_cls_e;
  typedef enum int { EP_NONE, EP_RD_SLV, EP_RD_DEC, EP_WR_SLV, EP_WR_DEC } err_e;
  typedef enum int { ST_CTRL, ST_SYNC_LATCH, ST_EXT } st_e;
  rand len_cls_e    len_cls;
  rand int unsigned len;
  rand err_e        err;
  rand st_e         st;
  rand bit          irq, blk, retrig;
  rand int unsigned s_off, d_off;          // word offsets into the channel's 1 MiB buffers
  rand bit [1:0]    s_byte, d_byte;        // byte offsets of SOURCE / DESTINATION in their word (AMB-09)
  bit               allow_unaligned = 0;   // knob: byte offsets drawn only when set (+DMA_UNALIGNED; BUG-014)
  rand int unsigned err_pre, w_pre;        // error transfers: words of good memory before the error region
  rand int unsigned w_cls, w_err, w_st, w_blk;   // uniform selectors -> weighted choices
  constraint c_w    { w_cls < 9; w_err < 14; w_st < 5; w_blk < 6; }
  // length class weights 2 : 4 : 1 : 1 : 1
  constraint c_cls  { (w_cls < 2) -> len_cls == LEN_SHORT;  (w_cls inside {[2:5]}) -> len_cls == LEN_MID;
                      (w_cls == 6) -> len_cls == LEN_LONG;  (w_cls == 7) -> len_cls == LEN_PAGES;
                      (w_cls == 8) -> len_cls == LEN_ZERO; }
  constraint c_len  { (len_cls == LEN_SHORT) -> len inside {[1:16]};
                      (len_cls == LEN_MID)   -> len inside {[17:400]};
                      (len_cls == LEN_LONG)  -> len inside {[401:3000]};
                      (len_cls == LEN_PAGES) -> len inside {[3001:12000]};   // several 4 KB pages
                      (len_cls == LEN_ZERO)  -> len == 0; }
  // error region weights 10 : 1 : 1 : 1 : 1
  constraint c_err  { (w_err < 10) -> err == EP_NONE;  (w_err == 10) -> err == EP_RD_SLV; (w_err == 11) -> err == EP_RD_DEC;
                      (w_err == 12) -> err == EP_WR_SLV; (w_err == 13) -> err == EP_WR_DEC; }
  // start path weights 3 : 1 : 1; block mode 5 : 1
  constraint c_st   { (w_st < 3) -> st == ST_CTRL; (w_st == 3) -> st == ST_SYNC_LATCH; (w_st == 4) -> st == ST_EXT; }
  constraint c_mode { blk == (w_blk != 0); }
  constraint c_off  { s_off <= 2048; d_off <= 2048; }   // + 12000 bytes stays inside the 1 MiB window
  constraint c_rt   { retrig -> (w_err < 10 && w_cls == 7 && w_st < 3 && w_blk != 0); }
  constraint c_ub   { !allow_unaligned -> (s_byte == 0 && d_byte == 0); }
  // Distance from the start of an error transfer to the error region: 0 (first beat fails) 2 : 1 : 1
  // a few words / up to 64 words, so errors also land after partial progress (several bursts).
  constraint c_pre  { w_pre < 4; (w_pre < 2) -> err_pre == 0; (w_pre == 2) -> err_pre inside {[1:8]};
                      (w_pre == 3) -> err_pre inside {[9:64]}; }
  function new(string name = "dma_rand_xfer"); super.new(name); endfunction
endclass

// TS-12 random: rounds of random channel subsets, each channel one dma_rand_xfer. Actions on
// top of the transfers (weighted): re-trigger while busy with new register values (latched
// second transfer, AMB-06) and a mid-run reset (MAS §10: everything in flight is dropped,
// the registers return to their reset values, the next round starts from scratch).
class dma_random_seq extends dma_base_seq;
  `uvm_object_utils(dma_random_seq)
  int unsigned rounds = 14;
  function new(string name = "dma_random_seq"); super.new(name); endfunction
  task body();
    dma_rand_xfer x = dma_rand_xfer::type_id::create("x");
    x.allow_unaligned = $test$plusargs("DMA_UNALIGNED");
    repeat (rounds) begin
      bit [N_CH-1:0] m = $urandom_range(1, (1 << N_CH) - 1), ext = 0, rt = 0;
      bit want_rt = ($urandom_range(0, 2) == 0);      // re-trigger action in one round of three
      wr(R_IRQ_MASK, $urandom);
      for (int c = 0; c < N_CH; c++) if (m[c]) begin
        bit [31:0] ctrl, s, d;
        if (want_rt) begin
          if (!x.randomize() with { retrig == 1; }) `uvm_fatal("RAND", "dma_rand_xfer randomize (retrig) failed")
          want_rt = 0;
        end else if (!x.randomize() with { retrig == 0; }) `uvm_fatal("RAND", "dma_rand_xfer randomize failed")
        ctrl = C_EN | (x.irq ? C_IRQ : 0) | (x.blk ? C_BLK : 0);
        s = src_base(c) + 4 * x.s_off + x.s_byte; d = dst_base(c) + 4 * x.d_off + x.d_byte;
        // Error transfers start err_pre words before their error region (0: inside it), so the
        // failing response can come after bytes were already moved.
        case (x.err)
          dma_rand_xfer::EP_RD_SLV: s = (x.err_pre ? 32'hE000_0000 - 4 * x.err_pre : 32'hE000_0000 + 4 * $urandom_range(0, 1023)) + x.s_byte;
          dma_rand_xfer::EP_RD_DEC: s = (x.err_pre ? 32'hE100_0000 - 4 * x.err_pre : 32'hE100_0000 + 4 * $urandom_range(0, 1023)) + x.s_byte;
          dma_rand_xfer::EP_WR_SLV: d = (x.err_pre ? 32'hE200_0000 - 4 * x.err_pre : 32'hE200_0000 + 4 * $urandom_range(0, 1023)) + x.d_byte;
          dma_rand_xfer::EP_WR_DEC: d = (x.err_pre ? 32'hE300_0000 - 4 * x.err_pre : 32'hE300_0000 + 4 * $urandom_range(0, 1023)) + x.d_byte;
          default: ;
        endcase
        fill(s, x.len + 4);
        case (x.st)
          dma_rand_xfer::ST_CTRL:       begin prog_ch(c, s, d, x.len, ctrl); wr(ra(c, R_CTRL), ctrl | C_START); end
          dma_rand_xfer::ST_SYNC_LATCH: begin prog_ch(c, s, d, x.len, ctrl); wr(ra(c, R_SYNC), 1); end
          default:                      begin prog_ch(c, s, d, x.len, ctrl | C_SYNC); ext[c] = 1; end
        endcase
        rt[c] = x.retrig;
      end
      if (ext) pulse_sync(ext);
      // Re-trigger while BUSY: new LENGTH/SOURCE/DESTINATION, then START (runs once afterwards).
      for (int c = 0; c < N_CH; c++) if (rt[c]) begin
        bit [31:0] st; int unsigned polls = 0;
        bit [31:0] s2 = src_base(c) + 32'h8_0000, d2 = dst_base(c) + 32'h8_0000;
        int unsigned len2 = 4 * $urandom_range(16, 300) + $urandom_range(0, 3);
        do begin rd(ra(c, R_STATUS), st); polls++; end while (!st[0] && !st[1] && !st[2] && polls < 100);
        if (!st[0] || st[1] || st[2]) begin rt[c] = 0; if (st[1] || st[2]) m[c] = 0; continue; end   // already finished (status read cleared it)
        fill(s2, len2 + 4);
        wr(ra(c, R_LEN), len2); wr(ra(c, R_SRC), s2); wr(ra(c, R_DST), d2);
        wr(ra(c, R_CTRL), C_EN | C_IRQ | C_BLK | C_START);
      end
      randcase
        7: begin
             wait_all(m);
             if (rt) wait_all(rt);                 // the latched second transfers
           end
        1: begin                                   // mid-run reset: drops every transfer in flight
             idle($urandom_range(20, 600));
             do_reset($urandom_range(1, 4));
           end
      endcase
      idle($urandom_range(0, 30));
    end
  endtask
endclass

// TS-20 descriptor queue full (MAS §6.2, §7.3): channel 0 runs a long transfer, so the engine
// keeps one descriptor and pops nothing; channels 1..N_CH-1 and a busy re-trigger of channel 0
// fill the 8-entry queue. A re-trigger of channel 1 (its first descriptor still queued) then
// finds the queue full: the request stays pending, SYNC_LATCH.LATCHED must read 1 (AMB-11,
// predicted by dq_full_proved), and a second START before acceptance replaces its values
// (AMB-06). When channel 0 finishes, the queue drains in grant order and every transfer,
// including the latched ones, must complete with the values latched at its start.
class dma_dqfull_seq extends dma_base_seq;
  `uvm_object_utils(dma_dqfull_seq)
  function new(string name = "dma_dqfull_seq"); super.new(name); endfunction
  task body();
    bit [31:0] st;
    int unsigned polls;
    bit [N_CH-1:0] all = '1;
    wr(R_IRQ_MASK, '1);
    for (int rep = 0; rep < 2; rep++) begin
      xfer(0, src_base(0), dst_base(0), 24576 + 4096 * rep);              // keeps the engine busy
      polls = 0;
      do begin rd(ra(0, R_STATUS), st); polls++; end while (!st[0] && polls < 100);
      idle(40);                                                          // channel 0's first AR has gone out
      for (int c = 1; c < N_CH; c++) xfer(c, src_base(c), dst_base(c), 64 + 16 * c + 4 * rep);   // queued
      fill(src_base(0) + 32'h8_0000, 300);
      wr(ra(0, R_LEN), 256 + 4 * rep); wr(ra(0, R_SRC), src_base(0) + 32'h8_0000); wr(ra(0, R_DST), dst_base(0) + 32'h8_0000);
      wr(ra(0, R_CTRL), C_EN | C_IRQ | C_BLK | C_START);                  // re-trigger of the running channel: queued
      idle(2 * 16);                                                      // > ACCEPT_MAX: every request so far accepted
      // channel 1 re-trigger: the queue is full, the request waits
      fill(src_base(1) + 32'h8_0000, 600);
      wr(ra(1, R_LEN), 200); wr(ra(1, R_SRC), src_base(1) + 32'h8_0000); wr(ra(1, R_DST), dst_base(1) + 32'h8_0000);
      // rep 0: software START with the queue full -> LATCHED = 0 (BUG-012: LATCHED is external only)
      // rep 1: external start (SYNC_ENABLE, ch_sync_i[1] pulse) with the queue full -> LATCHED = 1
      if (rep == 0) wr(ra(1, R_CTRL), C_EN | C_IRQ | C_BLK | C_START);
      else begin wr(ra(1, R_CTRL), C_EN | C_IRQ | C_BLK | C_SYNC); pulse_sync(2); end
      idle(2 * 16);
      repeat (3) begin rd_(ra(1, R_SYNC)); idle(8); end                   // rep 0: 0, rep 1: 1 (queue full)
      // second request before acceptance: replaces the pending values (one transfer)
      wr(ra(1, R_LEN), 512); wr(ra(1, R_SRC), src_base(1) + 32'h8_0100); wr(ra(1, R_DST), dst_base(1) + 32'h9_0000);
      wr(ra(1, R_CTRL), C_EN | C_IRQ | C_BLK | C_START);
      idle(2 * 16);
      rd_(ra(1, R_SYNC));                                                  // still LATCHED = 1
      wait_all(all);                                                       // channel 0 and the queued channels
      wait_all(3);                                                         // latched: channel 0 and channel 1 second transfers
      rd_(ra(1, R_SYNC));                                                  // idle: 0
    end
  endtask
endclass

// TS-13 data-buffer full: long transfers with reads at full rate and the write side slow
// (WREADY 15 %, long B latency), so the data FIFO runs full and read back-pressure
// (RREADY low) and read-headroom throttling are exercised (MAS §6.4, §7.3, §9.3).
class dma_fifo_seq extends dma_base_seq;
  `uvm_object_utils(dma_fifo_seq)
  function new(string name = "dma_fifo_seq"); super.new(name); endfunction
  task body();
    // Fixed lengths first (4 KB-sized and odd), then random lengths and source offsets
    // anywhere in a 4 KB page. The varying offsets give read bursts of every size from 1 to
    // 16 beats, so the buffer often fills to exactly its headroom limit, which is
    // where an off-by-one in headroom or RREADY drops a beat.
    int unsigned lens[$] = '{1024, 4096, 2965, 6000, 777, 4100};
    repeat (18) lens.push_back($urandom_range(600, 6000));
    wr(R_IRQ_MASK, '1);
    foreach (lens[i]) begin
      int c = (i * 3) % N_CH;
      xfer(c, src_base(c) + 4 * $urandom_range(0, 1023), dst_base(c) + 4 * $urandom_range(0, 1023), lens[i]);
      wait_all(1 << c);
    end
    // Address channels held off for 16+ cycles (COV-BURST cp_stall long): READY drops to a
    // 4% chance per cycle for two transfers, so AR and AW wait long before the handshake.
    begin
      int unsigned rp = env.cfg.ready_pct;
      env.cfg.ready_pct = 4;
      for (int c = 0; c < 2; c++) begin
        xfer(c, src_base(c), dst_base(c) + 32'h3000, 512);
        wait_all(1 << c);
      end
      env.cfg.ready_pct = rp;
    end
  endtask
endclass

// TS-14 maximum length: LENGTH_BYTES = 0xFFFF_FFFF in block mode saturates to 1 MiB, and
// exactly 1 MiB is copied: no byte past DESTINATION + 1 MiB is written (CHK-WR-RANGE), the
// whole megabyte matches the source (CHK-WDATA, CHK-COPY) and DONE follows the last B
// (MAS §7.2). The source is the slave's address pattern (no backdoor fill), which is
// distinct for every byte offset within the window.
class dma_max_seq extends dma_base_seq;
  `uvm_object_utils(dma_max_seq)
  function new(string name = "dma_max_seq"); super.new(name); endfunction
  task body();
    bit [N_CH-1:0] seen;
    int c = ch(1);
    wr(R_IRQ_MASK, 1 << c);
    prog_ch(c, src_base(c), dst_base(c), 32'hFFFF_FFFF, C_EN | C_IRQ | C_BLK);
    rd_(ra(c, R_LEN));                                         // reads 0x0010_0000
    wr(ra(c, R_CTRL), C_EN | C_IRQ | C_BLK | C_START);
    wait_irq(1_500_000, seen);
    if (!seen[c]) `uvm_error("SEQ-TIMEOUT", "1 MiB transfer did not complete within 1.5 M cycles")
    wait_all(1 << c);
    rd_(R_IRQ_STATUS);
    // the byte just past the window was never written: a 4-byte transfer from there reads the pattern
    xfer(c, dst_base(c) + 32'd1048576, dst_base(c) + 32'd1048576 + 32'h100, 4);
    wait_all(1 << c);
    // >= 64 KiB lengths with every tail (COV-XFER cp_len.huge, x_len_tail huge_x_t0..t3)
    for (int t = 0; t < 4; t++) begin
      xfer(ch(2), src_base(ch(2)), dst_base(ch(2)), 65536 + 4 * $urandom_range(0, 512) + t);
      wait_all(1 << ch(2));
    end
    // One word and 1-3 bytes whose single burst ends exactly at a 4 KB page end
    // (x_len_split one_word_x_auto_1, sub_word_x_auto_1)
    xfer(ch(3), src_base(ch(3)) + 32'h0FFC, dst_base(ch(3)) + 32'h1FFC, 4);
    wait_all(1 << ch(3));
    for (int n = 1; n <= 3; n++) begin
      xfer(ch(3), src_base(ch(3)) + 32'h2FFC, dst_base(ch(3)) + 32'h3FFC, n);
      wait_all(1 << ch(3));
    end
  endtask
endclass

// TS-15 busy channel: while a transfer runs, the channel's LENGTH/SOURCE/DESTINATION are
// reprogrammed (the running transfer must keep the values latched at its start), then the
// channel is re-triggered by START, SYNC_LATCH or an external pulse. AMB-06 resolution: the
// request is latched and runs once after the current transfer, with the new values
// (CHK-RETRIGGER, CHK-AW-ADDR, CHK-COPY on both transfers).
class dma_busy_seq extends dma_base_seq;
  `uvm_object_utils(dma_busy_seq)
  function new(string name = "dma_busy_seq"); super.new(name); endfunction
  task body();
    wr(R_IRQ_MASK, '1);
    for (int k = 0; k < 6; k++) begin
      int c = (k * 3) % N_CH;
      bit [31:0] s2 = src_base(c) + 32'h8_0000, d2 = dst_base(c) + 32'h8_0000;
      int unsigned len2 = 4 * $urandom_range(16, 300) + $urandom_range(0, 3);
      bit [31:0] s;
      int unsigned polls = 0;
      fill(s2, len2 + 4);
      xfer(c, src_base(c), dst_base(c), 2048 + 4 * $urandom_range(0, 256), C_EN | C_IRQ | C_BLK | C_SYNC);
      do begin rd(ra(c, R_STATUS), s); polls++; end while (!s[0] && polls < 200);   // wait for BUSY
      if (!s[0]) begin `uvm_error("SEQ-BUSY", $sformatf("ch%0d never showed BUSY", c)) continue; end
      wr(ra(c, R_LEN), len2); wr(ra(c, R_SRC), s2); wr(ra(c, R_DST), d2);   // reprogram while busy
      case (k % 3)
        0: wr(ra(c, R_CTRL), C_EN | C_IRQ | C_BLK | C_SYNC | C_START);
        1: wr(ra(c, R_SYNC), 1);
        2: pulse_sync(1 << c);
      endcase
      rd_(ra(c, R_SYNC));                                     // latched request (value open, AMB-11)
      wait_all(1 << c);                                       // first transfer
      wait_all(1 << c);                                       // the latched one
    end
    // (b) Early re-triggers (AMB-06): channel 0 runs a long transfer, so channel c's descriptor
    // waits for the engine; channel c is started and re-triggered at once with new values, one
    // variant per scoreboard decision level: same SOURCE + new DESTINATION (first AWADDR decides),
    // same SOURCE / DESTINATION + longer or shorter LENGTH (read span / byte count decides),
    // identical values (second run optional), and a re-trigger 40 cycles later (timing bound:
    // the original is accepted, so the request is latched). Whether one or two transfers run is
    // the DUT's choice, judged by the scoreboard; the sequence waits until the channel is quiet.
    for (int v = 0; v < 5; v++) begin
      int c = 1 + v % (N_CH - 1);
      bit [31:0] s1 = src_base(c) + 32'h4_0000, d1 = dst_base(c) + 32'h4_0000;
      int unsigned l1 = 256 + 4 * $urandom_range(0, 32);
      bit [31:0] s2 = s1, d2 = d1; int unsigned l2 = l1;
      case (v)
        0: d2 = d1 + 32'h1_0000;
        1: l2 = l1 + 128;
        2: l2 = l1 - 64;
        3: ;
        4: begin s2 = s1 + 32'h1_0000; d2 = d1 + 32'h1_0000; end
      endcase
      fill(s1, l1 + 256); fill(s2, l2 + 4);
      xfer(0, src_base(0), dst_base(0) + 32'h8_0000, 65536);          // keeps the engine busy
      xfer(c, s1, d1, l1);
      if (v == 4) idle(40);
      prog_ch(c, s2, d2, l2, C_EN | C_IRQ | C_BLK);
      wr(ra(c, R_CTRL), C_EN | C_IRQ | C_BLK | C_START);
      wait_all(1 << 0);
      wait_quiet(c);
    end
  endtask

  // Poll CHANNEL_STATUS until BUSY reads 0 on three polls 50 cycles apart (one or two transfers ran).
  task wait_quiet(int c);
    int unsigned quiet;
    bit [31:0]   s;
    quiet = 0;
    for (int unsigned p = 1; p <= 20000; p++) begin
      rd(ra(c, R_STATUS), s);
      if (s[0]) quiet = 0; else quiet++;
      if (quiet >= 3) return;
      idle(50);
    end
    `uvm_error("SEQ-BUSY", $sformatf("ch%0d still BUSY after 20000 polls (STATUS=%08h)", c, s))
  endtask
endclass

// TS-16 error position: the first error response arrives after progress was made.
//  * write: DESTINATION placed k bursts below the write-SLVERR region with long B latency, so
//    the error B arrives for burst k while >= 2 write bursts are outstanding;
//  * write, single error burst (every other write case): DESTINATION k bursts below the 64-byte
//    SLVERR window at 0xE400_0000, so exactly one burst errors and 2-6 OKAY bursts follow it.
//    The only error B arrives while later bursts are outstanding, so an engine that drops an
//    error unless it is the last response (mutant M23) reports DONE and fails SEQ-ERR/CHK-COMPLETE;
//  * read: SOURCE placed n words below the read-SLVERR region, so n words are read with OKAY
//    (and must be written correctly, CHK-WDATA) before the error beat.
// Each error transfer must end with ERROR after draining (MAS §8.3) and is followed by a
// recovery transfer on the same channel.
class dma_errpos_seq extends dma_base_seq;
  `uvm_object_utils(dma_errpos_seq)
  function new(string name = "dma_errpos_seq"); super.new(name); endfunction
  task body();
    bit [N_CH-1:0] e;
    wr(R_IRQ_MASK, '1);
    for (int i = 0; i < 12; i++) begin
      int c = i % N_CH;
      if (i % 2 == 0) begin
        int unsigned k = (i / 2) % 6 + 1;                     // 1..6 full bursts before the error region
        bit [31:0] edge_a = ((i / 2) % 2) ? 32'hE400_0000 : 32'hE200_0000;   // one-burst window / whole region
        xfer(c, src_base(c), edge_a - 64 * k, 64 * k + 64 * $urandom_range(2, 6), C_EN | C_BLK | (i[1] ? C_IRQ : 0));
      end else begin
        int unsigned n = $urandom_range(1, 120);
        xfer(c, 32'hE000_0000 - 4 * n, dst_base(c), 4 * n + 4 * $urandom_range(1, 60), C_EN | C_BLK | (i[1] ? C_IRQ : 0));
      end
      wait_done(1 << c, e);
      if (!e[c]) `uvm_error("SEQ-ERR", $sformatf("ch%0d: error after partial progress reported DONE without ERROR", c))
      rd_(ra(c, R_STATUS));
      xfer(c, src_base(c), dst_base(c) + 32'h1000, 4 * $urandom_range(1, 64));   // recovery
      wait_all(1 << c);
    end
    // Write-error position x bursts outstanding at the error B (COV-ERR x_wr_burst_out). The
    // destination starts n words below the 4 KB-aligned SLVERR region at 0xE200_0000, so the
    // first n words go out in bursts below it (a burst never crosses 4 KB, and the engine sizes
    // write bursts by the data it holds) and the error lands on burst 1 (n = 1) or later
    // (n = 3, 12, 64). The B latency sets how many bursts are still outstanding at that B:
    //   last  - one word into the region ends the transfer, so the error burst is the last
    //   quick - B after 0-1 cycles   medium - B after 3-8 cycles (about two outstanding)
    //   slow  - B after 24-40 cycles (several outstanding)
    begin
      int unsigned ns[4] = '{1, 3, 12, 64};
      int unsigned blo = env.cfg.b_lat_min, bhi = env.cfg.b_lat_max;
      foreach (ns[i]) for (int mode = 0; mode < 4; mode++) begin
        int c = (4 * i + mode) % N_CH;
        int unsigned tail = (mode == 0) ? 4 : 64 * 6;
        case (mode)
          2:       begin env.cfg.b_lat_min = 24; env.cfg.b_lat_max = 40; end
          3:       begin env.cfg.b_lat_min = 3;  env.cfg.b_lat_max = 8;  end
          default: begin env.cfg.b_lat_min = 0;  env.cfg.b_lat_max = 1;  end
        endcase
        xfer(c, src_base(c), 32'hE200_0000 - 4 * ns[i], 4 * ns[i] + tail, C_EN | C_BLK);
        wait_done(1 << c, e);
        if (!e[c]) `uvm_error("SEQ-ERR", $sformatf("ch%0d: write error after %0d words reported DONE without ERROR", c, ns[i]))
        env.cfg.b_lat_min = blo; env.cfg.b_lat_max = bhi;
        xfer(c, src_base(c), dst_base(c) + 32'h2000, 4 * $urandom_range(1, 64));   // recovery
        wait_all(1 << c);
      end
    end
  endtask
endclass

// TS-17 arbitration bound: all channels start together with long transfers (one external
// pulse); channel 0 has short transfers and is re-started each time it reports DONE. With
// round-robin (MAS §9.3) channel 0 gets at most one descriptor while any other channel waits
// (CHK-ARB-WAIT); every channel drains (CHK-DRAIN, SEQ-TIMEOUT).
class dma_arb_seq extends dma_base_seq;
  `uvm_object_utils(dma_arb_seq)
  function new(string name = "dma_arb_seq"); super.new(name); endfunction
  task body();
    bit [N_CH-1:0] left;
    bit [31:0] s;
    int unsigned restarts = 0, t0;
    bit busy0;
    wr(R_IRQ_MASK, '1);
    for (int round = 0; round < 2; round++) begin
      for (int c = 0; c < N_CH; c++) begin
        int unsigned len = (c == 0) ? 64 : 1024 + 4 * $urandom_range(0, 128);
        fill(src_base(c), len);
        prog_ch(c, src_base(c), dst_base(c), len, C_EN | C_IRQ | C_BLK | C_SYNC);
      end
      pulse_sync('1);
      busy0 = 1;
      left = '1; left[0] = 0;
      t0 = env.host.drv.ctl.cycle;
      while (left != 0 && env.host.drv.ctl.cycle - t0 < poll_timeout) begin
        rd(ra(0, R_STATUS), s);
        if (s[1]) begin
          busy0 = 0;
          if (restarts < 12) begin pulse_sync(1); restarts++; busy0 = 1; end   // channel 0 back in the queue
        end
        for (int c = 1; c < N_CH; c++) if (left[c]) begin
          rd(ra(c, R_STATUS), s);
          if (s[1] || s[2]) left[c] = 0;
        end
        idle($urandom_range(5, 20));
      end
      if (left != 0) `uvm_error("SEQ-TIMEOUT", $sformatf("channels %b did not complete", left))
      if (busy0) wait_all(1);
    end
    // Long waits behind a 64 KiB descriptor (COV-ARB x_waiters_wait *_x_very_long): channel 0
    // owns the engine while every other channel is triggered behind it, so each of them waits
    // more than 4096 cycles with two or more others still queued.
    begin
      bit [N_CH-1:0] others = '1;
      others[0] = 0;
      fill(src_base(0), 65536);
      prog_ch(0, src_base(0), dst_base(0) + 32'h4_0000, 65536, C_EN | C_IRQ | C_BLK | C_SYNC);
      for (int c = 1; c < N_CH; c++) begin
        fill(src_base(c), 64);
        prog_ch(c, src_base(c), dst_base(c) + 32'h8000, 64, C_EN | C_IRQ | C_BLK | C_SYNC);
      end
      pulse_sync(1);
      idle(40);
      pulse_sync(others);
      wait_all('1);
    end
  endtask
endclass

// TS-19 (negative): the AXI slave returns wrong RID / BID values on some beats and responses
// (cfg.id_fault_r / id_fault_b, set by dma_idfault_test). Multi-burst transfers on several
// channels with 2-4 outstanding write bursts give the injector R beats and B responses to
// corrupt. Expected (MAS addendum §24.3): the RTL's design-time assertion flags every wrong
// RID / BID (scripts/run.sh counts its messages against the ID-FAULT line); the transfers
// still complete with correct data, so every positive check stays live.
class dma_idfault_seq extends dma_base_seq;
  `uvm_object_utils(dma_idfault_seq)
  function new(string name = "dma_idfault_seq"); super.new(name); endfunction
  task body();
    wr(R_IRQ_MASK, '1);
    for (int i = 0; i < 6; i++) begin
      int c = (i * 3) % N_CH;
      xfer(c, src_base(c) + 4 * i, dst_base(c) + 32'h2000 + 8 * i, 160 + 36 * i);
      wait_all(1 << c);
    end
  endtask
endclass

// TS-22 / TS-25 / TS-26 / TS-27: four register-model rules, one test each (BUG-010..012).
// Each is a direct probe; the checks are the scoreboard's spec-derived ones.

// TS-22 REQ-IRQ-04 / BUG-010: a channel completes while its mask bit is 0; IRQ_STATUS keeps the
// pending bit, so setting the mask bit afterwards must raise dma_irq and hold it until IRQ_STATUS
// is read (CHK-IRQ-LEVEL). Repeated with IRQ_ENABLE = 1 and = 0, and for an error; then a pending
// bit with the mask cleared and set again (dma_irq follows the mask).
class dma_irqhold_seq extends dma_base_seq;
  `uvm_object_utils(dma_irqhold_seq)
  function new(string name = "dma_irqhold_seq"); super.new(name); endfunction
  task body();
    for (int k = 0; k < 4; k++) begin
      int c = ch(k + 1);
      bit ie = k[0], er = k[1];
      wr(R_IRQ_MASK, 0);
      xfer(c, er ? 32'hE000_0000 : src_base(c), dst_base(c), 32 + 16 * k, C_EN | C_BLK | (ie ? C_IRQ : 0));
      wait_all(1 << c);                       // CHANNEL_STATUS shows DONE/ERROR; IRQ_STATUS still pending
      idle(20);                               // dma_irq must stay low: mask bit is 0
      wr(R_IRQ_MASK, 1 << c);                 // pending bit now masked in: dma_irq must rise ...
      idle(40);                               // ... and hold (CHK-IRQ-LEVEL)
      rd_(R_IRQ_STATUS);                      // read-to-clear: dma_irq drops
      idle(20);
      rd_(R_IRQ_STATUS);
    end
    wr(R_IRQ_MASK, 0);
    xfer(ch(6), src_base(ch(6)), dst_base(ch(6)), 48);
    wait_all(1 << ch(6));
    wr(R_IRQ_MASK, 1 << ch(6)); idle(30);
    wr(R_IRQ_MASK, 0);      idle(30);         // low again, bit still pending
    wr(R_IRQ_MASK, '1);  idle(30);         // high again
    // A completion that lands while dma_irq is already high (COV-REQ dma_irq): channel 6's bit
    // is still pending, so the pin is high when the next channel completes.
    xfer(ch(7), src_base(ch(7)), dst_base(ch(7)) + 32'h200, 32);
    wait_all(1 << ch(7));
    rd_(R_IRQ_STATUS); idle(10);
  endtask
endclass

// TS-25 REQ-STA-03 / BUG-011: after an error, a clean transfer on the same channel must leave
// ERR_CODE non-zero ("last error code captured", CHK-ERRCODE): R SLVERR, R DECERR, B SLVERR.
class dma_errcode_seq extends dma_base_seq;
  `uvm_object_utils(dma_errcode_seq)
  function new(string name = "dma_errcode_seq"); super.new(name); endfunction
  task body();
    wr(R_IRQ_MASK, '1);
    for (int k = 0; k < 3; k++) begin
      int c = ch(2 * k + 1);
      xfer(c, (k < 2) ? 32'hE000_0000 + 32'h0100_0000 * k : src_base(c), (k == 2) ? 32'hE200_0000 : dst_base(c), 24);
      wait_all(1 << c);
      xfer(c, src_base(c), dst_base(c), 40);
      wait_all(1 << c);
      rd_(ra(c, R_STATUS)); rd_(ra(c, R_STATUS));                    // ERR_CODE != 0
    end
    rd_(R_IRQ_STATUS);
  endtask
endclass

// TS-26 REQ-START-05 / BUG-012: a software START (CTRL.START and SYNC_LATCH write) with the
// engine busy and the request not yet accepted must leave SYNC_LATCH.LATCHED = 0 (CHK-REG); an
// external start reads 1 until accepted.
class dma_latched_seq extends dma_base_seq;
  `uvm_object_utils(dma_latched_seq)
  function new(string name = "dma_latched_seq"); super.new(name); endfunction
  task body();
    wr(R_IRQ_MASK, '1);
    for (int k = 0; k < 2; k++) begin
      xfer(0, src_base(0), dst_base(0), 16384);                        // engine busy for a long time
      idle(40);
      fill(src_base(ch(7)), 64);
      prog_ch(ch(7), src_base(ch(7)), dst_base(ch(7)), 64, C_EN | C_IRQ | C_BLK);
      if (k == 0) wr(ra(ch(7), R_CTRL), C_EN | C_IRQ | C_BLK | C_START); else wr(ra(ch(7), R_SYNC), 1);
      rd_(ra(ch(7), R_SYNC)); idle(3); rd_(ra(ch(7), R_SYNC));                 // LATCHED = 0
      wait_all((1 << ch(7)) | 1);
      rd_(ra(ch(7), R_SYNC));                                              // idle: 0
    end
    prog_ch(ch(7), src_base(ch(7)), dst_base(ch(7)), 64, C_EN | C_IRQ | C_BLK | C_SYNC);
    pulse_sync(1 << ch(7));
    rd_(ra(ch(7), R_SYNC));                                                // external start: 1 until accepted
    wait_all(1 << ch(7));
    wr(ra(ch(7), R_CTRL), C_EN | C_IRQ | C_BLK);
    rd_(ra(ch(7), R_SYNC));
    rd_(R_IRQ_STATUS);
  endtask
endclass

// TS-27 REQ-REG-03: LENGTH_BYTES saturates writes above 1048576 to 1048576 (register XML,
// LENGTH_BYTES description) and keeps every value up to the cap as written (CHK-REG): just
// above, far above, all ones, exactly at the cap, below; on every channel. A transfer
// programmed above the cap is TS-14 (dma_max_test).
class dma_lencap_seq extends dma_base_seq;
  `uvm_object_utils(dma_lencap_seq)
  function new(string name = "dma_lencap_seq"); super.new(name); endfunction
  task body();
    bit [31:0] lens[$] = '{32'h0010_0001, 32'h0020_0000, 32'h8000_0000, 32'hFFFF_FFFF, 32'h0010_0000, 32'd64};
    for (int c = 0; c < N_CH; c++)
      foreach (lens[i]) begin
        wr(ra(c, R_LEN), lens[(i + c) % lens.size()]);
        rd_(ra(c, R_LEN));
      end
    for (int c = 0; c < N_CH; c++) wr(ra(c, R_LEN), 4);
    // one small transfer, so the test also proves a normal start after the saturation probes
    xfer(0, src_base(0), dst_base(0), 64);
    wait_all(1);
  endtask
endclass

// TS-23 top of the address space (AMB-09): transfers whose source or destination ends exactly
// at 0xFFFF_FFFF, as full pages, single bursts and with a partial last word. Expected: a normal
// copy, no burst wraps to address 0 (A_NO_ADDR_WRAP), no byte outside the destination
// (CHK-WR-RANGE, 33-bit), every destination byte equal to its source byte (CHK-COPY).
class dma_top_seq extends dma_base_seq;
  `uvm_object_utils(dma_top_seq)
  function new(string name = "dma_top_seq"); super.new(name); endfunction
  task body();
    bit [N_CH-1:0] e;
    // {source, destination, length}
    bit [31:0] t [5][3] = '{'{32'hFFFF_F000, dst_base(0), 4096},          // a whole page read up to the top
                            '{src_base(1), 32'hFFFF_FF00, 256},           // destination ends at the top
                            '{32'hFFFF_FFC0, 32'hFFFF_FE00, 64},          // both near the top, one burst each
                            '{src_base(2), 32'hFFFF_FFF8, 8},             // last two words of the space
                            '{32'hFFFF_FFF0, 32'hFFFF_FFE0, 13}};         // partial last word (13 bytes)
    for (int k = 0; k < 5; k++) begin
      int c = k % N_CH;
      xfer(c, t[k][0], t[k][1], t[k][2]);
      wait_done(1 << c, e);
      if (e) `uvm_error("SEQ-TOP", $sformatf("top-of-space transfer %0d (src %08h dst %08h len %0d) reported ERROR", k, t[k][0], t[k][1], t[k][2]))
    end
  endtask
endclass

// TS-24 unaligned SOURCE / DESTINATION (AMB-09: legal, MAS §5.1 AXI strobe rules): every source
// byte offset x every destination byte offset x lengths 1 / 3 / 5 / 8 / 63. Expected: the bytes
// [DESTINATION, DESTINATION + LENGTH) equal the source bytes, nothing outside them is written
// (CHK-COPY, CHK-WDATA, CHK-WR-RANGE), the first beat strobes no lane below AWADDR
// (A_W_STRB_UNALIGNED). The shipped design moves whole words without realigning them: BUG-014.
class dma_unaligned_seq extends dma_base_seq;
  `uvm_object_utils(dma_unaligned_seq)
  function new(string name = "dma_unaligned_seq"); super.new(name); endfunction
  task body();
    int unsigned lens[5] = '{1, 3, 5, 8, 63};
    int k = 0;
    bit [N_CH-1:0] e;
    for (int so = 0; so < 4; so++) for (int dof = 0; dof < 4; dof++) foreach (lens[i]) begin
      int c = k % N_CH;
      xfer(c, src_base(c) + 32'h100 * k + so, dst_base(c) + 32'h100 * k + dof, lens[i]);
      wait_done(1 << c, e);
      k++;
    end
  endtask
endclass

