#!/bin/bash
# host_sampler.sh LOGPREFIX - passive 1s host telemetry alongside a test run.
# Diagnostics only, not a fix: nothing here waits, retries or asserts.
#
# Writes LOGPREFIX.vmstat (r/b, cpu us/sy/id/wa/st), LOGPREFIX.load (loadavg,
# memory, any process >=50% CPU) and LOGPREFIX.pids (the sampler's own pids,
# so the caller can stop it: kill $(cat LOGPREFIX.pids)).
out="${1:?usage: host_sampler.sh LOGPREFIX}"
mkdir -p "$(dirname "$out")"
vmstat -n 1 > "${out}.vmstat" 2>&1 &
VMPID=$!
( while true; do
    printf '%s loadavg=[%s] mem=%s\n' "$(date +%H:%M:%S.%N | cut -c1-12)" "$(cat /proc/loadavg)" "$(free -m | awk '/^Mem:/ {printf "%s/%sMB used", $3, $2}')"
    ps -eo pid,pcpu,comm --sort=-pcpu | awk 'NR>1 && $2+0>=50 {print "  HOT", $0}'
    sleep 1
  done > "${out}.load" 2>&1 ) &
LPPID=$!
echo "$VMPID $LPPID" > "${out}.pids"
