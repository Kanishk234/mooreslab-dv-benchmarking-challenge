// dma_predictor.sv - programmer's-model reference, written from DMA-MAS-001 §11 and the
// bundled register description (dma_v2_register.xml).
//
//  * Per-channel window at ch*0x100: CHANNEL_CONTROL 0x00 {SYNC_ENABLE[3], MODE[2],
//    IRQ_ENABLE[1], ENABLE[0]}, START[4] write-one pulse reading 0; LENGTH_BYTES 0x04
//    (writes above 1 MiB saturate); SOURCE 0x08; DESTINATION 0x0C; CHANNEL_STATUS 0x10
//    {ERR_CODE[11:4], ERROR[2], DONE[1], BUSY[0]}, DONE/ERROR sticky read-to-clear;
//    SYNC_LATCH 0x14 (bit 0 reads the latch, write-one requests a software start).
//  * Global window at 0xF00: IRQ_STATUS 0x00 sticky read-to-clear per channel,
//    IRQ_ENABLE_MASK 0x04 [N_CH-1:0].
//  * Unmapped offsets read 0 (AMB-07).
//  * Start (MAS §7.1, §11.4): software START / SYNC_LATCH write with the channel enabled,
//    or an external start pulse with ENABLE and SYNC_ENABLE set. Effective length: block
//    mode -> min(LENGTH_BYTES, 1 MiB); packet mode -> one data-bus word (AMB-03).
//
// Sticky bits whose set time is only known to within a few cycles carry an "unsure until"
// cycle; a read inside that window accepts either value (testplan AMB-08).

