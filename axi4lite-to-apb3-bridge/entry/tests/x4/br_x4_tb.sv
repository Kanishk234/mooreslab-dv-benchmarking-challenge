// br_x4_tb.sv - TS-11: 4-state X/Z propagation bench (Icarus Verilog, -g2012).
//
// Verilator is 2-state, so the X/Z assertions of sva/br_sva.sv (A_KNOWN, A_KNOWN_PAYLOAD,
// M_APB_KNOWN) can never fire in the UVM regression. This bench runs the same rules on a
// 4-state simulator, with plain procedural checks (Icarus does not run concurrent SVA):
//
//   stimulus  every input the protocol leaves undefined is driven X: AWADDR / WDATA / WSTRB
//             while AWVALID / WVALID is low, ARADDR while ARVALID is low (AXI A3.2.1: payload is
//             only meaningful with VALID); PRDATA / PSLVERR in every cycle except the completing
//             ACCESS cycle and PREADY outside ACCESS (APB §3.1, §3.3: sampled only in ACCESS).
//   checks    sampled on every falling clock edge, in reset and out of it:
//             X4-CTRL     AWREADY, WREADY, ARREADY, BVALID, RVALID, PSEL, PENABLE are 0/1
//                         (A_KNOWN; in reset also their reset value 0, A_RST_OUTPUTS)
//             X4-PAYLOAD  PADDR / PWRITE known while PSEL; PWDATA known while PSEL && PWRITE;
//                         BRESP known while BVALID; RRESP known while RVALID, and RDATA known
//                         while RVALID with RRESP = OKAY (A_KNOWN_PAYLOAD)
//             X4-DATA     the read-back value equals what was written (so a known but wrong
//                         value, e.g. an X resolved by the RMW merge, is also caught)
//   traffic   register read / write, full APB write, APB read, partial write (RMW), PSLVERR,
//             DECERR (ENABLE = 0), timeout (TO_EN = 1, never-ready slave), and a reset
//             asserted in the middle of an APB wait, then recovery.
//
// Negative controls (scripts/run_x4.sh requires each to FAIL for the stated reason, not a hang):
//   +define+X4_X_READY      the DUT's AWREADY output forced to X for two cycles after reset
//                           (a checker sanity control)               -> X4-CTRL must fire
//   +define+X4_X_PRDATA     PRDATA driven X in the completing ACCESS cycle of an APB read: the
//                           bridge forwards it to RDATA with OKAY    -> X4-PAYLOAD must fire
// An X reset or an X FSM state is not a usable control: Verilog takes the else branch of
// if (X), and the RTL assigns every output a default before its state case, so both yield
// known outputs (the bridge just stops). The control path is X-robust by construction; the
// data path (X4_X_PRDATA) is where an X can reach the AXI side, and it is caught.
`timescale 1ns/1ps
module br_x4_tb;
  localparam int DW = 32, SW = DW / 8;
  logic clk = 0;
  logic aresetn = 0;
  always #5 clk = ~clk;

  axi4lite_if #(.ADDR_WIDTH(32), .DATA_WIDTH(DW)) axi (.ACLK(clk), .ARESETn(aresetn));
  apb3_if     #(.ADDR_WIDTH(32), .DATA_WIDTH(DW)) apb (.PCLK(clk), .PRESETn(aresetn));
  // Icarus binds an interface port only to a bare instance name (the modport comes from the port)
  axi2apb_bridge #(.ADDR_WIDTH(32), .DATA_WIDTH(DW)) dut (.axi4_lite(axi), .apb3(apb));

  int unsigned n_chk, n_err, n_x_in;
  // X/Z test: the reduction XOR of a vector is X if any bit is X or Z (used instead of
  // $isunknown, which Icarus 14 mis-evaluates on concatenations of interface signals).
  function automatic bit unk(input logic [127:0] v); return (^v) === 1'bx; endfunction
  task automatic fail(string id, string msg);
    n_err++;
    if (n_err <= 20) $display("X4-FAIL [%s] t=%0t %s", id, $time, msg);
  endtask

  // ---------------- checks (falling edge: after the DUT's outputs settled) ----------------
  always @(negedge clk) begin
    n_chk++;
    if (unk({axi.AWREADY, axi.WREADY, axi.ARREADY, axi.BVALID, axi.RVALID, apb.PSEL, apb.PENABLE}))
      fail("X4-CTRL", $sformatf("control output unknown: awready=%b wready=%b arready=%b bvalid=%b rvalid=%b psel=%b penable=%b",
           axi.AWREADY, axi.WREADY, axi.ARREADY, axi.BVALID, axi.RVALID, apb.PSEL, apb.PENABLE));
    else if (!aresetn && (axi.AWREADY || axi.WREADY || axi.ARREADY || axi.BVALID || axi.RVALID || apb.PSEL || apb.PENABLE))
      fail("X4-CTRL", "a READY / VALID / PSEL / PENABLE is 1 during reset");
    if (apb.PSEL === 1'b1 && unk({apb.PADDR, apb.PWRITE}))
      fail("X4-PAYLOAD", $sformatf("PSEL=1 with PADDR=%h PWRITE=%b", apb.PADDR, apb.PWRITE));
    if (apb.PSEL === 1'b1 && apb.PWRITE === 1'b1 && unk(apb.PWDATA))
      fail("X4-PAYLOAD", $sformatf("APB write with PWDATA=%h", apb.PWDATA));
    if (axi.BVALID === 1'b1 && unk(axi.BRESP)) fail("X4-PAYLOAD", $sformatf("BVALID with BRESP=%b", axi.BRESP));
    if (axi.RVALID === 1'b1 && unk(axi.RRESP)) fail("X4-PAYLOAD", $sformatf("RVALID with RRESP=%b", axi.RRESP));
    if (axi.RVALID === 1'b1 && axi.RRESP === 2'b00 && unk(axi.RDATA))
      fail("X4-PAYLOAD", $sformatf("OKAY RVALID with RDATA=%h", axi.RDATA));
  end

  // ---------------- APB slave: X on everything the protocol leaves undefined ----------------
  logic [DW-1:0] mem [0:1023]; bit mem_ok [0:1023];   // word memory, indexed by PADDR[11:2]
  int   left; bit err, act, wr; logic [31:0] a;
  always @(posedge clk) begin
    if (!aresetn) act = 0;
    else if (apb.PSEL && !apb.PENABLE) begin               // SETUP closes: plan the ACCESS phase
      a = apb.PADDR; wr = apb.PWRITE; act = 1;
      err  = (a[31:24] == 8'hE0);
      left = (a[31:24] == 8'hF0) ? -1 : a[9:8];             // 0xF0: never ready; else 0-3 waits
    end else if (act && apb.PSEL && apb.PENABLE) begin
      if (apb.PREADY === 1'b1) begin if (wr && !err) begin mem[a[11:2]] = apb.PWDATA; mem_ok[a[11:2]] = 1; end act = 0; end
      else if (left > 0) left--;
    end else act = 0;                                       // PSEL dropped: timeout abort
    #1;
    if (act && left == 0) begin
      apb.PREADY = 1; apb.PSLVERR = err;
      apb.PRDATA = wr ? 'x : (mem_ok[a[11:2]] ? mem[a[11:2]] : {a[15:0], ~a[15:0]});
`ifdef X4_X_PRDATA
      if (!wr) apb.PRDATA = 'x;                           // negative control: X read data
