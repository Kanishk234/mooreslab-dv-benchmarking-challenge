// WB_SYNC_RST_F, formal form (REQ-RST-02, MAS §5 / §10.2 / §18.1): the arbiter state
// (pointer_r, every credit_r[i] and prio_reg[i]) changes only at a rising edge of clk,
// whatever rst and the other inputs do between edges. Run by formal/wrr_sync_rst_f.sby
// (SymbiYosys, multiclock on: every input, clk included, is free on the global clock).
//
// Expected results (scripts/formal.sh): PASS on dut_bugs/fixed_rtl, FAIL with a
// counterexample on the shipped RTL (BUG-001: `always_ff @(posedge clk or posedge rst)`).
// This is the clocked, $global_clock form of the simulation check WB_SYNC_RST in
// sva/wrr_wb_sva.sv, which samples the state 1 ps after a mid-cycle rst change; here no
// delay window is involved. Yosys ignores the RTL's `<= #2` intra-assignment delays, so the
// state is the value the flop holds after each edge.
module wrr_sync_rst_f #(
  parameter int N          = 4,
  parameter int PRIORITY_W = 2,
  parameter int CREDIT_W   = 3,
  parameter int ID_BITS    = $clog2(N)
) (
  input  logic                  clk,
  input  logic                  rst,
  input  logic [N-1:0]          req,
  input  logic                  ack,
  input  logic [PRIORITY_W-1:0] prio,
  input  logic [ID_BITS-1:0]    prio_id,
  input  logic                  prio_upt
);
  logic [N-1:0]       gnt_w;
  logic [ID_BITS-1:0] gnt_id;

  weighted_round_robin #(.N(N), .PRIORITY_W(PRIORITY_W), .ID_BITS(ID_BITS), .CREDIT_W(CREDIT_W)) dut (
    .clk(clk), .rst(rst), .req(req), .ack(ack), .gnt_w(gnt_w), .gnt_id(gnt_id),
    .prio(prio), .prio_id(prio_id), .prio_upt(prio_upt));

endmodule

// The checker wrr_sync_rst_chk is in formal/wrr_sync_rst_chk.sv (read by yosys's own
// frontend, which provides $global_clock / $past / $rose); it is bound into the DUT here so it
// sees the state registers directly (no hierarchical references). The formal configuration is
// N = 4, PRIORITY_W = 2, CREDIT_W = 3, so the state vector is 2 + 4 * (3 + 2) = 22 bits.
bind weighted_round_robin wrr_sync_rst_chk u_sync_rst_chk (
  .clk(clk), .rst(rst), .ptr_nonzero(pointer_r != 0),
  .state_vec({pointer_r, credit_r[0], prio_reg[0], credit_r[1], prio_reg[1],
              credit_r[2], prio_reg[2], credit_r[3], prio_reg[3]}));
