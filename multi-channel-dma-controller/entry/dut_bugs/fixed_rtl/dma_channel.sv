module dma_channel(
  input  logic        clk,
  input  logic        rstn,
  // Config
  input  logic        enable,
  input  logic        irq_en,
  input  logic        mode_block,
  input  logic        sync_en,
  input  logic [31:0] len_bytes_cfg,
  input  logic [31:0] src_addr_cfg,
  input  logic [31:0] dst_addr_cfg,
  input  logic        sw_start_pulse,
  input  logic        ext_sync,
  // Arbitration
  output logic        req,
  input  logic        grant,
  output logic        start_xfer,
  input  logic        xfer_done,
  input  logic        xfer_error,
  input  logic [7:0]  xfer_error_code,
  input  logic        xfer_accept,
  // Status/IRQ
  output logic        busy,
  output logic        done,
  output logic        error,
  output logic [7:0]  last_err_code,
  output logic        irq,
  output logic        sync_latched,
  // Effective xfer params
  output logic [31:0] eff_len_bytes,
  output logic [31:0] eff_src_addr,
  output logic [31:0] eff_dst_addr
);

  localparam MAX_BLOCK_BYTES = 32'd1048576; // 1 MB cap

  localparam AXI_BYTES = 4; // AXI_W/8

  logic pending;
  logic [31:0] capped_len;
  assign capped_len = (len_bytes_cfg > MAX_BLOCK_BYTES) ? MAX_BLOCK_BYTES : len_bytes_cfg;

  logic sync_event;
  logic ext_sync_q;   // [FIX BUG-009] previous external start level: the start is its rising edge
  logic ext_event;    // [FIX BUG-012] an external start event (SYNC_ENABLE = 1, rising edge of ext_sync)
  assign ext_event  = sync_en & ext_sync & ~ext_sync_q;   // [FIX BUG-009]
  assign sync_event = ext_event | sw_start_pulse;           // [FIX BUG-009]

  // [FIX BUG-008] descriptors accepted and not yet completed: BUSY stays 1 while any is in flight
  logic [3:0] n_inflight, n_inflight_nx;
  assign n_inflight_nx = n_inflight + 4'(grant && xfer_accept && (eff_len_bytes != 0)) - 4'(xfer_done || xfer_error);

  always_ff @(posedge clk) begin   // [FIX BUG-002] synchronous reset
    if (!rstn) begin
      pending <= 1'b0; busy <= 1'b0; done <= 1'b0; error <= 1'b0; last_err_code <= 8'd0; sync_latched <= 1'b0;
      eff_len_bytes <= 32'd0; eff_src_addr <= 32'd0; eff_dst_addr <= 32'd0;
      ext_sync_q <= 1'b0; n_inflight <= 4'd0;   // [FIX BUG-009] [FIX BUG-008]
    end else begin
      ext_sync_q <= ext_sync;   // [FIX BUG-009]
      done  <= 1'b0;
      error <= 1'b0;
      if (enable && sync_event) begin
        pending        <= 1'b1;
        eff_len_bytes  <= (mode_block ? capped_len : AXI_BYTES);
        eff_src_addr   <= src_addr_cfg;
        eff_dst_addr   <= dst_addr_cfg;
        // [FIX BUG-012] LATCHED records an external start only (XML SYNC_LATCH.LATCHED)
        if (ext_event) sync_latched <= 1'b1;
        // [FIX BUG-011] ERR_CODE keeps the last failure cause across new starts (was cleared here)
      end
      if (grant && xfer_accept) begin
        pending      <= 1'b0;
        busy         <= 1'b1;
        sync_latched <= 1'b0;
      end
      if (xfer_done) begin
        busy <= 1'b0; done <= 1'b1;
      end
      if (xfer_error) begin
        busy <= 1'b0; error <= 1'b1; last_err_code <= xfer_error_code;
      end
      if (grant && xfer_accept && (eff_len_bytes==0)) begin
        busy <= 1'b0; error <= 1'b1; last_err_code <= 8'h01;
      end
      // [FIX BUG-008] BUSY follows the in-flight descriptor count (overrides the per-event updates above)
      n_inflight <= n_inflight_nx;
      busy       <= (n_inflight_nx != 0);
    end
  end

  assign req        = enable & pending;
  assign start_xfer = grant & req;
  assign irq        = irq_en & (done | error);
endmodule