class dma_predictor extends uvm_object;
  `uvm_object_utils(dma_predictor)
  localparam bit [31:0] MAX_BLOCK = 32'd1048576;

  bit            en[N_CH], irq_en[N_CH], mode_blk[N_CH], sync_en[N_CH];
  bit [31:0]     len[N_CH], src[N_CH], dst[N_CH];
  bit [N_CH-1:0] mask;

  bit            done_st[N_CH], err_st[N_CH];
  int unsigned   st_unsure[N_CH];         // DONE/ERROR may still be settling until this cycle
  bit            code_nz[N_CH];           // ERR_CODE must be non-zero (an error since reset: the last failure cause is kept, BUG-011)
  bit            err_ever[N_CH];          // an error completion since reset (ERR_CODE may leave its reset value 0)
  bit            irq_pend[N_CH];
  int unsigned   irq_unsure[N_CH];

  function new(string name = "dma_predictor"); super.new(name); reset(); endfunction

  function void reset();
    foreach (en[c]) begin
      en[c] = 0; irq_en[c] = 0; mode_blk[c] = 0; sync_en[c] = 0; len[c] = 0; src[c] = 0; dst[c] = 0;
      done_st[c] = 0; err_st[c] = 0; st_unsure[c] = 0; code_nz[c] = 0; err_ever[c] = 0; irq_pend[c] = 0; irq_unsure[c] = 0;
    end
    mask = '0;
  endfunction

  static function bit is_ch(bit [11:0] a);  return a[11:8] < N_CH; endfunction
  static function bit is_glb(bit [11:0] a); return a[11:8] == 4'hF; endfunction

  function bit [31:0] eff_len(int c);
    if (!mode_blk[c]) return 32'd4;
    return (len[c] > MAX_BLOCK) ? MAX_BLOCK : len[c];
  endfunction

  // Register write; returns 1 (and the channel) if it starts a transfer.
  function bit write(bit [11:0] a, bit [31:0] d, output int ch, output dma_start_src_e how);
    ch = a[11:8]; how = S_CTRL;
    if (is_glb(a)) begin
      if (a[7:0] == 8'h04) mask = d[N_CH-1:0];
      return 0;
    end
    if (!is_ch(a)) return 0;
    case (a[7:0])
      8'h00: begin
        en[ch] = d[0]; irq_en[ch] = d[1]; mode_blk[ch] = d[2]; sync_en[ch] = d[3];
        if (d[4] && en[ch]) begin how = S_CTRL; return 1; end
      end
      8'h04: len[ch] = (d > MAX_BLOCK) ? MAX_BLOCK : d;   // REQ-REG-03: register XML, LENGTH_BYTES: writes above 1048576 are saturated
      8'h08: src[ch] = d;
      8'h0C: dst[ch] = d;
      8'h14: if (d[0] && en[ch]) begin how = S_SYNC_LATCH; return 1; end
      default: ;
    endcase
    return 0;
  endfunction

  // REQ-STA-03 / BUG-011: a new start does not clear ERR_CODE (XML: "Last error code captured by
  // the channel"; MAS §8.1 "error code for last failure cause"), so code_nz is not reset here.
  function void on_start(int c); endfunction

  // Completion event (done or error) for channel c, settling until cycle 'unsure'.
  function void on_complete(int c, bit is_err, int unsigned unsure);
    if (is_err) begin err_st[c] = 1; code_nz[c] = 1; err_ever[c] = 1; end
    else        done_st[c] = 1;
    st_unsure[c] = unsure;
    irq_pend[c] = 1; irq_unsure[c] = unsure;
  endfunction

  // Expected read value and the mask of bits that are checked.
  // busy_exp: 0/1 known, 2 = don't care. idle: channel has no transfer pending or active.
  // latched_exp: SYNC_LATCH.LATCHED expected 0 / 1, or 2 = not determined (AMB-11)
  function void read(bit [11:0] a, int unsigned cyc, int busy_exp, bit idle, int latched_exp,
                     output bit [31:0] exp, output bit [31:0] chk);
    int c = a[11:8];
    exp = 0; chk = '1;
    if (is_glb(a)) begin
      case (a[7:0])
        8'h00: for (int i = 0; i < N_CH; i++) begin
                 exp[i] = irq_pend[i];
                 if (cyc <= irq_unsure[i]) chk[i] = 0;
               end
        8'h04: exp = 32'(mask);
        default: ;
      endcase
      return;
    end
    if (!is_ch(a)) return;
    case (a[7:0])
      8'h00: exp = {28'd0, sync_en[c], mode_blk[c], irq_en[c], en[c]};
      8'h04: exp = len[c];
      8'h08: exp = src[c];
      8'h0C: exp = dst[c];
      8'h10: begin
        exp[0] = (busy_exp == 1);
        if (busy_exp == 2) chk[0] = 0;
        exp[1] = done_st[c]; exp[2] = err_st[c];
        if (cyc <= st_unsure[c]) begin chk[1] = 0; chk[2] = 0; chk[11:4] = '0; end
        chk[11:4] = '0;                         // ERR_CODE checked separately (CHK-ERRCODE: non-zero after an error, 0 before the first)
      end
      // AMB-11 (closed): LATCHED = 1 from an accepted start until the descriptor queue accepts
      // the request, 0 otherwise (idle, or the request already queued / running). Bits 31:1 read 0.
      8'h14: begin exp = (latched_exp == 1); if (latched_exp == 2) chk[0] = 0; end
      default: ;
    endcase
  endfunction

  // Read-to-clear side effects (applied after the compare).
  function void after_read(bit [11:0] a, bit [31:0] got, int unsigned cyc);
    int c = a[11:8];
    if (is_glb(a) && a[7:0] == 8'h00) begin
      for (int i = 0; i < N_CH; i++) if (cyc > irq_unsure[i] || got[i]) irq_pend[i] = 0;
    end else if (is_ch(a) && a[7:0] == 8'h10) begin
      if (cyc > st_unsure[c] || got[1]) done_st[c] = 0;
      if (cyc > st_unsure[c] || got[2]) err_st[c]  = 0;
    end
  endfunction
endclass
