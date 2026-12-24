#!/bin/sh
# Wall-clock round trip = gap between consecutive pings arriving at the echo child (perl Time::HiRes).
for f in "$@"; do
awk '$2 ~ /^[0-9]+$/ {if (p) printf "%.4f\n", ($1-p)*1000; p=$1}' "$f" | sort -n |
awk -v f="$f" '{a[NR]=$1;s+=$1} END{printf "%s n=%d mean=%.4f p50=%.4f p95=%.4f max=%.4f min=%.4f (ms)\n",f,NR,s/NR,a[int((NR+1)*0.5)],a[int(NR*0.95+0.999)],a[NR],a[1]}'
done
