// serial_env.sv - environment: two agents, predictor, scoreboard, output checker, coverage
//
//   in_agt.sqr -> in_agt.drv -> serial_if -> DUT -> serial_if
//   in_agt.in_mon.line_ap   -> pred (serial_predictor)  -> sb.exp_imp, out_chk.exp_imp
//                           -> sb.tick_imp                (per-edge expiry of missed predictions, reset flush)
//   in_agt.in_mon.frame_ap  -> frame_cov, reset_cov, out_cov  (coverage)
//                           -> sb.frame_imp               (CHK-SB-FRAMING vs the DUT FSM STOP decisions)
//   in_agt.in_mon.glitch_ap -> reset_cov                  (pin-observed sub-cycle reset glitches)
//   out_agt.out_mon.ap      -> sb.act_imp                 (one item per done: CHK-SB-DATA/MISSING/UNEXPECTED/SPACING)
//                           -> out_cov
//   out_agt.out_mon.obyte_ap -> out_chk.obyte_imp         (per-edge port sample: CHK-SB-HOLD, CHK-SB-XDONE)
//                            -> sb.obyte_imp              (edge count for CHK-SB-DRAIN)
class serial_env extends uvm_env;
  `uvm_component_utils(serial_env)
  serial_env_cfg     cfg;
  serial_in_agent    in_agt;
  serial_out_agent   out_agt;
  serial_predictor   pred;
  serial_scoreboard  sb;
  serial_out_checker out_chk;
  serial_frame_cov   frame_cov;
  serial_reset_cov   reset_cov;
  serial_out_cov     out_cov;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(serial_env_cfg)::get(this, "", "cfg", cfg)) cfg = serial_env_cfg::type_id::create("cfg");
    in_agt    = serial_in_agent::type_id::create("in_agt", this);
    out_agt   = serial_out_agent::type_id::create("out_agt", this);
    pred      = serial_predictor::type_id::create("pred", this);
    sb        = serial_scoreboard::type_id::create("sb", this);
    out_chk   = serial_out_checker::type_id::create("out_chk", this);
    frame_cov = serial_frame_cov::type_id::create("frame_cov", this);
    reset_cov = serial_reset_cov::type_id::create("reset_cov", this);
    out_cov   = serial_out_cov::type_id::create("out_cov", this);
    sb.cfg = cfg;
  endfunction

  function void connect_phase(uvm_phase phase);
    in_agt.in_mon.line_ap.connect(pred.analysis_export);
    in_agt.in_mon.line_ap.connect(sb.tick_imp);
    pred.exp_ap.connect(sb.exp_imp);
    pred.exp_ap.connect(out_chk.exp_imp);
    out_agt.out_mon.ap.connect(sb.act_imp);
    out_agt.out_mon.ap.connect(out_cov.out_imp);
    out_agt.out_mon.obyte_ap.connect(out_chk.obyte_imp);
    out_agt.out_mon.obyte_ap.connect(sb.obyte_imp);
    in_agt.in_mon.frame_ap.connect(frame_cov.frame_imp);
    in_agt.in_mon.frame_ap.connect(reset_cov.frame_imp);
    in_agt.in_mon.frame_ap.connect(out_cov.frame_imp);
    in_agt.in_mon.frame_ap.connect(sb.frame_imp);        // CHK-SB-FRAMING
    in_agt.in_mon.glitch_ap.connect(reset_cov.glitch_imp);
  endfunction
endclass
