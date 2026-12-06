// br_env.sv - AXI master agent + APB slave agent + scoreboard (with predictor) + coverage.
class br_env extends uvm_env;
  `uvm_component_utils(br_env)
  br_env_cfg    cfg;
  br_axi_agent  axi;
  br_apb_agent  apb;
  br_scoreboard sb;
  br_coverage   cov;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(br_env_cfg)::get(this, "", "cfg", cfg)) begin
      cfg = br_env_cfg::type_id::create("cfg");
      uvm_config_db#(br_env_cfg)::set(this, "*", "cfg", cfg);
    end
    axi = br_axi_agent::type_id::create("axi", this);
    apb = br_apb_agent::type_id::create("apb", this);
    sb  = br_scoreboard::type_id::create("sb", this);
    cov = br_coverage::type_id::create("cov", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    axi.mon.ap.connect(sb.axi_imp);
    axi.mon.ap.connect(cov.req_imp);
    apb.mon.ap.connect(sb.apb_imp);
    sb.txn_ap.connect(cov.analysis_export);
    sb.rst_ap.connect(cov.rst_imp);
    cov.sb = sb;
  endfunction
endclass