`endif
    end else begin
      apb.PREADY  = act ? 1'b0 : 1'bx;                      // X outside ACCESS
      apb.PRDATA  = 'x; apb.PSLVERR = 1'bx; n_x_in++;
    end
  end

  // ---------------- AXI master: X payload whenever VALID is low ----------------
  task automatic idle_inputs();
    axi.AWVALID = 0; axi.WVALID = 0; axi.ARVALID = 0;
    axi.AWADDR = 'x; axi.WDATA = 'x; axi.WSTRB = 'x; axi.ARADDR = 'x;
  endtask
  task automatic write(input logic [31:0] ad, input logic [DW-1:0] d, input logic [SW-1:0] s, output logic [1:0] resp);
    bit aw_done = 0, w_done = 0;
    @(posedge clk); #1;
    axi.AWADDR = ad; axi.AWVALID = 1; axi.WDATA = d; axi.WSTRB = s; axi.WVALID = 1; axi.BREADY = 1;
    while (!(aw_done && w_done)) begin
      @(posedge clk);
      if (axi.AWVALID && axi.AWREADY) aw_done = 1;
      if (axi.WVALID && axi.WREADY)   w_done = 1;
      #1;
      if (aw_done) begin axi.AWVALID = 0; axi.AWADDR = 'x; end
      if (w_done)  begin axi.WVALID = 0; axi.WDATA = 'x; axi.WSTRB = 'x; end
    end
    do @(posedge clk); while (axi.BVALID !== 1'b1);
    resp = axi.BRESP;
  endtask
  task automatic read(input logic [31:0] ad, output logic [DW-1:0] d, output logic [1:0] resp);
    @(posedge clk); #1;
    axi.ARADDR = ad; axi.ARVALID = 1; axi.RREADY = 1;
    do @(posedge clk); while (!(axi.ARVALID && axi.ARREADY));
    #1 axi.ARVALID = 0; axi.ARADDR = 'x;
    do @(posedge clk); while (axi.RVALID !== 1'b1);
    d = axi.RDATA; resp = axi.RRESP;
  endtask
  task automatic expect_eq(string what, logic [DW-1:0] got, logic [DW-1:0] exp);
    if (got !== exp) fail("X4-DATA", $sformatf("%s: got %h, expected %h", what, got, exp));
  endtask
  task automatic expect_resp(string what, logic [1:0] got, logic [1:0] exp);
    if (got !== exp) fail("X4-DATA", $sformatf("%s: response %b, expected %b", what, got, exp));
  endtask

  logic [DW-1:0] d; logic [1:0] r;
  initial begin
    idle_inputs(); axi.BREADY = 0; axi.RREADY = 0;
    repeat (3) @(posedge clk);
    #2 aresetn = 1;
    repeat (4) @(posedge clk);
`ifdef X4_X_READY
    force axi.AWREADY = 1'bx; repeat (2) @(posedge clk); release axi.AWREADY;
