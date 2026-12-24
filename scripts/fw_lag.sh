#!/bin/bash
# FreezeWatch "Mark Lag": run the moment the GUI feels slow. Captures a detailed snapshot of that exact moment
# and adds a marker the daily report compares against normal minutes.
. "$(dirname "$0")/fw_common.sh"
DIR="$FW_HOME"; mkdir -p "$DIR/lagmarks"
NOW=$(date '+%Y-%m-%d %H:%M:%S'); F="$DIR/lagmarks/lag-$(date '+%Y-%m-%d_%H%M%S').txt"
echo "$NOW ${1:-user marked lag}" >> "$DIR/marks.log"
osascript -e 'display notification "Capturing this lag moment…" with title "FreezeWatch"' >/dev/null 2>&1
{
  echo "=== LAG MARK $NOW  (note: ${1:-none})"
  echo "uptime: $(uptime)"
  echo; echo "=== CPU right now (2 samples, 1 s apart)"; tl 20 top -l 2 -s 1 -o cpu -n 30 -stats pid,command,cpu,mem,threads,state | awk '/^PID/{n++} n==2'
  echo; echo "=== memory footprint top 30 (includes GPU buffers)"; tl 20 top -l 1 -o mem -n 30 -stats pid,command,mem | awk '/^PID/{f=1} f'
  echo; echo "=== GPU"; tl 8 /usr/sbin/ioreg -r -d 1 -c IOAccelerator | grep -oE '"(Device Utilization %|Renderer Utilization %|Tiler Utilization %|In use system memory|Alloc system memory|recoveryCount)"=[0-9]+'
  echo; echo "=== windows per app"; tl 15 osascript -l JavaScript "$FW_SCRIPTS/fw_windows.js"
  echo; echo "=== memory / swap"; vm_stat; sysctl vm.swapusage
  echo; echo "=== thermal"; pmset -g therm
  echo; echo "=== screen-capture clients (last 3 min)"
  tl 30 /usr/bin/log show --last 3m --style compact --predicate 'eventMessage CONTAINS "SCContentFilter" OR eventMessage CONTAINS "SCStream"' | awk '{split($4,a,"["); print a[1]}' | sort | uniq -c | sort -rn | head
  echo; echo "=== Apple Intelligence requests (last 3 min)"
  tl 30 /usr/bin/log show --last 3m --style compact --predicate 'process == "modelmanagerd" AND eventMessage CONTAINS "useCaseIdentifier"' | grep -oE 'useCaseIdentifier: [A-Za-z0-9._-]+' | sort | uniq -c | sort -rn
  echo; echo "=== busiest log writers (last 1 min) = what the system is busy doing"
  tl 40 /usr/bin/log show --last 1m --style compact | awk '{split($4,a,"["); print a[1]}' | sort | uniq -c | sort -rn | head -20
  echo; echo "=== WindowServer, Dock, WindowManager, kernel errors/faults (last 3 min)"
  tl 40 /usr/bin/log show --last 3m --style compact --predicate '(process == "WindowServer" OR process == "Dock" OR process == "WindowManager" OR process == "kernel") AND (messageType == error OR messageType == fault)' | cut -c1-260 | tail -200
} > "$F" 2>&1
osascript -e 'display notification "Lag moment saved in ~/Library/FreezeWatch/lagmarks" with title "FreezeWatch"' >/dev/null 2>&1
