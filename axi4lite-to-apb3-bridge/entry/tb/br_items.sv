// br_items.sv - stimulus and observation types
//
//   br_axi_item  : one AXI-side operation (sequence -> AXI master driver)
//   br_axi_evt   : one AXI handshake / reset observation (AXI monitor -> scoreboard)
//   br_apb_xfer  : one complete or aborted APB transfer (APB monitor -> scoreboard)
//   br_txn       : one checked AXI transaction with its outcome (scoreboard -> coverage)

typedef enum {
  BR_WRITE,   // AW + W (independent channels, each with its own delay), then B
  BR_READ,    // AR, then R
  BR_RACE,    // write and read presented in the same cycle (MAS §8.2 write-first)
  BR_IDLE,    // no AXI activity for idle_cycles
  BR_RESET    // ARESETn low for rst_cycles (sync to an edge, or mid-cycle)
} br_kind_e;

class br_axi_item extends uvm_sequence_item;
  rand br_kind_e     kind;
  rand bit [31:0]    addr;        // write or read address (BR_RACE: write address)
  rand bit [31:0]    raddr;       // BR_RACE: read address
  rand bit [DW-1:0]  data;
  rand bit [SW-1:0]  strb;
  rand int unsigned  aw_delay;    // cycles before AWVALID rises
  rand int unsigned  w_delay;     // cycles before WVALID rises
  rand int unsigned  ar_delay;    // cycles before ARVALID rises
  rand int           resp_delay;  // -1: B/RREADY high before VALID; n >= 0: raised n cycles after VALID
  rand int unsigned  idle_cycles;
  rand int           rst_at;      // -1: none; n: assert reset n cycles into this item (in flight)
  rand bit           rst_mid;     // assert reset in the middle of a clock cycle (MAS §4.1 async assert)
  rand int unsigned  rst_cycles;

  constraint c_delays { aw_delay inside {[0:3]}; w_delay inside {[0:3]}; ar_delay inside {[0:3]};
                        resp_delay inside {[-1:3]}; idle_cycles inside {[1:8]};
                        rst_cycles inside {[1:4]}; }
  constraint c_rst    { soft rst_at == -1; soft rst_mid == 0; }

  `uvm_object_utils_begin(br_axi_item)
    `uvm_field_enum(br_kind_e, kind, UVM_ALL_ON)
    `uvm_field_int(addr,  UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(raddr, UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(data,  UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(strb,  UVM_ALL_ON | UVM_BIN)
  `uvm_object_utils_end

  function new(string name = "br_axi_item");
    super.new(name);
    kind = BR_IDLE; strb = '1; resp_delay = -1; idle_cycles = 1; rst_at = -1; rst_cycles = 2;
  endfunction

  function string convert2string();
    return $sformatf("%s addr=%h raddr=%h data=%h strb=%b dly(aw=%0d w=%0d ar=%0d resp=%0d) rst_at=%0d%s",
                     kind.name(), addr, raddr, data, strb, aw_delay, w_delay, ar_delay, resp_delay,
                     rst_at, rst_mid ? " mid" : "");
  endfunction
endclass

typedef enum { EV_AW, EV_W, EV_AR, EV_B, EV_R, EV_RST } br_evt_kind_e;

class br_axi_evt extends uvm_object;
  br_evt_kind_e     kind;
  int unsigned      cycle;        // edge at which the handshake was sampled
  int unsigned      valid_cycle;  // first edge at which this channel's VALID was seen
  bit [31:0]        addr;
  bit [DW-1:0]      data;         // W data or R data
  bit [SW-1:0]      strb;
  bit [1:0]         resp;
  bit               rst_mid;      // EV_RST: reset fell between edges (seen asynchronously)
  `uvm_object_utils(br_axi_evt)
  function new(string name = "br_axi_evt"); super.new(name); endfunction
  function string convert2string();
    return $sformatf("%s @%0d addr=%h data=%h strb=%b resp=%0d valid@%0d",
                     kind.name(), cycle, addr, data, strb, resp, valid_cycle);
  endfunction
endclass

class br_apb_xfer extends uvm_object;
  int unsigned      setup_cycle;  // edge closing the SETUP cycle (PSEL=1, PENABLE=0)
  int unsigned      end_cycle;    // edge closing the last ACCESS cycle
  bit [31:0]        addr;
  bit               write;
  bit [DW-1:0]      wdata;
  bit [DW-1:0]      rdata;
  bit               slverr;
  int unsigned      waits;        // ACCESS cycles with PREADY = 0
  bit               aborted;      // ACCESS left without PREADY (timeout, MAS §7.4)
  `uvm_object_utils(br_apb_xfer)
  function new(string name = "br_apb_xfer"); super.new(name); endfunction
  function string convert2string();
    return $sformatf("APB %s addr=%h wdata=%h rdata=%h slverr=%0b waits=%0d%s setup@%0d end@%0d",
                     write ? "WR" : "RD", addr, wdata, rdata, slverr, waits,
                     aborted ? " ABORTED" : "", setup_cycle, end_cycle);
  endfunction
endclass

// Kinds of checked transaction (testplan COV-TXN)
typedef enum { K_CSR_RD, K_CSR_WR, K_APB_RD, K_APB_WR_FULL, K_APB_WR_PART, K_DEC_RD, K_DEC_WR } br_txn_kind_e;
typedef enum { E_NONE, E_PSLVERR, E_TIMEOUT, E_DECERR } br_err_src_e;
typedef enum { L_NONE, L_READ, L_RMW_READ, L_WRITE } br_err_leg_e;
typedef enum { O_SAME, O_AW_FIRST, O_W_FIRST, O_READ } br_order_e;

class br_txn extends uvm_object;
  bit               is_write;
  bit [31:0]        addr;
  bit [DW-1:0]      data;
  bit [SW-1:0]      strb;
  int unsigned      accept_cycle;  // write: later of the AW/W handshakes; read: AR handshake
  int unsigned      start_ref;     // max(accept_cycle, end of the previous transaction)
  br_order_e        order;
  bit               queued;        // accepted while another transaction was in service
  br_txn_kind_e     kind;
  bit [1:0]         exp_resp;
  bit [DW-1:0]      exp_rdata;
  bit               rdata_known;
  br_err_src_e      err_src;
  br_err_leg_e      err_leg;
  int unsigned      max_waits;
  int unsigned      resp_wait;     // cycles B/RVALID was high before the handshake
  bit               to_en;
  int unsigned      to_cycles;
  bit               to_boundary;   // completed with exactly TO_CYCLES wait states
  bit               race;          // a write and a read were presented in the same cycle
  bit [1:0]         obs_resp;      // BRESP/RRESP the bridge returned (sampled by coverage)
  bit               enabled;       // CTRL.ENABLE when the transaction was planned
  `uvm_object_utils(br_txn)
  function new(string name = "br_txn"); super.new(name); endfunction
  function string convert2string();
    return $sformatf("%s addr=%h data=%h strb=%b accept@%0d", kind.name(), addr, data, strb, accept_cycle);
  endfunction
endclass
