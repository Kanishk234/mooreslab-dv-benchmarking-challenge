// br_seq_lib.sv - stimulus sequences. Each names the test-plan rows (TS-xx) it serves.
// Addresses select the APB slave behaviour (see tb/br_env_cfg.sv):
//   0xD0..: waits = addr[15:8]   0xD1..: waits = addr[23:8] (16-bit)
//   0xE0..: PSLVERR   0xE1..: PSLVERR on writes
//   0xF0..: never ready          0xF1..: never ready on writes   other: random waits

class br_base_seq extends uvm_sequence #(br_axi_item);
  `uvm_object_utils(br_base_seq)
  br_env_cfg cfg;
  br_apb_mem apb_mem;      // shared APB memory / responder plan (br_apb_mem::plan)
  function new(string name = "br_base_seq"); super.new(name); endfunction

  task pre_body();
    if (!uvm_config_db#(br_env_cfg)::get(m_sequencer, "", "cfg", cfg)) `uvm_fatal("NOCFG", "sequence: no cfg")
    if (!uvm_config_db#(br_apb_mem)::get(m_sequencer, "", "apb_mem", apb_mem)) `uvm_fatal("NOMEM", "sequence: no apb_mem")
  endtask
  // Plan the APB response of the next transfer(s) of one transaction (per-transaction error
  // and wait-state selection, overriding the address region): a read or full write has one
  // transfer, a partial write a read leg then a write leg at the same word address.
  function void apb_plan(bit [31:0] a, bit wr, int unsigned waits, bit err);
    apb_mem.plan(a & ~32'(SW - 1), wr, waits, err);
  endfunction

  task send(br_kind_e k, bit [31:0] a, bit [DW-1:0] d = '0, bit [SW-1:0] s = '1,
            int unsigned awd = 0, int unsigned wd = 0, int rdl = -1,
            bit [31:0] ra = '0, int rst_at = -1, bit rst_mid = 0, int unsigned n = 1, int ard = -1);
    br_axi_item it = br_axi_item::type_id::create("it");
    start_item(it);
    it.kind = k; it.addr = a; it.raddr = ra; it.data = d; it.strb = s;
    it.aw_delay = awd; it.w_delay = wd; it.ar_delay = (ard < 0) ? awd : ard; it.resp_delay = rdl;
    it.rst_at = rst_at; it.rst_mid = rst_mid; it.rst_cycles = (n < 1) ? 1 : n; it.idle_cycles = n;
    finish_item(it);
  endtask

  task wr(bit [31:0] a, bit [DW-1:0] d, bit [SW-1:0] s = '1, int unsigned awd = 0, int unsigned wd = 0, int rdl = -1);
    send(BR_WRITE, a, d, s, awd, wd, rdl);
  endtask
  // 32-bit register write at a control-block byte offset. The register's four bytes go in
  // the lanes the offset selects: lanes 0-3 at DW = 32; at DW = 64 lanes 0-3 for an offset
  // with bit 2 clear and lanes 4-7 for bit 2 set (AMB-11 interim layout, MAS §5 byte
  // addressing). The other lanes carry no strobe.
  task reg_wr(bit [31:0] a, bit [31:0] d, bit [3:0] s = 4'hF, int unsigned awd = 0, int unsigned wd = 0, int rdl = -1);
    int unsigned k = (SW == 8) ? int'(a[2]) : 0;
    wr(a, DW'(d) << (32 * k), SW'(s) << (4 * k), awd, wd, rdl);
  endtask
  task rd(bit [31:0] a, int unsigned ard = 0, int rdl = -1);
    send(BR_READ, a, '0, '1, ard, 0, rdl);
  endtask
  task race(bit [31:0] wa, bit [DW-1:0] d, bit [SW-1:0] s, bit [31:0] ra, int rdl = -1);
    send(BR_RACE, wa, d, s, 0, 0, rdl, ra);
  endtask
  // Write and read with independent AW / W / AR launch delays (REQ-ORD-02 skew).
  task race_skew(bit [31:0] wa, bit [DW-1:0] d, bit [SW-1:0] s, bit [31:0] ra,
                 int unsigned awd, int unsigned wd, int unsigned ard, int rdl = -1);
    send(BR_RACE, wa, d, s, awd, wd, rdl, ra, -1, 0, 1, int'(ard));
  endtask
  // Sustained write contention (AMB-17): read ra presented ard cycles after a stream of n
  // back-to-back full writes starting at wa.
  task storm(bit [31:0] wa, bit [31:0] ra, int unsigned n, int unsigned ard = 0, int rdl = -1);
    send(BR_STORM, wa, '0, '1, 0, 0, rdl, ra, -1, 0, n, int'(ard));
  endtask
  // Constrained-random item: the item's own constraints (br_axi_item c_*) pick delays, response
  // READY policy, data and (unless the caller fixes it) strobes; the caller pins the kind and
  // address, and optionally an in-flight reset.
  task send_rand(br_kind_e k_, bit [31:0] a_, bit [31:0] ra_ = 0, bit pin_strb = 0, bit [SW-1:0] s_ = '1,
                 bit with_rst = 0);
    br_axi_item it = br_axi_item::type_id::create("it");
    start_item(it);
    if (!it.randomize() with { kind == k_; addr == a_;
                               (k_ == BR_RACE) -> raddr == ra_;
                               pin_strb -> strb == s_;
                               with_rst -> rst_at inside {[0:8]}; }) `uvm_fatal("RAND", "br_axi_item randomize failed")
    finish_item(it);
  endtask
  task idle(int unsigned n = 1);                  send(BR_IDLE, 0, '0, '1, 0, 0, -1, 0, -1, 0, n); endtask
  task do_reset(int unsigned n = 2, bit mid = 0); send(BR_RESET, 0, '0, '1, 0, 0, -1, 0, -1, mid, n); endtask

  // Register helpers (MAS §9.2)
  task set_timeout(int unsigned cycles, bit en);
    reg_wr(32'h008, DW'(cycles));
    reg_wr(32'h004, DW'({en, 1'b1}));
  endtask
  task read_err_regs();
    rd(32'h00C); rd(32'h010); rd(32'h014);
  endtask
  // Address-decode boundaries (MAS §9.1): last control-block word, first and last APB
  // window words, with the bridge enabled and disabled (DECERR only in the APB window).
  task decode_boundaries();
    bit [31:0] edges[] = '{32'h0000_0FFC, 32'h0000_1000, 32'hFFFF_FFFC};
    for (int en = 1; en >= 0; en--) begin
      reg_wr(32'h004, DW'(en));
      foreach (edges[i]) begin
        wr(edges[i], rnd_data());
        rd(edges[i]);
        wr(edges[i], rnd_data(), SW'(1));         // partial: RMW, or DECERR when disabled
      end
      if (!en) read_err_regs();                   // ERR_ADDR = last boundary address
    end
    reg_wr(32'h004, DW'(1));
  endtask
  // Wait until the driver has no request in flight (after a pipelined section).
  task blocking();
    cfg.outstanding = 1;
    rd(32'h000);                                  // issued only once the pipeline drained
  endtask

  // COV-TXN x_kind_gap: every transaction class issued after a short (2-4 edge) and a long
  // (5+ edge) idle gap following the previous response, blocking mode (REQ-AXI-07: the bridge
  // is back in IDLE with READY pre-asserted). DECERR kinds run with the bridge disabled.
  task gap_sweep();
    int unsigned gaps[2] = '{2, 6};
    blocking();
    foreach (gaps[g]) begin
      idle(gaps[g]); rd(32'h000);                                  // register read
      idle(gaps[g]); reg_wr(32'h008, 32'h0000_1000);                // register write
      idle(gaps[g]); rd(pool_addr());                              // APB read
      idle(gaps[g]); wr(pool_addr(), rnd_data());                  // APB full write
      idle(gaps[g]); wr(pool_addr(), rnd_data(), SW'(1));          // APB partial write (RMW)
      begin                                                        // DECERR needs a CTRL write
        reg_wr(32'h004, DW'(0));                                       // disable: window -> DECERR
        idle(gaps[g]); rd(pool_addr());                            // DECERR read
        idle(gaps[g]); wr(pool_addr(), rnd_data());                // DECERR write
        reg_wr(32'h004, DW'(1));
      end
    end
  endtask

  // COV-APB cp_region: transfers in every PADDR region, read and write: first window word,
  // low 64 KB, lower half, upper half (PADDR[31] = 1), last window word.
  task region_sweep();
    bit [31:0] r[5] = '{32'h0000_1000, 32'h0000_1000 + 32'(SW) * $urandom_range(1, 32'h3BFF / SW),
                        32'h0001_0000 + 32'(SW) * $urandom_range(0, 32'h0FFF_FFFF),
                        32'h8000_0000 + 32'(SW) * $urandom_range(0, 32'h0FFF_FFFF), 32'hFFFF_FFFF & ~32'(SW - 1)};
    foreach (r[i]) begin wr(r[i], rnd_data()); rd(r[i]); end
  endtask

  // COV-DATA (REQ-WR-01, REQ-RD-01): data-value corners through every byte lane, written
  // with a full strobe and read back: all zeros, all ones, alternating 0x55 / 0xAA, and a
  // walking one inside each byte (the same byte replicated on every lane). With full_walk = 1
  // also a single 1 walked across the whole data word (DW writes and reads), so every bit line
  // of the bus is driven alone with all others 0. Dedicated words, so the read-back value is
  // the pattern just written.
  task data_corners(bit full_walk = 0);
    bit [7:0]  pat[4] = '{8'h00, 8'hFF, 8'h55, 8'hAA};
    bit [31:0] base   = 32'h4000_8000;
    foreach (pat[i]) begin
      wr(base + 32'(i * SW), {SW{pat[i]}}); rd(base + 32'(i * SW));
    end
    for (int b = 0; b < 8; b++) begin
      wr(base + 32'((4 + b) * SW), {SW{8'(1 << b)}}); rd(base + 32'((4 + b) * SW));
    end
    if (full_walk)
      for (int b = 0; b < DW; b++) begin
        bit [DW-1:0] w = '0;
        w[b] = 1'b1;
        wr(base + 32'(16 * SW), w); rd(base + 32'(16 * SW));
      end
  endtask
  // COV-APB x_region_err: PSLVERR returned from every PADDR region, reads and writes.
  task region_sweep_err();
    int unsigned ep = cfg.err_pct;
    cfg.err_pct = 100;
    region_sweep();
    cfg.err_pct = ep;
  endtask
  // Scenario-family gate for the split TS-06 / TS-07 tests.
  function bit fam(string f);
    return cfg.ts_case == "all" || cfg.ts_case == f;
  endfunction

  function bit [DW-1:0] rnd_data();
    return {DW/32{$urandom}};
  endfunction
  // Normal APB region (random waits), word aligned; small pool so reads hit written data.
  function bit [31:0] pool_addr(int unsigned n = 16);
    return 32'h4000_0000 + 32'($urandom_range(0, n - 1)) * SW;
  endfunction
  function bit [31:0] any_apb_addr();
    bit [31:0] a = $urandom_range(32'h0000_1000, 32'hCFFF_FFFF);
    return br_predictor::align(a);
  endfunction
  // 16-bit wait count (one word per count), for the reset-value and maximum thresholds
  function bit [31:0] wait_addr_long(int unsigned waits);
    return 32'hD100_0000 | (32'(waits & 16'hFFFF) << 8);
  endfunction
  function bit [31:0] wait_addr(int unsigned waits, int unsigned word = 0);
    return 32'hD000_0000 | (32'(waits & 255) << 8) | (32'(word & 15) * SW);
  endfunction
endclass

// TS-01: one of each basic operation.
class br_smoke_seq extends br_base_seq;
  `uvm_object_utils(br_smoke_seq)
  function new(string name = "br_smoke_seq"); super.new(name); endfunction
  task body();
    rd(32'h000);                                   // ID
    rd(32'h004); rd(32'h008);                      // CTRL / TIMEOUT reset values
    reg_wr(32'h008, 32'h0000_0020); rd(32'h008);       // TIMEOUT RW
    wr(32'h4000_0000, 32'hDEAD_BEEF); rd(32'h4000_0000);
    wr(32'h4000_0000, 32'h0000_00AA, 4'b0001);     // partial: read-modify-write
    rd(32'h4000_0000);
    rd(32'h4000_0010);                             // unwritten location
    wr(wait_addr(3), 32'h1234_5678); rd(wait_addr(3));   // three wait states
    idle(5);
  endtask
endclass

// TS-02: register block: reset values, RW fields with byte strobes, RO and reserved
// locations ignore writes, register access while the bridge is disabled.
class br_csr_seq extends br_base_seq;
  `uvm_object_utils(br_csr_seq)
  function new(string name = "br_csr_seq"); super.new(name); endfunction
  task body();
    bit [31:0] offs[] = '{32'h000, 32'h004, 32'h008, 32'h00C, 32'h010, 32'h014, 32'h018, 32'h01C, 32'h100, 32'h800, 32'hFFC};
    foreach (offs[i]) rd(offs[i]);                                  // reset values / RAZ
    foreach (offs[i]) if (offs[i] != 32'h004 && offs[i] != 32'h008) begin
      wr(offs[i], rnd_data()); rd(offs[i]);                         // RO / reserved: write ignored
    end
    // TIMEOUT byte lanes
    reg_wr(32'h008, 32'hFFFF_FFFF, 4'b0000); rd(32'h008);
    reg_wr(32'h008, 32'h0000_00AB, 4'b0001); rd(32'h008);
    reg_wr(32'h008, 32'h0000_CD00, 4'b0010); rd(32'h008);
    reg_wr(32'h008, 32'hFFFF_FFFF, 4'b1100); rd(32'h008);              // reserved bits stay 0
    reg_wr(32'h008, 32'hFFFF_FFFF);          rd(32'h008);
    // CTRL: strobe 0 ignored, reserved bits read 0, TO_EN alone, disable
    reg_wr(32'h004, 32'h0000_0000, 4'b0000); rd(32'h004);
    reg_wr(32'h004, 32'hFFFF_FFFF);          rd(32'h004);
    reg_wr(32'h004, 32'h0000_0002);          rd(32'h004);              // enable = 0, TO_EN = 1
    foreach (offs[i]) rd(offs[i]);                                  // block stays accessible
    reg_wr(32'h004, 32'h0000_0001);          rd(32'h004);
    reg_wr(32'h008, 32'h0000_1000);
    repeat (60) begin                                               // random register traffic
      bit [31:0] o = offs[$urandom_range(0, offs.size() - 1)];
      if ($urandom_range(0, 2) == 0) begin
        if (o == 32'h004) wr(o, DW'({$urandom_range(0, 1), 1'b1}), $urandom);   // keep enabled
        else              wr(o, rnd_data(), $urandom);
      end else rd(o);
    end
    reg_wr(32'h004, 32'h0000_0001);
    // Empty-strobe writes to the read-only and reserved locations (COV-CSR x_reg_wstrb *_x_none)
    foreach (offs[i]) if (offs[i] != 32'h004 && offs[i] != 32'h008) begin
      wr(offs[i], rnd_data(), '0); rd(offs[i]);
    end
    // Register writes with AW first / W first and with B back-pressure of one and of several
    // cycles (COV-TXN x_kind_order and x_kind_bp, csr_wr cells)
    for (int d = 1; d <= 2; d++) begin
      reg_wr(32'h008, DW'(32'h0000_1000), '1, 0, d);          // AW first, W d cycles later
      reg_wr(32'h008, DW'(32'h0000_1000), '1, d, 0);          // W first, AW d cycles later
      reg_wr(32'h008, DW'(32'h0000_1000), '1, 0, 0, d);       // BREADY held d cycles
      rd(32'h008);
    end
    // Register writes under B back-pressure. The collector's policy rdl = n raises BREADY n
    // cycles after BVALID is first seen, so rdl = 0 makes BVALID wait exactly 1 cycle
    // (x_kind_bp csr_wr x one) and rdl = 1..3 longer (x more).
    for (int d = 0; d <= 3; d++) reg_wr(32'h008, DW'(32'h0000_1000), '1, 0, 0, d);
    // Every single byte lane, and a two-lane strobe, into each writable register (COV-CSR
    // cp_wr_lanes): TIMEOUT lane 1 alone writes TO_CYCLES[15:8] only, lanes 2-3 are reserved
    // (read 0); CTRL lanes 1-3 hold only reserved bits. CTRL data keeps ENABLE = 1, TO_EN = 0.
    for (int l = 0; l < 4; l++) begin
      reg_wr(32'h008, 32'hA5C3_96E1, 4'(1 << l)); rd(32'h008);
      reg_wr(32'h004, 32'hFFFF_FF01, 4'(1 << l)); rd(32'h004);
    end
    reg_wr(32'h008, 32'h0000_3C00, 4'b0110); rd(32'h008);
    reg_wr(32'h004, 32'h0000_0001, 4'b1001); rd(32'h004);
    reg_wr(32'h008, 32'h0000_1000);
    reg_wr(32'h004, 32'h0000_0001);
    decode_boundaries();
  endtask
endclass

// TS-03: APB reads and full writes with random wait states, request delays and
// response back-pressure; data written is read back through the bridge.
class br_apb_rw_seq extends br_base_seq;
  `uvm_object_utils(br_apb_rw_seq)
  int unsigned n_ops = 300;
  function new(string name = "br_apb_rw_seq"); super.new(name); endfunction
  task body();
    repeat (n_ops) begin
      bit [31:0] a = ($urandom_range(0, 9) == 0) ? any_apb_addr() : pool_addr();
      // knobs from br_axi_item's constraints (c_delays: AW/W/AR launch 0-3; c_resp: READY -1..4)
      if ($urandom_range(0, 1)) send_rand(BR_WRITE, a, 0, 1, '1);   // full write (strobe pinned)
      else                      send_rand(BR_READ, a);
    end
    // Long APB waits (16-24 wait states; CTRL.TO_EN is 0 out of reset, so nothing times out),
    // completing OKAY and PSLVERR, with B/R held off 1-3 cycles (COV-APB cp_waits long,
    // x_dir_waits_err long, COV-TXN x_kind_waits *_x_long, x_resp_bp slverr).
    begin
      int unsigned mw = cfg.max_wait, zp = cfg.zero_wait_pct, ep = cfg.err_pct;
      cfg.max_wait = 24; cfg.zero_wait_pct = 0;
      for (int e = 0; e < 2; e++) begin
        cfg.err_pct = e ? 100 : 0;
        repeat (10) begin
          wr(pool_addr(), rnd_data(), '1, 0, 0, $urandom_range(1, 3));
          rd(pool_addr(), 0, $urandom_range(1, 3));
          wr(pool_addr(), rnd_data(), SW'($urandom_range(1, (1 << SW) - 2)), 0, 0, $urandom_range(0, 3));   // RMW legs
        end
      end
      cfg.max_wait = mw; cfg.zero_wait_pct = zp; cfg.err_pct = ep;
    end
    data_corners();                                // COV-DATA corner bytes on every lane
  endtask
endclass

// TS-04: every WSTRB value, with and without wait states on both RMW legs; read back.
class br_strobe_seq extends br_base_seq;
  `uvm_object_utils(br_strobe_seq)
  function new(string name = "br_strobe_seq"); super.new(name); endfunction
  task body();
    for (int s = 0; s < (1 << SW) && s < 256; s++) begin
      wr(pool_addr(), rnd_data(), SW'(s));
      wr(wait_addr(s % 3, s), rnd_data(), SW'(s));
      rd(wait_addr(s % 3, s));
    end
    for (int s = 0; s < 16; s++) begin                // partial writes hitting slave errors
      wr(32'hE000_0000 | 32'(s * SW), rnd_data(), SW'(s));      // read-leg / full-write error
      wr(32'hE100_0000 | 32'(s * SW), rnd_data(), SW'(s));      // write-leg error
    end
    data_corners(1);                                 // COV-DATA corners + walking one across the word
  endtask
endclass

// TS-05: error mapping (MAS §8.1): PSLVERR on reads, full writes, both RMW legs; DECERR
// when the bridge is disabled; STATUS / ERR_ADDR / ERR_INFO after each error.
class br_error_seq extends br_base_seq;
  `uvm_object_utils(br_error_seq)
  function new(string name = "br_error_seq"); super.new(name); endfunction
  task body();
    read_err_regs();                                         // no error yet
    rd(32'hE000_0010);             read_err_regs();          // read PSLVERR
    wr(32'hE000_0020, rnd_data()); read_err_regs();          // full write PSLVERR
    wr(32'hE000_0030, rnd_data(), 4'b0011); read_err_regs(); // RMW read-leg PSLVERR
    wr(32'hE100_0040, rnd_data(), 4'b0001); read_err_regs(); // RMW write-leg PSLVERR
    wr(32'hE100_0044, rnd_data());          read_err_regs(); // full write, write-only error
    rd(32'hE100_0048);             read_err_regs();          // read OK; error regs keep last error
    // unaligned errored accesses (AMB-05): ERR_ADDR records the AXI address as issued
    rd(32'hE000_0051);             read_err_regs();          // read PSLVERR, low bits 01
    wr(32'hE000_0062, rnd_data()); read_err_regs();          // write PSLVERR, low bits 10
    wr(32'hE000_0073, rnd_data(), SW'(1) << 3); read_err_regs(); // RMW read-leg PSLVERR, low bits 11
    // DECERR: bridge disabled
    reg_wr(32'h004, 32'h0);
    rd(32'h5000_0000);             read_err_regs();
    wr(32'h5000_0004, rnd_data()); read_err_regs();
    wr(32'h5000_0008, rnd_data(), 4'b0100); read_err_regs();
    rd(32'hE000_0000);             read_err_regs();          // DECERR wins: no APB transfer at all
    rd(32'h000);                                             // register block still OK
    // disabled with the timeout enabled (CTRL = 0x2): still DECERR, no APB transfer, no timeout
    // (COV-TXN x_kind_cfg dec_*_x_disabled_x_on)
    reg_wr(32'h004, 32'h2);
    rd(32'h5000_0010);             read_err_regs();
    wr(32'h5000_0014, rnd_data()); read_err_regs();
    wr(32'h5000_0018, rnd_data(), 4'b0001);
    rd(32'h5000_0023);             read_err_regs();          // unaligned DECERR read: ERR_ADDR as issued (AMB-05)
    wr(32'h5000_0026, rnd_data()); read_err_regs();          // unaligned DECERR write
    reg_wr(32'h004, 32'h1);
    rd(32'h5000_0000);                                       // enabled again: OKAY
    // timeouts recorded in ERR_ADDR, aligned and unaligned, read and write (never-ready region
    // 0xF0, TO_CYCLES = 4; COV-ERRADDR x_state_src / x_src_dir)
    set_timeout(16'h0004, 1);
    rd(32'hF000_0100);             read_err_regs();          // aligned timeout read
    rd(32'hF000_0107);             read_err_regs();          // unaligned timeout read
    wr(32'hF000_0200, rnd_data()); read_err_regs();          // aligned timeout write
    wr(32'hF000_0209, rnd_data()); read_err_regs();          // unaligned timeout write
    set_timeout(16'h1000, 0);                                // back to the reset values (§9.2)
    // random PSLVERR in the normal region
    cfg.err_pct = 30;
    repeat (120) begin
      bit [31:0] a = pool_addr();
      case ($urandom_range(0, 3))
        0: rd(a);
        1: wr(a, rnd_data());
        2: wr(a, rnd_data(), $urandom);
        3: read_err_regs();
      endcase
    end
    cfg.err_pct = 0;
    // PSLVERR after a long wait (16-24 wait states, timeout disabled) on reads and writes
    // (COV-APB x_dir_waits_err long x pslverr), chosen per transaction through the responder
    // plan (br_apb_mem::plan) so every one is a long-wait error, not a random draw; then the
    // same addresses answered OKAY with zero and with a long wait (the plan, not the region,
    // decides the response).
    for (int i = 0; i < 6; i++) begin
      bit [31:0] a = pool_addr(), b = pool_addr();
      apb_plan(a, 0, 16 + $urandom_range(0, 8), 1); rd(a);
      apb_plan(b, 1, 16 + $urandom_range(0, 8), 1); wr(b, rnd_data());
      apb_plan(a, 0, 0, 0);                         rd(a);
      apb_plan(b, 1, 20, 0);                        wr(b, rnd_data());
    end
    read_err_regs();
    region_sweep_err();                              // PSLVERR in every PADDR region (COV-APB x_region_err)
    read_err_regs();                                 // ERR_ADDR = last region (last window word)
  endtask
endclass

// TS-06: PREADY timeout (MAS §7.4, §9.3, §9.4): limit exactly at TO_CYCLES wait states
// (completes) and one beyond (aborts), on reads, full writes and both RMW legs, for
// several thresholds; no timeout when TO_EN = 0.
class br_timeout_seq extends br_base_seq;
  `uvm_object_utils(br_timeout_seq)
  function new(string name = "br_timeout_seq"); super.new(name); endfunction
  task body();
    int unsigned thr[] = '{0, 1, 3, 8, 16};
    int unsigned leg_thr[] = '{1, 3, 8};
    if (fam("limits"))                          // TS-06a: limit exactly / one beyond, every leg
    foreach (thr[i]) begin
      int unsigned t = thr[i];
      set_timeout(t, 1);
      rd(wait_addr(t));                         // exactly TO_CYCLES waits: completes
      rd(wait_addr(t + 1));                     // one more: timeout
      read_err_regs();
      wr(wait_addr(t, 1), rnd_data());          // completes
      wr(wait_addr(t + 1, 1), rnd_data());      // timeout on the write
      wr(wait_addr(t + 1, 2), rnd_data(), 4'b0001);   // timeout on the RMW read leg
      wr(32'hF100_0000, rnd_data(), 4'b0010);   // RMW read OK, write leg never ready
      wr(32'hF000_0000, rnd_data());            // never ready
      rd(32'hF000_0004);
      read_err_regs();
    end
    if (fam("limits")) begin
      set_timeout(16'h0100, 1);                 // large threshold, transfers well below it
      rd(wait_addr(5)); wr(wait_addr(9, 1), rnd_data());   // (COV-TO x_thr_out big_thr x below)
    end
    // TS-06b (AMB-14): the timeout count restarts for each APB leg of a partial write. The
    // read leg waits exactly TO_CYCLES (completes at the limit) and the write leg then waits
    // for ever (0xF2 region): the write leg is abandoned after its own TO_CYCLES + 1 not-ready
    // cycles, not after the total of both legs. A partial write whose two legs each wait
    // exactly TO_CYCLES completes OKAY although the sum exceeds TO_CYCLES.
    if (fam("rmw_legs")) begin
      foreach (leg_thr[i]) begin
        int unsigned t = leg_thr[i];
        set_timeout(t, 1);
        wr(32'hF200_0000 | (32'(t) << 8), rnd_data(), 4'b0001);   // read leg t waits, write leg times out
        read_err_regs();                                           // TIMEOUT on the write leg (ERR_INFO)
        wr(wait_addr(t, 5), rnd_data(), 4'b0100);                   // both legs t waits: completes OKAY
        rd(wait_addr(t, 5));
      end
      set_timeout(16'h1000, 0);
    end
    if (fam("off")) begin                       // TS-06c: TO_EN = 0
      set_timeout(16'h0040, 0);                 // TO_EN = 0: long waits complete
      rd(wait_addr(200)); wr(wait_addr(150, 3), rnd_data()); wr(wait_addr(90, 4), rnd_data(), 4'b1000);
      set_timeout(16'h0000, 0);                 // TO_EN = 0 with TO_CYCLES = 0: still no timeout
      rd(wait_addr(0)); rd(wait_addr(7)); wr(wait_addr(5, 1), rnd_data()); wr(wait_addr(3, 2), rnd_data(), 4'b0100);
      rd(wait_addr(20));                        // a long wait (>= 16) with TO_CYCLES = 0 and TO_EN = 0
    end
    if (!fam("wide")) begin set_timeout(16'h1000, 0); return; end
    set_timeout(16'h1000, 1);                   // TS-06d: reset-value threshold
    rd(wait_addr(255));                         // well below 0x1000: completes
    rd(wait_addr_long(16'h1000));               // exactly 0x1000 waits: completes at the limit
    rd(32'hF000_0008);                          // never ready: aborts after exactly 0x1001 not-ready cycles
    set_timeout(16'hFFFF, 1);                   // largest threshold (§9.4): 16-bit counter, no wrap
    rd(wait_addr(255));                         // far below the limit: completes
    rd(wait_addr_long(16'hFFFF));               // exactly 0xFFFF waits: completes at the limit
    wr(32'hF000_0010, rnd_data());              // never ready: aborts after exactly 0x10000 not-ready cycles
    read_err_regs();
    set_timeout(16'h1000, 0);
  endtask
endclass

// TS-07: channel ordering and flow control: AW before W, W before AW, write and read in
// the same cycle (write-first, MAS §8.2), B/R back-pressure, back-to-back requests.
class br_ordering_seq extends br_base_seq;
  `uvm_object_utils(br_ordering_seq)
  function new(string name = "br_ordering_seq"); super.new(name); endfunction
  task body();
    if (fam("order"))                             // TS-07a: AW/W arrival order
    for (int d = 1; d <= 4; d++) begin
      wr(pool_addr(), rnd_data(), '1, 0, d);      // AW first
      wr(pool_addr(), rnd_data(), '1, d, 0);      // W first
      wr(pool_addr(), rnd_data(), 4'b0110, d, 0);
    end
    if (fam("race"))                              // TS-07b: same-cycle write + read
    repeat (25) begin                             // same-cycle write + read
      bit [31:0] a = pool_addr();
      race(a, rnd_data(), ($urandom_range(0, 1) ? '1 : SW'($urandom)), $urandom_range(0, 1) ? a : pool_addr(),
           $urandom_range(0, 3) - 1);
    end
    if (fam("bp"))                                // TS-07c: response back-pressure, back-to-back
    for (int r = -1; r <= 4; r++) begin           // response back-pressure
      wr(pool_addr(), rnd_data(), '1, 0, 0, r);
      rd(pool_addr(), 0, r);
      rd(32'h000, 0, r);
    end
    if (fam("bp"))
    repeat (60) begin                             // back-to-back, no idle cycles
      bit [31:0] a = pool_addr(4);
      if ($urandom_range(0, 1)) wr(a, rnd_data(), $urandom_range(0, 3) ? '1 : SW'($urandom));
      else rd(a);
    end
    // REQ-ORD-02 skew sweep: AW, W and AR launched 0-2 cycles apart in every combination,
    // so the read meets the write on AW alone, W alone, both, or neither.
    if (fam("race"))
    for (int awd = 0; awd <= 2; awd++)
      for (int wd = 0; wd <= 2; wd++)
        for (int ard = 0; ard <= 2; ard++)
          race_skew(pool_addr(), rnd_data(), (awd + wd + ard) % 3 ? '1 : SW'(4'b0101), pool_addr(),
                    awd, wd, ard, $urandom_range(0, 2) - 1);
    // Sustained write contention beside a pending read (AMB-17, TS-07b): the AR is presented
    // with the first write (ard = 0) or while it is in service (ard = 1, 3), and every IDLE
    // cycle of the stream sees a new write. The MAS has write priority (§8.2) and no fairness
    // rule, so the read is held for the whole stream and accepted in the first IDLE cycle with
    // no write presented (A_WRITE_FIRST / CHK-WRITE-FIRST each IDLE cycle, CHK-ACCEPT-BUSY,
    // A_RESP_ORDER; A_REQ_ACCEPT_LIVENESS bounds the hold-off).
    if (fam("race"))
    // Stream lengths 2 and 3 (COV-REQ cp_overtaken few) as well as 4, 8 and 16 (stream).
    for (int i = 0; i < 5; i++) begin
      int unsigned n = (i == 0) ? 2 : (i == 1) ? 3 : (i == 2) ? 4 : (i == 3) ? 8 : 16;
      storm(32'h1000_0400 + 32'(i * 32'h100), pool_addr(), n, (i % 3 == 0) ? 0 : (i % 3 == 1) ? 1 : 3);
      storm(32'h1000_0A00 + 32'(i * 32'h100), pool_addr(), n, 0, 1);   // B / R READY late (back-pressure)
    end
    // A write presented while a read is in service (read into 4-6 wait states, write 1-4
    // cycles later), and a read presented while a write (full or RMW) is in service.
    if (fam("busy"))                              // TS-07d: request presented while busy
    for (int k = 1; k <= 4; k++) begin
      race_skew(pool_addr(), rnd_data(), '1, wait_addr(3 + k % 3, k), k, k, 0);
      race_skew(wait_addr(3 + k % 3, k), rnd_data(), k[0] ? '1 : SW'(4'b0011), pool_addr(), 0, 0, k);
    end
    // Pipelined requests: up to 2-3 in flight from the master; the single-outstanding
    // bridge must hold each new request off until the previous response is taken (§2).
    if (fam("pipe"))                              // TS-07e: pipelined master, 2-3 in flight
    for (int depth = 2; depth <= 3; depth++) begin
      cfg.outstanding = depth;
      repeat (30) begin
        bit [31:0] a = pool_addr(4);
        randcase   // write / read knobs from br_axi_item's constraints (c_delays, c_resp, c_strb)
          3: send_rand(BR_WRITE, a);
          3: send_rand(BR_READ, a);
          1: rd(32'h00C);
          1: race_skew(a, rnd_data(), '1, pool_addr(4), $urandom_range(0, 2), $urandom_range(0, 2), $urandom_range(0, 2));
        endcase
      end
    end
    blocking();
  endtask
endclass

// TS-08: reset in every phase (idle, capture, APB setup/access, response), asserted on
// an edge and mid-cycle; register values return to reset; traffic recovers.
class br_reset_seq extends br_base_seq;
  `uvm_object_utils(br_reset_seq)
  function new(string name = "br_reset_seq"); super.new(name); endfunction
  task body();
    do_reset(2, 0); do_reset(1, 1);
    // Error record cleared by reset (§9.2, AMB-12; COV-ERRADDR zero_after_reset, COV-ERRREC
    // reset_clears): a PSLVERR read (aligned) and a write (unaligned) are recorded, then a reset
    // on an edge and one mid-cycle each return STATUS / ERR_ADDR / ERR_INFO to zero.
    rd(32'hE000_0010);             read_err_regs();
    do_reset(2, 0);                read_err_regs();
    wr(32'hE000_0023, rnd_data()); read_err_regs();
    do_reset(1, 1);                read_err_regs();
    // Directed phase sweep. Half-captured write: AW accepted, W held back 4 cycles, reset
    // 1-2 cycles in. RMW: partial write into 2 wait states per leg, reset 2-9 cycles in,
    // which walks the reset across capture, read leg, write-back leg and response.
    for (int at = 1; at <= 3; at++)
      for (int m = 0; m <= 1; m++) begin           // on the edge and mid-cycle (x_phase_mid)
        send(BR_WRITE, pool_addr(), rnd_data(), '1, 0, 4, -1, 0, at, m, 1);   // AW captured, W pending
        rd(32'h008);
        send(BR_WRITE, pool_addr(), rnd_data(), '1, 4, 0, -1, 0, at, m, 1);   // W captured, AW pending
        rd(32'h008);
      end
    for (int at = 2; at <= 9; at++) begin
      send(BR_WRITE, wait_addr(2, at), rnd_data(), 4'b0011, 0, 0, -1, 0, at, at[0], 1 + at % 3);
      rd(32'h004);
    end
    // Register and DECERR transactions hit by a reset (x_phase_kind register/DECERR cells):
    // reset 0-3 cycles after the request launches, i.e. before acceptance, in the capture
    // cycle and during the response, with B/R back-pressure holding the response.
    for (int at = 0; at <= 3; at++) begin
      send(BR_READ,  32'h000, '0, '1, 0, 0, 3, 0, at, at[0], 1);             // register read (ID)
      send(BR_WRITE, 32'h008, DW'(32'h0000_0077), '1, 0, 0, 3, 0, at, at[0], 1); // register write
      rd(32'h008);                                                            // 0x1000 if the reset landed
    end
    for (int at = 0; at <= 3; at++) begin
      reg_wr(32'h004, DW'(0));                                                    // disable: APB window decodes to DECERR
      send(BR_READ,  32'h5000_0000, '0, '1, 0, 0, 3, 0, at, at[0], 1);
      send(BR_WRITE, 32'h5000_0010, rnd_data(), '1, 0, 0, 3, 0, at, at[0], 1);
      reg_wr(32'h004, DW'(1));                                                    // reset re-enables; harmless if it did not land
    end
    // Reset while a transfer waits with the timeout armed (TO_EN = 1, TO_CYCLES = 12): the
    // reset lands 4-9 cycles into the wait, before the abort deadline, on a read and on an
    // RMW write. The reset discards the transaction, returns CTRL/TIMEOUT to their reset values
    // (TO_EN = 0, 0x1000) and leaves no stale timeout: the following long-wait read completes.
    for (int at = 6; at <= 11; at += 5) begin
      set_timeout(12, 1);
      send(BR_READ,  32'hF000_0100, '0, '1, 0, 0, -1, 0, at, at[0], 2);               // never ready, reset mid-wait
      rd(32'h004); rd(32'h008);                                                        // reset values again
      set_timeout(12, 1);
      send(BR_WRITE, wait_addr(40, 7), rnd_data(), 4'b0011, 0, 0, -1, 0, at, at[0], 2); // RMW read leg waiting
      rd(wait_addr(20, 7));                                                            // TO_EN back to 0: completes
    end
    repeat (40) begin
      bit [31:0] a = ($urandom_range(0, 1)) ? wait_addr($urandom_range(0, 6), $urandom_range(0, 15)) : pool_addr();
      int at = $urandom_range(0, 9);
      bit mid = $urandom_range(0, 1);
      reg_wr(32'h008, 32'h0000_0055);                 // non-reset register value
      // random AW/W/AR launch skew, so the reset also lands on half-captured writes of either order
      case ($urandom_range(0, 2))
        0: send(BR_WRITE, a, rnd_data(), '1, $urandom_range(0, 3), $urandom_range(0, 3), $urandom_range(0, 4) - 1, 0, at, mid, $urandom_range(1, 3));
        1: send(BR_WRITE, a, rnd_data(), 4'b0101, $urandom_range(0, 3), $urandom_range(0, 3), $urandom_range(0, 4) - 1, 0, at, mid, $urandom_range(1, 3));
        2: send(BR_READ,  a, '0, '1, $urandom_range(0, 3), 0, $urandom_range(0, 4) - 1, 0, at, mid, $urandom_range(1, 3));
      endcase
      rd(32'h008);                                // 0x1000 again if the reset hit
      rd(32'h004);
      rd(a);                                      // traffic recovers
    end
  endtask
endclass

// TS-09: unaligned addresses (MAS §5): low address bits ignored on APB and registers.
class br_unaligned_seq extends br_base_seq;
  `uvm_object_utils(br_unaligned_seq)
  function new(string name = "br_unaligned_seq"); super.new(name); endfunction
  task body();
    for (int lo = 1; lo < SW; lo++) begin
      wr(32'h4000_0100 + lo, rnd_data());
      rd(32'h4000_0100 + lo);
      wr(32'h4000_0200 + lo, rnd_data(), 4'b0011);
      rd(32'h4000_0200);
      rd(32'h000 + lo);                           // ID
      rd(32'h004 + lo);                           // CTRL
      reg_wr(32'h008 + lo, 32'h0000_0123, 4'b0011);   // TIMEOUT
      rd(32'h008);
      rd(32'h800 + lo);                           // reserved control-block space
    end
    reg_wr(32'h008, 32'h0000_1000);
    // Unaligned accesses on the decode edges, enabled and disabled (REQ-ADDR-02/03/04,
    // COV-TXN x_region_low): the last control-block word (0x0FFC / 0x0FF8 aligned, reserved:
    // read-as-zero, writes ignored), the first APB-window word (PADDR 0x1000) and the last one
    // (up to 0xFFFF_FFFF). Each low-bit offset must decode with the aligned word: the control
    // block never forwards, the window forwards with the low bits cleared while enabled and
    // answers DECERR while disabled.
    for (int en = 1; en >= 0; en--) begin
      reg_wr(32'h004, 32'(en));
      for (int lo = 0; lo < SW; lo++) begin         // lo = 0: the aligned edge words themselves
        rd(32'h0000_1000 - SW + lo);
        wr(32'h0000_1000 - SW + lo, rnd_data());
        rd(32'h0000_1000 + lo);
        wr(32'h0000_1000 + lo, rnd_data());
        rd(32'hFFFF_FFFF - (SW - 1) + lo);
        wr(32'hFFFF_FFFF - (SW - 1) + lo, rnd_data(), SW'(1) << lo);
      end
    end
    reg_wr(32'h004, 32'h1);
  endtask
endclass

// TS-10: constrained-random mix of everything above.
class br_random_seq extends br_base_seq;
  `uvm_object_utils(br_random_seq)
  int unsigned n_items = 600;
  function new(string name = "br_random_seq"); super.new(name); endfunction
  task body();
    void'($value$plusargs("N_ITEMS=%d", n_items));
    cfg.max_wait = 6;
    decode_boundaries();
    for (int i = 0; i < n_items; i++) begin
      bit [31:0] a = ($urandom_range(0, 3) == 0) ? any_apb_addr() : pool_addr(32);
      bit [SW-1:0] s = ($urandom_range(0, 1)) ? '1 : SW'($urandom);
      if ($urandom_range(0, 4) == 0) a = a | ($urandom & (SW - 1)); // unaligned: any offset inside the data word (0..SW-1)
      if (i % 50 == 0) cfg.outstanding = $urandom_range(1, 3);   // blocking or pipelined phases
      if (i % 50 == 49) reg_wr(32'h004, 32'h1);                      // keep the bridge mostly enabled
      randcase
        30: send_rand(BR_WRITE, a);                               // item constraints: delays, READY policy, strobes
        30: send_rand(BR_READ, a);
        6:  rd(32'($urandom_range(0, 9)) * 4);                   // registers incl. reserved
        2:  reg_wr(32'h004, DW'($urandom_range(0, 3)));              // enable / TO_EN
        2:  reg_wr(32'h008, DW'($urandom_range(0, 12)));             // small thresholds
        6:  wr(wait_addr($urandom_range(0, 14), $urandom_range(0, 15)), rnd_data(), s);
        6:  rd(wait_addr($urandom_range(0, 14), $urandom_range(0, 15)));
        4:  send_rand(BR_RACE, a, pool_addr(32));                 // AW/W/AR skew from c_delays
        4:  if ($urandom_range(0, 1)) wr(($urandom_range(0, 1) ? 32'hE000_0000 : 32'hE100_0000) | a[15:0], rnd_data(), s);   // PSLVERR: every leg (E0) or write leg only (E1)
            else rd(32'hE000_0000 | a[15:0]);                                                          // read PSLVERR (E0 errors every transfer)
        2:  send_rand($urandom_range(0, 1) ? BR_WRITE : BR_READ, a, 0, 0, '1, 1);   // in-flight reset (c_rst), random skew
        2:  idle($urandom_range(1, 6));
      endcase
    end
    reg_wr(32'h004, 32'h1);
    blocking();
    region_sweep();
    region_sweep_err();
    gap_sweep();
  endtask
endclass
