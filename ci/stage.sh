#!/usr/bin/env bash
# ci/stage.sh SAMPLE STAGE - one regression stage of one sample, the same commands the local
# pipeline runs. Used by .github/workflows/regress.yml (one job per stage) and runnable locally.
#   SAMPLE: serial | wrr | bridge | dma | nic
#   STAGE : see the case table below; "evidence" runs the sample's collect_evidence.sh on a
#           build/ directory merged from the other stages.
# Outputs land in <sample>/entry/build/ (gitignored); the stage's exit status is the
# regression's (a failing baseline stage is expected: it runs the shipped, buggy RTL).
set -uo pipefail
SAMPLE="${1:?sample}"; STAGE="${2:?stage}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" && source common/setup_env.sh > /dev/null
export BUILD_JOBS="${BUILD_JOBS:-2}"
case "$SAMPLE" in
  serial) E=serial-data-receiver ;;  wrr) E=weighted-round-robin-arbiter ;;
  bridge) E=axi4lite-to-apb3-bridge ;; dma) E=multi-channel-dma-controller ;;
  nic)    E=axi4-nic-fabric ;; *) echo "unknown sample $SAMPLE"; exit 2 ;;
esac
cd "$ROOT/$E/entry"; mkdir -p build
rc=0
case "$SAMPLE:$STAGE" in
  serial:fixed)    bash scripts/regress.sh dut_bugs/fixed_rtl fixed > build/reg_fixed.out 2>&1 || rc=$? ;;
  serial:baseline) bash scripts/regress.sh ../sample/rtl baseline  > build/reg_base.out  2>&1 || rc=$? ;;
  serial:mutate)   bash scripts/mutate.sh > build/mutate.out 2>&1 || rc=$? ;;
  serial:amb)      mkdir -p build/amb; bash scripts/amb_check.sh > build/amb/summary.txt 2>&1 || rc=$? ;;
  serial:x4)       { bash scripts/run_x4.sh; bash scripts/run_x4.sh --negative; } > build/x4.out 2>&1 || rc=$? ;;
  # random-test seed sweep, seeds 6-20 (seed_sweep.sh writes build/sweep.out itself)
  serial:sweep)    bash scripts/seed_sweep.sh > build/sweep_run.log 2>&1 || rc=$? ;;

  wrr:fixed)       NEGATIVES=0 bash scripts/regress.sh dut_bugs/fixed_rtl fixed > build/reg_fixed.out 2>&1 || rc=$? ;;
  # The same fixed-RTL regression split into 7 parallel jobs (one per configuration group).
  # Build tags differ per group, so the merged build/ trees do not collide; TS-10 and the
  # spec-reading switches run in the N=32 shard only. The evidence stage concatenates the
  # shard outputs into build/reg_fixed.out.
  wrr:fixed_n*|wrr:fixed_pw|wrr:fixed_cw)
                   sh="${STAGE#fixed_}"; C=""; P=""; W=""; X=0; A=0
                   case "$sh" in n32) C=32; X=1; A=1 ;; n[0-9]*) C="${sh#n}" ;; pw) P="1 2 3 5" ;; cw) W="8:4:5 64:5:16 32:2:8" ;; esac
                   CONFIGS="$C" PW_CONFIGS="$P" CW_CONFIGS="$W" X4=$X AMB_SWITCH=$A NEGATIVES=0 \
                     bash scripts/regress.sh dut_bugs/fixed_rtl fixed > "build/reg_fixed_$sh.out" 2>&1 || rc=$? ;;
  # pass = proof holds on the fixed RTL and fails (counterexample, BUG-001) on the shipped RTL
  wrr:formal)      bash scripts/formal.sh > build/formal.out 2>&1 || rc=1
                   bash scripts/formal.sh ../sample/rtl shipped >> build/formal.out 2>&1 && rc=1 ;;
  wrr:param_neg)   bash scripts/param_neg.sh dut_bugs/fixed_rtl > build/param_neg.out 2>&1 || rc=$? ;;
  wrr:shipped)     CONFIGS=32 PW_CONFIGS="" CW_CONFIGS="" NEGATIVES=0 bash scripts/regress.sh ../sample/rtl baseline > build/reg_base.out 2>&1 || rc=$? ;;
  wrr:mutate)      bash scripts/mutate.sh > build/mutate.out 2>&1 || rc=$? ;;

  bridge:fixed)    bash scripts/regress.sh dut_bugs/fixed_rtl fixed > build/reg_fixed.out 2>&1 || rc=$? ;;
  bridge:dw64)     DEFINES="+define+BR_DW=64" DIRECTED=dw64.list RANDOM_LIST=dw64_random.list \
                     bash scripts/regress.sh dut_bugs/fixed_rtl dw64 > build/reg_dw64.out 2>&1 || rc=$? ;;
  bridge:baseline) bash scripts/regress.sh ../sample/rtl baseline > build/reg_base.out 2>&1 || rc=$? ;;
  bridge:mutate)   bash scripts/mutate.sh > build/mutate.out 2>&1 || rc=$? ;;
  # scoreboard-only kills: assertions compiled silent (+define+BR_SVA_MUTE); informational, survivors expected
  bridge:mutate_sb) SB_ONLY=1 bash scripts/mutate.sh > build/mutate_sb.out 2>&1 || true ;;
  # TS-11 4-state X run (Icarus): the three verdicts on the reference-fixed RTL gate the stage; the
  # shipped RTL run is recorded for information (its clean run fails on BUG-001, READY high in reset).
  # quiet-PSLVERR build: the completer rule M_PSLVERR_QUIET (apb3_proto_sva) enabled, TS-01/03/04/05
  bridge:quiet)    bash scripts/run_quiet.sh dut_bugs/fixed_rtl > build/quiet.out 2>&1 || rc=$? ;;
  bridge:x4)       { bash scripts/run_x4.sh dut_bugs/fixed_rtl || rc=$?; echo; bash scripts/run_x4.sh ../sample/rtl || true; } > build/x4.out 2>&1 ;;

  dma:fixed)       SEEDS="${SEEDS:-2 3}" bash scripts/regress.sh dut_bugs/fixed_rtl fixed > build/reg_fixed.out 2>&1 || rc=$? ;;
  dma:shipped)     NCH_CONFIGS="" SEEDS="${SEEDS:-2}" bash scripts/regress.sh ../sample/rtl baseline > build/reg_base.out 2>&1 || rc=$? ;;
  dma:mutate)      bash scripts/mutate.sh > build/mutate.out 2>&1 || rc=$?
                   : > build/reg_n4.out
                   DEFINES=+define+DMA_N_CH=4 bash scripts/build.sh dut_bugs/fixed_rtl fixed_n4 > build/build_n4.out 2>&1 || rc=1
                   for t in dma_smoke_test dma_reg_test dma_len_test dma_4k_test dma_reset_test; do
                     if bash scripts/run.sh $t 1 fixed_n4 > /dev/null 2>&1; then r=PASS; else r=FAIL; rc=1; fi
                     echo "$r  $t seed=1 [fixed_n4]" >> build/reg_n4.out
                   done ;;

  nic:fixed)       bash scripts/regress.sh dut_bugs/fixed_rtl fixed > build/reg_fixed.out 2>&1 || rc=$? ;;
  nic:shipped)     bash scripts/regress.sh ../sample/rtl baseline > build/reg_base.out 2>&1 || rc=$? ;;
  nic:mutate)      bash scripts/mutate.sh > build/mutate.out 2>&1 || rc=$? ;;
  # TS-11 4-state X run (Icarus): the verdicts on the reference-fixed RTL gate the stage; the shipped
  # RTL run is recorded for information (its decode-error writes hang on the direct ports).
  nic:sweep)       bash scripts/sweep.sh dut_bugs/fixed_rtl sweep > build/sweep.out 2>&1 || rc=$? ;;   # TS-09 seeds 6-25
  nic:x4)          { bash scripts/run_x4.sh dut_bugs/fixed_rtl || rc=$?; echo; bash scripts/run_x4.sh ../sample/rtl || true; } > build/x4.out 2>&1 ;;

  wrr:evidence)    if ls build/reg_fixed_*.out > /dev/null 2>&1; then   # merge the sharded fixed regression
                     cat build/reg_fixed_n32.out build/reg_fixed_n4.out build/reg_fixed_n8.out build/reg_fixed_n16.out \
                         build/reg_fixed_n64.out build/reg_fixed_pw.out build/reg_fixed_cw.out > build/reg_fixed.out 2>/dev/null
                     p=$(grep -ac '^PASS ' build/reg_fixed.out); f=$(grep -ac '^FAIL \|^NOT-RUN ' build/reg_fixed.out)
                     echo "REGRESSION [fixed] merged from 7 CI shards (N=32,4,8,16,64; PW 1,2,3,5; CW 3 sets): $p passed, $f failed" | tee -a build/reg_fixed.out
                     [[ $f -eq 0 ]] || rc=1
                   fi
                   bash scripts/collect_evidence.sh || rc=$? ;;
  *:evidence)      if [[ -f scripts/collect_evidence.sh ]]; then bash scripts/collect_evidence.sh || rc=$?
                   else echo "no scripts/collect_evidence.sh for $SAMPLE"; fi ;;
  *) echo "unknown stage $SAMPLE:$STAGE"; exit 2 ;;
esac
# Short summary for the job log (the full outputs are in the uploaded build/ artifact)
grep -ahE "^(FAIL)|REGRESSION|MUTATION|SCORE|SCOREBOARD|killed|SURVIVED|TS10 (PASSED|FAILED)|AMB-04 CHECK|^PASS|^FAIL" build/*.out build/amb/summary.txt 2>/dev/null | tail -40
echo "STAGE $SAMPLE:$STAGE rc=$rc"
exit $rc
