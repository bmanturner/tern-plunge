#!/bin/bash
# Cells that run_matrix.sh measured against a still-reloading instance after a fault; rerun one by one.
cd /tmp/tern-engine-spike/perf
for c in "cv-split 5000 0 0" "el-inline 5000 1 0" "el-lefttop 5000 1 0" "cv-full 5000 1 0" "cv-split 5000 1 0" "cv-image 5000 1 0" "svg 5000 1 0" "el-inline 10000 0 0" "cv-full 4096 0 0" "cv-split 10000 0 0" "el-kfsame 100 0 0"; do
  ./cell.sh $c
done
