// dma_apb_phase_cov.sv - COV-APB-PHASE: cycle-sampled APB3 phase-transition coverage on the
// register port (APB3 §3.1, MAS §5.2). Instantiated by tb_top; sampled at every clock edge
// while PRESETn is high, with the phase of the previous edge and of this edge.
//   IDLE   : PSEL = 0                SETUP  : PSEL = 1, PENABLE = 0
//   ACCESS : PSEL = 1, PENABLE = 1   (PENABLE without PSEL is the illegal fourth state)
// Legal transitions are goal bins: IDLE->IDLE, IDLE->SETUP, SETUP->ACCESS, ACCESS->ACCESS
// (a wait state: the DUT answers with zero wait states, so this cell is an ignore bin, see
// below), ACCESS->IDLE and ACCESS->SETUP (back-to-back). The protocol violations are
// illegal_bins: IDLE->ACCESS (PENABLE without a SETUP phase), SETUP->IDLE and SETUP->SETUP
// (a SETUP not followed by ACCESS), and the PENABLE-without-PSEL state. The same rules are
// assertions in sva/dma_sva.sv (A_APB_PENABLE_PSEL, A_APB_SETUP_ACCESS); a hit on one of them
// is reported by the simulator as an illegal bin hit and fails the run.
module dma_apb_phase_cov (input logic clk, presetn, psel, penable, pready);
  typedef enum bit [1:0] { PH_IDLE = 2'd0, PH_SETUP = 2'd1, PH_ACCESS = 2'd2, PH_BAD = 2'd3 } ph_e;
  function automatic bit [1:0] phase_of(logic s, logic e);
    return !s ? (e ? PH_BAD : PH_IDLE) : (e ? PH_ACCESS : PH_SETUP);
  endfunction

  covergroup dma_apb_phase_cg with function sample(bit [1:0] prev, bit [1:0] cur, bit prev_ready);
    option.per_instance = 1;
    cp_trans : coverpoint {prev, cur} {
      bins idle_idle       = {{PH_IDLE,   PH_IDLE}};
      bins idle_setup      = {{PH_IDLE,   PH_SETUP}};
      bins setup_access    = {{PH_SETUP,  PH_ACCESS}};
      bins access_idle     = {{PH_ACCESS, PH_IDLE}};
      bins access_setup    = {{PH_ACCESS, PH_SETUP}};      // back-to-back transfers
      // ACCESS -> ACCESS is a wait state (or a new ACCESS after PREADY, which is illegal).
      // PREADY is tied high in this DUT (RTL-derived; MAS §5.2 allows a bounded wait), so a
      // wait state cannot occur: a legal but unreachable cell, ignore_bins.
      ignore_bins access_access = {{PH_ACCESS, PH_ACCESS}};
      illegal_bins idle_access  = {{PH_IDLE,   PH_ACCESS}};  // PENABLE without a SETUP phase
      illegal_bins setup_idle   = {{PH_SETUP,  PH_IDLE}};    // SETUP not followed by ACCESS
      illegal_bins setup_setup  = {{PH_SETUP,  PH_SETUP}};   // SETUP held for two cycles
      illegal_bins bad_state    = {[4'b0011:4'b0011], [4'b0111:4'b0111], [4'b1011:4'b1111]};   // PENABLE without PSEL
    }
    // A second ACCESS after a completed one (PREADY high) is a repeated transfer: illegal.
    cp_access_end : coverpoint {prev == PH_ACCESS && cur == PH_ACCESS, prev_ready} {
      bins no = {2'b00, 2'b01};
      ignore_bins wait_state = {2'b10};
      illegal_bins repeated_access = {2'b11};
    }
  endgroup

  dma_apb_phase_cg cg = new();
  bit [1:0] prev_ph;
  logic     prev_rdy;
  bit       armed;
  always @(posedge clk) begin
    if (!presetn) begin armed <= 0; prev_ph <= PH_IDLE; end
    else begin
      if (armed) cg.sample(prev_ph, phase_of(psel, penable), prev_rdy === 1'b1);
      prev_ph <= phase_of(psel, penable); prev_rdy <= pready; armed <= 1;
    end
  end
endmodule
