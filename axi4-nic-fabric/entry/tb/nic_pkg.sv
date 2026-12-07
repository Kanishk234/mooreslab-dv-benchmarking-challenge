// nic_pkg.sv - testbench package for axi_nic_fabric_top (6 subordinate x 3 manager AXI4 ports).
package nic_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"

  // SVA antecedent evidence: every cover property in sva/ calls sva_hit() from its action
  // block; the base test prints one "SVA-COVER <label> hits=<n>" line per label in
  // report_phase (hits summed over all bound instances), so each log shows which antecedents
  // and stall cases occurred. scripts/collect_evidence.sh takes the union over the regression.
  int unsigned sva_hits[string];
  function automatic void sva_hit(string k); sva_hits[k]++; endfunction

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

  // Default content of never-written memory (shared by responders and the reference model)
  function automatic bit [7:0] init_byte(bit [39:0] a);
    return a[7:0] ^ a[15:8] ^ a[23:16] ^ a[31:24] ^ a[39:32] ^ 8'h5A;
  endfunction

  `include "nic_items.sv"
  `include "nic_env_cfg.sv"
  `include "nic_agents.sv"
  `include "nic_scoreboard.sv"
  `include "nic_coverage.sv"
  `include "nic_env.sv"
endpackage
