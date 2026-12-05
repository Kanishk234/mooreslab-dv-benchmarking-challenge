// br_coverage.sv - functional coverage, sampled on checked transactions only.
//
// Covergroups are declared at package scope with sample() arguments (portable
// IEEE 1800 style; also the form the local simulator supports). Each bin maps to a
// behaviour or corner named in testplan.md (COV-* rows).

// COV-TXN: every transaction kind with every response code, wait-state class,
// AW/W arrival order, response back-pressure and address alignment.
covergroup br_txn_cg with function sample(br_txn_kind_e kind, bit [1:0] resp, int unsigned waits,
                                          br_order_e order, int unsigned resp_wait, bit [1:0] lowbits,
                                          bit queued);
  option.per_instance = 1;
  cp_kind : coverpoint kind {
    bins csr_rd = {K_CSR_RD}; bins csr_wr = {K_CSR_WR}; bins apb_rd = {K_APB_RD};
    bins apb_wr_full = {K_APB_WR_FULL}; bins apb_wr_part = {K_APB_WR_PART};
    bins dec_rd = {K_DEC_RD}; bins dec_wr = {K_DEC_WR};
  }
  cp_resp : coverpoint resp {
    bins okay   = {2'b00};
    bins slverr = {2'b10};
    bins decerr = {2'b11};
    illegal_bins exokay = {2'b01};          // AXI4-Lite has no EXOKAY (MAS §8.1)
  }
  cp_waits : coverpoint waits {
    bins zero = {0}; bins one = {1}; bins few = {[2:4]}; bins many = {[5:15]}; bins long = {[16:$]};
  }
  cp_order : coverpoint order { bins same = {O_SAME}; bins aw_first = {O_AW_FIRST}; bins w_first = {O_W_FIRST}; bins read = {O_READ}; }
  cp_bp : coverpoint resp_wait { bins none = {0}; bins one = {1}; bins more = {[2:$]}; }
  cp_low : coverpoint lowbits;              // unaligned addresses (MAS §5: low bits ignored)
  cp_queued : coverpoint queued;
  x_kind_resp : cross cp_kind, cp_resp {
    ignore_bins csr_err  = binsof(cp_kind) intersect {K_CSR_RD, K_CSR_WR} && binsof(cp_resp) intersect {2'b10, 2'b11};
    ignore_bins dec_ok   = binsof(cp_kind) intersect {K_DEC_RD, K_DEC_WR} && binsof(cp_resp) intersect {2'b00, 2'b10};
    ignore_bins apb_dec  = binsof(cp_kind) intersect {K_APB_RD, K_APB_WR_FULL, K_APB_WR_PART} && binsof(cp_resp) intersect {2'b11};
  }
  x_kind_waits : cross cp_kind, cp_waits {
    ignore_bins no_apb = binsof(cp_kind) intersect {K_CSR_RD, K_CSR_WR, K_DEC_RD, K_DEC_WR};
  }
  x_kind_order : cross cp_kind, cp_order {
    ignore_bins rd = binsof(cp_kind) intersect {K_CSR_RD, K_APB_RD, K_DEC_RD};
    ignore_bins wr = binsof(cp_order) intersect {O_READ};
  }
  x_kind_low : cross cp_kind, cp_low;
  x_kind_bp  : cross cp_kind, cp_bp;
endgroup

// COV-STRB: every WSTRB value on APB-window writes, with the outcome (§5.1).
covergroup br_strb_cg with function sample(bit [3:0] strb, bit [1:0] resp);
  option.per_instance = 1;
  cp_strb : coverpoint strb {
    bins full     = {4'b1111};
    bins none     = {4'b0000};
    bins byte_[]  = {4'b0001, 4'b0010, 4'b0100, 4'b1000};
    bins half[]   = {4'b0011, 4'b1100};
    bins three[]  = {4'b0111, 4'b1011, 4'b1101, 4'b1110};
    bins sparse[] = {4'b0101, 4'b1010, 4'b1001, 4'b0110};
  }
  cp_resp : coverpoint resp { bins okay = {2'b00}; bins slverr = {2'b10}; }
  x_strb_resp : cross cp_strb, cp_resp;
endgroup

// COV-ERR: every error source on every leg it can occur in (§5.1, §7.4, §8.1).
covergroup br_err_cg with function sample(br_err_src_e src, br_err_leg_e leg);
  option.per_instance = 1;
  cp_src : coverpoint src { bins pslverr = {E_PSLVERR}; bins timeout = {E_TIMEOUT}; bins decerr = {E_DECERR}; }
  cp_leg : coverpoint leg { bins none = {L_NONE}; bins read = {L_READ}; bins rmw_read = {L_RMW_READ}; bins write = {L_WRITE}; }
  x_src_leg : cross cp_src, cp_leg {
    ignore_bins dec_leg = binsof(cp_src) intersect {E_DECERR} && binsof(cp_leg) intersect {L_READ, L_RMW_READ, L_WRITE};
    ignore_bins apb_none = binsof(cp_src) intersect {E_PSLVERR, E_TIMEOUT} && binsof(cp_leg) intersect {L_NONE};
  }
endgroup

// COV-TO: timeout threshold classes against the outcome, including the exact boundary.
covergroup br_to_cg with function sample(int unsigned to_cycles, int unsigned outcome);
  option.per_instance = 1;
  cp_thr : coverpoint to_cycles { bins zero = {0}; bins one = {1}; bins mid_thr = {[2:15]}; bins big_thr = {[16:$]}; }
  cp_out : coverpoint outcome { bins below = {0}; bins at_limit = {1}; bins aborted = {2}; }
  x_thr_out : cross cp_thr, cp_out;
endgroup

// COV-TO-OFF: timeout disabled. TO_CYCLES = 0 is the corner where a counter that ignores
// TO_EN would abort at once; a timeout while disabled is illegal.
covergroup br_to_off_cg with function sample(int unsigned to_cycles, int unsigned waits, bit aborted);
  option.per_instance = 1;
  cp_thr   : coverpoint to_cycles { bins zero = {0}; bins nonzero = {[1:$]}; }
  cp_waits : coverpoint waits { bins none = {0}; bins some = {[1:15]}; bins long_wait = {[16:$]}; }
  cp_abort : coverpoint aborted { bins completed = {0}; illegal_bins timeout_while_disabled = {1}; }
  x_thr_waits : cross cp_thr, cp_waits;
endgroup

// COV-CSR: each register (and the reserved space) read and written, enabled and disabled.
covergroup br_csr_cg with function sample(bit [11:0] off, bit is_write, bit enabled);
  option.per_instance = 1;
  cp_reg : coverpoint off {
    bins id = {12'h000}; bins ctrl = {12'h004}; bins timeout = {12'h008};
    bins status = {12'h00C}; bins err_addr = {12'h010}; bins err_info = {12'h014};
    bins reserved = {[12'h018:12'hFFC]};
  }
  cp_dir : coverpoint is_write;
  cp_en  : coverpoint enabled;
  x_reg_dir : cross cp_reg, cp_dir;
  x_reg_en  : cross cp_reg, cp_en;
endgroup

// COV-RST: reset hitting each phase of a transaction, asserted on and between edges.
covergroup br_rst_cg with function sample(int unsigned phase, bit mid);
  option.per_instance = 1;
  cp_phase : coverpoint phase { bins idle = {0}; bins accepted = {1}; bins apb = {2}; bins response = {3}; }
  cp_mid   : coverpoint mid;
  x_phase_mid : cross cp_phase, cp_mid;
endgroup

`uvm_analysis_imp_decl(_rst)

class br_coverage extends uvm_subscriber #(br_txn);
  `uvm_component_utils(br_coverage)
  uvm_analysis_imp_rst #(br_axi_evt, br_coverage) rst_imp;
  br_scoreboard sb;     // reset coverage asks the scoreboard which phase was hit
  br_txn_cg  txn_cg;
  br_strb_cg strb_cg;
  br_err_cg  err_cg;
  br_to_cg   to_cg;
  br_to_off_cg to_off_cg;
  br_csr_cg  csr_cg;
  br_rst_cg  rst_cg;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    rst_imp = new("rst_imp", this);
    txn_cg = new(); strb_cg = new(); err_cg = new(); to_cg = new(); to_off_cg = new(); csr_cg = new(); rst_cg = new();
  endfunction

  function void write(br_txn t);
    txn_cg.sample(t.kind, t.exp_resp, t.max_waits, t.order, t.resp_wait, t.addr[1:0], t.queued);
    if (t.kind == K_APB_WR_FULL || t.kind == K_APB_WR_PART) strb_cg.sample(t.strb[3:0], t.exp_resp);
    if (t.err_src != E_NONE) err_cg.sample(t.err_src, t.err_leg);
    if (t.to_en && (t.kind == K_APB_RD || t.kind == K_APB_WR_FULL || t.kind == K_APB_WR_PART))
      to_cg.sample(t.to_cycles, t.err_src == E_TIMEOUT ? 2 : t.to_boundary ? 1 : 0);
    if (!t.to_en && (t.kind == K_APB_RD || t.kind == K_APB_WR_FULL || t.kind == K_APB_WR_PART))
      to_off_cg.sample(t.to_cycles, t.max_waits, t.err_src == E_TIMEOUT);
    if (t.kind == K_CSR_RD || t.kind == K_CSR_WR)
      csr_cg.sample(t.addr[11:0] & 12'hFFC, t.is_write, sb.model.enable);
  endfunction

  function void write_rst(br_axi_evt e);
    rst_cg.sample(sb.phase_of_service(), e.rst_mid);
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("COV", $sformatf("txn=%0.1f%% strb=%0.1f%% err=%0.1f%% to=%0.1f%% csr=%0.1f%% rst=%0.1f%% (informational)",
              txn_cg.get_inst_coverage(), strb_cg.get_inst_coverage(), err_cg.get_inst_coverage(),
              to_cg.get_inst_coverage(), csr_cg.get_inst_coverage(), rst_cg.get_inst_coverage()), UVM_NONE)
  endfunction
endclass
