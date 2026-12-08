// dma_host_agent.sv - host side: APB3 master + external start pulses + reset (driver),
// APB / interrupt / reset monitor, agent.
//
// Timing: every drive happens 1 ns after a rising edge. APB: one SETUP cycle
// (PSEL=1, PENABLE=0), then ACCESS until PREADY is sampled high (APB3, MAS §5.2).

typedef virtual AXI4_if #(.ADDR_W(32), .DATA_W(32), .ID_W(4)) dma_axi_vif_t;
typedef virtual APB_if                                        dma_apb_vif_t;
typedef virtual dma_ctl_if #(.N_CH(N_CH))                     dma_ctl_vif_t;

class dma_host_driver extends uvm_driver #(dma_host_item);
  `uvm_component_utils(dma_host_driver)
  dma_apb_vif_t apb;
  dma_ctl_vif_t ctl;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(dma_apb_vif_t)::get(this, "", "apb_vif", apb)) `uvm_fatal("NOVIF", "apb_vif")
    if (!uvm_config_db#(dma_ctl_vif_t)::get(this, "", "ctl_vif", ctl)) `uvm_fatal("NOVIF", "ctl_vif")
  endfunction

  function void apb_idle();
    apb.Psel = 0; apb.Penable = 0; apb.Pwrite = 0; apb.Paddr = $urandom; apb.Pwdata = $urandom;
  endfunction

  task run_phase(uvm_phase phase);
    apb_idle();
    ctl.ch_sync = '0;
    ctl.rstn = 1'b0;                              // power-on reset: 4 edges (MAS §10)
    repeat (4) @(posedge ctl.clk);
    #1 ctl.rstn = 1'b1;
    forever begin
      seq_item_port.get_next_item(req);
      `uvm_info("HOST", req.convert2string(), UVM_HIGH)
      case (req.kind)
        H_WRITE, H_READ: apb_xfer(req);
        H_SYNC: begin
          ctl.ch_sync = req.sync_mask;              // held for req.cycles edges (1 = one-cycle pulse, AMB-04)
          repeat ((req.cycles == 0) ? 1 : req.cycles) @(posedge ctl.clk);
          #1 ctl.ch_sync = '0;
        end
        H_WAIT: repeat (req.cycles) begin @(posedge ctl.clk); #1; end
        H_RESET: begin                             // synchronous reset over req.cycles edges
          ctl.rstn = 1'b0; apb_idle();
          repeat (req.cycles) @(posedge ctl.clk);
          #1 ctl.rstn = 1'b1;
        end
        H_RESET_APB: begin                         // APB write whose ACCESS cycle meets a synchronous reset
          apb.Paddr = req.addr; apb.Pwrite = 1; apb.Pwdata = req.data; apb.Psel = 1; apb.Penable = 0;
          @(posedge ctl.clk); #1 apb.Penable = 1; ctl.rstn = 1'b0;
          @(posedge ctl.clk); #1 apb_idle();      // the ACCESS edge saw rstn low: reset wins, write lost
          repeat ((req.cycles > 1) ? req.cycles - 1 : 1) @(posedge ctl.clk);
          #1 ctl.rstn = 1'b1;
        end
        H_GLITCH: begin                            // 2 ns low pulse that covers no rising edge
          #3 ctl.rstn = 1'b0; #2 ctl.rstn = 1'b1;
          @(posedge ctl.clk); #1;
        end
        H_WAIT_IRQ: begin
          req.irq_seen = '0;
          for (int i = 0; i < req.cycles && req.irq_seen == '0; i++) begin
            @(posedge ctl.clk); req.irq_seen = ctl.ch_irq;
          end
          #1;
        end
      endcase
      seq_item_port.item_done();
    end
  endtask

  // Called 1 ns after a rising edge (every driver item ends there), so SETUP starts edge-aligned.
  // ACCESS is held until PREADY; a slave that never answers ends the wait after APB_TIMEOUT cycles.
  localparam int unsigned APB_TIMEOUT = 64;
  task apb_xfer(dma_host_item it);
    int unsigned waits = 0;
    apb.Paddr = it.addr; apb.Pwrite = (it.kind == H_WRITE); apb.Pwdata = it.data;
    apb.Psel = 1; apb.Penable = 0;
    @(posedge ctl.clk); #1 apb.Penable = 1;
    do begin
      @(posedge ctl.clk);
      if (!apb.Pready && ++waits >= APB_TIMEOUT) begin
        `uvm_error("APB-TIMEOUT", $sformatf("PREADY low for %0d ACCESS cycles at %03h", waits, it.addr))
        break;
      end
    end while (!apb.Pready);
    it.rdata = apb.Prdata;
    #1 apb_idle();
  endtask
endclass

// Publishes completed APB accesses and, at every edge where something happens, the
// interrupt outputs, the external start inputs and the reset level.
class dma_host_monitor extends uvm_monitor;
  `uvm_component_utils(dma_host_monitor)
  dma_apb_vif_t apb;
  dma_ctl_vif_t ctl;
  uvm_analysis_port #(dma_apb_evt) apb_ap;
  uvm_analysis_port #(dma_irq_evt) irq_ap;

  function new(string name, uvm_component parent);
    super.new(name, parent); apb_ap = new("apb_ap", this); irq_ap = new("irq_ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(dma_apb_vif_t)::get(this, "", "apb_vif", apb)) `uvm_fatal("NOVIF", "apb_vif")
    if (!uvm_config_db#(dma_ctl_vif_t)::get(this, "", "ctl_vif", ctl)) `uvm_fatal("NOVIF", "ctl_vif")
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      @(posedge ctl.clk);
      if (!ctl.rstn || ctl.ch_irq != 0 || ctl.dma_irq || ctl.ch_sync != 0) begin
        dma_irq_evt e = dma_irq_evt::type_id::create("e");
        e.cycle = ctl.cycle; e.ch_irq = ctl.ch_irq; e.dma_irq = ctl.dma_irq; e.sync = ctl.ch_sync; e.rst = !ctl.rstn; e.apb_busy = apb.Psel;
        irq_ap.write(e);
      end
      if (ctl.rstn && apb.Psel && apb.Penable && apb.Pready) begin
        dma_apb_evt a = dma_apb_evt::type_id::create("a");
        a.cycle = ctl.cycle; a.write = apb.Pwrite; a.addr = apb.Paddr;
        a.data = apb.Pwrite ? apb.Pwdata : apb.Prdata;
        apb_ap.write(a);
      end
    end
  endtask
endclass

class dma_host_agent extends uvm_agent;
  `uvm_component_utils(dma_host_agent)
  uvm_sequencer #(dma_host_item) sqr;
  dma_host_driver                drv;
  dma_host_monitor               mon;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = dma_host_monitor::type_id::create("mon", this);
    sqr = uvm_sequencer#(dma_host_item)::type_id::create("sqr", this);
    drv = dma_host_driver::type_id::create("drv", this);
  endfunction
  function void connect_phase(uvm_phase phase);
    drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction
endclass
