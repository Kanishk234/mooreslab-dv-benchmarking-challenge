module serial_dp(
    input  wire       clk,
    input  wire       in,
    input  wire       reset,    // Synchronous reset
    output reg  [7:0] out_byte, // Captured data byte
    output reg        done      // Asserted for 1 cycle when a valid byte is received
);

    // -------------------------
    // Instantiate parity module
    // -------------------------
    wire odd_parity;
    reg  parity_reset; // Will be pulsed high when we detect the start bit

    // We'll only feed the data bits + parity bit into the parity checker.
    // The start bit (always 0) and the stop bit (always 1) should NOT affect parity.
    // So we create a gated signal that is 'in' only when we are in DATA or PARITY states.
    wire parity_in;    


    // Counter for 8 data bits
    reg [3:0] bit_count;

    // [FIX BUG-003] Receive shift register. out_byte is loaded from it only on the edge that
    // raises done (MAS §7.1 "out_byte latched when STOP bit is verified"), so out_byte holds
    // the last valid byte between done pulses instead of showing partial frames.
    reg [7:0] shift;

    // -------------------------
    // State machine definition
    // -------------------------

    typedef enum reg [2:0] {
        IDLE,
        START,
        DATA,
        PARITY,
        STOP,
        WAIT_STOP
    } state_t;


    state_t state, next_state;


    // We'll assign this below in the sequential block or in a combinational block:
    // parity_in = (state == DATA || state == PARITY) ? in : 1'b0;
    // [FIX BUG-001] START is the D0 sample cycle, so it feeds the parity checker too.
    assign parity_in = ( (state == START) || (state == DATA) || (state == PARITY) ) ? in : 1'b0;


    parity p0 (
        .clk   (clk),
        // [FIX BUG-001] clear the parity TFF on every IDLE cycle (combinational), so it
        // is already clear when D0 is sampled in the cycle right after the start bit.
        .reset (parity_reset | (state == IDLE)),
        .in    (parity_in),
        .odd   (odd_parity)
    );


    // -------------------------
    // Next-state logic
    // -------------------------
    always @(*) begin
        next_state = state;  // Default: remain in same state

        case (state)
            IDLE: begin
                // Wait for start bit (line low)
                if (in == 1'b0)
                    next_state = START;
            end

            START: begin
                // Move to DATA after 1 cycle in START
                next_state = DATA;
            end

            DATA: begin
                // Collect 8 bits
                if (bit_count == 4'd7)
                    next_state = PARITY;  // After 8 data bits, go get parity bit
                else
                    next_state = DATA;
            end

            PARITY: begin
                // Single parity bit. Next cycle, check stop bit.
                next_state = STOP;
            end

            STOP: begin
                // Check if stop bit is 1. If not, we must wait until it goes high.
                // [FIX BUG-002] MAS §6: only a good stop bit AND odd parity return to IDLE;
                // any invalid frame goes to WAIT_STOP.
                if (in == 1'b1 && odd_parity == 1'b1)
                    next_state = IDLE;   // If line is high, go idle
                else
                    next_state = WAIT_STOP;
            end

            WAIT_STOP: begin
                // Stay here until the line goes high to re-sync
                if (in == 1'b1)
                    next_state = IDLE;
            end

            // default: next_state = IDLE; // Not strictly needed for an enum
        endcase
    end

    // -------------------------
    // Sequential block
    // -------------------------
    always @(posedge clk) begin
        if (reset) begin
            state       <= IDLE;
            bit_count   <= 4'd0;
            out_byte    <= 8'd0;
            shift       <= 8'd0;
            done        <= 1'b0;
            parity_reset <= 1'b1;  // Reset the TFF on system reset
        end
        else begin
            // Default outputs each clock
            done         <= 1'b0;
            parity_reset <= 1'b0;

            state <= next_state;

            case (state)
                IDLE: begin
                    // Clear counters, outputs
                    bit_count <= 4'd0;
                    // Reset the parity checker as we detect the start bit, so parity_reset
                    // has deasserted by the first DATA cycle (otherwise the first data bit
                    // is swallowed by the parity TFF reset and odd_parity is miscounted).
                    // [FIX BUG-001] no registered parity_reset pulse here: it would clear the
                    // TFF during START, which now samples D0. The TFF is held clear by the
                    // combinational (state == IDLE) term on its reset instead.
                end

                START: begin
                    // [FIX BUG-001] The start bit was sampled in IDLE; this cycle carries D0
                    // (MAS §5.4/§9.2/§17: one bit per clock, done 10 cycles after the start bit).
                    shift       <= {in, 7'd0};   // [FIX BUG-003] shift, not out_byte
                    bit_count   <= 4'd1;
                end

                DATA: begin
                    // Shift in the LSB first: the first received data bit lands in bit 0.
                    shift <= {in, shift[7:1]};
                    bit_count <= bit_count + 1;
                end

                PARITY: begin
                    // Here, 'in' is the parity bit, automatically toggling parity checker
                    // No need to store it in out_byte.
                    // Move to STOP next cycle
                end

                STOP: begin
                    // If stop bit == 1 and the overall parity was correct (odd_parity == 1),
                    // then we have a valid byte
                    if (in == 1'b1 && odd_parity == 1'b1) begin
                        done     <= 1'b1;   // Good frame + correct parity
                        out_byte <= shift;  // [FIX BUG-003] latched together with done
                    end
                    // If in == 1'b0 (bad stop bit) or odd_parity == 0 (bad parity),
                    // we do not assert done. Next_state logic moves us to WAIT_STOP or IDLE.
                end

                WAIT_STOP: begin
                    // Wait until line is high, then we’ll return to IDLE in next_state.
                end
            endcase
        end
    end

endmodule
