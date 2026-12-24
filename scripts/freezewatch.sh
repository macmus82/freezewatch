#!/bin/bash
# FreezeWatch sampler. Runs every minute through launchd (local.freezewatch) and pinpoints what drags the Mac down.
#   vitals-DAY.log   one line per run: load, memory, WindowServer, audio, stall signs
#   procs-DAY.csv    CPU per process since the last run, and memory, top 25
#   windows-DAY.log  number of windows per app (finds window leaks)
#   mem-, gpu-, stage-DAY   every 5 minutes: memory footprint, GPU, Stage Manager switch times
#   snapshots/       details, saved when a real stall is building
# Read them with: fw_report.sh [hours]
#
# launchd must run this as ProcessType Standard. As Background, macOS throttles the probe below and it reads 2-4x too slow.
. "$(dirname "$0")/fw_common.sh"
DIR="$FW_HOME"; SNAP="$DIR/snapshots"; mkdir -p "$SNAP"
NOW=$(date '+%Y-%m-%d %H:%M:%S'); MIN=${NOW:0:16}; DAY=${NOW:0:10}; TS=$(date +%s); BOOT=$(boot_epoch)
VITALS="$DIR/vitals-$DAY.log"; PROCS="$DIR/procs-$DAY.csv"; WINS="$DIR/windows-$DAY.log"
SLICE=$(mktemp "${TMPDIR:-/tmp}/freezewatch.XXXXXX") || exit 1; trap 'rm -f "$SLICE"' EXIT

# --- 1. CPU per process
STATE="$DIR/.cpu_state"
ps -axo pid=,time=,rss=,comm= | awk -v ts="$TS" -v boot="$BOOT" -v min="$MIN" -v state="$STATE" -v out="$STATE.new" -f "$FW_SCRIPTS/fw_procs.awk" \
  | sort -t, -k4 -rn | head -25 >> "$PROCS"
mv "$STATE.new" "$STATE"

# --- 2. Windows per app. Timing the call is also the responsiveness probe: WindowServer has to answer it.
T0=$(now_ms); WC=$(tl 15 osascript -l JavaScript "$FW_SCRIPTS/fw_windows.js" compact); PROBE=$(( $(now_ms) - T0 ))
if [ -n "$WC" ]; then echo "$MIN $WC" >> "$WINS"; else PROBE=15000; fi
WSMS=$(sed -nE 's/.* cg_ms=([0-9]+).*/\1/p' <<<"$WC")

# --- 3. System log since the last run. Slices are back to back: nothing is counted twice, and a late run loses nothing.
#        A slice never covers more than 5 minutes; anything older is reported as missed (logmiss) instead of hidden.
CUR="$DIR/.log_cursor"; END=$(( TS - 2 )); START=$(cat "$CUR" 2>/dev/null); case "$START" in ''|*[!0-9]*) START=$(( END - 60 ));; esac
[ "$START" -ge "$END" ] && START=$(( END - 1 ))
LOGMISS=0; [ $(( END - START )) -gt 300 ] && { LOGMISS=$(( END - START - 300 )); START=$(( END - 300 )); }
LOGSEC=$(( END - START ))
if tl 40 $LOW /usr/bin/log show --start "@$START" --end "@$END" --style compact \
  --predicate '(process == "WindowServer" AND (eventMessage CONTAINS "timed out fence" OR eventMessage CONTAINS "Cursor disabled" OR eventMessage CONTAINS "Could not find display" OR eventMessage CONTAINS "failed to act on a ping")) OR (eventMessage CONTAINS "GPUProcess" AND eventMessage CONTAINS "unresponsive") OR (process == "coreaudiod" AND (eventMessage CONTAINS "Audio IO Overload" OR eventMessage CONTAINS "overload_type")) OR (process == "modelmanagerd" AND eventMessage CONTAINS "useCaseIdentifier") OR (process == "WindowManager" AND category == "activity" AND eventMessage CONTAINS "stageTransition") OR (process == "kernel" AND (messageType == error OR messageType == fault) AND (eventMessage CONTAINS "IOGPU" OR eventMessage CONTAINS "fClientTask"))' > "$SLICE"
