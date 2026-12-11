// serial_env.sv - configuration and environment
//
//   sequencer -> driver -> serial_if -> DUT
//   in_mon.line_ap  -> predictor -> scoreboard.exp_imp
//                   -> scoreboard.tick_imp          (expiry of missed predictions)
//   out_mon.ap      -> scoreboard.act_imp
//   out_mon.obyte_ap -> scoreboard.obyte_imp   (per-edge out_byte sample: CHK-SB-HOLD)
//                   -> coverage.out_imp
//   in_mon.frame_ap -> coverage.frame_imp
//                   -> scoreboard.frame_imp        (CHK-SB-FRAMING vs the DUT FSM STOP decisions)
class serial_env extends uvm_env;
  `uvm_component_utils(serial_env)
  serial_env_cfg    cfg;
  serial_agent      agent;
  serial_predictor  pred;
  serial_scoreboard sb;
  serial_coverage   cov;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(serial_env_cfg)::get(this, "", "cfg", cfg)) cfg = serial_env_cfg::type_id::create("cfg");
    agent = serial_agent::type_id::create("agent", this);
    pred  = serial_predictor::type_id::create("pred", this);
    sb    = serial_scoreboard::type_id::create("sb", this);
    cov   = serial_coverage::type_id::create("cov", this);
    sb.cfg = cfg;
  endfunction

  function void connect_phase(uvm_phase phase);
    agent.in_mon.line_ap.connect(pred.analysis_export);
    agent.in_mon.line_ap.connect(sb.tick_imp);
    pred.exp_ap.connect(sb.exp_imp);
    agent.out_mon.ap.connect(sb.act_imp);
    agent.out_mon.obyte_ap.connect(sb.obyte_imp);
    agent.out_mon.ap.connect(cov.out_imp);
    agent.in_mon.frame_ap.connect(cov.frame_imp);
    agent.in_mon.frame_ap.connect(sb.frame_imp);      // CHK-SB-FRAMING
    agent.in_mon.glitch_ap.connect(cov.glitch_imp);   // pin-observed glitches, active or passive
  endfunction
endclass
