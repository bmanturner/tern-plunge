#!/bin/bash
# Full matrix against the private serve started by ./serve.sh. Raw perf JSON lands in raw/<cell>.json.
cd /tmp/tern-engine-spike/perf
./cell.sh idle 100 0 0
for N in 100 500 2000 5000; do
  for M in el-inline el-will el-flow el-lefttop el-trans el-keyframes el-kfsame cv-full cv-split cv-image cv-camera cv-static cv-csscam svg; do
    ./cell.sh $M $N 0 0
  done
  for M in el-inline el-lefttop cv-full cv-split cv-image cv-camera svg; do
    ./cell.sh $M $N 1 0
  done
done
# Full-screen retro()+crt() filter on the game root
./cell.sh idle 100 0 1
for N in 100 2000 5000; do ./cell.sh cv-split $N 0 1; ./cell.sh el-inline $N 0 1; done
./cell.sh cv-csscam 2000 0 1
# Limits
./cell.sh el-inline 10000 0 0
./cell.sh cv-full 4096 0 0
./cell.sh cv-full 4097 0 0
./cell.sh cv-split 10000 0 0
# Visual checks
for c in "el-inline 2000" "cv-image 2000" "svg 500"; do set -- $c; ./ctl.sh click .crt-0 >/dev/null; ./ctl.sh click .n-$2 >/dev/null; ./ctl.sh click .m-$1 >/dev/null; ./ctl.sh wait 300 >/dev/null; ./ctl.sh shot "$1-$2" >/dev/null; done
./ctl.sh click .crt-1 >/dev/null; ./ctl.sh click .n-500 >/dev/null; ./ctl.sh click .m-cv-full >/dev/null; ./ctl.sh wait 300 >/dev/null; ./ctl.sh shot cv-full-500-crt >/dev/null
./ctl.sh click .crt-0 >/dev/null; ./ctl.sh click .stop >/dev/null
