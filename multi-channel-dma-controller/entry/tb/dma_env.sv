// dma_env.sv - host agent (APB/sync/reset) + AXI memory slave agent + scoreboard + coverage.
class dma_env extends uvm_env;
  `uvm_component_utils(dma_env)
  dma_env_cfg    cfg;
  dma_host_agent host;
  dma_axi_agent  axi;
  dma_scoreboard sb;
  dma_coverage   cov;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(dma_env_cfg)::get(this, "", "cfg", cfg)) begin
      cfg = dma_env_cfg::type_id::create("cfg");
      uvm_config_db#(dma_env_cfg)::set(this, "*", "cfg", cfg);
    end
    host = dma_host_agent::type_id::create("host", this);
    axi  = dma_axi_agent::type_id::create("axi", this);
    sb   = dma_scoreboard::type_id::create("sb", this);
    cov  = dma_coverage::type_id::create("cov", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    host.mon.apb_ap.connect(sb.apb_imp);
    host.mon.irq_ap.connect(sb.irq_imp);
    host.mon.irq_ap.connect(cov.irq_imp);           // interrupt-pin and reset coverage
    axi.mon.ap.connect(sb.axi_imp);
    sb.xfer_ap.connect(cov.xfer_export);
    sb.burst_ap.connect(cov.burst_imp);
    sb.reg_ap.connect(cov.reg_imp);
    sb.mem = axi.slv;
    cov.sb = sb;
  endfunction
endclass
