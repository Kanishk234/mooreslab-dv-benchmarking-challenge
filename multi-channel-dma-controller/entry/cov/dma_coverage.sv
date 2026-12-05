// dma_coverage.sv - functional coverage sampled on checked transfers, AXI bursts,
// register accesses and resets. Package-scope covergroups with sample() arguments.

// COV-XFER: transfers by length class, mode, start source, channel, outcome, 4 KB splits,
// and how many other channels had transfers in flight when it started.
covergroup dma_xfer_cg with function sample(int unsigned len, bit blk, dma_start_src_e how, int unsigned ch,
                                            dma_outcome_e outcome, bit split4k, int unsigned conc);
  option.per_instance = 1;
  cp_len : coverpoint len {
    bins zero = {0}; bins sub_word = {[1:3]}; bins one_word = {4}; bins few_words = {[5:64]};
    bins burst16 = {[65:1024]}; bins big = {[1025:$]};
  }
  cp_mode : coverpoint blk { bins packet = {0}; bins block = {1}; }
  cp_start : coverpoint how { bins ctrl = {S_CTRL}; bins sync_latch = {S_SYNC_LATCH}; bins ext = {S_EXT}; }
  cp_ch : coverpoint ch { bins ch[] = {[0:N_CH-1]}; }
  cp_out : coverpoint outcome {
    bins done = {OUT_DONE}; bins rd_slverr = {OUT_RD_SLVERR}; bins rd_decerr = {OUT_RD_DECERR};
    bins wr_slverr = {OUT_WR_SLVERR}; bins wr_decerr = {OUT_WR_DECERR}; bins zero_len = {OUT_ZERO_LEN};
  }
  cp_split : coverpoint split4k;
  cp_conc : coverpoint conc { bins alone = {0}; bins one = {1}; bins some = {[2:4]}; bins many = {[5:N_CH-1]}; }
  x_ch_out    : cross cp_ch, cp_out;
  x_len_mode  : cross cp_len, cp_mode;
  x_start_mode: cross cp_start, cp_mode;
  x_len_split : cross cp_len, cp_split;
  cp_zero_rule : coverpoint {len == 0, outcome == OUT_DONE} {
    bins nonzero_done = {2'b01}; bins nonzero_error = {2'b00}; bins zero_error = {2'b10};
    illegal_bins zero_reported_done = {2'b11};
  }
endgroup

// COV-BURST: burst lengths on both channels, burst ending exactly at a 4 KB boundary,
// and write bursts outstanding when a new AW is accepted.
covergroup dma_burst_cg with function sample(bit is_write, int unsigned beats, bit ends_at_4k, int unsigned outstanding,
                                             bit [1:0] burst, bit [2:0] size, bit crosses_4k);
  option.per_instance = 1;
  cp_dir   : coverpoint is_write { bins rd = {0}; bins wr = {1}; }
  cp_beats : coverpoint beats { bins one = {1}; bins two_to_7 = {[2:7]}; bins eight_to_15 = {[8:15]}; bins sixteen = {16}; bins more = {[17:256]}; }
  cp_4k    : coverpoint ends_at_4k;
  cp_out   : coverpoint outstanding { bins none = {0}; bins one = {1}; bins two = {2}; bins three_plus = {[3:$]}; }
  x_dir_beats : cross cp_dir, cp_beats;
  x_dir_4k    : cross cp_dir, cp_4k;
  x_wr_out    : cross cp_dir, cp_out { ignore_bins rd = binsof(cp_dir) intersect {0}; }
  // Rules the DUT must never break (MAS §5.1, §6.4; AXI4 A3.4): any hit is an error.
  cp_type  : coverpoint burst { bins incr = {2'b01}; illegal_bins not_incr = {2'b00, 2'b10, 2'b11}; }
  cp_size  : coverpoint size  { bins bus_width = {3'd2}; illegal_bins other_size = {[3'd0:3'd1], [3'd3:3'd7]}; }
  cp_x4k   : coverpoint crosses_4k { bins within_4k = {1'b0}; illegal_bins crosses_4k_boundary = {1'b1}; }
endgroup

// COV-RESP: AXI response classes the DUT receives on R and B (MAS §8.3, §16), and the
// beat on which a read error arrives (first, middle, last of a burst).
covergroup dma_resp_cg with function sample(bit is_write, bit [1:0] resp, int unsigned beat, int unsigned beats);
  option.per_instance = 1;
  cp_dir  : coverpoint is_write { bins r = {0}; bins b = {1}; }
  cp_resp : coverpoint resp { bins okay = {2'b00}; bins slverr = {2'b10}; bins decerr = {2'b11};
                              illegal_bins exokay = {2'b01}; }   // the slave model never grants exclusive access
  cp_pos  : coverpoint (beats == 1) ? 0 : (beat == 0) ? 1 : (beat == beats - 1) ? 3 : 2 {
    bins single = {0}; bins first = {1}; bins middle = {2}; bins last = {3}; }
  x_dir_resp : cross cp_dir, cp_resp;
  x_rd_err_pos : cross cp_resp, cp_pos iff (!is_write);   // read error on the first / middle / last beat
endgroup

// COV-REG: every register read and written, per channel window and the global window.
covergroup dma_reg_cg with function sample(bit [7:0] off, bit is_global, bit is_write, int unsigned ch);
  option.per_instance = 1;
  cp_off : coverpoint off iff (!is_global) {
    bins ctrl = {8'h00}; bins len = {8'h04}; bins src = {8'h08}; bins dst = {8'h0C};
    bins status = {8'h10}; bins sync_latch = {8'h14}; bins reserved = {[8'h18:8'hFC]};
  }
  cp_goff : coverpoint off iff (is_global) { bins irq_status = {8'h00}; bins irq_mask = {8'h04}; bins reserved = {[8'h08:8'hFC]}; }
  cp_dir : coverpoint is_write;
  cp_ch  : coverpoint ch iff (!is_global) { bins ch[] = {[0:N_CH-1]}; bins unmapped = {[N_CH:14]}; }
  x_off_dir : cross cp_off, cp_dir;
  x_goff_dir: cross cp_goff, cp_dir;
endgroup

// COV-IRQ: completion reporting with per-channel enable and global mask combinations.
covergroup dma_irq_cg with function sample(bit irq_en, bit masked_in, bit is_err);
  option.per_instance = 1;
  cp_en   : coverpoint irq_en;
  cp_mask : coverpoint masked_in;
  cp_err  : coverpoint is_err;
  x_all   : cross cp_en, cp_mask, cp_err;
endgroup

class dma_coverage extends uvm_component;
  `uvm_component_utils(dma_coverage)
  uvm_analysis_imp_axi #(dma_axi_evt, dma_coverage) burst_imp;
  uvm_analysis_imp_apb #(dma_apb_evt, dma_coverage) reg_imp;
  uvm_analysis_imp_irq #(dma_irq_evt, dma_coverage) unused_imp;   // (keeps the imp set uniform)
  uvm_analysis_export  #(dma_xfer)                  xfer_export;
  uvm_tlm_analysis_fifo #(dma_xfer)                 xfer_fifo;
  dma_scoreboard sb;
  dma_xfer_cg  xfer_cg;
  dma_burst_cg burst_cg;
  dma_reg_cg   reg_cg;
  dma_irq_cg   irq_cg;
  dma_resp_cg  resp_cg;
  int unsigned r_beat;   // beat index within the current read burst
  int unsigned r_beats;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    burst_imp = new("burst_imp", this); reg_imp = new("reg_imp", this); unused_imp = new("unused_imp", this);
    xfer_export = new("xfer_export", this); xfer_fifo = new("xfer_fifo", this);
    xfer_cg = new(); burst_cg = new(); reg_cg = new(); irq_cg = new(); resp_cg = new();
  endfunction

  function void connect_phase(uvm_phase phase);
    xfer_export.connect(xfer_fifo.analysis_export);
  endfunction

  task run_phase(uvm_phase phase);
    dma_xfer t;
    forever begin
      xfer_fifo.get(t);
      xfer_cg.sample(t.len, t.block_mode, t.start_src, t.ch, t.outcome, t.crossed_4k_rd || t.crossed_4k_wr, t.concurrent);
      irq_cg.sample(sb.model.irq_en[t.ch], sb.model.mask[t.ch], t.outcome != OUT_DONE);
    end
  endtask

  function void write_axi(dma_axi_evt e);
    if (e.kind == AX_AW || e.kind == AX_AR) begin
      int unsigned end_off = {20'd0, e.addr[11:0]} + (e.len + 1) * 4;
      burst_cg.sample(e.kind == AX_AW, e.len + 1, end_off == 4096, sb.bq.size(), e.burst, e.size, end_off > 4096);
      if (e.kind == AX_AR) begin r_beat = 0; r_beats = e.len + 1; end
    end else if (e.kind == AX_R) begin
      resp_cg.sample(0, e.resp, r_beat, r_beats);
      r_beat = e.last ? 0 : r_beat + 1;
    end else if (e.kind == AX_B) begin
      resp_cg.sample(1, e.resp, 0, 1);
    end
  endfunction
  function void write_apb(dma_apb_evt e);
    reg_cg.sample(e.addr[7:0], e.addr[11:8] == 4'hF, e.write, e.addr[11:8]);
  endfunction
  function void write_irq(dma_irq_evt e); endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("COV", $sformatf("xfer=%0.1f%% burst=%0.1f%% reg=%0.1f%% irq=%0.1f%% resp=%0.1f%% (informational)",
              xfer_cg.get_inst_coverage(), burst_cg.get_inst_coverage(), reg_cg.get_inst_coverage(),
              irq_cg.get_inst_coverage(), resp_cg.get_inst_coverage()), UVM_NONE)
  endfunction
endclass
