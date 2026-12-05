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
  task do_reset(int unsigned n = 3); dma_host_item it; op(H_RESET, 0, 0, n, 0, it); endtask
  task glitch(); dma_host_item it; op(H_GLITCH, 0, 0, 1, 0, it); endtask

  // Fill a source buffer with random bytes (memory backdoor).
  function void fill(bit [31:0] a, int unsigned n);
    for (int unsigned i = 0; i < n; i++) env.axi.slv.wr_byte(a + i, $urandom);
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
    wait_all(8'h01);
    rd_(R_IRQ_STATUS); rd_(R_IRQ_STATUS);
    xfer(1, src_base(1) + 4, dst_base(1) + 8, 20, C_EN | C_BLK);
    wait_all(8'h02);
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
    for (int c = N_CH; c < 15; c++) begin wr(ra(c, R_SRC), $urandom); rd_(ra(c, R_SRC)); end   // unmapped windows
    repeat (4) begin wr(R_IRQ_MASK, $urandom); rd_(R_IRQ_MASK); end
    wr(12'hF08, $urandom); rd_(12'hF08);
    wr(R_IRQ_STATUS, '1); rd_(R_IRQ_STATUS);                             // read-only
    wr(R_IRQ_MASK, 0);
    for (int c = 0; c < N_CH; c++) wr(ra(c, R_CTRL), 0);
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
    xfer(2, src_base(2) + 32'h0FC0, dst_base(2) + 32'h1FF8, 8192 + 12);      // several pages
    wait_all(8'h04);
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
    // error on one channel while others run normally
    for (int c = 0; c < N_CH; c++)
      if (c == 3) xfer(c, 32'hE000_0000, dst_base(c), 256);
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
    for (int c = 0; c < 4; c++) begin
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
    wr(R_IRQ_MASK, '1);
    // external start
    for (int c = 0; c < N_CH; c++) begin
      fill(src_base(c), 200);
      prog_ch(c, src_base(c), dst_base(c), 4 * $urandom_range(1, 50), C_EN | C_IRQ | C_BLK | C_SYNC);
    end
    pulse_sync(8'b1010_0101); wait_all(8'b1010_0101);
    pulse_sync(8'b0101_1010); wait_all(8'b0101_1010);
    // software start through SYNC_LATCH, block and packet mode
    for (int c = 0; c < N_CH; c++) begin
      fill(src_base(c) + 32'h1000, 64);
      prog_ch(c, src_base(c) + 32'h1000, dst_base(c) + 32'h1000, 40, C_EN | C_IRQ | (c[0] ? C_BLK : 0));
      wr(ra(c, R_SYNC), 1);
      rd_(ra(c, R_SYNC));
    end
    wait_all('1);
    // packet mode through START
    xfer(4, src_base(4) + 32'h2000, dst_base(4) + 32'h2000, 100, C_EN | C_IRQ);
    wait_all(8'h10);
    // ignored starts: ENABLE = 0 (START, SYNC_LATCH, external), SYNC_ENABLE = 0 (external)
    prog_ch(5, src_base(5), dst_base(5), 64, C_IRQ | C_BLK | C_SYNC);
    wr(ra(5, R_CTRL), C_IRQ | C_BLK | C_SYNC | C_START);
    wr(ra(5, R_SYNC), 1);
    pulse_sync(8'h20);
    prog_ch(6, src_base(6), dst_base(6), 64, C_EN | C_IRQ | C_BLK);
    pulse_sync(8'h40);
    idle(300);
    rd_(ra(5, R_STATUS)); rd_(ra(6, R_STATUS)); rd_(ra(5, R_SYNC)); rd_(ra(6, R_SYNC)); rd_(R_IRQ_STATUS);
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
      wr(R_IRQ_MASK, mk ? (1 << c) : ~(1 << c) & 8'hFF);
      xfer(c, er ? 32'hE000_0000 : src_base(c), dst_base(c), 4 * $urandom_range(1, 30), C_EN | C_BLK | (ie ? C_IRQ : 0));
      idle(400);
      rd_(R_IRQ_STATUS); rd_(R_IRQ_STATUS);
      wait_all(1 << c);
    end
    // several channels completing close together
    wr(R_IRQ_MASK, 8'h55);
    for (int c = 0; c < N_CH; c++) xfer(c, src_base(c), dst_base(c), 8, C_EN | C_BLK | C_IRQ);
    idle(500);
    rd_(R_IRQ_STATUS);
    wait_all('1);
    rd_(R_IRQ_STATUS);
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
      wait_all(8'h55);
    end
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
class dma_random_seq extends dma_base_seq;
  `uvm_object_utils(dma_random_seq)
  int unsigned rounds = 12;
  function new(string name = "dma_random_seq"); super.new(name); endfunction
  task body();
    repeat (rounds) begin
      bit [N_CH-1:0] m = $urandom_range(1, 255), ext = 0;
      wr(R_IRQ_MASK, $urandom);
      for (int c = 0; c < N_CH; c++) if (m[c]) begin
        bit [31:0] ctrl = C_EN | ($urandom_range(0, 1) ? C_IRQ : 0) | ($urandom_range(0, 5) ? C_BLK : 0);
        bit [31:0] s = src_base(c) + 4 * $urandom_range(0, 2048), d = dst_base(c) + 4 * $urandom_range(0, 2048);
        int unsigned len;
        randcase
          2: len = $urandom_range(1, 16);
          4: len = $urandom_range(17, 400);
          1: len = $urandom_range(401, 3000);
          1: len = 0;
        endcase
        randcase
          10: ;
          1: s = 32'hE000_0000 + 4 * $urandom_range(0, 1023);
          1: s = 32'hE100_0000 + 4 * $urandom_range(0, 1023);
          1: d = 32'hE200_0000 + 4 * $urandom_range(0, 1023);
          1: d = 32'hE300_0000 + 4 * $urandom_range(0, 1023);
        endcase
        fill(s, len + 4);
        randcase
          3: begin prog_ch(c, s, d, len, ctrl); wr(ra(c, R_CTRL), ctrl | C_START); end
          1: begin prog_ch(c, s, d, len, ctrl); wr(ra(c, R_SYNC), 1); end
          1: begin prog_ch(c, s, d, len, ctrl | C_SYNC); ext[c] = 1; end
        endcase
      end
      if (ext) pulse_sync(ext);
      wait_all(m);
      idle($urandom_range(0, 30));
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
  endtask
endclass
