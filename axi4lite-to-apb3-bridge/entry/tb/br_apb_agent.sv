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
  br_apb_mem   mem;      // shared memory model, built by br_env (config_db "apb_mem")
  int unsigned n_planned;  // transfers answered from a per-transaction plan (br_apb_mem::plan)

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(br_apb_vif_t)::get(this, "", "apb_vif", vif)) `uvm_fatal("NOVIF", "apb_vif")
    if (!uvm_config_db#(br_ctl_vif_t)::get(this, "", "ctl_vif", ctl)) `uvm_fatal("NOVIF", "ctl_vif")
    if (!uvm_config_db#(br_env_cfg)::get(this, "", "cfg", cfg))       `uvm_fatal("NOCFG", "cfg")
    // The responder must serve the same memory the scoreboard/predictor read: a private
    // fallback copy would make every data check compare against a different model.
    if (!uvm_config_db#(br_apb_mem)::get(this, "", "apb_mem", mem))  `uvm_fatal("NOMEM", "apb_mem not set: br_env must build and publish the shared br_apb_mem")
  endfunction

  function bit [DW-1:0] read_word(bit [31:0] a); return mem.read_word(a); endfunction

  function int unsigned pick_waits(bit [31:0] a, bit wr);
    case (a[31:24])
      8'hD0: return a[15:8];
      8'hD1: return a[23:8];          // 16-bit wait count: reaches TO_CYCLES = 0x1000 and 0xFFFF
      8'hF0: return 32'hFFFF_FFFF;
      8'hF1: return wr ? 32'hFFFF_FFFF : 0;
      8'hF2: return wr ? 32'hFFFF_FFFF : a[15:8];   // RMW: read leg waits addr[15:8], write leg never ready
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
      8'hD0, 8'hD1, 8'hF0, 8'hF1, 8'hF2: return 0;
      default: return ($urandom_range(1, 100) <= cfg.err_pct);
    endcase
  endfunction

  // PSLVERR outside the completing ACCESS cycle: random noise (legal, APB §3.4: only valid in
  // the last cycle), or held low in the quiet build (+define+BR_APB_QUIET), where
  // apb3_proto_sva's M_PSLVERR_QUIET checks that recommended practice.
  function bit idle_pslverr();
`ifdef BR_APB_QUIET
    return 1'b0;
`else
    return 1'($urandom);
`endif
  endfunction

  function void drive_noise();
    if (cfg.noise) begin
      vif.PREADY <= $urandom; vif.PSLVERR <= idle_pslverr(); vif.PRDATA <= {$urandom, $urandom};
    end else begin
      vif.PREADY <= 0; vif.PSLVERR <= 0; vif.PRDATA <= '0;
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
        // a per-transaction plan from the test layer wins over the region / cfg selection
        if (mem.take_plan(a, wr, left, err)) n_planned++;
        else begin left = pick_waits(a, wr); err = pick_err(a, wr); end
        active = 1;
      end else if (active && vif.PSEL && vif.PENABLE) begin
        if (vif.PREADY) begin                                 // transfer completed at this edge
          if (wr && !err) mem.write_word(a, vif.PWDATA);
          active = 0;
        end else if (left != 32'hFFFF_FFFF && left > 0) left--;
      end else active = 0;                                    // PSEL dropped (timeout abort)
      #1;
      if (active && left == 0) begin
        vif.PREADY <= 1; vif.PSLVERR <= err; vif.PRDATA <= wr ? {$urandom, $urandom} : read_word(a);
      end else if (active) begin
        vif.PREADY <= 0; vif.PSLVERR <= idle_pslverr(); vif.PRDATA <= {$urandom, $urandom};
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
  uvm_analysis_port #(br_apb_arc)  arc_ap;   // one phase arc per clock out of reset (COV-APB)

  function new(string name, uvm_component parent);
    super.new(name, parent); ap = new("ap", this); arc_ap = new("arc_ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(br_apb_vif_t)::get(this, "", "apb_vif", vif)) `uvm_fatal("NOVIF", "apb_vif")
    if (!uvm_config_db#(br_ctl_vif_t)::get(this, "", "ctl_vif", ctl)) `uvm_fatal("NOVIF", "ctl_vif")
  endfunction

  task run_phase(uvm_phase phase);
    br_apb_xfer x;
    bit in_access;
    int unsigned prev_ph = 0;
    forever begin
      int unsigned c, ph;
      @(posedge ctl.clk);
      c = ctl.cycle;
      if (!ctl.aresetn) begin x = null; in_access = 0; prev_ph = 0; continue; end
      ph = {vif.PENABLE, vif.PSEL} == 2'b00 ? 0 : {vif.PENABLE, vif.PSEL} == 2'b01 ? 1 : {vif.PENABLE, vif.PSEL} == 2'b11 ? 2 : 3;
      begin
        br_apb_arc a = br_apb_arc::type_id::create("a");
        a.prev = prev_ph; a.cur = ph; a.cycle = c;
        arc_ap.write(a);
      end
      prev_ph = ph;
      if (x != null && in_access && !(vif.PSEL && vif.PENABLE)) begin   // ACCESS left without PREADY
        x.aborted = 1; x.end_cycle = c - 1;
        ap.write(x); x = null; in_access = 0;
      end
      if (vif.PSEL && !vif.PENABLE) begin
        x = br_apb_xfer::type_id::create("x");
        x.setup_cycle = c; x.addr = vif.PADDR; x.write = vif.PWRITE; x.wdata = vif.PWDATA;
        in_access = 1;
      end else if (x != null && vif.PSEL && vif.PENABLE) begin
        // PADDR / PWRITE / PWDATA re-sampled at every ACCESS edge, including the completing
        // one, against the SETUP values (APB §3.1, MAS §6): the transfer is recorded with the
        // SETUP values, so a change would otherwise go unseen here (A_SETUP_ACCESS / A_WAIT_HOLD
        // check the same rule on the pins). Reported once per transfer.
        if (!x.ctrl_changed && (vif.PADDR != x.addr || vif.PWRITE != x.write || (x.write && vif.PWDATA != x.wdata))) begin
          x.ctrl_changed = 1;
          `uvm_error("MON-APB-STABLE", $sformatf("ACCESS controls differ from SETUP: PADDR %h->%h PWRITE %0b->%0b PWDATA %h->%h",
                                                 x.addr, vif.PADDR, x.write, vif.PWRITE, x.wdata, vif.PWDATA))
        end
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
