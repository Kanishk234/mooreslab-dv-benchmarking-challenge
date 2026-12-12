// serial_in_agent.sv - input-side agent: driver, input-line monitor, agent (active by default)
//
// REQ trace: the driver implements the line protocol of MAS §2.1/§5.4 (REQ-FRM-01..04); the
// input monitor observes `in`/`reset` at every edge (line_ap feeds the predictor and the
// scoreboard's per-edge tick, REQ-* all) and frames bytes for coverage (frame_ap). Passive
// (UVM_PASSIVE through the config db "is_active" of env.in_agt): only the monitor is built, so
// the same agent observes a line driven by another block.

// The driver is tb/serial_driver.sv and the monitor tb/serial_in_monitor.sv.

//------------------------------------------------------------------------------
// Input agent: sequencer + driver when active, input monitor always.
//------------------------------------------------------------------------------
class serial_in_agent extends uvm_agent;
  `uvm_component_utils(serial_in_agent)
  uvm_sequencer #(serial_item) sqr;
  serial_driver                drv;
  serial_in_monitor            in_mon;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    in_mon = serial_in_monitor::type_id::create("in_mon", this);
    if (get_is_active() == UVM_ACTIVE) begin
      sqr = uvm_sequencer#(serial_item)::type_id::create("sqr", this);
      drv = serial_driver::type_id::create("drv", this);
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    if (get_is_active() == UVM_ACTIVE) drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction
endclass
