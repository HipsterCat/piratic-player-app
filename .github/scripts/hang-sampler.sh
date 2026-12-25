#!/bin/bash
# Samples the simulator's Piratic process when a UI test reports that the app's main
# thread never settled («App event loop idle notification not received») or that the app
# did not answer a query for 30 s («… (retry 1)»). Started in the
# background by the test steps of ci.yml, in the same step (a step's background jobs may
# not outlive it). Up to 4 samples in /tmp/hang-samples; its own log in /tmp/hang-sampler.log.
# With the simulator's UDID as $2 it also keeps the app's own log of the last 40 s
# (SwiftUI names the state that «tried to update multiple times per frame» there).
log="$1"; udid="$2"
mkdir -p /tmp/hang-samples
seen=0; taken=0
while [ $taken -lt 4 ]; do
  sleep 10
  # Every two minutes, what keeps the machine busy (printed by «Test durations», green or red).
  tick=$((${tick:-0} + 1))
  if [ $((tick % 12)) -eq 0 ]; then
    { echo "$(date -u +%T)$(uptime | sed 's/.*load averages/ load/')"
      ps -Aro %cpu,comm | sed -n '2,5p' | sed -E 's|/.*/||'; } >>/tmp/machine-load.log
  fi
  [ -f "$log" ] || continue
  count=$(grep -cE "idle notification not received|Checking existence of .*\(retry [0-9]+\)" "$log" 2>/dev/null || true)
  [ "${count:-0}" -gt "$seen" ] || continue
  seen=$count
  echo "$(date -u +%T) unanswered wait #$count in $log"
  # What the machine was doing then: an idle main thread below means it was starved.
  uptime; sysctl -n vm.swapusage; vm_stat | grep -E "Pages (free|occupied by compressor)|Swapouts"
  ps -Aro pid,%cpu,rss,etime,comm | head -15
  pgrep -lf "Piratic" | grep -v -e xcodebuild -e Runner -e hang-sampler
  for pid in $(pgrep -f "\.app/Piratic( |$)"); do
    taken=$((taken + 1))
    echo "sampling $pid → /tmp/hang-samples/${taken}-pid${pid}.txt"
    sudo /usr/bin/sample "$pid" 3 -file "/tmp/hang-samples/${taken}-pid${pid}.txt" 2>&1 | tail -2
  done
  if [ -n "$udid" ]; then
    xcrun simctl spawn "$udid" log show --last 40s --style compact --info --debug \
      --predicate 'process == "Piratic"' > "/tmp/hang-samples/log-${count}.log" 2>&1
    echo "app log → /tmp/hang-samples/log-${count}.log ($(wc -l < "/tmp/hang-samples/log-${count}.log") lines)"
  fi
done
