#!/bin/bash
# Queue of design fits (designs/fit-design.R), run one after another.
# Run from reports/latent-class/:
#   nohup bash designs/run-designs.sh A > designs/fits/stage-A.log 2>&1 &
#   caffeinate -i -w $! &
# Each fit also writes designs/fits/<design>_K<K>.log. Fits already saved
# are skipped, so a stage can be restarted after an interruption.
#
# A: class membership (age at entry, APOE x age) and random effects, K = 3,
#    trajectories as now (ns2); seeded from the current K = 3 fit.
# B: trajectory shape (linear, 3-df spline), K = 3, with membership on APOE
#    and the spline of age at entry ("age"; the APOE x age interaction was
#    dropped after stage A); seeded from the matching stage A fit.
# C: K = 4 for the main designs; seeded from the current K = 4 fit.
# D: confirmatory random searches (2 per design) for the designs carried
#    forward. Edit the list after reviewing stages A-C.

stage=${1:?usage: run-designs.sh A|B|C|D}
fit() {  # design K [options]
  local log="designs/fits/$1_K$2.log"
  echo "==== $(date '+%F %T') $*"
  Rscript designs/fit-design.R "$@" > "$log" 2>&1
  grep -E "finished|Best:|did not converge|Error" "$log" | tail -3
}

case $stage in
  A)
    fit ns2-cur-agelin 3
    fit ns2-cur-age 3
    fit ns2-cur-ageint 3
    fit ns2-int-apoe 3
    fit ns2-int-ageint 3
    ;;
  B)
    fit lin-cur-age 3 --seed=ns2-cur-age
    fit ns3-cur-age 3 --seed=ns2-cur-age
    fit ns2-int-age 3 --seed=ns2-int-ageint
    fit lin-int-age 3 --seed=ns2-int-ageint
    fit ns3-int-age 3 --seed=ns2-int-ageint
    ;;
  C)
    fit ns2-cur-age 4
    fit ns2-int-apoe 4
    fit ns2-int-age 4
    ;;
  D)
    fit ns2-cur-age 3 --searches=2
    ;;
  *) echo "unknown stage $stage"; exit 1 ;;
esac
echo "==== $(date '+%F %T') stage $stage done"
