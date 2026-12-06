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
  // Fields are set procedurally by the sequences (br_seq_lib.sv) with $urandom_range, seeded
  // per run by +verilator+seed, so the legal ranges live next to each scenario. Ranges in use:
  // channel delays 0-3, resp_delay -1..4, idle 1-8, reset length 1-4 cycles.
  br_kind_e     kind;
  bit [31:0]    addr;        // write or read address (BR_RACE: write address)
  bit [31:0]    raddr;       // BR_RACE: read address
  bit [DW-1:0]  data;
  bit [SW-1:0]  strb;
  int unsigned  aw_delay;    // cycles before AWVALID rises
  int unsigned  w_delay;     // cycles before WVALID rises
  int unsigned  ar_delay;    // cycles before ARVALID rises
  int           resp_delay;  // -1: B/RREADY high before VALID; n >= 0: raised n cycles after VALID
  int unsigned  idle_cycles;
  int           rst_at;      // -1: none; n: assert reset n cycles into this item (in flight)
  bit           rst_mid;     // assert reset in the middle of a clock cycle (MAS §4.1 async assert)
  int unsigned  rst_cycles;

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
  int unsigned      rst_phase;    // EV_RST, stamped by the scoreboard: bridge phase the reset hit (br_rst_cg)
  int unsigned      rst_kind;     // EV_RST, stamped by the scoreboard: kind class of the transaction hit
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
  bit               queued;        // presented (VALID) while another transaction was still in service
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
  bit [1:0]         obs_resp;      // BRESP/RRESP the bridge returned (sampled by coverage)
  bit               enabled;       // CTRL.ENABLE when the transaction was planned
  `uvm_object_utils(br_txn)
  function new(string name = "br_txn"); super.new(name); endfunction
  function string convert2string();
    return $sformatf("%s addr=%h data=%h strb=%b accept@%0d", kind.name(), addr, data, strb, accept_cycle);
  endfunction
endclass

// One clock of the APB phase sequence, published by br_apb_monitor for COV-APB.
// Phase codes: 0 IDLE, 1 SETUP, 2 ACCESS, 3 PENABLE without PSEL (protocol error).
class br_apb_arc extends uvm_object;
  int unsigned prev, cur, cycle;
  `uvm_object_utils(br_apb_arc)
  function new(string name = "br_apb_arc"); super.new(name); endfunction
endclass

// APB-side memory model, built once by br_env and shared through uvm_config_db
// ("apb_mem"), so the responder, a test or a future reference model all see the same
// contents. Unwritten words read as an address-dependent pattern, so every read is
// distinct. +MEM_INIT=<file> preloads it: one "<hex addr> <hex data>" pair per line.
class br_apb_mem extends uvm_object;
  bit [DW-1:0] mem [bit [31:0]];
  `uvm_object_utils(br_apb_mem)
  function new(string name = "br_apb_mem"); super.new(name); endfunction
  function bit [DW-1:0] read_word(bit [31:0] a);
    if (mem.exists(a)) return mem[a];
    return {DW/32{a ^ 32'h5A5A_0000}};
  endfunction
  function void write_word(bit [31:0] a, bit [DW-1:0] d); mem[a] = d; endfunction
  function void preload_from_plusarg();
    string fn; int fd; bit [31:0] a; bit [DW-1:0] d; int n = 0;
    if (!$value$plusargs("MEM_INIT=%s", fn)) return;
    fd = $fopen(fn, "r");
    if (fd == 0) begin `uvm_error("MEM_INIT", $sformatf("cannot open %s", fn)) return; end
    while ($fscanf(fd, "%h %h", a, d) == 2) begin mem[a] = d; n++; end
    $fclose(fd);
    `uvm_info("MEM_INIT", $sformatf("preloaded %0d words from %s", n, fn), UVM_LOW)
  endfunction
endclass
