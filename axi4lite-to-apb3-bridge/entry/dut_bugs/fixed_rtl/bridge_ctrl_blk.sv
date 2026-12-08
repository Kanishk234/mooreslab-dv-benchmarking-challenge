// bridge_ctrl_blk.sv
// Optional control/status register block for axi2apb_bridge, per MAS section 9.
// Implements ID / CTRL / TIMEOUT / STATUS / ERR_ADDR / ERR_INFO at offsets
// 0x000, 0x004, 0x008, 0x00C, 0x010, 0x014. All other offsets within the
// 4 KB control window read as 0 and ignore writes.

module bridge_ctrl_blk #(
  parameter int DATA_WIDTH = 32
) (
  input  logic                          clk,
  input  logic                          rstn,

  // CSR access port (driven by the bridge FSM)
  input  logic [11:0]                   csr_addr,
  input  logic                          csr_wr_en,
  input  logic                          csr_rd_en,
  input  logic [DATA_WIDTH-1:0]         csr_wdata,
  input  logic [(DATA_WIDTH/8)-1:0]     csr_wstrb,
  output logic [DATA_WIDTH-1:0]         csr_rdata,

  // Status inputs from the bridge core
  input  logic                          bridge_busy,
  input  logic                          err_set,
  input  logic                          err_is_write,
  input  logic                          err_apb_pslverr,
  input  logic                          err_decode,
  input  logic                          err_timeout,
  input  logic [31:0]                   err_addr_in,

  // Control outputs to the bridge core
  output logic                          ctrl_enable,
  output logic                          ctrl_to_en,
  output logic [15:0]                   ctrl_to_cycles
);

  localparam logic [31:0] ID_VALUE = 32'hA2B3_0001;

  // CTRL register
  logic        ctrl_enable_r;
  logic        ctrl_to_en_r;
  // TIMEOUT register
  logic [15:0] timeout_cycles_r;
  // STATUS error fields
  logic        last_err_valid_r;
  logic [1:0]  last_err_code_r;
  // ERR_ADDR / ERR_INFO
  logic [31:0] err_addr_r;
  logic        err_is_write_r;
  logic        err_apb_pslverr_r;
  logic        err_decode_r;
  logic        err_timeout_r;

  assign ctrl_enable    = ctrl_enable_r;
  assign ctrl_to_en     = ctrl_to_en_r;
  assign ctrl_to_cycles = timeout_cycles_r;

  // Encode last-error code per MAS 9.5
  function automatic logic [1:0] encode_err_code(
    input logic pslverr,
    input logic decode,
    input logic timeout
  );
    if (timeout)      encode_err_code = 2'b11;
    else if (decode)  encode_err_code = 2'b10;
    else if (pslverr) encode_err_code = 2'b01;
    else              encode_err_code = 2'b00;
  endfunction

  // Read mux. [DV-INTERIM AMB-11] The register map is specified as 32-bit registers at
  // 4-byte offsets (MAS §9.2). With DATA_WIDTH = 64 each aligned 64-bit word carries the
  // register at its offset in lanes 0-3 and the register at offset + 4 in lanes 4-7
  // (little-endian byte addressing, sub-word selection by WSTRB, MAS §5). For DATA_WIDTH = 32
  // NW = 1 and the decode is exactly the original one.
  localparam int NW = DATA_WIDTH / 32;

  function automatic logic [31:0] reg_rd(input logic [11:0] a);
    case (a)
      12'h000: reg_rd = ID_VALUE;
      12'h004: reg_rd = {30'd0, ctrl_to_en_r, ctrl_enable_r};
      12'h008: reg_rd = {16'd0, timeout_cycles_r};
      12'h00C: reg_rd = {28'd0, last_err_code_r, last_err_valid_r, bridge_busy};
      12'h010: reg_rd = err_addr_r;
      12'h014: reg_rd = {28'd0, err_timeout_r, err_decode_r, err_apb_pslverr_r, err_is_write_r};
      default: reg_rd = 32'd0;
    endcase
  endfunction

  always_comb begin
    csr_rdata = '0;
    if (csr_rd_en)
      for (int k = 0; k < NW; k++) csr_rdata[k*32 +: 32] = reg_rd(csr_addr + 12'(4 * k));
  end

  // Strobe-aware next values of the RW registers, per 32-bit sub-word of the write.
  logic [31:0] ctrl_next, timeout_next;
  logic        ctrl_hit,  timeout_hit;
  always_comb begin
    ctrl_next    = {30'd0, ctrl_to_en_r, ctrl_enable_r};
    timeout_next = {16'd0, timeout_cycles_r};
    ctrl_hit     = 1'b0;
    timeout_hit  = 1'b0;
    if (csr_wr_en)
      for (int k = 0; k < NW; k++) begin
        if (csr_addr + 12'(4 * k) == 12'h004) begin
          ctrl_hit = 1'b1;
          for (int b = 0; b < 4; b++) if (csr_wstrb[4*k + b]) ctrl_next[b*8 +: 8] = csr_wdata[32*k + 8*b +: 8];
        end
        if (csr_addr + 12'(4 * k) == 12'h008) begin
          timeout_hit = 1'b1;
          for (int b = 0; b < 4; b++) if (csr_wstrb[4*k + b]) timeout_next[b*8 +: 8] = csr_wdata[32*k + 8*b +: 8];
        end
      end
  end

  always_ff @(posedge clk or negedge rstn) begin   // [FIX BUG-002] async assert (MAS §4.1)
    if (!rstn) begin
      ctrl_enable_r     <= 1'b1;
      ctrl_to_en_r      <= 1'b0;
      timeout_cycles_r  <= 16'h1000;
      last_err_valid_r  <= 1'b0;
      last_err_code_r   <= 2'd0;
      err_addr_r        <= 32'd0;
      err_is_write_r    <= 1'b0;
      err_apb_pslverr_r <= 1'b0;
      err_decode_r      <= 1'b0;
      err_timeout_r     <= 1'b0;
    end else begin
      if (ctrl_hit) begin
        ctrl_enable_r <= ctrl_next[0];
        ctrl_to_en_r  <= ctrl_next[1];
      end
      if (timeout_hit) timeout_cycles_r <= timeout_next[15:0];

      if (err_set) begin
        last_err_valid_r  <= 1'b1;
        last_err_code_r   <= encode_err_code(err_apb_pslverr, err_decode, err_timeout);
        err_addr_r        <= err_addr_in;
        err_is_write_r    <= err_is_write;
        err_apb_pslverr_r <= err_apb_pslverr;
        err_decode_r      <= err_decode;
        err_timeout_r     <= err_timeout;
      end
    end
  end

endmodule
