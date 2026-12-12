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
  BR_RESET,   // ARESETn low for rst_cycles (sync to an edge, or mid-cycle)
  BR_STORM    // a read (raddr) held pending beside idle_cycles back-to-back full writes from addr
              // (one per data word), each presented as soon as the previous one is accepted
              // (sustained write contention, AMB-17); directed use only
} br_kind_e;

class br_axi_item extends uvm_sequence_item;
  // Every knob is rand with a named constraint stating its legal range. The constrained-random
  // test (br_random_seq) randomizes items with inline constraints (randomize() with {...});
  // directed sequences set the fields procedurally (no randomize), which the constraints do
  // not restrict. Seeded per run by +verilator+seed.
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

  // AXI channel launch delays: 0 = same cycle (races, §8.2), up to 3 = skewed AW/W/AR
  // (REQ-ORD-02); zero-delay launches weighted up so same-edge cases are frequent.
  constraint c_delays    { aw_delay inside {[0:3]}; w_delay inside {[0:3]}; ar_delay inside {[0:3]};
                           aw_delay dist {0 := 4, [1:3] := 3}; w_delay dist {0 := 4, [1:3] := 3}; }
  // Response READY policy (AXI A3.2.1 back-pressure): READY early (-1) or 0-4 cycles late.
  constraint c_resp      { resp_delay inside {[-1:4]}; resp_delay dist {-1 := 3, [0:4] := 5}; }
  // Idle gaps and reset pulse lengths.
  constraint c_idle      { idle_cycles inside {[1:8]}; rst_cycles inside {[1:4]}; }
  // In-flight reset: off by default; when used, 0-9 cycles into the item (every phase, REQ-RST-04).
  constraint c_rst       { rst_at inside {[-1:9]}; soft rst_at == -1; }
  // Byte strobes: full words half of the time, any pattern (incl. none) otherwise (§5.1).
  constraint c_strb      { strb dist {{SW{1'b1}} := 1, [0:{SW{1'b1}} - 1] := 1}; }
  // The write-storm item is built procedurally by br_base_seq::storm, never randomized.
  constraint c_kind      { kind != BR_STORM; }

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
  bit               wr_pending;   // EV_AR: AWVALID or WVALID was high at the AR handshake edge
  int unsigned      ar_cause;     // EV_AR: 0 = accepted in its VALID cycle; held off: 1 = by a transaction in
                                  // service, 2 = by a write presented on the AR's first VALID edge (write-first)
  `uvm_object_utils(br_axi_evt)
  function new(string name = "br_axi_evt"); super.new(name); endfunction
  function string convert2string();
    return $sformatf("%s @%0d addr=%h data=%h strb=%b resp=%0d valid@%0d%s",
                     kind.name(), cycle, addr, data, strb, resp, valid_cycle, wr_pending ? " (write pending)" : "");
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
  bit               ctrl_changed; // PADDR/PWRITE/PWDATA at an ACCESS edge differed from SETUP (MON-APB-STABLE)
  `uvm_object_utils(br_apb_xfer)
  function new(string name = "br_apb_xfer"); super.new(name); endfunction
  function string convert2string();
    return $sformatf("APB %s addr=%h wdata=%h rdata=%h slverr=%0b waits=%0d%s setup@%0d end@%0d",
                     write ? "WR" : "RD", addr, wdata, rdata, slverr, waits,
                     aborted ? " ABORTED" : "", setup_cycle, end_cycle);
  endfunction
endclass

localparam int unsigned GAP_FIRST = 32'hFFFF_FFFF;   // br_txn.gap: first request after reset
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
  int unsigned      rd_leg_waits;  // partial write: wait states of its completed RMW read leg
  int unsigned      resp_wait;     // cycles B/RVALID was high before the handshake
  bit               to_en;
  int unsigned      to_cycles;
  bit               to_boundary;   // completed with exactly TO_CYCLES wait states
  bit [1:0]         obs_resp;      // BRESP/RRESP the bridge returned (sampled by coverage)
  bit [DW-1:0]      obs_rdata;     // RDATA the bridge returned (reads; sampled by coverage)
  int unsigned      latency;       // edges from acceptance to the first response VALID edge
  int unsigned      gap;           // edges from the previous response handshake to this request's
                                   // first VALID; 0 = presented while the previous was in service
                                   // (queued); GAP_FIRST = first request after reset
  bit               enabled;       // CTRL.ENABLE when the transaction was planned
  `uvm_object_utils(br_txn)
  function new(string name = "br_txn"); super.new(name); endfunction
  function void copy_fields(br_txn o);
    is_write = o.is_write; addr = o.addr; data = o.data; strb = o.strb; accept_cycle = o.accept_cycle;
    start_ref = o.start_ref; order = o.order; queued = o.queued; kind = o.kind; exp_resp = o.exp_resp;
    exp_rdata = o.exp_rdata; rdata_known = o.rdata_known; err_src = o.err_src; err_leg = o.err_leg;
    max_waits = o.max_waits; rd_leg_waits = o.rd_leg_waits; resp_wait = o.resp_wait; to_en = o.to_en;
    to_cycles = o.to_cycles; to_boundary = o.to_boundary; obs_resp = o.obs_resp; obs_rdata = o.obs_rdata;
    latency = o.latency; gap = o.gap; enabled = o.enabled;
  endfunction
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
  // Per-transaction responder plan (test layer): the next APB transfer to word address a in
  // direction wr takes exactly `waits` wait states and answers PSLVERR = err, overriding the
  // address-region / cfg selection of br_apb_responder::pick_waits / pick_err. One entry is
  // consumed per transfer, in the order planned. The scoreboard never reads the plan: it checks
  // the response against the PSLVERR and PREADY the APB monitor observed.
  int unsigned plan_waits[bit [32:0]][$];
  bit          plan_err[bit [32:0]][$];
  function void plan(bit [31:0] a, bit wr, int unsigned waits, bit err);
    plan_waits[{wr, a}].push_back(waits); plan_err[{wr, a}].push_back(err);
  endfunction
  function bit take_plan(bit [31:0] a, bit wr, output int unsigned waits, output bit err);
    if (!plan_waits.exists({wr, a}) || plan_waits[{wr, a}].size() == 0) return 0;
    waits = plan_waits[{wr, a}].pop_front(); err = plan_err[{wr, a}].pop_front();
    return 1;
  endfunction
endclass
