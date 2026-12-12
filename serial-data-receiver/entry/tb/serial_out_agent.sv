// serial_out_agent.sv - output-side agent: output monitor, agent (always passive)
//
// REQ trace: the output monitor observes `done`/`out_byte` at every edge (REQ-OUT-01..04): one
// serial_out_item per done cycle with its done-to-done spacing (ap -> scoreboard, coverage), and
// one 4-state output-port sample per edge (obyte_ap -> serial_out_checker: CHK-SB-HOLD,
// CHK-SB-XDONE; scoreboard: CHK-SB-DRAIN edge count). The DUT drives these pins, so the agent
// has no driver and is passive whatever is_active says.

// The monitor is tb/serial_out_monitor.sv.

//------------------------------------------------------------------------------
// Output agent: passive, output monitor only.
//------------------------------------------------------------------------------
class serial_out_agent extends uvm_agent;
  `uvm_component_utils(serial_out_agent)
  serial_out_monitor out_mon;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    is_active = UVM_PASSIVE;   // the DUT drives done / out_byte
    out_mon = serial_out_monitor::type_id::create("out_mon", this);
  endfunction
endclass
