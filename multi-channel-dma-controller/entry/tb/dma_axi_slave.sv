// dma_axi_slave.sv - reactive AXI4 memory slave (frontdoor of the shared dma_mem_model) and AXI monitor.
//
// The slave is a cycle-based model: at each rising edge it takes the handshakes present
// at that edge, updates its queues and memory, and 1 ns later drives the next values.
//  * AR/AW/W READY: random per cycle (cfg.ready_pct).
//  * R: bursts returned in order (single ID per descriptor, addendum §23.3), with random
//    gaps between beats; RVALID/RDATA/RLAST held until RREADY.
//  * W: beats applied to the oldest AW burst, honouring WSTRB; B returned in order after
//    a random latency (cfg.b_lat_min..max), so several write bursts can be outstanding.
//  * Error regions: see dma_env_cfg. Reset: VALIDs drop as rstn falls (level-sensitive
//    thread); every edge with rstn low flushes all state.

class dma_axi_slave extends uvm_component;
  `uvm_component_utils(dma_axi_slave)
  dma_axi_vif_t vif;
  dma_ctl_vif_t ctl;
  dma_env_cfg   cfg;

  dma_mem_model mem;           // shared memory model (built by dma_env, config_db "mem")

  typedef struct { bit [31:0] addr; int unsigned beats; bit [3:0] id; } burst_t;
  typedef struct { bit [31:0] data; bit [3:0] strb; bit last; } wbeat_t;
  typedef struct { int unsigned due; bit [1:0] resp; bit [3:0] id; } bresp_t;
  burst_t  ar_q[$];
  burst_t  aw_q[$];
  wbeat_t  w_q[$];
  bresp_t  b_q[$];
  int unsigned w_beat;       // beats written into aw_q[0]
  int unsigned r_beat;       // beats returned from ar_q[0]
  int unsigned r_gap;
  bit          r_on, b_on;
  bit [1:0]    aw_err;       // BRESP decided for aw_q[0] (by address)
  bit          r_inj, b_inj; // the R beat / B response on the bus carries an injected wrong ID (TS-19)

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(dma_axi_vif_t)::get(this, "", "axi_vif", vif)) `uvm_fatal("NOVIF", "axi_vif")
    if (!uvm_config_db#(dma_ctl_vif_t)::get(this, "", "ctl_vif", ctl)) `uvm_fatal("NOVIF", "ctl_vif")
    if (!uvm_config_db#(dma_env_cfg)::get(this, "", "cfg", cfg))       `uvm_fatal("NOCFG", "cfg")
    if (!uvm_config_db#(dma_mem_model)::get(this, "", "mem", mem))     `uvm_fatal("NOMEM", "mem")
  endfunction


  static function bit [1:0] rresp_for(bit [31:0] a);
    case (a[31:24]) 8'hE0: return 2'b10; 8'hE1: return 2'b11; default: return 2'b00; endcase
  endfunction
  static function bit [1:0] bresp_for(bit [31:0] a);
    if (a[31:6] == 26'(32'hE400_0000 >> 6)) return 2'b10;   // one-burst SLVERR window (TS-16)
    case (a[31:24]) 8'hE2: return 2'b10; 8'hE3: return 2'b11; default: return 2'b00; endcase
  endfunction

  function bit coin(); return $urandom_range(1, 100) <= cfg.ready_pct; endfunction

  function void flush();
    ar_q.delete(); aw_q.delete(); w_q.delete(); b_q.delete();
    w_beat = 0; r_beat = 0; r_gap = 0; r_on = 0; b_on = 0; r_inj = 0; b_inj = 0;
  endfunction

  function void drive_idle();
    vif.ARREADY = 0; vif.AWREADY = 0; vif.WREADY = 0;
    vif.RVALID = 0; vif.RLAST = 0; vif.RDATA = $urandom; vif.RRESP = $urandom; vif.RID = $urandom;
    vif.BVALID = 0; vif.BRESP = $urandom; vif.BID = $urandom;
  endfunction

  // Level-sensitive reset watcher (AXI4 A3.1.2: a slave drives RVALID/BVALID low during reset).
  // The host may drive rstn low in the same time slot as this model's post-edge drive, so the
  // main loop alone could leave a VALID high for the first cycle of reset. The watcher drops the
  // VALIDs and READYs the moment rstn falls, whichever of the two ran first. It then waits for
  // the next clock edge or the end of the pulse: a pulse that ends before any edge (TS-11 glitch)
  // was never seen by the synchronous DUT, so the driven values are restored and the AXI
  // stability rules hold; a reset seen at an edge is handled (flush) by the main loop.
  task reset_watch();
    forever begin
      logic rv, bv, arr, awr, wr;
      @(negedge ctl.rstn);
      rv = vif.RVALID; bv = vif.BVALID; arr = vif.ARREADY; awr = vif.AWREADY; wr = vif.WREADY;
      vif.RVALID = 0; vif.BVALID = 0; vif.ARREADY = 0; vif.AWREADY = 0; vif.WREADY = 0;
      @(posedge ctl.clk or posedge ctl.rstn);
      if (ctl.rstn) begin                       // glitch between edges: restore, nothing was sampled
        vif.RVALID = rv; vif.BVALID = bv; vif.ARREADY = arr; vif.AWREADY = awr; vif.WREADY = wr;
        cfg.n_rst_glitch_restore++;
      end
    end
  endtask

  function void report_phase(uvm_phase phase);
    `uvm_info("AXI-SLV", $sformatf("reset pulses between edges (outputs restored): %0d", cfg.n_rst_glitch_restore), UVM_LOW)
  endfunction

  task run_phase(uvm_phase phase);
    drive_idle();
    fork reset_watch(); join_none
    // Reset is sampled at clock edges only, like the DUT (MAS §10: synchronous reset). A reset
    // seen at an edge flushes every queue; reset_watch has already dropped the VALIDs when rstn
    // fell. A glitch on rstn between two edges (TS-11) is ignored by the DUT and by this model
    // alike (reset_watch restores the bus), so no half-reset state arises.
    forever begin
      @(posedge ctl.clk);
      if (!ctl.rstn) begin flush(); r_on = 0; b_on = 0; #1 drive_idle(); continue; end
      // ---- handshakes at this edge ----
      if (vif.ARVALID && vif.ARREADY) ar_q.push_back('{addr: vif.ARADDR, beats: vif.ARLEN + 1, id: vif.ARID});
      if (vif.AWVALID && vif.AWREADY) aw_q.push_back('{addr: vif.AWADDR, beats: vif.AWLEN + 1, id: vif.AWID});
      if (vif.WVALID  && vif.WREADY)  w_q.push_back('{data: vif.WDATA, strb: vif.WSTRB, last: vif.WLAST});
      if (r_on && vif.RREADY) begin
        if (r_inj) cfg.id_inj_r++;            // a wrong RID completed a handshake
        r_on = 0; r_inj = 0; r_beat++;
        if (r_beat == ar_q[0].beats) begin void'(ar_q.pop_front()); r_beat = 0; end
        r_gap = $urandom_range(0, cfg.r_gap_max);
      end
      if (b_on && vif.BREADY) begin
        if (b_inj) cfg.id_inj_b++;            // a wrong BID completed a handshake
        b_on = 0; b_inj = 0; void'(b_q.pop_front());
      end
      // ---- apply W beats to the oldest AW burst ----
      while (w_q.size() && aw_q.size()) begin
        wbeat_t     w = w_q.pop_front();
        bit [31:0]  base = {aw_q[0].addr[31:2], 2'b00} + 32'(w_beat) * 4;
        bit [1:0]   br = bresp_for(aw_q[0].addr);
        if (br == 2'b00)
          for (int i = 0; i < 4; i++) if (w.strb[i]) mem.wr_byte(base + i, w.data[i*8 +: 8]);
        w_beat++;
        if (w_beat == aw_q[0].beats) begin   // burst complete (WLAST is checked by the scoreboard)
          b_q.push_back('{due: ctl.cycle + $urandom_range(cfg.b_lat_min, cfg.b_lat_max), resp: br, id: aw_q[0].id});
          void'(aw_q.pop_front()); w_beat = 0;
        end
      end
      // ---- drive next cycle ----
      #1;
      // Reset may have fallen in the 1 ns since the edge: reset_watch has already idled the
      // bus, so drive nothing (no VALID re-asserted in the reset-entry cycle).
      if (!ctl.rstn) begin flush(); drive_idle(); continue; end
      vif.ARREADY = coin(); vif.AWREADY = coin(); vif.WREADY = (cfg.w_ready_pct == 0) ? coin() : ($urandom_range(1, 100) <= cfg.w_ready_pct);
      if (!r_on && ar_q.size()) begin
        if (r_gap > 0) r_gap--;
        else begin
          bit [31:0] a = {ar_q[0].addr[31:2], 2'b00} + 32'(r_beat) * 4;
          r_on = 1;
          vif.RDATA = mem.rd_word(a); vif.RID = ar_q[0].id; vif.RRESP = rresp_for(a);   // per beat: a burst can start below an error region and run into it
          // TS-19: wrong RID on some beats (another channel's ID, or one outside the channel range)
          if (cfg.id_inj_r < cfg.id_fault_r && $urandom_range(0, 3) == 0) begin
            r_inj = 1; vif.RID = ar_q[0].id ^ ((cfg.id_inj_r % 2) ? 4'h8 : 4'h1);
          end
          vif.RLAST = (r_beat == ar_q[0].beats - 1);
        end
      end
      vif.RVALID = r_on;
      if (!r_on) begin vif.RLAST = 0; vif.RDATA = $urandom; end
      if (!b_on && b_q.size() && ctl.cycle >= b_q[0].due) begin
        b_on = 1; vif.BRESP = b_q[0].resp; vif.BID = b_q[0].id;
        if (cfg.id_inj_b < cfg.id_fault_b && $urandom_range(0, 1) == 0) begin
          b_inj = 1; vif.BID = b_q[0].id ^ ((cfg.id_inj_b % 2) ? 4'h8 : 4'h1);
        end
      end
      vif.BVALID = b_on;
    end
  endtask
endclass

// Publishes every AXI4 handshake (sampled at the rising edge) and every reset edge.
class dma_axi_monitor extends uvm_monitor;
  `uvm_component_utils(dma_axi_monitor)
  dma_axi_vif_t vif;
  dma_ctl_vif_t ctl;
  uvm_analysis_port #(dma_axi_evt) ap;

  function new(string name, uvm_component parent); super.new(name, parent); ap = new("ap", this); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(dma_axi_vif_t)::get(this, "", "axi_vif", vif)) `uvm_fatal("NOVIF", "axi_vif")
    if (!uvm_config_db#(dma_ctl_vif_t)::get(this, "", "ctl_vif", ctl)) `uvm_fatal("NOVIF", "ctl_vif")
  endfunction

  function dma_axi_evt mk(dma_axi_kind_e k);
    dma_axi_evt e = dma_axi_evt::type_id::create("e");
    e.kind = k; e.cycle = ctl.cycle;
    return e;
  endfunction

  // VALID-without-READY counters per channel (stall / back-pressure lengths for coverage)
  int unsigned ar_w, aw_w, w_w, r_w, b_w;

  task run_phase(uvm_phase phase);
    forever begin
      dma_axi_evt e;
      @(posedge ctl.clk);
      if (!ctl.rstn) begin ap.write(mk(AX_RST)); ar_w = 0; aw_w = 0; w_w = 0; r_w = 0; b_w = 0; continue; end
      if (vif.ARVALID && vif.ARREADY) begin
        e = mk(AX_AR); e.addr = vif.ARADDR; e.len = vif.ARLEN; e.size = vif.ARSIZE; e.burst = vif.ARBURST; e.id = vif.ARID; e.wait_cyc = ar_w; ap.write(e);
      end
      if (vif.AWVALID && vif.AWREADY) begin
        e = mk(AX_AW); e.addr = vif.AWADDR; e.len = vif.AWLEN; e.size = vif.AWSIZE; e.burst = vif.AWBURST; e.id = vif.AWID; e.wait_cyc = aw_w; ap.write(e);
      end
      if (vif.WVALID && vif.WREADY) begin
        e = mk(AX_W); e.data = vif.WDATA; e.strb = vif.WSTRB; e.last = vif.WLAST; e.wait_cyc = w_w; ap.write(e);
      end
      if (vif.RVALID && vif.RREADY) begin
        e = mk(AX_R); e.data = vif.RDATA; e.resp = vif.RRESP; e.last = vif.RLAST; e.id = vif.RID; e.wait_cyc = r_w; ap.write(e);
      end
      if (vif.BVALID && vif.BREADY) begin
        e = mk(AX_B); e.resp = vif.BRESP; e.id = vif.BID; e.wait_cyc = b_w; ap.write(e);
      end
      ar_w = (vif.ARVALID && !vif.ARREADY) ? ar_w + 1 : 0;
      aw_w = (vif.AWVALID && !vif.AWREADY) ? aw_w + 1 : 0;
      w_w  = (vif.WVALID  && !vif.WREADY)  ? w_w + 1  : 0;
      r_w  = (vif.RVALID  && !vif.RREADY)  ? r_w + 1  : 0;
      b_w  = (vif.BVALID  && !vif.BREADY)  ? b_w + 1  : 0;
    end
  endtask
endclass

class dma_axi_agent extends uvm_agent;
  `uvm_component_utils(dma_axi_agent)
  dma_axi_slave   slv;
  dma_axi_monitor mon;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    slv = dma_axi_slave::type_id::create("slv", this);
    mon = dma_axi_monitor::type_id::create("mon", this);
  endfunction
endclass
