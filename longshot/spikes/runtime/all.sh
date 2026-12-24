#!/bin/bash
# Reruns every measurement of this spike and writes the short readouts to results/ (about 3 minutes).
# Headless only: `tern shot` runs (virtual time) and a private `tern serve` (real-time pacing). No window.
cd "$(dirname "$0")"
OUT=../../../out/spikes/runtime/runs
mkdir -p results
shot() { # label scenario size
  RUN=$1 ./run.sh "$2" --size "$3" >/dev/null
  { echo "# $1: tern shot $2 --size $3 (virtual time)"; echo "## bundle readout (boxes, in order)"; ./vals.sh "$OUT/$1/stdout.txt" | grep -v "^err $\|^kdtgt $\|^tr \|^scrolls\|^ft "
    echo "## host summary at the end"; cat "$OUT/$1/"summary-*.txt 2>/dev/null; } > "results/$1.txt"
}
for P in 8 16 33; do shot clock$P scen/clock$P.txt 1200x700@1; done
for n in busy burst relay1 relay2 relaysc everyrelay rate-relay1 rate-relay2 rate-relaysc focusloss focusloss1 focuslosssc; do
  shot $n scen/$n.txt 1200x700@1
done
RUN=fitprobe ./run.sh scen/fitprobe.txt --size 1200x700@1 >/dev/null
./vals.sh $OUT/fitprobe/stdout.txt | grep "^every=\|^scrolls\|^tr " > results/fitprobe.txt
for d in 1 2; do
  RUN=fit${d}x ./run.sh scen/fit.txt --size 1200x700@$d >/dev/null
  RUN=fitmodes${d}x ./run.sh scen/fitmodes.txt --size 1600x1000@$d >/dev/null
  { ./vals.sh $OUT/fit${d}x/stdout.txt | grep "^fit"; ./vals.sh $OUT/fitmodes${d}x/stdout.txt | grep "^fit"
    python3 tools/pixcheck.py $OUT/fit${d}x/fit-*.png $OUT/fitmodes${d}x/mode-*.png; } > results/fit${d}x.txt
done
./serve_rt.sh "Spike Relay Two" s1 3 > results/serve-relay2.txt 2>&1
./serve_rt.sh "Spike Every Relay" s1 3 > results/serve-everyrelay.txt 2>&1
./serve_rt.sh "Spike Clock" s6 3 > results/serve-clock.txt 2>&1
./perf.sh > results/perf.txt 2>&1
(cd clock && luau clocksim.luau) > results/clocksim.txt
sed -i '' 's/^\(init#[0-9]* \)vm=[0-9.]* pane=[0-9]*/\1/' results/*.txt
pgrep -f "out/spikes/runtime/.*\.sock" >/dev/null && echo "WARNING: a private tern serve is still running"
ls results
