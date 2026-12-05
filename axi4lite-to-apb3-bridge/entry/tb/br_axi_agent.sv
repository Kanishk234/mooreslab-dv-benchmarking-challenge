// br_axi_agent.sv - AXI4-Lite master driver, AXI monitor, agent.
//
// Driver timing: every drive happens 1 ns after a rising edge; handshakes are judged
// on the values present at the rising edge (VALID && READY), which is what the DUT
// samples. VALID is held until its handshake (AXI rule), payload changes only after
// the handshake, and the payload pins carry random data while VALID is low (the DUT
// must ignore them). AW and W are independent processes with their own delays.

typedef virtual axi4lite_if #(.ADDR_WIDTH(32), .DATA_WIDTH(DW)) br_axi_vif_t;
typedef virtual apb3_if     #(.ADDR_WIDTH(32), .DATA_WIDTH(DW)) br_apb_vif_t;
typedef virtual br_ctl_if                                       br_ctl_vif_t;

class br_axi_driver extends uvm_driver #(br_axi_item);
  `uvm_component_utils(br_axi_driver)
  br_axi_vif_t vif;
  br_ctl_vif_t ctl;
  bit          abort;      // reset asserted while a transaction was in flight
  bit          txn_done;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(br_axi_vif_t)::get(this, "", "axi_vif", vif)) `uvm_fatal("NOVIF", "axi_vif")
    if (!uvm_config_db#(br_ctl_vif_t)::get(this, "", "ctl_vif", ctl)) `uvm_fatal("NOVIF", "ctl_vif")
  endfunction

  task run_phase(uvm_phase phase);
    idle_bus();
    ctl.aresetn = 1'b0;                        // power-on reset, 5 edges (MAS §4.1)
    repeat (5) @(posedge ctl.clk);
    #1 ctl.aresetn = 1'b1;
    forever begin
      seq_item_port.get_next_item(req);
      `uvm_info("DRV", req.convert2string(), UVM_HIGH)
      do_item(req);
      seq_item_port.item_done();
    end
  endtask

  task tick(); @(posedge ctl.clk); #1; endtask

  function void idle_bus();
    vif.AWVALID = 0; vif.WVALID = 0; vif.ARVALID = 0; vif.BREADY = 0; vif.RREADY = 0;
    vif.AWADDR = $urandom; vif.ARADDR = $urandom; vif.WDATA = {$urandom, $urandom}; vif.WSTRB = $urandom;
  endfunction

  task do_item(br_axi_item it);
    case (it.kind)
      BR_IDLE:  repeat (it.idle_cycles) tick();
      BR_RESET: begin
        if (it.rst_mid) #5;                    // falls 6 ns after the edge (clock low), mid-cycle
        ctl.aresetn = 1'b0;
        idle_bus();
        repeat (it.rst_cycles) @(posedge ctl.clk);
        #1 ctl.aresetn = 1'b1;
      end
      default: begin
        abort = 0; txn_done = 0;
        fork
          begin
            case (it.kind)
              BR_WRITE: do_write(it);
              BR_READ:  do_read(it);
              BR_RACE:  do_race(it);
              default: ;
            endcase
            txn_done = 1;
          end
          begin                                 // optional reset while the transaction is in flight
            if (it.rst_at >= 0) begin
              int n = 0;
              while (n <= it.rst_at && !txn_done) begin @(posedge ctl.clk); n++; end
              if (!txn_done) begin
                #(it.rst_mid ? 6 : 1);
                abort = 1; ctl.aresetn = 1'b0;
              end
            end
          end
        join
        if (abort) begin
          idle_bus();
          repeat (it.rst_cycles) @(posedge ctl.clk);
          #1 ctl.aresetn = 1'b1;
          abort = 0;
        end
      end
    endcase
  endtask

  task do_write(br_axi_item it);
    fork
      drive_aw(it.addr, it.aw_delay);
      drive_w(it.data, it.strb, it.w_delay);
    join
    wait_resp(1, it.resp_delay);
  endtask

  task do_read(br_axi_item it);
    drive_ar(it.addr, it.ar_delay);
    wait_resp(0, it.resp_delay);
  endtask

  // Write and read presented in the same cycle. Each side waits for its own response,
  // so a bridge that holds the read off until the write response is accepted
  // (MAS §8.2) does not deadlock the driver.
  task do_race(br_axi_item it);
    fork
      begin
        fork
          drive_aw(it.addr, 0);
          drive_w(it.data, it.strb, 0);
        join
        wait_resp(1, it.resp_delay);
      end
      begin
        drive_ar(it.raddr, 0);
        wait_resp(0, it.resp_delay);
      end
    join
  endtask

  task drive_aw(bit [31:0] a, int unsigned dly);
    repeat (dly) tick();
    vif.AWADDR = a; vif.AWVALID = 1;
    do @(posedge ctl.clk); while (!vif.AWREADY && !abort);
    #1 vif.AWVALID = 0; vif.AWADDR = $urandom;
  endtask

  task drive_w(bit [DW-1:0] d, bit [SW-1:0] s, int unsigned dly);
    repeat (dly) tick();
    vif.WDATA = d; vif.WSTRB = s; vif.WVALID = 1;
    do @(posedge ctl.clk); while (!vif.WREADY && !abort);
    #1 vif.WVALID = 0; vif.WDATA = {$urandom, $urandom}; vif.WSTRB = $urandom;
  endtask

  task drive_ar(bit [31:0] a, int unsigned dly);
    repeat (dly) tick();
    vif.ARADDR = a; vif.ARVALID = 1;
    do @(posedge ctl.clk); while (!vif.ARREADY && !abort);
    #1 vif.ARVALID = 0; vif.ARADDR = $urandom;
  endtask

  // B (is_b = 1) or R response. rd < 0: READY is high before VALID arrives;
  // rd = n: READY rises n cycles after VALID is first seen (back-pressure).
  task wait_resp(bit is_b, int rd);
    int left = (rd > 0) ? rd : 0;
    if (rd < 0) set_ready(is_b, 1);
    while (!abort) begin
      @(posedge ctl.clk);
      if (is_b ? (vif.BVALID && vif.BREADY) : (vif.RVALID && vif.RREADY)) break;
      if (is_b ? vif.BVALID : vif.RVALID) begin
        if (left == 0) begin #1 set_ready(is_b, 1); end
        else left--;
      end
    end
    #1 set_ready(is_b, 0);
  endtask

  function void set_ready(bit is_b, bit v);
    if (is_b) vif.BREADY = v; else vif.RREADY = v;
  endfunction
endclass

// Publishes every AXI handshake (sampled at the rising edge, the DUT's view) and
// every edge at which ARESETn is low. B/R events carry the edge at which VALID was
// first seen, so the scoreboard can check response latency and back-pressure.
class br_axi_monitor extends uvm_monitor;
  `uvm_component_utils(br_axi_monitor)
  br_axi_vif_t vif;
  br_ctl_vif_t ctl;
  uvm_analysis_port #(br_axi_evt) ap;

  function new(string name, uvm_component parent); super.new(name, parent); ap = new("ap", this); endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(br_axi_vif_t)::get(this, "", "axi_vif", vif)) `uvm_fatal("NOVIF", "axi_vif")
    if (!uvm_config_db#(br_ctl_vif_t)::get(this, "", "ctl_vif", ctl)) `uvm_fatal("NOVIF", "ctl_vif")
  endfunction

  function br_axi_evt mk(br_evt_kind_e k, int unsigned c);
    br_axi_evt e = br_axi_evt::type_id::create("e");
    e.kind = k; e.cycle = c;
    return e;
  endfunction

  task run_phase(uvm_phase phase);
    bit b_on, r_on, mid_seen;
    int unsigned b_start, r_start;
    fork
      forever begin                            // reset falling between edges (async assertion)
        @(negedge ctl.aresetn);
        if (ctl.clk == 1'b0) mid_seen = 1;   // second half of the cycle
      end
    join_none
    forever begin
      br_axi_evt e;
      int unsigned c;
      @(posedge ctl.clk);
      c = ctl.cycle;
      if (!ctl.aresetn) begin
        e = mk(EV_RST, c); e.rst_mid = mid_seen; mid_seen = 0;
        ap.write(e);
        b_on = 0; r_on = 0;
        continue;
      end
      mid_seen = 0;
      if (vif.AWVALID && vif.AWREADY) begin e = mk(EV_AW, c); e.addr = vif.AWADDR; ap.write(e); end
      if (vif.WVALID  && vif.WREADY)  begin e = mk(EV_W,  c); e.data = vif.WDATA; e.strb = vif.WSTRB; ap.write(e); end
      if (vif.ARVALID && vif.ARREADY) begin e = mk(EV_AR, c); e.addr = vif.ARADDR; ap.write(e); end
      if (vif.BVALID && !b_on) begin b_on = 1; b_start = c; end
      if (vif.RVALID && !r_on) begin r_on = 1; r_start = c; end
      if (vif.BVALID && vif.BREADY) begin
        e = mk(EV_B, c); e.resp = vif.BRESP; e.valid_cycle = b_start; ap.write(e); b_on = 0;
      end
      if (vif.RVALID && vif.RREADY) begin
        e = mk(EV_R, c); e.resp = vif.RRESP; e.data = vif.RDATA; e.valid_cycle = r_start; ap.write(e); r_on = 0;
      end
    end
  endtask
endclass

class br_axi_agent extends uvm_agent;
  `uvm_component_utils(br_axi_agent)
  uvm_sequencer #(br_axi_item) sqr;
  br_axi_driver                drv;
  br_axi_monitor               mon;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = br_axi_monitor::type_id::create("mon", this);
    sqr = uvm_sequencer#(br_axi_item)::type_id::create("sqr", this);
    drv = br_axi_driver::type_id::create("drv", this);
  endfunction
  function void connect_phase(uvm_phase phase);
    drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction
endclass
