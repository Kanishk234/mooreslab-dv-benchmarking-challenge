// wrr_env.sv - configuration and environment
//
//   sequencer -> driver -> wrr_if -> DUT
//   monitor.ap -> predictor -> (wrr_pred_item) -> scoreboard  (CHK-GNT-*, CHK-FAIR, CHK-STARVE)
//                                              -> coverage    (transaction-level covergroups)
class wrr_env extends uvm_env;
  `uvm_component_utils(wrr_env)
  wrr_env_cfg    cfg;
  wrr_agent      agent;
  wrr_predictor  pred;
  wrr_scoreboard sb;
  wrr_coverage   cov;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(wrr_env_cfg)::get(this, "", "cfg", cfg)) cfg = wrr_env_cfg::type_id::create("cfg");
    agent = wrr_agent::type_id::create("agent", this);
    pred  = wrr_predictor::type_id::create("pred", this);
    sb    = wrr_scoreboard::type_id::create("sb", this);
    cov   = wrr_coverage::type_id::create("cov", this);
    sb.cfg = cfg;
    cov.cfg = cfg;
  endfunction
  function void connect_phase(uvm_phase phase);
    agent.mon.ap.connect(pred.analysis_export);
    pred.ap.connect(sb.analysis_export);
    pred.ap.connect(cov.analysis_export);
  endfunction
endclass
