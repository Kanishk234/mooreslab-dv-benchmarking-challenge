// serial_dp_state_enc.svh - named codes of the serial_dp FSM state register, shared by every
// white-box checker and collector bound into serial_dp (sva/serial_dp_wb_sva.sv,
// sva/serial_dp_err_sva.sv, sva/serial_dp_datapath_sva.sv, cov/serial_fsm_cov.sv).
// Included inside a module body, so it declares module-local constants and has no include
// guard. The values follow serial_dp.sv state_t (IDLE=0 ... WAIT_STOP=5); WB_ENC_CONTRACT in
// sva/serial_dp_wb_sva.sv checks every edge that the DUT's encoding still matches them, so a
// re-encoded FSM fails loudly instead of skewing the white-box checks and coverage.
localparam logic [2:0] S_IDLE = 3'd0, S_START = 3'd1, S_DATA = 3'd2,
                       S_PARITY = 3'd3, S_STOP = 3'd4, S_WAIT_STOP = 3'd5;
