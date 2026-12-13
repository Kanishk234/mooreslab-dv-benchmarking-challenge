// serial_rst_agent.sv - reset agent: reset driver (power-on reset) and reset-pin monitor
//
// REQ trace: REQ-RST-01..03. Active (default): serial_rst_driver applies the power-on reset and
// raises "por_done"; serial_rst_monitor always observes the pin. Passive (UVM_PASSIVE through the
// config db "is_active" of env.rst_agt): only the monitor is built, for a bench where another
// block owns reset. An active line agent needs por_done, so the environment refuses an active
// line agent with a passive reset agent (serial_env::build_phase, ENV-CFG).
// The driver is tb/serial_rst_driver.sv and the monitor tb/serial_rst_monitor.sv.
class serial_rst_agent extends uvm_agent;
  `uvm_component_utils(serial_rst_agent)
  serial_rst_driver  drv;
  serial_rst_monitor mon;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = serial_rst_monitor::type_id::create("mon", this);
    if (get_is_active() == UVM_ACTIVE) drv = serial_rst_driver::type_id::create("drv", this);
  endfunction
endclass