`endif
    read (32'h0000_0000, d, r);           expect_resp("ID read", r, 2'b00); expect_eq("ID", d, 32'hA2B3_0001);
    write(32'h0000_0008, 32'h0000_0010, 4'hF, r); expect_resp("TIMEOUT write", r, 2'b00);
    write(32'h4000_0100, 32'hCAFE_F00D, 4'hF, r); expect_resp("APB full write", r, 2'b00);
    read (32'h4000_0100, d, r);           expect_resp("APB read", r, 2'b00); expect_eq("APB read-back", d, 32'hCAFE_F00D);
    write(32'h4000_0100, 32'h1122_3344, 4'b0101, r); expect_resp("RMW", r, 2'b00);
    read (32'h4000_0100, d, r);           expect_eq("RMW merge", d, 32'hCA22_F044);
    write(32'h4000_0201, 32'h5555_AAAA, 4'hF, r);    // unaligned, 1 wait state (a[9:8] = 2'b10)
    read (32'h4000_0203, d, r);           expect_eq("unaligned read-back", d, 32'h5555_AAAA);
    read (32'hE000_0000, d, r);           expect_resp("PSLVERR read", r, 2'b10);
    write(32'hE000_0004, 32'h0, 4'b0011, r); expect_resp("PSLVERR RMW", r, 2'b10);
    read (32'h0000_000C, d, r);           expect_eq("STATUS after PSLVERR", d[3:1], 3'b011);
    write(32'h0000_0004, 32'h0, 4'hF, r);           // ENABLE = 0
    read (32'h4000_0100, d, r);           expect_resp("DECERR read", r, 2'b11);
    write(32'h4000_0100, 32'h0, 4'hF, r); expect_resp("DECERR write", r, 2'b11);
    write(32'h0000_0004, 32'h3, 4'hF, r);           // ENABLE = 1, TO_EN = 1 (TO_CYCLES = 16)
    read (32'hF000_0000, d, r);           expect_resp("timeout read", r, 2'b10);
    write(32'hF000_0010, 32'h0, 4'b0001, r); expect_resp("timeout RMW", r, 2'b10);
    // reset in the middle of a never-ready wait, then recovery
    fork
      begin read(32'hF000_0020, d, r); end
      begin repeat (8) @(posedge clk); #3 aresetn = 0; end
    join_any
    disable fork;
    idle_inputs(); axi.BREADY = 0; axi.RREADY = 0;
    repeat (2) @(posedge clk); #2 aresetn = 1;
    repeat (4) @(posedge clk);
    read (32'h0000_0004, d, r);           expect_eq("CTRL after reset", d, 32'h0000_0001);
    read (32'h4000_0100, d, r);           expect_eq("APB read after reset", d, 32'hCA22_F044);
    repeat (4) @(posedge clk);
    if (n_err == 0)
      $display("X4-PASS: %0d edges checked, %0d responder cycles with X inputs, 0 failures", n_chk, n_x_in);
    else
      $display("X4-FAIL: %0d failures in %0d edges checked", n_err, n_chk);
    $finish;
  end
  initial begin #200000; $display("X4-FAIL: timeout (hang) after %0d failures", n_err); $finish; end
endmodule
