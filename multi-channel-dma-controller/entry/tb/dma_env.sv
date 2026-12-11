// dma_env.sv - host agent (APB/sync/reset) + AXI memory slave agent + scoreboard + coverage.
class dma_env extends uvm_env;
  `uvm_component_utils(dma_env)
  dma_env_cfg    cfg;
  dma_host_agent host;
  dma_axi_agent  axi;
  dma_scoreboard sb;
  dma_coverage   cov;
  dma_mem_model  mem;            // shared memory model: AXI slave frontdoor, scoreboard/sequence backdoor

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(dma_env_cfg)::get(this, "", "cfg", cfg)) begin
      cfg = dma_env_cfg::type_id::create("cfg");
      uvm_config_db#(dma_env_cfg)::set(this, "*", "cfg", cfg);
    end
    begin
      string f;
      mem = dma_mem_model::type_id::create("mem");
      if ($value$plusargs("MEM_INIT=%s", f)) void'(mem.load(f));    // optional preload (format: dma_mem_model)
      uvm_config_db#(dma_mem_model)::set(this, "*", "mem", mem);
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
    axi.mon.ap.connect(cov.burst_imp);              // coverage samples the monitors directly
    host.mon.apb_ap.connect(cov.reg_imp);
    sb.state_ap.connect(cov.state_imp);             // in-flight state at reset (transaction, no handle)
    sb.mem = mem;
  endfunction
endclass
