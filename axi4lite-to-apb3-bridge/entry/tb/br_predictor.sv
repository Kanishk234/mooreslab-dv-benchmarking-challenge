// br_predictor.sv - reference model of the bridge, written from the MAS only.
//
// It holds the programmer-visible state (MAS §9 register block) and, for each
// accepted AXI transaction, produces the plan the bridge must execute:
//   * region decode (MAS §9.1): 0x0000_0000-0x0000_0FFF control block, else APB window
//   * APB window access with CTRL.ENABLE = 0 -> DECERR, no APB transfer (§8.1, §7.4)
//   * control block -> no APB transfer, OKAY, register read/write semantics (§9.2-§9.6)
//   * APB read -> one APB read; full write (all WSTRB set) -> one APB write;
//     partial write -> APB read, merge per WSTRB, APB write (§5.1)
//   * PADDR = AXI address with the low log2(DW/8) bits forced to 0 (§5, §9)
//   * error recording: STATUS.LAST_ERR_*, ERR_ADDR, ERR_INFO (§9.5, §9.6)
//   * register state lives in a uvm_reg model (br_reg_model.sv, br_reg_block): writes are
//     predicted through the field access policies, reads return the mirror
//   * timeout: with TO_EN = 1 the bridge tolerates TO_CYCLES wait states; a transfer
//     still not ready in the next ACCESS cycle is aborted with SLVERR (§7.4, AMB-03)

typedef struct {
  bit          write;
  bit [31:0]   addr;
} br_step_t;

