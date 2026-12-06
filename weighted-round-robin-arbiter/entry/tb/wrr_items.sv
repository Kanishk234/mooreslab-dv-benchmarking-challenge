// wrr_items.sv - transaction types
//
//  wrr_item       : stimulus for one or more clock cycles (sequence -> driver)
//  wrr_cycle_item : one sampled clock of all pins (monitor -> predictor/scoreboard/coverage)

// How the ack responder answers the grant it sees in a cycle (MAS §5 ack, §6.2, §16.2)
typedef enum {
  ACK_IF_GNT,   // consumer accepts any grant (ack = |gnt_w)
  ACK_NONE,     // back-pressure: grant shown but not accepted, must be held (§6.2)
  ACK_RANDOM,   // accept a grant with probability ack_pct
  ACK_FORCE     // ack high even without a grant ("illegal_ack" case of §16.2), must be harmless
} wrr_ack_mode_e;

class wrr_item extends uvm_sequence_item;
  rand bit [N-1:0]          req;
  rand wrr_ack_mode_e       ack_mode;
  rand int unsigned         ack_pct;      // ACK_RANDOM probability (0..100)
  rand bit                  prio_upt;
  rand bit [ID_BITS-1:0]    prio_id;
  rand bit [PRIORITY_W-1:0] prio;
  rand bit                  rst;          // synchronous reset in this cycle
  rand bit                  rst_glitch;   // rst pulse strictly between two edges (MAS §10.2: must do nothing)
  rand int unsigned         cycles;       // hold these inputs for this many cycles (prio_upt only in the first)

  constraint c_cycles  { cycles inside {[1:8]}; }
  constraint c_ack_pct { ack_pct inside {[0:100]}; }
  constraint c_rst     { soft rst == 0; soft rst_glitch == 0; }
  constraint c_prio_id { prio_id < N; }   // MAS §16.1: no out-of-range priority writes

  `uvm_object_utils_begin(wrr_item)
    `uvm_field_int(req,        UVM_ALL_ON | UVM_HEX)
    `uvm_field_enum(wrr_ack_mode_e, ack_mode, UVM_ALL_ON)
    `uvm_field_int(ack_pct,    UVM_ALL_ON | UVM_DEC)
    `uvm_field_int(prio_upt,   UVM_ALL_ON)
    `uvm_field_int(prio_id,    UVM_ALL_ON | UVM_DEC)
    `uvm_field_int(prio,       UVM_ALL_ON | UVM_DEC)
    `uvm_field_int(rst,        UVM_ALL_ON)
    `uvm_field_int(rst_glitch, UVM_ALL_ON)
    `uvm_field_int(cycles,     UVM_ALL_ON | UVM_DEC)
  `uvm_object_utils_end

  function new(string name = "wrr_item");
    super.new(name);
    cycles = 1; ack_mode = ACK_IF_GNT; ack_pct = 50;
  endfunction

  function string convert2string();
    return $sformatf("req=%h ack=%s upt=%0b id=%0d prio=%0d rst=%0b glitch=%0b x%0d",
                     req, ack_mode.name(), prio_upt, prio_id, prio, rst, rst_glitch, cycles);
  endfunction
endclass

class wrr_cycle_item extends uvm_object;
  int unsigned           cycle;
  // All pin copies are 4-state so X/Z on any input survives into the item (A_KNOWN_IN covers
  // inputs at the SVA level; CHK-GNT-X checks the outputs here).
  logic                  rst;
  bit                    rst_glitch;   // rst rose and fell inside the cycle ending at this edge (wrr_if detector)
  logic [N-1:0]          req;
  logic                  ack;
  logic                  prio_upt;
  logic [ID_BITS-1:0]    prio_id;
  logic [PRIORITY_W-1:0] prio;
  logic [N-1:0]          gnt_w;        // 4-state on purpose: the scoreboard checks for X/Z (CHK-GNT-X)
  logic [ID_BITS-1:0]    gnt_id;
  `uvm_object_utils(wrr_cycle_item)
  function new(string name = "wrr_cycle_item"); super.new(name); endfunction
  function string convert2string();
    return $sformatf("@%0d rst=%0b%s req=%h ack=%0b upt=%0b(%0d<-%0d) gnt_w=%h gnt_id=%0d",
                     cycle, rst, rst_glitch ? "(glitch)" : "", req, ack, prio_upt, prio_id, prio, gnt_w, gnt_id);
  endfunction
endclass

// Predictor's view of one cycle, published for scoreboard/coverage.
class wrr_pred_item extends uvm_object;
  wrr_cycle_item         obs;          // what the pins showed
  bit [N-1:0]            exp_gnt_w;    // what the spec model requires
  bit [ID_BITS-1:0]      exp_gnt_id;
  bit                    exp_found;    // an eligible requestor existed
  bit                    refill;       // credits replenished at this edge
  bit [ID_BITS-1:0]      ptr_before;   // round-robin pointer during this cycle
  bit [CREDIT_W-1:0]     credit_of_winner;   // model credit of the predicted winner
  bit [PRIORITY_W-1:0]   prio_of_winner;
  bit                    upt_hits_winner;
  // Model state during this cycle (input-only predictor; no DUT output is read)
  bit [CREDIT_W-1:0]     credit_snap      [N];
  bit [PRIORITY_W-1:0]   refill_prio_snap [N];
  // The OBSERVED grant, looked up in the snapshot by wrr_coverage::write (the coverage
  // collector fills these from the pins). Coverage samples them, so its illegal bins fire
  // on what the DUT did, not on what the model predicted.
  bit                    obs_found;          // DUT showed a (one-hot) grant
  bit [ID_BITS-1:0]      obs_id;
  bit [CREDIT_W-1:0]     credit_of_obs;      // model credit of the requestor the DUT granted
  bit [PRIORITY_W-1:0]   refill_prio_of_obs; // weight its credit was last refilled from
  bit                    obs_req;            // the requestor the DUT granted was requesting
  `uvm_object_utils(wrr_pred_item)
  function new(string name = "wrr_pred_item"); super.new(name); endfunction
endclass
