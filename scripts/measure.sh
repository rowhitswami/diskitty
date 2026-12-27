#!/bin/bash
# Measures the installed app while its panel is closed, and fails if it takes more than it may.
# It runs all day on Macs that are busy already, so these limits are part of the product.
set -euo pipefail
cd "$(dirname "$0")/.."
name=$(sed -nE 's/.*static let name = "(.*)"/\1/p' Sources/AppCore/Product.swift)
seconds=${1:-120}
most_share=0.5   # percent of one core
most_memory=60   # MB
most_size=15     # MB on the disk

pid=$(pgrep -x "$name") || { echo "$name isn’t running."; exit 1; }
# The seconds of processor time used so far, by the app and by everything it started, such as git. "ps" leaves out the second part.
spent() {
  /usr/bin/python3 - "$pid" <<'P'
import ctypes, sys
system, used, unit = ctypes.CDLL(None), (ctypes.c_uint64 * 64)(), (ctypes.c_uint32 * 2)()
system.mach_timebase_info(unit)
if system.proc_pid_rusage(int(sys.argv[1]), 1, used): sys.exit("It isn’t running any more.")
print(sum(used[i] for i in (2, 3, 12, 13)) * unit[0] / unit[1] / 1e9)
P
}
before=$(spent); after=$before; steps=""
for _ in $(seq $((seconds / 5))); do
  sleep 5; now=$(spent); steps+=" $(awk "BEGIN { printf \"%.2f\", $now - $after }")"; after=$now
done
share=$(awk "BEGIN { printf \"%.2f\", ($after - $before) / $seconds * 100 }")
memory=$(footprint "$pid" 2>/dev/null | awk '/phys_footprint:/ { print $2; exit }')
size=$(du -sm "$(ps -o comm= -p "$pid" | sed 's|/Contents/.*||')" | cut -f1)

echo "Processor: $share% of one core (at most $most_share%)"
echo "Memory:    $memory MB (at most $most_memory MB)"
echo "On disk:   $size MB (at most $most_size MB)"
awk "BEGIN { exit !($share <= $most_share && $memory <= $most_memory && $size <= $most_size) }" || { echo "Too much. Seconds of processor time in every 5 seconds:$steps"; exit 1; }
