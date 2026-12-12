// serial_spec_ref.sv - the single SVA golden model of the MAS §6 receive FSM
//
// Every assertion that needs "what the spec FSM is doing now" reads it from this module, and
// no other SVA file restates the frame timing or the accept rule:
//   - serial_if_sva (Tier 1, black box) instantiates it for the forward rules
//     A_VALID_FRAME_DONE and A_DONE_ONLY_VALID (what may produce done, and when);
//   - serial_rst_sva and serial_out_sva (Tier 1, black box) instantiate it for their reset
//     and output-port rules;
//   - serial_dp_datapath_sva (Tier 2, white box) instantiates it for WB_FRAME_TIMING, which
//     checks that the DUT's own FSM is in PARITY / STOP exactly when this model is, both ways.
// It is written from the spec only, shares no code with tb/serial_predictor.sv (the UVM
// golden model), and uses only clk / reset / in, so it is independent of the RTL encoding.
//
// Model (MAS §2.1, §4.4, §5.4, §6, §9.2; AMB-01, AMB-04): one bit per clock.
//   IDLE   --in==0 (start-bit sample)-->  DATA x8 (D0..D7, LSB first)  --> PARITY --> STOP
//   STOP   --in==1 and odd parity over D0..D7,P--> IDLE, exp_done high in the next cycle
//   STOP   --otherwise--> WAIT_STOP (with +AMB04_IDLE: a parity error with stop==1 -> IDLE)
//   WAIT   --in==1--> IDLE
// Synchronous reset returns the model to IDLE and clears exp_done.
`include "serial_study.svh"
`timescale 1ns/1ps
module serial_spec_ref (
  input  logic       clk,
  input  logic       reset,
  input  logic       in,
  output logic [2:0] st,         // R_IDLE .. R_WAIT below
  output logic       exp_done,   // high in exactly the cycle the spec requires done
  output logic [7:0] exp_byte,   // the byte that done must carry in that cycle
  output bit         seen_rst    // a reset has been sampled (the model is defined from then on)
);
  localparam logic [2:0] R_IDLE = 3'd0, R_DATA = 3'd1, R_PARITY = 3'd2, R_STOP = 3'd3, R_WAIT = 3'd4;
  bit         amb04_idle = `SER_STUDY_ARG("AMB04_IDLE");   // AMB-04 alternative reading (see predictor)
  logic [2:0] n   = '0;
  logic [7:0] sh  = '0;
  logic       par = 1'b0;
  initial begin st = R_IDLE; exp_done = 1'b0; exp_byte = '0; seen_rst = 1'b0; end
  always @(posedge clk) begin
    if (reset) begin
      st <= R_IDLE; exp_done <= 1'b0; seen_rst <= 1'b1;
    end else begin
      exp_done <= 1'b0;
      case (st)
        R_IDLE:   if (!in) begin st <= R_DATA; n <= '0; par <= 1'b0; end
        R_DATA:   begin
                    sh[n] <= in; par <= par ^ in; n <= n + 3'd1;
                    if (n == 3'd7) st <= R_PARITY;
                  end
        R_PARITY: begin par <= par ^ in; st <= R_STOP; end
        R_STOP:   if (in && par) begin exp_done <= 1'b1; exp_byte <= sh; st <= R_IDLE; end
                  else st <= (amb04_idle && in) ? R_IDLE : R_WAIT;
        R_WAIT:   if (in) st <= R_IDLE;
        default:  st <= R_IDLE;
      endcase
    end
  end
endmodule