class br_predictor extends uvm_object;
  `uvm_object_utils(br_predictor)

  // Register model (MAS §9.2-§9.6): the authoritative register state, including the error
  // record (STATUS, ERR_ADDR, ERR_INFO), which is read only through rm. The three fields
  // below are the control values plan() needs for every transaction, copied from the mirror
  // by sync() after every prediction.
  br_reg_block rm;
  bit        enable;
  bit        to_en;
  bit [15:0] to_cycles;

  function new(string name = "br_predictor");
    super.new(name);
    rm = br_reg_block::type_id::create("rm");
    rm.build();
    reset();
  endfunction

  // Reset values come from the register model (uvm_reg_field reset values, MAS §9.2).
  function void reset();
    rm.reset();
    sync();
  endfunction

  function void sync();
    enable         = rm.CTRL.ENABLE.get_mirrored_value();
    to_en          = rm.CTRL.TO_EN.get_mirrored_value();
    to_cycles      = rm.TIMEOUT.TO_CYCLES.get_mirrored_value();
  endfunction

  // Register at a control-block offset, null for reserved space.
  function uvm_reg reg_at(bit [31:0] a, bit read);
    return rm.default_map.get_reg_by_offset(uvm_reg_addr_t'(a & 32'hFFC), read);
  endfunction

  static function bit [31:0] align(bit [31:0] a);
    return a & ~(32'(SW) - 32'd1);
  endfunction

  static function bit is_csr(bit [31:0] a);
    return a[31:12] == 20'd0;
  endfunction

  static function bit [DW-1:0] merge(bit [DW-1:0] old_w, bit [DW-1:0] new_w, bit [SW-1:0] strb);
    bit [DW-1:0] r = old_w;
    for (int i = 0; i < SW; i++) if (strb[i]) r[i*8 +: 8] = new_w[i*8 +: 8];
    return r;
  endfunction

  // Register read at a (naturally aligned, §5) control-block offset.
  // STATUS.BUSY is predicted 1: the reading transaction is itself in progress when the
  // register is sampled (AMB-04, closed with this rule), and the bit is compared.
  // The data word holds DW/32 consecutive 32-bit registers: sub-word k is the register at
  // the aligned offset + 4k (k = 0 only at DW = 32; at DW = 64 lanes 4-7 carry the register
  // at offset + 4, the AMB-11 interim layout, MAS §5 byte addressing).
  function bit [DW-1:0] csr_read(bit [31:0] a);
    bit [DW-1:0] d = '0;
    for (int k = 0; k < DW / 32; k++) d[k*32 +: 32] = reg_read32(align(a) + 32'(4 * k));
    return d;
  endfunction

  function bit [31:0] reg_read32(bit [31:0] a);
    uvm_reg r = reg_at(a, 1);
    bit [31:0] v;
    if (r == null) return '0;             // reserved: read-as-zero (§9.2)
    v = 32'(r.get_mirrored_value());
    if (r == rm.STATUS) v[0] = 1'b1;      // BUSY: the reading transaction is in progress
    return v;
  endfunction

  // Every register bit is compared, STATUS.BUSY included (AMB-04 closed). Kept as a hook
  // so a future spec answer can mask a field in one place.
  static function bit [DW-1:0] csr_read_mask(bit [31:0] a);
    return '1;
  endfunction

  // Register write with byte strobes; RO and reserved locations ignore writes (§8.1, §9.2).
  // The strobed bytes are merged into the mirror first (WSTRB is a per-byte enable, §5), then
  // the whole register is predicted as written and the field access policies (RO/RW) decide
  // what changes. (uvm_reg_field::predict skips a field whose lowest byte is not enabled,
  // which would be wrong for a TIMEOUT write with WSTRB = 4'b0010.) Each 32-bit sub-word of
  // the data word writes the register at the aligned offset + 4k with its own four strobes.
  function void csr_write(bit [31:0] a, bit [DW-1:0] d, bit [SW-1:0] s);
    for (int k = 0; k < DW / 32; k++)
      reg_write32(align(a) + 32'(4 * k), d[k*32 +: 32], s[k*4 +: 4]);
    sync();
  endfunction

  function void reg_write32(bit [31:0] a, bit [31:0] d, bit [3:0] s);
    uvm_reg r = reg_at(a, 0);
    bit [31:0] new_v;
    if (r == null) return;
    new_v = 32'(r.get_mirrored_value());
    for (int i = 0; i < 4; i++) if (s[i]) new_v[i*8 +: 8] = d[i*8 +: 8];
    void'(r.predict(uvm_reg_data_t'(new_v), -1, UVM_PREDICT_WRITE));
  endfunction

  // Fill in kind, expected response (where known before APB) and the APB step list.
  function void plan(br_txn t, ref br_step_t steps[$]);
    steps.delete();
    t.to_en = to_en; t.to_cycles = to_cycles; t.enabled = enable;
    t.rdata_known = 0; t.err_src = E_NONE; t.err_leg = L_NONE;
    if (is_csr(t.addr)) begin
      t.kind = t.is_write ? K_CSR_WR : K_CSR_RD;
      t.exp_resp = 2'b00;
      if (t.is_write) csr_write(t.addr, t.data, t.strb);
      else begin t.exp_rdata = csr_read(t.addr); t.rdata_known = 1; end
    end else if (!enable) begin
      t.kind = t.is_write ? K_DEC_WR : K_DEC_RD;
      t.exp_resp = 2'b11;
      t.err_src = E_DECERR;
    end else if (!t.is_write) begin
      t.kind = K_APB_RD;
      steps.push_back('{write: 0, addr: align(t.addr)});
    end else if (&t.strb) begin
      t.kind = K_APB_WR_FULL;
      steps.push_back('{write: 1, addr: align(t.addr)});
    end else begin
      t.kind = K_APB_WR_PART;
      steps.push_back('{write: 0, addr: align(t.addr)});
      steps.push_back('{write: 1, addr: align(t.addr)});
    end
  endfunction

  // Record an error response in STATUS / ERR_ADDR / ERR_INFO (§9.5, §9.6).
  // ERR_ADDR holds the AXI address of the failing transaction (AMB-05).
  function void record_error(br_txn t);
    bit [1:0] code; bit [3:0] info;
    case (t.err_src)
      E_PSLVERR: begin code = 2'b01; info = {1'b0, 1'b0, 1'b1, t.is_write}; end
      E_DECERR:  begin code = 2'b10; info = {1'b0, 1'b1, 1'b0, t.is_write}; end
      E_TIMEOUT: begin code = 2'b11; info = {1'b1, 1'b0, 1'b0, t.is_write}; end
      default:   return;
    endcase
    // The bridge (not the bus) writes these RO fields, so they are predicted directly.
    void'(rm.STATUS.LAST_ERR_VALID.predict(1, .kind(UVM_PREDICT_DIRECT)));
    void'(rm.STATUS.LAST_ERR_CODE.predict(code, .kind(UVM_PREDICT_DIRECT)));
    void'(rm.ERR_ADDR.predict(uvm_reg_data_t'(t.addr), .kind(UVM_PREDICT_DIRECT)));
    void'(rm.ERR_INFO.predict(uvm_reg_data_t'(info), .kind(UVM_PREDICT_DIRECT)));
    sync();
  endfunction
endclass
