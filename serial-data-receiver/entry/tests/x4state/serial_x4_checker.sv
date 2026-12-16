// serial_x4_checker.sv - TS-10 scoreboard: the 4-state checker of the Icarus bench (REQ-OUT-03)
//
// The UVM scoreboard runs on Verilator (2-state), so it can never see an X. This module is the
// TS-10 counterpart: a passive checker on the DUT pins, written for a 4-state simulator, with
// two independent oracles and the X rules.
//
//   Oracle 1, X4_MODEL  a pin-level reference model written from the MAS alone (not from the
//                       stimulus and not from sva/serial_spec_ref.sv): it decodes reset/in at
//                       every edge and predicts, for the next edge, whether `done` must be 1 and
//                       with which out_byte. Every edge where the model is known is compared
//                       (exact cycle, both directions: a missing done, an unexpected done, a
//                       wrong byte). The model goes UNKNOWN on an X/Z input and predicts nothing
//                       until a reset sampled as 1 (MAS §10: the state after an unknown input is
//                       undefined), exactly like the UVM predictor's P_UNKNOWN.
//   Oracle 2, X4_DATA / X4_TIME  the stimulus-intent list: the bench calls expect_byte() for
//                       every frame it drives as valid; each observed done must match that
//                       list in order (X4_DATA) and arrive 11 edges after the frame's start-bit
//                       edge (X4_TIME, REQ-TIM-01).
//   X rules             X4_KNOWN (= A_KNOWN_DONE/DATA): after a reset sampled as 1, done is 0/1
//                       at every edge and out_byte is 0/1 whenever done = 1; X4_RST_DONE
//                       (= A_RST_DONE): reset sampled high |=> done == 0, with ===.
//   Non-vacuity         X4_PRE_X: before the first reset the outputs really are X; X4_MODEL must
//                       have compared at least one done (X4_MODEL_VACUOUS otherwise).
//   Coverage (COV-X4-*) Icarus has no covergroups, so TS-10's functional coverage is a set of
//                       named hit counters sampled on the same edges as the checks (pins, and the
//                       pin-level model's state, never the stimulus list). report() prints one
//                       "X4-COV <bin> hits=<n>" line per bin and "TS10 coverage: <k>/<N> bins hit";
//                       scripts/run_x4.sh requires N/N on every all-phase seed (each phase alone
//                       covers only its own part, so the per-phase runs print it without a goal).
//
// Model (MAS §2.1, §4.4, §5.4, §6, §9.2, §10, §17; AMB-01 and AMB-04 as in testplan §1.1):
//   IDLE      in == 0 -> DATA (that sample is the start bit)
//   DATA      8 samples, D0 first (LSB first)
//   PARITY    1 sample, joins the odd-parity check over D0..D7 + P
//   STOP      in == 1 and odd parity -> IDLE, done (and out_byte = data) at the next edge;
//             otherwise -> WAIT_STOP, no done (MAS §6 diagram, AMB-04)
//   WAIT_STOP in == 1 -> IDLE (that sample is consumed), else stay
//   reset sampled 1 -> IDLE, nothing pending (synchronous, MAS §10.2)
//
// Interface for the bench (hierarchical task calls; Icarus has no classes for this):
//   cyc                 rising edges so far (read at a negedge = index of the next edge)
//   expect_byte(d, s)   oracle 2: a valid frame with data d whose start bit is sampled at edge s
//   phase_begin(), phase_end(ph)   per-phase verdict line (TS10 phase<n> PASSED|FAILED ...)
//   report()            final verdict: prints the summary and TS10 PASSED / TS10 FAILED
`include "serial_spec_const.svh"
module serial_x4_checker (
  input logic       clk,
  input logic       reset,
  input logic       in,
  input logic       done,
  input logic [7:0] out_byte
);
  localparam int unsigned DONE_AFTER_START = `SER_DONE_AFTER_START;   // sva/serial_spec_const.svh: start at edge S, done at S+11

  int unsigned n_err = 0, n_pre_x = 0, n_checked = 0;
  int unsigned n_known_pre_err = 0;   // X4_KNOWN_PRE failures (AMB-05 decision, counted apart)
  bit          done_since_rst = 0;    // a done was seen since the last reset sampled as 1
  int unsigned cyc = 0;
  bit          seen_rst = 1'b0;
  logic        rst_q    = 1'b0;     // reset as sampled at the previous edge
  logic [7:0]  got [$];             // bytes observed on done
  int unsigned got_cyc [$];         // edge index of each observed done
  logic [7:0]  exp [$];             // oracle 2: bytes the bench drove as valid frames
  int unsigned exp_cyc [$];         // oracle 2: edge each of them owes its done

  // ------------------------------------------------------------- oracle 1: pin-level model
  typedef enum int {M_UNKNOWN, M_IDLE, M_DATA, M_PARITY, M_STOP, M_WAIT} mstate_e;
  mstate_e     m_st = M_UNKNOWN;
  int unsigned m_nbits;
  logic [7:0]  m_sh;
  bit          m_odd;
  bit          m_pend = 1'b0;       // model: done must be 1 at the next edge
  logic [7:0]  m_byte;              // model: out_byte with that done
  bit          m_known_q = 1'b0;    // the model was known at the previous edge (its m_pend is valid)
  int unsigned n_model_edges = 0, n_model_dones = 0, n_model_err = 0;
  // Hold reference (REQ-OUT-04, MAS §7.1): the byte of the last done the model matched. Between
  // dones out_byte must equal it; a reset clears it (the reset value is not specified, AMB-05).
  logic [7:0]  m_held;
  bit          m_held_valid = 1'b0;
  int unsigned n_model_holds = 0;
  // Stability anchor (REQ-OUT-04): from reset release to the first matched done there is no value
  // reference (AMB-05), but out_byte still must not change without done. m_stab is the first
  // out-of-reset value, used only to detect a change, never as an expected value.
  logic [7:0]  m_stab;
  bit          m_stab_valid = 1'b0;
  int unsigned n_model_stable = 0;

  // ------------------------------------------------------------- functional coverage (COV-X4-*)
  // Bin                 sampled when (at an edge, pre-edge values)
  //  pre_reset_x_out    before the first reset: done or out_byte is X          (REQ-OUT-03 power-up)
  //  rst_line_x         reset = 1 with the line X/Z                            (reset dominates X input)
  //  rst_x_between      reset goes X/Z with the model between frames (IDLE/WAIT_STOP)  (X episode starts)
  //  rst_x_in_frame     reset goes X/Z with the model inside a frame (DATA/PARITY/STOP) (X episode cuts a frame)
  //  rst_in_frame       reset = 1 while the model is in DATA/PARITY/STOP       (REQ-RST-02: frame cut)
  //  recover_done_between    first done after an X episode that began between frames (recovery via reset)
  //  recover_done_in_frame   first done after an X episode that began inside a frame  (recovery via reset)
  //  out_valid          model STOP decision: stop = 1, odd parity -> done      (REQ-OUT-01)
  //  out_parity_err     model STOP decision: stop = 1, parity bad -> no done   (REQ-ERR-01)
  //  out_stop_err       model STOP decision: stop = 0, parity good -> no done  (REQ-ERR-02/03)
  //  out_both_err       model STOP decision: stop = 0, parity bad -> no done   (REQ-ERR-01/02/03)
  //  hold_between_dones done = 0 on the pins while the model holds a byte       (REQ-OUT-04)
  //  stable_after_reset done = 0 out of reset before the first done, 2nd edge on (REQ-OUT-04, AMB-05)
  //  done_b2b           done = 1 on the pins at two expected dones 11 edges apart (REQ-TIM-02)
  //  Every bin counts an occurrence from the pins and the model's state, in its own block before
  //  the compare: a bin never depends on whether the compare passed (a failing compare fails the
  //  run on its own).
  //  Illegal (must stay 0, run_x4.sh fails the seed otherwise):
  //  line_x_no_reset    the line X/Z with reset = 0 after the first reset: A_KNOWN_IN makes it an
  //                     illegal input, so the bench drives X on the line only with reset = 1 or X.
  localparam int NCOV = 14;
  int unsigned cov_hits [NCOV];
  string       cov_name [NCOV] = '{"pre_reset_x_out", "rst_line_x", "rst_x_between", "rst_in_frame", "recover_done_between",
                                   "out_valid", "out_parity_err", "out_stop_err", "hold_between_dones",
                                   "stable_after_reset", "done_b2b", "rst_x_in_frame", "out_both_err",
                                   "recover_done_in_frame"};
  int unsigned cov_illegal_line_x = 0;
  bit          cov_after_x = 1'b0;  // an UNKNOWN episode happened and no done has been seen since
  bit          cov_x_in_frame = 1'b0;  // that episode began inside a frame (latched at its entry edge)
  int unsigned cov_last_done = 0;
  bit          cov_have_done = 1'b0;
  initial foreach (cov_hits[i]) cov_hits[i] = 0;

  // Report fallback: every X4_* failure is printed as it happens and counted in n_err, and
  // report() turns the count into the verdict. If the run ends without report() (a bench that
  // stops early), the final block still prints a failing verdict, so a failure is never silent.
  bit reported = 1'b0;
  final if (!reported) begin
    $display("TS10 FAILED: report() was not reached; %0d X4_* failures counted so far", n_err);
    $display("%s", fcov_line("FCOV-FINAL"));
  end
  // Canonical coverage line, the same form as the UVM groups: samples = counter hits summed,
  // pct = goal bins hit / NCOV.
  function automatic string fcov_line(input string tag);
    int unsigned tot, nb;
    tot = 0; nb = 0;
    for (int i = 0; i < NCOV; i++) begin tot = tot + cov_hits[i]; if (cov_hits[i] != 0) nb = nb + 1; end
    return $sformatf("%s serial_x4_tb.u_chk.cov_x4 samples=%0d pct=%0.1f", tag, tot, 100.0 * nb / NCOV);
  endfunction

  task automatic model_fail(input string msg);
    n_err++; n_model_err++;
    $display("%0t %m: X4_MODEL FAILED: %s", $time, msg);
  endtask

  always @(posedge clk) begin
    // Values read here are the pre-edge (sampled) values, like $sampled in SVA.
    // -- coverage of the pins against the model state (independent of the compare below)
    if (m_known_q) begin
      if (m_pend && done === 1'b1) begin
        if (cov_after_x) begin
          if (cov_x_in_frame) cov_hits[13]++; else cov_hits[4]++;
          cov_after_x = 1'b0;
        end
        if (cov_have_done && cyc - cov_last_done == DONE_AFTER_START) cov_hits[10]++;
        cov_last_done = cyc; cov_have_done = 1'b1;
      end else if (!m_pend && done === 1'b0) begin
        if (m_held_valid)                         cov_hits[8]++;
        else if (reset === 1'b0 && m_stab_valid)  cov_hits[9]++;
      end
    end
    // -- compare: done sampled now was decided at the previous edge, where m_pend was set
    if (m_known_q) begin
      n_model_edges++;
      if (m_pend) begin
        if (done !== 1'b1)            model_fail($sformatf("edge %0d: done=%b, model expects done=1 with %02h", cyc, done, m_byte));
        else if (out_byte !== m_byte) model_fail($sformatf("edge %0d: out_byte=%b with done, model expects %02h", cyc, out_byte, m_byte));
        else begin
          n_model_dones++; m_held = m_byte; m_held_valid = 1'b1; m_stab_valid = 1'b0;
        end
      end else if (done !== 1'b0)     model_fail($sformatf("edge %0d: done=%b, model expects no done", cyc, done));
      else if (m_held_valid) begin
        n_model_holds++;
        if (out_byte !== m_held)      model_fail($sformatf("edge %0d: out_byte=%b without done, model holds %02h (MAS §7.1)", cyc, out_byte, m_held));
      end else if (reset === 1'b0) begin
        if (!m_stab_valid) begin m_stab = out_byte; m_stab_valid = 1'b1; end
        else begin
          n_model_stable++;
          if (out_byte !== m_stab) begin
            model_fail($sformatf("edge %0d: out_byte %b -> %b after reset with no done (MAS §7.1)", cyc, m_stab, out_byte));
            m_stab = out_byte;
          end
        end
      end
    end
    // -- coverage of this edge's inputs against the model state before it advances
    if (reset === 1'b1 && (^in) === 1'bx) cov_hits[1]++;
    if (reset !== 1'b0 && reset !== 1'b1 && m_st != M_UNKNOWN) begin   // entry edge of an X episode
      cov_x_in_frame = (m_st == M_DATA || m_st == M_PARITY || m_st == M_STOP);
      if (cov_x_in_frame) cov_hits[11]++;
      else                cov_hits[2]++;
    end
    if (seen_rst && reset === 1'b0 && (^in) === 1'bx) cov_illegal_line_x++;
    if (reset === 1'b1 && (m_st == M_DATA || m_st == M_PARITY || m_st == M_STOP)) cov_hits[3]++;
    if (reset === 1'b0 && (^in) !== 1'bx && m_st == M_STOP) begin
      if (in == 1'b1 && m_odd)          cov_hits[5]++;
      else if (in == 1'b1)              cov_hits[6]++;
      else if (m_odd)                   cov_hits[7]++;
      else                              cov_hits[12]++;
    end
    // -- advance the model on this edge's sample
    m_pend = 1'b0;
    if (reset !== 1'b0) begin m_held_valid = 1'b0; m_stab_valid = 1'b0; end   // no held value across a reset
    if (reset === 1'b1) m_st = M_IDLE;                         // synchronous reset (MAS §10.2)
    else if (reset !== 1'b0 || (^in) === 1'bx) m_st = M_UNKNOWN; // undefined until a real reset
    else case (m_st)
      M_IDLE:   if (in == 1'b0) begin m_st = M_DATA; m_nbits = 0; m_odd = 1'b0; end
      M_DATA:   begin m_sh[m_nbits] = in; m_odd ^= in; m_nbits++; if (m_nbits == 8) m_st = M_PARITY; end
      M_PARITY: begin m_odd ^= in; m_st = M_STOP; end
      M_STOP:   if (in == 1'b1 && m_odd) begin m_pend = 1'b1; m_byte = m_sh; m_st = M_IDLE; end
                else m_st = M_WAIT;
      M_WAIT:   if (in == 1'b1) m_st = M_IDLE;
      default:  ;                                              // M_UNKNOWN: wait for reset == 1
    endcase
    m_known_q = (m_st != M_UNKNOWN);
    if (m_st == M_UNKNOWN && seen_rst) cov_after_x = 1'b1;   // an X episode after the first real reset

    // -- X rules and oracle-2 capture (reset-aware, like A_KNOWN_*)
    if (!seen_rst) begin
      if ((^{done, out_byte}) === 1'bx) begin n_pre_x++; cov_hits[0]++; end   // XOR-reduce is X if any bit is X/Z
    end else begin
      n_checked++;
      // X4_KNOWN (spec-unambiguous): done is 0/1 at every edge after reset; out_byte is 0/1 with
      // done (§5.2: the received byte) and at every out-of-reset edge after a done since the last
      // reset (§7.1: it holds that byte). Icarus $isunknown is unreliable, so XOR-reduce is used.
      if ((^done) === 1'bx || ((done === 1'b1 || (reset === 1'b0 && done_since_rst)) && (^out_byte) === 1'bx)) begin
        n_err++;
        $display("%0t %m: X4_KNOWN FAILED: done=%b out_byte=%b after reset", $time, done, out_byte);
      end
      // X4_KNOWN_PRE (DV decision, AMB-05 part b): between reset and the first done the MAS gives
      // out_byte no value; this plan decides it must still be a 0/1 value (REQ-OUT-03: an X is not
      // a value, §18.1 synthesizable RTL with a reset). Counted apart from the unambiguous checks
      // (TS10 verdict split) and still a failure; erratum request Q-04 asks the owner.
      else if (reset === 1'b0 && !done_since_rst && done !== 1'b1 && (^out_byte) === 1'bx) begin
        n_err++; n_known_pre_err++;
        $display("%0t %m: X4_KNOWN_PRE FAILED: out_byte=%b between reset and the first done [AMB-05 decision]", $time, out_byte);
      end
      if (rst_q === 1'b1 && done !== 1'b0) begin
        n_err++;
        $display("%0t %m: X4_RST_DONE FAILED: done=%b in the cycle after reset", $time, done);
      end
      if (done === 1'b1) begin got.push_back(out_byte); got_cyc.push_back(cyc); end
    end
    if (reset === 1'b1 || reset !== 1'b0) done_since_rst <= 1'b0;
    else if (done === 1'b1)               done_since_rst <= 1'b1;
    // A_KNOWN_DONE/DATA applies once a real reset has been sampled. An unknown reset line re-arms
    // it: the outputs may legitimately go X until the next real reset.
    if (reset === 1'b1)      seen_rst <= 1'b1;
    else if (reset !== 1'b0) seen_rst <= 1'b0;
    rst_q <= reset;
    cyc   <= cyc + 1;
  end

  // ------------------------------------------------------------- oracle 2: stimulus intent
  task automatic expect_byte(input logic [7:0] d, input int unsigned start_edge);
    exp.push_back(d);
    exp_cyc.push_back(start_edge + DONE_AFTER_START);
  endtask

  // Per-phase verdict: failures raised and bytes owed / seen while the phase ran.
  int unsigned ph_err0, ph_exp0, ph_got0;
  task automatic phase_begin();
    ph_err0 = n_err; ph_exp0 = exp.size(); ph_got0 = got.size();
  endtask
  task automatic phase_end(input int ph);
    int unsigned ne, ng, f, nt;
    ne = exp.size() - ph_exp0; ng = got.size() - ph_got0; nt = 0;
    if (ng != ne) begin
      n_err++;
      $display("%m: X4_DATA FAILED in phase %0d: %0d bytes observed, %0d expected", ph, ng, ne);
    end else for (int i = 0; i < ne; i++) begin
      if (got[ph_got0 + i] !== exp[ph_exp0 + i]) begin
        n_err++;
        $display("%m: X4_DATA FAILED in phase %0d: byte %0d = %02h, expected %02h", ph, i, got[ph_got0 + i], exp[ph_exp0 + i]);
      end else if (got_cyc[ph_got0 + i] != exp_cyc[ph_exp0 + i]) begin
        n_err++;
        $display("%m: X4_TIME FAILED in phase %0d: byte %0d (%02h) done at edge %0d, expected edge %0d (%0d edges after its start bit)",
                 ph, i, exp[ph_exp0 + i], got_cyc[ph_got0 + i], exp_cyc[ph_exp0 + i], DONE_AFTER_START);
      end else nt++;
    end
    f = n_err - ph_err0;
    $display("TS10 phase%0d %s: bytes=%0d/%0d done_cycles=%0d failures=%0d", ph, (f == 0) ? "PASSED" : "FAILED", ng, ne, nt, f);
  endtask

  // ------------------------------------------------------------- final verdict
  task automatic report();
    int unsigned nt, ncov;
    reported = 1'b1;
    nt = 0; ncov = 0;
    foreach (cov_hits[i]) begin
      $display("X4-COV %s hits=%0d", cov_name[i], cov_hits[i]);
      if (cov_hits[i] != 0) ncov++;
    end
    $display("TS10 coverage: %0d/%0d bins hit", ncov, NCOV);
    $display("X4-COV-ILLEGAL line_x_no_reset hits=%0d (must be 0)", cov_illegal_line_x);
    $display("%s", fcov_line("FCOV"));
    if (got.size() != exp.size()) begin
      n_err++;
      $display("%m: X4_DATA FAILED: %0d bytes observed, %0d expected", got.size(), exp.size());
    end else foreach (exp[i]) begin
      if (got[i] !== exp[i]) begin
        n_err++;
        $display("%m: X4_DATA FAILED: byte %0d = %02h, expected %02h", i, got[i], exp[i]);
      end else if (got_cyc[i] != exp_cyc[i]) begin
        n_err++;
        $display("%m: X4_TIME FAILED: byte %0d (%02h) done at edge %0d, expected edge %0d (%0d edges after its start bit)",
                 i, exp[i], got_cyc[i], exp_cyc[i], DONE_AFTER_START);
      end else nt++;
    end
    // Both oracles must agree on how many bytes there were: the model is independent of the
    // bench's expect_byte() calls, so a stimulus bug (a frame the bench thinks is valid but is
    // not) shows up here even when the DUT is right.
    if (n_model_dones != exp.size()) begin
      n_err++;
      $display("%m: X4_ORACLES FAILED: pin-level model matched %0d dones, stimulus list expects %0d", n_model_dones, exp.size());
    end
    if (n_model_dones == 0) begin
      n_err++;
      $display("%m: X4_MODEL_VACUOUS FAILED: the pin-level model compared no done");
    end
    if (n_pre_x == 0) begin
      n_err++;
      $display("%m: X4_PRE_X FAILED: outputs were never X before reset (test would be vacuous)");
    end
    $display("TS10 model: edges compared=%0d dones matched=%0d hold cycles compared=%0d post-reset stability cycles compared=%0d model failures=%0d", n_model_edges, n_model_dones, n_model_holds, n_model_stable, n_model_err);
    $display("TS10 summary: pre-reset X samples=%0d, checked edges=%0d, bytes=%0d/%0d, done cycles checked=%0d, failures=%0d",
             n_pre_x, n_checked, got.size(), exp.size(), nt, n_err);
    $display("TS10 verdict split: spec_unambiguous=%0d by_decision AMB-05=%0d (X4_KNOWN_PRE)", n_err - n_known_pre_err, n_known_pre_err);
    if (n_err == 0) $display("TS10 PASSED");
    else begin $display("TS10 FAILED"); $fatal(1, "TS-10 failed"); end
  endtask
endmodule