then LOGSTATE=ok; echo "$END" > "$CUR"
else LOGSTATE=logshow_timeout; LOGSEC=0; LOGMISS=0; : > "$SLICE"; fi      # the cursor stays, so the next run reads this part again

grep 'stageTransition' "$SLICE" | awk -v open="$DIR/.stage_open" -v out="$DIR/.stage_open.new" -v now="$NOW" "$AWK_EP $(cat "$FW_SCRIPTS/fw_stage.awk")" >> "$DIR/.stage_done"
mv "$DIR/.stage_open.new" "$DIR/.stage_open"
grep -E ' kernel\[' "$SLICE" >> "$DIR/.kernel_faults"
WSLOG=$(grep -vE 'stageTransition| kernel\[' "$SLICE")

FENCE=$(grep -c 'timed out fence' <<<"$WSLOG"); CURSOR=$(grep -c 'Cursor disabled' <<<"$WSLOG")
NODISP=$(grep -c 'Could not find display' <<<"$WSLOG"); PING=$(grep -c 'failed to act on a ping' <<<"$WSLOG")
GPUHANG=$(grep -c 'GPUProcess.*unresponsive' <<<"$WSLOG"); AUDIO=$(grep -c 'Audio IO Overload' <<<"$WSLOG")
# Which app missed its audio deadline, the smallest buffer in use at the time, and the device.
AUDIOAPPS=$(grep 'ClientTimeoutStart' <<<"$WSLOG" | sed -nE 's/.*"HostApplicationDisplayID": ([^,]+),.*/\1/p' | sed 's/^org\.mozilla\./mozilla./' | sort | uniq -c | awk '{printf "%s:%s ", $2, $1}')
AUDIOBUF=$(grep 'ClientTimeoutStart' <<<"$WSLOG" | sed -nE 's/.*"smallest_buffer_frame_size": ([0-9]+).*/\1/p' | sort -n | head -1)
AUDIODEV=$(grep 'ClientTimeoutStart' <<<"$WSLOG" | sed -nE 's/.*"output_device_uid_list": ([^,]+),.*/\1/p' | awk -F: '{print ($3!=""? $3 : $1)}' | sort | uniq -c | sort -rn | head -1 | sed -E 's/^ *[0-9]+ //; s/ /_/g')
# Every overload type (ClientTimeout = an app was late, anything else = device or driver), every client involved, and
# clients whose sample rate is not exactly the device's (clock drift, resampling, glitches).
AUDIOTYPES=$(grep -oE '"overload_type": [A-Za-z]+' <<<"$WSLOG" | sed 's/.*: //' | grep -v 'End$' | sort | uniq -c | awk '{printf "%s:%s ", $2, $1}')
AUDIOCLIENTS=$(grep 'overload_type' <<<"$WSLOG" | grep -oE '(HostApplicationDisplayID"?: |HostApplicationDisplayID_other_client: )[^,]+' | sed -E 's/.*: //; s/^org\.mozilla\./mozilla./; s/^com\.//' | sort | uniq -c | sort -rn | head -6 | awk '{printf "%s:%s ", $2, $1}')
AUDIODRIFT=$(grep 'overload_type' <<<"$WSLOG" | grep -oE 'HostApplicationDisplayID_other_client: [^,]+, sample_rate_other_client: [0-9.]+' | awk -F'[:,] *' '{r=$4+0; if(r>0 && r!=48000 && r!=44100 && r!=96000) print $2"@"int(r)}' | sort -u | head -4 | tr '\n' ' ')
AI=$(grep -c 'useCaseIdentifier' <<<"$WSLOG")
AIUSE=$(grep -oE 'useCaseIdentifier: [A-Za-z0-9._-]+' <<<"$WSLOG" | awk '{print $2}' | sort | uniq -c | sort -rn | head -3 | awk '{printf "%s:%s ", $2, $1}')
# Names of the apps WindowServer could not reach.
PINGPIDS=$(grep -oE 'pid [0-9]+ failed to act' <<<"$WSLOG" | awk '{print $2}' | sort -u | head -8)
PINGAPPS=$(for p in $PINGPIDS; do ps -o comm= -p "$p" 2>/dev/null | sed 's#.*/##; s/ /_/g'; done | sort | uniq -c | awk '{printf "%s:%s ", $2, $1}')

