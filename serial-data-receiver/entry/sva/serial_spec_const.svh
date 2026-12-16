// serial_spec_const.svh - the MAS timing constants, defined once for every checker that uses them:
// the predictor (tb/serial_predictor.sv), the timing checker (tb/serial_timing_checker.sv) and
// the TS-10 checker (tests/x4state/serial_x4_checker.sv). Included by tb/serial_pkg.sv and by the
// TS-10 checker (iverilog -I sva).
`ifndef SERIAL_SPEC_CONST_SVH
`define SERIAL_SPEC_CONST_SVH
// A frame is 11 bit-times: start + 8 data + parity + stop (MAS §5.4).
`define SER_FRAME_BITS       11
// done is sampled high in the cycle after the edge that samples the stop bit (MAS §5.4, §7.1) ...
`define SER_DONE_AFTER_STOP  1
// ... so, with the start bit sampled at edge S and the stop bit at S + 10, done is high at
// S + 11 (MAS §5.4/§9.2 fixed latency, testplan REQ-TIM-01).
`define SER_DONE_AFTER_START (`SER_FRAME_BITS - 1 + `SER_DONE_AFTER_STOP)
`endif
