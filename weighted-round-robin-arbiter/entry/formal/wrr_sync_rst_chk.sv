// WB_SYNC_RST_F checker (REQ-RST-02, MAS §5 / §10.2 / §18.1), bound into the DUT by
// formal/wrr_sync_rst_f.sv. With sby "multiclock on" every input, clk and rst included, may
// change at each global-clock step, so a step without a rising clk edge is any moment between
// edges. Read with yosys's own frontend (read -formal), which supports $global_clock.
module wrr_sync_rst_chk (
  input wire        clk,
  input wire        rst,
  input wire [21:0] state_vec,     // {pointer_r, credit_r[0], prio_reg[0], ..., credit_r[3], prio_reg[3]}
  input wire        ptr_nonzero
);
  reg past_valid = 1'b0;
  always @($global_clock) begin
    past_valid <= 1'b1;
    // WB_SYNC_RST_F: in a step that is not a rising edge of clk, the state is unchanged.
    if (past_valid && !$rose(clk))
      WB_SYNC_RST_F: assert (state_vec == $past(state_vec));
    // Non-vacuity: rst changes between clk edges while the pointer was away from its reset
    // value in the step before (what an asynchronous reset would act on; the previous step is
    // used so the cover is reachable on the shipped RTL too, whose reset clears it at once).
    if (past_valid && !$rose(clk) && $changed(rst) && $past(ptr_nonzero))
      C_RST_MIDCYCLE_F: cover (1);
  end
endmodule