# --- 4. Every 5 minutes: memory footprint (includes GPU buffers, unlike RSS), Stage Manager switches, GPU.
#        Slow growth here over days is the "laggy after a few days" leak.
GPUF=0
if [ "$(age_of "$DIR/.last_mem")" -ge 290 ]; then
  SPAN=$(age_of "$DIR/.last_mem"); [ "$SPAN" -gt 86400 ] && SPAN=300; touch "$DIR/.last_mem"
  # st_* are switch durations in ms. st_slow counts 800 ms and up, st_short the cancelled ones, st_unfinished those that never ended.
  ST=$(sort -k2,2n "$DIR/.stage_done" | awk '$1=="ms"{a[++n]=$2; if($2>=800)sl++} $1=="short"{sh++} $1=="unfinished"{un++}
    END{k=int(n*0.9); if(k<1)k=1; printf "st_n=%d st_med=%d st_p90=%d st_max=%d st_slow=%d st_short=%d st_unfinished=%d", n, (n?a[int((n+1)/2)]:0), (n?a[k]:0), (n?a[n]:0), sl, sh, un}'); : > "$DIR/.stage_done"
  # CPU and age of the apps you listed in FW_WATCH ("label=Process Name", one per line; a * at the end matches a prefix).
  WATCHED=$(printf 'ws=WindowServer\ncoreaudiod=coreaudiod\n%s\n' "$FW_WATCH" | while IFS='=' read -r label name; do [ -z "$name" ] && continue
    printf '%s_cpu=%s ' "$label" "$(ps -Aceo pcpu=,comm= | awk -v n="$name" '{c=$1; $1=""; p=substr($0,2); if(p==n || (n ~ /\*$/ && index(p,substr(n,1,length(n)-1))==1)) t+=c} END{printf "%.0f", t}')"
    [ "$label" = ws ] || [ "$label" = coreaudiod ] || printf '%s_h=%s ' "$label" "$(app_hours "${name/%\*/.*}")"; done)
  SDM=$(tl 8 $LOW system_profiler SPDisplaysDataType | awk '/^ +[A-Za-z0-9]+:$/ {n=$1} /UI Looks like/ {sub(/.*like: /,""); gsub(/ /,""); printf "%s%s,", n, $0}')
  echo "$MIN $ST st_sec=$SPAN ${WATCHED}displays=[${SDM%,}]" >> "$DIR/stage-$DAY.log"

  WL=""; for w in Dock WindowManager ControlCenter SystemUIServer; do p=$(pgrep -x "$w" | head -1); [ -n "$p" ] && WL="$WL -pid $p"; done
  while IFS='=' read -r label name; do [ -z "$name" ] && continue; for p in $(pgrep -f "/${name%\*}[^/]*\.app/"); do WL="$WL -pid $p"; done; done <<<"$FW_WATCH"
  { tl 20 $LOW top -l 1 -o mem -n 25 -stats pid,mem; [ -n "$WL" ] && tl 10 $LOW top -l 1 $WL -stats pid,mem; } | awk '
    /^PID/ { hdr=1; next }
    hdr && NF>=2 && $1 ~ /^[0-9]+$/ { v=$2; sub(/[+-]$/,"",v); u=substr(v,length(v)); n=substr(v,1,length(v)-1)+0
      mb=(u=="G")? n*1024 : (u=="M")? n : (u=="K")? n/1024 : n/1048576; if(!seen[$1]++) printf "%s %d\n", $1, mb }' |
  while read -r pid mb; do n=$(ps -o comm= -p "$pid" 2>/dev/null | sed 's#.*/##; s/,/_/g'); echo "$MIN,$pid,${n:-exited},$mb"; done >> "$DIR/mem-$DAY.csv"

  GPU=$(tl 8 /usr/sbin/ioreg -r -d 1 -c IOAccelerator | grep -oE '"(Alloc system memory|In use system memory|Device Utilization %)"=[0-9]+' | tr '\n' ' ')
  GALLOC=$(sed -nE 's/.*"Alloc system memory"=([0-9]+).*/\1/p' <<<"$GPU"); GUSE=$(sed -nE 's/.*"In use system memory"=([0-9]+).*/\1/p' <<<"$GPU")
  GUTIL=$(sed -nE 's/.*"Device Utilization %"=([0-9]+).*/\1/p' <<<"$GPU")
  KF="$DIR/.kernel_faults"; GPUF=$(grep -c 'IOGPUCommandDescriptor' "$KF"); SURF=$(grep -c 'fClientTask' "$KF"); GRST=$(grep -ciE 'GPU (restart|reset|hang)' "$KF")
  GPUFAPP=$(grep 'IOGPUCommandDescriptor' "$KF" | grep -oE '<[A-Za-z][^>]{1,40}>' | sort | uniq -c | sort -rn | head -2 | awk '{printf "%s:%s ", $2, $1}' | tr -d "<>"); : > "$KF"
  echo "$MIN gpu_alloc_mb=$(( ${GALLOC:-0} / 1048576 )) gpu_inuse_mb=$(( ${GUSE:-0} / 1048576 )) gpu_util=${GUTIL:-0} gpu_faults_5m=${GPUF:-0} surface_orphans_5m=${SURF:-0} gpu_resets_5m=${GRST:-0} fault_apps=[$GPUFAPP] uptime_h=$(uptime_h)" >> "$DIR/gpu-$DAY.log"
fi

# --- 5. Vitals. pv=2 marks the unthrottled probe: ws_ms and wsprobe_ms without it are not comparable.
LOAD=$(sysctl -n vm.loadavg | awk '{print $2"/"$3"/"$4}')
SWAP=$(sysctl -n vm.swapusage | awk '{print $6}')
MEMFREE=$(tl 5 memory_pressure -Q | awk -F': ' '/free percentage/{print $2}')
NOWPROCS=$(grep "^$MIN," "$PROCS")
WS=$(awk -F, '$3=="WindowServer"{c=$4; m=$5} END{printf "%s%%cpu,%sMB", c+0, m+0}' <<<"$NOWPROCS")
CA=$(awk -F, '$3=="coreaudiod"{c=$4} END{print c+0}' <<<"$NOWPROCS")
DISPLAYS=$(tl 8 /usr/sbin/ioreg -c IOMobileFramebufferShim -r -d1 | grep -c '+-o')
TOP3=$(head -3 <<<"$NOWPROCS" | awk -F, '{printf "%s:%s ", $3, $4}')
echo "$NOW load=$LOAD memfree=$MEMFREE swap=$SWAP WS=$WS disp=$DISPLAYS coreaudiod=$CA fence=$FENCE cursor=$CURSOR nodisp=$NODISP ping=$PING gpuhang=$GPUHANG audio=$AUDIO logshow=$LOGSTATE logsec=$LOGSEC logmiss=$LOGMISS pv=2 wsprobe_ms=$PROBE ws_ms=${WSMS:-0} took=$(( $(date +%s) - TS )) ai=$AI top=[$TOP3] unresponsive=[$PINGAPPS] ai_use=[$AIUSE] audio_apps=[${AUDIOAPPS% }] audio_minbuf=${AUDIOBUF:-0} audio_dev=${AUDIODEV:-none} audio_types=[${AUDIOTYPES% }] audio_clients=[${AUDIOCLIENTS% }] audio_drift=[${AUDIODRIFT% }]" >> "$VITALS"

# --- 6. Every hour: settings that affect switching windows and Spaces
if [ "$(age_of "$DIR/.last_state")" -ge 3540 ]; then touch "$DIR/.last_state"
  SM=$(defaults read com.apple.WindowManager GloballyEnabled 2>/dev/null); RMO=$(defaults read com.apple.universalaccess reduceMotion 2>/dev/null)
  RTR=$(defaults read com.apple.universalaccess reduceTransparency 2>/dev/null); SPD=$(defaults read com.apple.spaces spans-displays 2>/dev/null)
  SPX=$(defaults read com.apple.spaces 2>/dev/null); NSP=$(grep -c 'ManagedSpaceID = ' <<<"$SPX"); NMON=$(grep -c '"Display Identifier"' <<<"$SPX")
  FG=$(lsappinfo list 2>/dev/null | grep -c 'type="Foreground"')
  echo "$MIN stage_manager=${SM:-0} reduce_motion=${RMO:-0} reduce_transparency=${RTR:-0} spans_displays=${SPD:-0} space_ids=$NSP monitors_in_spaces_prefs=$NMON displays=$DISPLAYS foreground_apps=$FG uptime_h=$(uptime_h)" >> "$DIR/state-$DAY.log"
fi

# --- 7. Detailed snapshot for real stalls, at most one per 5 minutes. Counts are compared per minute, whatever the slice length.
per_min() { [ "$LOGSEC" -gt 60 ] && echo $(( $1 * 60 / LOGSEC )) || echo "$1"; }
TRIGGER=0
[ "$(per_min "$FENCE")" -ge 30 ] && TRIGGER=1; [ "$(per_min "$CURSOR")" -ge 20 ] && TRIGGER=1; [ "$GPUHANG" -ge 1 ] && TRIGGER=1
[ "$(per_min "$NODISP")" -ge 20 ] && TRIGGER=1; [ "${CA%.*}" -ge 80 ] && TRIGGER=1; [ "$(per_min "$AUDIO")" -ge 100 ] && TRIGGER=1
[ "$LOGSTATE" = logshow_timeout ] && TRIGGER=1; [ "$PROBE" -ge 3000 ] && TRIGGER=1; [ "${GPUF:-0}" -ge 5 ] && TRIGGER=1
if [ "$TRIGGER" -eq 1 ] && [ "$(age_of "$DIR/.last_snapshot")" -ge 300 ]; then
  touch "$DIR/.last_snapshot"; F="$SNAP/snap-$(date '+%Y-%m-%d_%H%M%S').txt"
  {
    echo "=== FreezeWatch snapshot $NOW"
    echo "trigger: fence=$FENCE cursor=$CURSOR nodisp=$NODISP gpuhang=$GPUHANG coreaudiod=$CA logshow=$LOGSTATE (log covers $LOGSEC s)"
    echo "unresponsive apps: $PINGAPPS"
    echo "audio overloads: $AUDIO by [$AUDIOAPPS] smallest buffer ${AUDIOBUF:-?} frames on ${AUDIODEV:-?}"
    echo; echo "=== CPU since the last run (exact)"; echo "$NOWPROCS"
    echo; echo "=== windows per app"; tl 15 osascript -l JavaScript "$FW_SCRIPTS/fw_windows.js"
    echo; echo "=== memory"; vm_stat; sysctl vm.swapusage
    echo; echo "=== screen-capture clients (last 2 min)"
    tl 25 $LOW /usr/bin/log show --last 2m --style compact --predicate 'eventMessage CONTAINS "SCContentFilter" OR eventMessage CONTAINS "SCStream"' \
      | awk '{split($4,a,"["); print a[1]}' | sort | uniq -c | sort -rn | head
    echo; echo "=== WindowServer stall lines"; head -60 <<<"$WSLOG"
    echo; echo "=== WindowServer and kernel errors (last 2 min)"
    tl 30 $LOW /usr/bin/log show --last 2m --style compact --predicate '(process == "WindowServer" OR process == "kernel") AND (messageType == error OR messageType == fault)' | tail -150
  } > "$F" 2>&1
fi

# --- 8. Housekeeping
find "$DIR" -maxdepth 1 \( -name 'vitals-*.log' -o -name 'procs-*.csv' -o -name 'windows-*.log' -o -name 'mem-*.csv' -o -name 'gpu-*.log' -o -name 'state-*.log' -o -name 'stage-*.log' \) -mtime +"$FW_KEEP_DAYS" -delete 2>/dev/null
find "$SNAP" -name 'snap-*.txt' -mtime +"$FW_KEEP_DAYS" -delete 2>/dev/null
[ -d "$DIR/lagmarks" ] && find "$DIR/lagmarks" -name 'lag-*.txt' -mtime +30 -delete 2>/dev/null
exit 0
