// br_apb_agent.sv - reactive APB3 slave (responder with memory), APB monitor, agent.
//
// APB3 slave timing (IHI0024 §3, MAS §6): at the edge that closes the SETUP cycle
// (PSEL = 1, PENABLE = 0) the responder decides the wait states and error for the
// transfer, then 1 ns later drives PREADY/PRDATA/PSLVERR for the first ACCESS cycle.
// PRDATA and PSLVERR are only meaningful in the ACCESS cycle with PREADY = 1; in
// every other cycle the responder drives random values (cfg.noise) so a bridge that
// samples them at the wrong time is caught by the scoreboard.

class br_apb_responder extends uvm_component;
  `uvm_component_utils(br_apb_responder)
  br_apb_vif_t vif;
  br_ctl_vif_t ctl;
  br_env_cfg   cfg;
  bit [DW-1:0] mem [bit [31:0]];

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(br_apb_vif_t)::get(this, "", "apb_vif", vif)) `uvm_fatal("NOVIF", "apb_vif")
    if (!uvm_config_db#(br_ctl_vif_t)::get(this, "", "ctl_vif", ctl)) `uvm_fatal("NOVIF", "ctl_vif")
    if (!uvm_config_db#(br_env_cfg)::get(this, "", "cfg", cfg))       `uvm_fatal("NOCFG", "cfg")
  endfunction

  // Unwritten locations return an address-dependent pattern, so every read is distinct.
  function bit [DW-1:0] read_word(bit [31:0] a);
    if (mem.exists(a)) return mem[a];
    return {DW/32{a ^ 32'h5A5A_0000}};
  endfunction

  function int unsigned pick_waits(bit [31:0] a, bit wr);
    case (a[31:24])
      8'hD0: return a[15:8];
      8'hF0: return 32'hFFFF_FFFF;
      8'hF1: return wr ? 32'hFFFF_FFFF : 0;
      default: begin
        if ($urandom_range(1, 100) <= cfg.zero_wait_pct) return 0;
        return $urandom_range(0, cfg.max_wait);
      end
    endcase
  endfunction

  function bit pick_err(bit [31:0] a, bit wr);
    case (a[31:24])
      8'hE0: return 1;
      8'hE1: return wr;
      8'hD0, 8'hF0, 8'hF1: return 0;
      default: return ($urandom_range(1, 100) <= cfg.err_pct);
    endcase
  endfunction

  function void drive_noise();
    if (cfg.noise) begin
      vif.PREADY = $urandom; vif.PSLVERR = $urandom; vif.PRDATA = {$urandom, $urandom};
    end else begin
      vif.PREADY = 0; vif.PSLVERR = 0; vif.PRDATA = '0;
    end
  endfunction

  task run_phase(uvm_phase phase);
    bit          active;   // inside an ACCESS phase
    int unsigned left;     // wait states still to insert
    bit          err;
    bit [31:0]   a;
    bit          wr;
    drive_noise();
    forever begin
      @(posedge ctl.clk);
      if (!ctl.aresetn) begin active = 0; #1 drive_noise(); continue; end
      if (vif.PSEL && !vif.PENABLE) begin                     // SETUP closes: plan ACCESS
        a = vif.PADDR; wr = vif.PWRITE;
        left = pick_waits(a, wr); err = pick_err(a, wr); active = 1;
      end else if (active && vif.PSEL && vif.PENABLE) begin
        if (vif.PREADY) begin                                 // transfer completed at this edge
          if (wr && !err) mem[a] = vif.PWDATA;
          active = 0;
        end else if (left != 32'hFFFF_FFFF && left > 0) left--;
      end else active = 0;                                    // PSEL dropped (timeout abort)
      #1;
      if (active && left == 0) begin
        vif.PREADY = 1; vif.PSLVERR = err; vif.PRDATA = wr ? {$urandom, $urandom} : read_word(a);
      end else if (active) begin
        vif.PREADY = 0; vif.PSLVERR = $urandom; vif.PRDATA = {$urandom, $urandom};
      end else drive_noise();
    end
  endtask
endclass

// Reconstructs APB transfers from the pins: SETUP, any number of ACCESS cycles with
// PREADY = 0 (wait states), and the ACCESS cycle with PREADY = 1. A transfer whose
// ACCESS phase ends without PREADY is published as aborted (MAS §7.4 timeout).
// Protocol rules on the pins are checked by sva/br_sva.sv; this monitor only reports.
class br_apb_monitor extends uvm_monitor;
  `uvm_component_utils(br_apb_monitor)
  br_apb_vif_t vif;
  br_ctl_vif_t ctl;
  uvm_analysis_port #(br_apb_xfer) ap;

  function new(string name, uvm_component parent); super.new(name, parent); ap = new("ap", this); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(br_apb_vif_t)::get(this, "", "apb_vif", vif)) `uvm_fatal("NOVIF", "apb_vif")
    if (!uvm_config_db#(br_ctl_vif_t)::get(this, "", "ctl_vif", ctl)) `uvm_fatal("NOVIF", "ctl_vif")
  endfunction

  task run_phase(uvm_phase phase);
    br_apb_xfer x;
    bit in_access;
    forever begin
      int unsigned c;
      @(posedge ctl.clk);
      c = ctl.cycle;
      if (!ctl.aresetn) begin x = null; in_access = 0; continue; end
      if (x != null && in_access && !(vif.PSEL && vif.PENABLE)) begin   // ACCESS left without PREADY
        x.aborted = 1; x.end_cycle = c - 1;
        ap.write(x); x = null; in_access = 0;
      end
      if (vif.PSEL && !vif.PENABLE) begin
        x = br_apb_xfer::type_id::create("x");
        x.setup_cycle = c; x.addr = vif.PADDR; x.write = vif.PWRITE; x.wdata = vif.PWDATA;
        in_access = 1;
      end else if (x != null && vif.PSEL && vif.PENABLE) begin
        if (vif.PREADY) begin
          x.end_cycle = c; x.rdata = vif.PRDATA; x.slverr = vif.PSLVERR;
          ap.write(x); x = null; in_access = 0;
        end else x.waits++;
      end
    end
  endtask
endclass

class br_apb_agent extends uvm_agent;
  `uvm_component_utils(br_apb_agent)
  br_apb_responder rsp;
  br_apb_monitor   mon;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = br_apb_monitor::type_id::create("mon", this);
    rsp = br_apb_responder::type_id::create("rsp", this);
  endfunction
endclass
