// nic_env.sv - six initiator agents (subordinate ports), three responder agents (manager
// ports), shared target memory, scoreboard, coverage.
class nic_env extends uvm_env;
  `uvm_component_utils(nic_env)
  nic_env_cfg    cfg;
  nic_mem        mem;
  nic_ini_agent  ini[S_COUNT];
  nic_rsp_agent  rsp[M_COUNT];
  nic_scoreboard sb;
  nic_coverage   cov;
  nic_ctl_vif_t  ctl;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    nic_load_preload();   // +NIC_PRELOAD / +NIC_INIT_SEED (nic_pkg.sv)
    super.build_phase(phase);
    if (!uvm_config_db#(nic_env_cfg)::get(this, "", "cfg", cfg)) cfg = nic_env_cfg::type_id::create("cfg");
    if (!uvm_config_db#(nic_ctl_vif_t)::get(this, "", "ctl_vif", ctl)) `uvm_fatal("NOVIF", "ctl_vif")
    mem = nic_mem::type_id::create("mem");
    foreach (ini[p]) ini[p] = nic_ini_agent::type_id::create($sformatf("ini%0d", p), this);
    foreach (rsp[m]) rsp[m] = nic_rsp_agent::type_id::create($sformatf("rsp%0d", m), this);
    sb  = nic_scoreboard::type_id::create("sb", this);
    cov = nic_coverage::type_id::create("cov", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    foreach (ini[p]) begin
      nic_vif_t v;
      if (!uvm_config_db#(nic_vif_t)::get(this, "", $sformatf("s_vif%0d", p), v)) `uvm_fatal("NOVIF", $sformatf("s_vif%0d", p))
      ini[p].drv.vif = v; ini[p].drv.cfg = cfg; ini[p].drv.port = p;
      ini[p].mon.vif = v; ini[p].mon.port = p; ini[p].mon.mgr_side = 0;
      ini[p].mon.ap.connect(sb.evt_imp);
    end
    foreach (rsp[m]) begin
      nic_vif_t v;
      if (!uvm_config_db#(nic_vif_t)::get(this, "", $sformatf("m_vif%0d", m), v)) `uvm_fatal("NOVIF", $sformatf("m_vif%0d", m))
      rsp[m].rsp.vif = v; rsp[m].rsp.cfg = cfg; rsp[m].rsp.mem = mem; rsp[m].rsp.port = m;
      rsp[m].mon.vif = v; rsp[m].mon.port = m; rsp[m].mon.mgr_side = 1;
      rsp[m].mon.ap.connect(sb.evt_imp);
    end
    sb.cfg = cfg; sb.mem = mem; sb.ctl = ctl;
    sb.done_ap.connect(cov.analysis_export);
    sb.rst_ap.connect(cov.rst_imp);
    cov.sb = sb; cov.cfg = cfg;
  endfunction
endclass
