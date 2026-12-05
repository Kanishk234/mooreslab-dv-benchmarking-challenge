// wrr_wb_sva.sv - white-box assertions bound into weighted_round_robin
// Uses the debug-visible state listed in MAS §8.1/§14.1 (credit_r, prio_reg, pointer_r).
// Bound with `bind weighted_round_robin` at the end of the file; the RTL is unmodified.
`timescale 1ns/1ps
module wrr_wb_sva #(parameter int N = 32, parameter int PRIORITY_W = 4, parameter int CREDIT_W = 8,
                    parameter int ID_BITS = $clog2(N)) (
  input logic                  clk,
  input logic                  rst,
  input logic [N-1:0]          req,
  input logic                  ack,
  input logic [PRIORITY_W-1:0] prio,
  input logic [ID_BITS-1:0]    prio_id,
  input logic                  prio_upt,
  input logic [N-1:0]          gnt_w,
  input logic [ID_BITS-1:0]    gnt_id,
  input logic [ID_BITS-1:0]    pointer_r,
  // Same descending ranges as the RTL declarations, so element i maps to element i.
  input logic [PRIORITY_W-1:0] prio_reg [N-1:0],
  input logic [CREDIT_W-1:0]   credit_r [N-1:0]
);
  // WB_PTR_RANGE (MAS §16.1 pointer_r < N)
  WB_PTR_RANGE: assert property (@(posedge clk) disable iff (rst) pointer_r < N)
    else $error("WB_PTR_RANGE: pointer_r=%0d", pointer_r);

  // WB_PTR_ADVANCE (REQ-RR-01, MAS §6.3): an acked grant to i moves the pointer to i+1.
  WB_PTR_ADVANCE: assert property (@(posedge clk) disable iff (rst)
                                   gnt_w != 0 && ack |=> pointer_r == ($past(gnt_id) + 1) % N)
    else $error("WB_PTR_ADVANCE: pointer_r=%0d after grant to %0d", pointer_r, $past(gnt_id));

  // WB_PTR_HOLD (REQ-CRD-02 / AMB-02): no acked grant -> pointer unchanged.
  WB_PTR_HOLD: assert property (@(posedge clk) disable iff (rst)
                                !(gnt_w != 0 && ack) |=> pointer_r == $past(pointer_r))
    else $error("WB_PTR_HOLD: pointer moved %0d -> %0d without an acked grant", $past(pointer_r), pointer_r);

  // WB_RST_VALUES (REQ-RST-01, MAS §10.3): prio 0, credit 1, pointer 0 after reset.
  WB_RST_PTR: assert property (@(posedge clk) rst |=> pointer_r == '0)
    else $error("WB_RST_PTR: pointer_r=%0d after reset", pointer_r);

  for (genvar i = 0; i < N; i++) begin : g_req
    // WB_RST_VALUES per requestor
    WB_RST_VALUES: assert property (@(posedge clk) rst |=> prio_reg[i] == '0 && credit_r[i] == 1)
      else $error("WB_RST_VALUES[%0d]: prio=%0d credit=%0d after reset", i, prio_reg[i], credit_r[i]);

    // WB_ELIGIBLE (REQ-GNT-03, MAS §6.3): the winner has credit > 0.
    WB_ELIGIBLE: assert property (@(posedge clk) disable iff (rst) gnt_w[i] |-> credit_r[i] != 0)
      else $error("WB_ELIGIBLE[%0d]: granted with zero credit", i);

    // WB_CREDIT_DEC (REQ-CRD-01, MAS §6.2): acked grant consumes exactly one credit.
    WB_CREDIT_DEC: assert property (@(posedge clk) disable iff (rst)
                                    gnt_w[i] && ack |=> credit_r[i] == $past(credit_r[i]) - 1)
      else $error("WB_CREDIT_DEC[%0d]: %0d -> %0d", i, $past(credit_r[i]), credit_r[i]);

    // WB_CREDIT_KEEP (REQ-CRD-02): a requestor that is not the acked winner keeps its
    // credit unless this is a refill cycle.
    WB_CREDIT_KEEP: assert property (@(posedge clk) disable iff (rst)
                                     gnt_w != 0 && !(gnt_w[i] && ack) |=> credit_r[i] == $past(credit_r[i]))
      else $error("WB_CREDIT_KEEP[%0d]: %0d -> %0d", i, $past(credit_r[i]), credit_r[i]);

    // WB_REFILL (REQ-CRD-03, MAS §6.2/§7.1): a no-grant cycle sets credit = prio + 1, using
    // a priority update that arrives in the same cycle (MAS §5: no hazard).
    WB_REFILL: assert property (@(posedge clk) disable iff (rst)
                                gnt_w == 0 |=> credit_r[i] == (($past(prio_upt) && $past(prio_id) == i)
                                                               ? $past(prio) : $past(prio_reg[i])) + 1)
      else $error("WB_REFILL[%0d]: credit=%0d", i, credit_r[i]);

    // WB_PRIO_WRITE (REQ-PRI-01, MAS §6.1): an update lands in prio_reg[prio_id] only.
    WB_PRIO_WRITE: assert property (@(posedge clk) disable iff (rst)
                                    1'b1 |=> prio_reg[i] == (($past(prio_upt) && $past(prio_id) == i) ? $past(prio)
                                                                                                      : $past(prio_reg[i])))
      else $error("WB_PRIO_WRITE[%0d]: prio_reg=%0d", i, prio_reg[i]);

    // WB_CREDIT_MAX (MAS §15: CREDIT_W wide enough): credit never exceeds 2^PRIORITY_W.
    WB_CREDIT_MAX: assert property (@(posedge clk) disable iff (rst) credit_r[i] <= (1 << PRIORITY_W))
      else $error("WB_CREDIT_MAX[%0d]: credit=%0d", i, credit_r[i]);
  end

  WC_REFILL_UPT: cover property (@(posedge clk) disable iff (rst) gnt_w == 0 && prio_upt);
  WC_PTR_WRAP:   cover property (@(posedge clk) disable iff (rst) gnt_w != 0 && ack && gnt_id == N-1);
  WC_LAST_CRED:  cover property (@(posedge clk) disable iff (rst) gnt_w != 0 && ack && credit_r[gnt_id] == 1);
endmodule

bind weighted_round_robin wrr_wb_sva #(.N(N), .PRIORITY_W(PRIORITY_W), .CREDIT_W(CREDIT_W), .ID_BITS(ID_BITS)) u_wb_sva (
  .clk(clk), .rst(rst), .req(req), .ack(ack), .prio(prio), .prio_id(prio_id), .prio_upt(prio_upt),
  .gnt_w(gnt_w), .gnt_id(gnt_id), .pointer_r(pointer_r), .prio_reg(prio_reg), .credit_r(credit_r)
);
