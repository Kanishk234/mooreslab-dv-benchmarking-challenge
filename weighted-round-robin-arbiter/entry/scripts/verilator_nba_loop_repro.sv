// Minimal repro: intra-assignment-delayed NBA to an array element indexed by a loop variable.
`timescale 1ns/1ps
module nba_loop;
  logic clk = 0; always #5 clk = ~clk;
  logic [7:0] a [4]; logic [7:0] b [4]; logic [7:0] c [4];
  initial foreach (a[i]) begin a[i] = 0; c[i] = 0; end
  always @(posedge clk) begin
    for (int i = 0; i < 4; i++) begin
      a[i] <= #2 a[i] + 8'd1;   // delayed NBA, loop index (as in weighted_round_robin.sv)
      c[i] <=    c[i] + 8'd1;   // plain NBA reference
    end
  end
  initial begin
    repeat (3) @(posedge clk); #5;
    $display("delayed: %0d %0d %0d %0d | plain: %0d %0d %0d %0d", a[0], a[1], a[2], a[3], c[0], c[1], c[2], c[3]);
    $finish;
  end
endmodule
