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
//   * timeout: with TO_EN = 1 the bridge tolerates TO_CYCLES wait states; a transfer
//     still not ready in the next ACCESS cycle is aborted with SLVERR (§7.4, AMB-03)

typedef struct {
  bit          write;
  bit [31:0]   addr;
} br_step_t;

class br_predictor extends uvm_object;
  `uvm_object_utils(br_predictor)

  // Register state (MAS §9.2 reset values)
  bit        enable;
  bit        to_en;
  bit [15:0] to_cycles;
  bit        last_err_valid;
  bit [1:0]  last_err_code;
  bit [31:0] err_addr;
  bit [3:0]  err_info;        // {TIMEOUT, DECODE_ERR, APB_PSLVERR, IS_WRITE}

  localparam bit [31:0] ID_VALUE = 32'hA2B3_0001;

  function new(string name = "br_predictor"); super.new(name); reset(); endfunction

  function void reset();
    enable = 1; to_en = 0; to_cycles = 16'h1000;
    last_err_valid = 0; last_err_code = 0; err_addr = 0; err_info = 0;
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
  function bit [DW-1:0] csr_read(bit [31:0] a);
    case (align(a) & 32'hFFF)
      32'h000: return DW'(ID_VALUE);
      32'h004: return DW'({30'd0, to_en, enable});
      32'h008: return DW'({16'd0, to_cycles});
      32'h00C: return DW'({28'd0, last_err_code, last_err_valid, 1'b1});
      32'h010: return DW'(err_addr);
      32'h014: return DW'({28'd0, err_info});
      default: return '0;                 // reserved: read-as-zero (§9.2)
    endcase
  endfunction

  // Every register bit is compared, STATUS.BUSY included (AMB-04 closed). Kept as a hook
  // so a future spec answer can mask a field in one place.
  static function bit [DW-1:0] csr_read_mask(bit [31:0] a);
    return '1;
  endfunction

  // Register write with byte strobes; RO and reserved locations ignore writes (§8.1, §9.2).
  function void csr_write(bit [31:0] a, bit [DW-1:0] d, bit [SW-1:0] s);
    case (align(a) & 32'hFFF)
      32'h004: if (s[0]) begin enable = d[0]; to_en = d[1]; end
      32'h008: begin
        if (s[0]) to_cycles[7:0]  = d[7:0];
        if (s[1]) to_cycles[15:8] = d[15:8];
      end
      default: ;
    endcase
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
    last_err_valid = 1;
    err_addr = t.addr;
    case (t.err_src)
      E_PSLVERR: begin last_err_code = 2'b01; err_info = {1'b0, 1'b0, 1'b1, t.is_write}; end
      E_DECERR:  begin last_err_code = 2'b10; err_info = {1'b0, 1'b1, 1'b0, t.is_write}; end
      E_TIMEOUT: begin last_err_code = 2'b11; err_info = {1'b1, 1'b0, 1'b0, t.is_write}; end
      default: ;
    endcase
  endfunction
endclass
