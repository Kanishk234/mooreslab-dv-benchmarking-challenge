// nic_pkg.sv - testbench package for axi_nic_fabric_top (6 subordinate x 3 manager AXI4 ports).
package nic_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"

  // SVA cover-hit counters live in sva/nic_sva_cov_pkg.sv (UVM-free, so the checkers stay
  // standalone); the base test prints them as "SVA-COVER <label> hits=<n>" lines.

  localparam int S_COUNT = 6;
  localparam int M_COUNT = 3;
  // Port data widths in bytes (MAS §5.1/§5.2) and manager ID widths
  localparam int S_BYTES [S_COUNT] = '{64, 64, 16, 32, 32, 64};
  localparam int M_BYTES = 64;
  localparam int M_IDW   [M_COUNT] = '{14, 18, 18};
  localparam bit [39:0] M_BASE [M_COUNT] = '{40'h00_0000_0000, 40'h40_0000_0000, 40'h80_0000_0000};
  localparam bit [39:0] WIN_SIZE = 40'h40_0000_0000;   // 2^38 bytes per manager (MAS §6)

  // Target manager for an address, -1 if unmapped (MAS §6: 0xC0_0000_0000 and up -> DECERR)
  function automatic int route(bit [39:0] a);
    return (a[39:38] == 2'b11) ? -1 : int'(a[39:38]);
  endfunction

  // Responder error regions (testbench convention, see nic_env_cfg), selected by addr[37:32]
  // inside every manager window:
  //   0x3F  SLVERR on B and on every R beat
  //   0x3E  SLVERR on B; R beats alternate per 64-byte line (odd lines SLVERR): per-beat errors
  //   0x3D  the target answers DECERR (a target-generated DECERR the fabric must pass through)
  // Writes answered with an error never update memory.
  localparam bit [5:0] RGN_SLVERR = 6'h3F, RGN_BEAT_SLVERR = 6'h3E, RGN_TGT_DECERR = 6'h3D;
  function automatic bit slverr_addr(bit [39:0] a);
    return route(a) >= 0 && a[37:32] inside {RGN_SLVERR, RGN_BEAT_SLVERR};
  endfunction
  function automatic bit [1:0] tgt_b_resp(bit [39:0] a);
    if (route(a) < 0) return 2'b11;
    case (a[37:32]) RGN_SLVERR, RGN_BEAT_SLVERR: return 2'b10; RGN_TGT_DECERR: return 2'b11; default: return 2'b00; endcase
  endfunction
  // Response of one R beat: 'a' is the burst start address, 'beat_addr' the beat's first byte.
  function automatic bit [1:0] tgt_r_resp(bit [39:0] a, bit [39:0] beat_addr);
    if (route(a) < 0) return 2'b11;
    case (a[37:32]) RGN_SLVERR: return 2'b10; RGN_BEAT_SLVERR: return beat_addr[6] ? 2'b10 : 2'b00;
                    RGN_TGT_DECERR: return 2'b11; default: return 2'b00; endcase
  endfunction

  // AXI4 beat addressing (AMBA AXI A3.4.1). For beat n of a burst, returns the address of
  // the first valid byte and the number of valid bytes; the byte lane of address x on a
  // bus of 'bus_bytes' bytes is x % bus_bytes.
  function automatic void beat_bytes(bit [39:0] addr, bit [7:0] len, bit [2:0] size, bit [1:0] burst, int n,
                                     output bit [39:0] first, output int count);
    longint unsigned nb = 1 << size;
    longint unsigned aligned = (addr / nb) * nb;
    longint unsigned an;
    case (burst)
      2'b00: an = addr;                                            // FIXED
      2'b10: begin                                                 // WRAP
        longint unsigned span = nb * (len + 1);
        longint unsigned lower = (addr / span) * span;
        an = aligned + n * nb;
        if (an >= lower + span) an -= span;
      end
      default: an = (n == 0) ? addr : aligned + n * nb;            // INCR
    endcase
    if (n == 0 || burst == 2'b00) begin
      first = an;
      count = int'(((an / nb) * nb) + nb - an);
    end else begin
      first = an;
      count = int'(nb);
    end
  endfunction

  // Default content of never-written memory (shared by responders and the reference model, so a
  // read of a byte nobody wrote is still predicted exactly). Preload path: +NIC_PRELOAD=<file>
  // gives chosen bytes chosen values (one line per run of bytes: "<hex address> <hex byte> ...",
  // '#' starts a comment) and +NIC_INIT_SEED=<hex byte> changes the address-hash pattern of every
  // other byte. nic_load_preload() runs once in nic_env::build_phase, before any traffic.
  bit [7:0] g_preload [bit [39:0]];
  bit [7:0] g_init_seed = 8'h5A;
  function automatic bit [7:0] init_byte(bit [39:0] a);
    if (g_preload.exists(a)) return g_preload[a];
    return a[7:0] ^ a[15:8] ^ a[23:16] ^ a[31:24] ^ a[39:32] ^ g_init_seed;
  endfunction
  function automatic void nic_load_preload();
    string fn, line; int fd, n, seed;
    if ($value$plusargs("NIC_INIT_SEED=%h", seed)) g_init_seed = 8'(seed);
    if (!$value$plusargs("NIC_PRELOAD=%s", fn)) return;
    fd = $fopen(fn, "r");
    if (fd == 0) begin $fatal(1, "NIC_PRELOAD: cannot open %s", fn); return; end
    while ($fgets(line, fd)) begin
      bit [39:0] a; int unsigned b; int pos;
      if (line.len() == 0 || line.getc(0) == 8'd35) continue;
      if ($sscanf(line, "%h", a) != 1) continue;
      pos = 0;
      while (pos < line.len() && !(line.getc(pos) inside {8'd32, 8'd9})) pos++;    // skip the address field
      while (pos < line.len()) begin
        // 8'd32 space, 8'd9 tab, 8'd10 / 8'd13 end of line, 8'd35 '#'
        while (pos < line.len() && (line.getc(pos) == 8'd32 || line.getc(pos) == 8'd9)) pos++;
        if (pos >= line.len() || line.getc(pos) inside {8'd10, 8'd13, 8'd35}) break;
        if ($sscanf(line.substr(pos, line.len() - 1), "%h", b) != 1) break;
        g_preload[a] = 8'(b); a++; n++;
        while (pos < line.len() && !(line.getc(pos) inside {8'd32, 8'd9, 8'd10, 8'd13})) pos++;
      end
    end
    $fclose(fd);
    $display("NIC_PRELOAD: %0d bytes from %s, init seed %02h", n, fn, g_init_seed);
  endfunction

  `include "nic_items.sv"
  `include "nic_env_cfg.sv"
  `include "nic_agents.sv"
  `include "nic_scoreboard.sv"
  `include "nic_coverage.sv"
  `include "nic_env.sv"
endpackage
