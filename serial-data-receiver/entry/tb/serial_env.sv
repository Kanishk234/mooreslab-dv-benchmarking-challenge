// serial_env.sv - environment: line, reset and output agents, predictor, scoreboard, checkers, coverage
//
//   rst_agt.drv (power-on reset, then por_done) -> serial_if; in_agt.drv waits for por_done
//   rst_agt.mon.ap          -> rst_cov                    (reset recurrence; CHK-RST-POR/X/AGREE in the monitor)
//   in_agt.sqr -> in_agt.drv -> serial_if -> DUT -> serial_if
//   in_agt.in_mon.line_ap   -> pred (serial_predictor)  -> sb.exp_imp, out_chk.exp_imp
//                           -> sb.tick_imp                (per-edge expiry of missed predictions, reset flush)
//   in_agt.in_mon.frame_ap  -> frame_cov, reset_cov, out_cov  (coverage)
//                           -> sb.frame_imp               (CHK-SB-FRAMING vs the DUT FSM STOP decisions)
//   in_agt.in_mon.glitch_ap -> glitch_cov                 (pin-observed sub-cycle reset glitches)
//   out_agt.out_mon.ap      -> sb.act_imp                 (one item per done: CHK-SB-DATA/MISSING/UNEXPECTED)
//                           -> tim_chk.act_imp            (CHK-SB-SPACING, CHK-TIM-LATENCY/MINSPACE)
//                           -> out_cov, toggle_cov, frame_cov (coverage: done context, bit toggles, held byte)
//   pred.exp_ap, in_mon.frame_ap, in_mon.line_ap -> tim_chk (spacing oracle, pin-framed latency oracle, expiry/reset)
//   uvm_event_pool "reset_asserted" (in_mon) -> pred, sb, out_chk, tim_chk (serial_reset_evt_cb; CHK-PRED-RSTEVT, CHK-SB-RSTEVT)
//   out_agt.out_mon.obyte_ap -> out_chk.obyte_imp         (per-edge port sample: CHK-SB-HOLD, CHK-SB-XDONE)
//                            -> sb.obyte_imp              (edge count for CHK-SB-DRAIN)
class serial_env extends uvm_env;
  `uvm_component_utils(serial_env)
  serial_env_cfg     cfg;
  serial_in_agent    in_agt;
  serial_rst_agent   rst_agt;
  serial_out_agent   out_agt;
  serial_predictor   pred;
  serial_scoreboard  sb;
  serial_out_checker out_chk;
  serial_timing_checker tim_chk;
  serial_frame_cov   frame_cov;
  serial_reset_cov   reset_cov;
  serial_glitch_cov  glitch_cov;
  serial_out_cov     out_cov;
  serial_toggle_cov  toggle_cov;
  serial_rst_pin_cov rst_cov;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(serial_env_cfg)::get(this, "", "cfg", cfg)) cfg = serial_env_cfg::type_id::create("cfg");
    in_agt    = serial_in_agent::type_id::create("in_agt", this);
    rst_agt   = serial_rst_agent::type_id::create("rst_agt", this);
    out_agt   = serial_out_agent::type_id::create("out_agt", this);
    pred      = serial_predictor::type_id::create("pred", this);
    sb        = serial_scoreboard::type_id::create("sb", this);
    out_chk   = serial_out_checker::type_id::create("out_chk", this);
    tim_chk   = serial_timing_checker::type_id::create("tim_chk", this);
    frame_cov = serial_frame_cov::type_id::create("frame_cov", this);
    reset_cov = serial_reset_cov::type_id::create("reset_cov", this);
    glitch_cov = serial_glitch_cov::type_id::create("glitch_cov", this);
    out_cov   = serial_out_cov::type_id::create("out_cov", this);
    toggle_cov = serial_toggle_cov::type_id::create("toggle_cov", this);
    rst_cov   = serial_rst_pin_cov::type_id::create("rst_cov", this);
    sb.cfg = cfg;
    tim_chk.cfg = cfg;
  endfunction

  function void connect_phase(uvm_phase phase);
    // ENV-CFG: an active line driver waits for the reset driver's por_done before its first item.
    if (in_agt.get_is_active() == UVM_ACTIVE && rst_agt.get_is_active() != UVM_ACTIVE)
      `uvm_fatal("ENV-CFG", "env.in_agt is active but env.rst_agt is passive: nobody would apply the power-on reset")
    rst_agt.mon.peer = in_agt.in_mon;                    // CHK-RST-AGREE
    rst_agt.mon.ap.connect(rst_cov.analysis_export);
    in_agt.in_mon.line_ap.connect(pred.analysis_export);
    in_agt.in_mon.line_ap.connect(sb.tick_imp);
    pred.exp_ap.connect(sb.exp_imp);
    pred.exp_ap.connect(out_chk.exp_imp);
    out_agt.out_mon.ap.connect(sb.act_imp);
    out_agt.out_mon.ap.connect(tim_chk.act_imp);
    pred.exp_ap.connect(tim_chk.exp_imp);
    in_agt.in_mon.frame_ap.connect(tim_chk.frame_imp);
    in_agt.in_mon.line_ap.connect(tim_chk.tick_imp);
    out_agt.out_mon.ap.connect(out_cov.out_imp);
    out_agt.out_mon.ap.connect(toggle_cov.analysis_export);
    out_agt.out_mon.obyte_ap.connect(out_chk.obyte_imp);
    out_agt.out_mon.obyte_ap.connect(sb.obyte_imp);
    in_agt.in_mon.frame_ap.connect(frame_cov.frame_imp);
    out_agt.out_mon.ap.connect(frame_cov.out_imp);     // cp_data_vs_held: last done byte on the port
    in_agt.in_mon.frame_ap.connect(reset_cov.analysis_export);
    in_agt.in_mon.frame_ap.connect(out_cov.frame_imp);
    in_agt.in_mon.frame_ap.connect(sb.frame_imp);        // CHK-SB-FRAMING
    in_agt.in_mon.glitch_ap.connect(glitch_cov.analysis_export);
  endfunction
endclass
