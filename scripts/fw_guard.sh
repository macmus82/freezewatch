#!/bin/bash
# FreezeWatch guard. Runs every 10 minutes through launchd (local.freezewatch.guard). It only slows things down.
# Heavy macOS background services (photo analysis, Spotlight, Siri suggestions) go to background priority when they use
# 10% CPU or more, so they always give way to what you are doing. Nothing is restarted or quit. Only processes you own can
# be changed; system-owned ones are logged. Your own apps are never touched. Actions are written to guard.log.
. "$(dirname "$0")/fw_common.sh"
DIR="$FW_HOME"; LOG="$DIR/guard.log"; ST="$DIR/.guard_throttled"; mkdir -p "$DIR"; touch "$ST"
BG="mediaanalysisd photoanalysisd corespotlightd mdworker_shared spotlightknowledged spotlightknowledged.updater biomesyncd siriactionsd intelligencecontextd suggestd knowledge-agent duetexpertd triald hybridsearchd ANECompilerService"
ROOTWATCH="XprotectService syspolicyd coreduetd modelcatalogd backupd softwareupdated mds_stores TGOnDeviceInferenceProviderService"
say() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }
ME=$(id -un); SINCE=$(date -v-10M '+%Y-%m-%d %H:%M')
# Per process over the last 10 logged minutes: "pid,average,peak"
CPU=$(cat "$DIR"/procs-*.csv 2>/dev/null | awk -F, -v s="$SINCE" '$1>=s {t[$2]+=$4; if($4>m[$2]) m[$2]=$4; if(!($1 in M)){M[$1]=1; N++}} END{for(p in t) printf "%s,%d,%d\n", p, t[p]/(N?N:1), m[p]}')

# 1. Slow down hungry background services, once per process.
for n in $BG; do
  for p in $(pgrep -f "/${n}( |\$)"); do
    read -r c pk < <(awk -F, -v p="$p" '$1==p{print $2, $3; exit}' <<<"$CPU"); { [ "${c:-0}" -ge 10 ] || [ "${pk:-0}" -ge 25 ]; } || continue
    grep -qx "$p" "$ST" && continue
    [ "$(ps -o user= -p "$p" | tr -d ' ')" = "$ME" ] || continue
    if taskpolicy -b -p "$p" 2>/dev/null; then renice 15 -p "$p" >/dev/null 2>&1; echo "$p" >> "$ST"; say "THROTTLED $n pid $p (avg ${c}%, peak ${pk}% CPU over 10 min) -> background priority"
    else say "could not throttle $n pid $p (${c}% CPU)"; fi
  done
done
# Forget processes that are gone.
awk 'NF' "$ST" | while read -r p; do kill -0 "$p" 2>/dev/null && echo "$p"; done > "$ST.new"; mv "$ST.new" "$ST"

# 2. System-owned services that compete heavily: log only (changing them needs admin rights), at most every 30 min each.
for n in $ROOTWATCH; do p=$(pgrep -f "/${n}( |\$)" | head -1); [ -z "$p" ] && continue
  read -r c pk < <(awk -F, -v p="$p" '$1==p{print $2, $3; exit}' <<<"$CPU"); [ "${pk:-0}" -ge 25 ] || continue
  L="$DIR/.guard_note_$n"; if [ "$(age_of "$L")" -ge 1800 ]; then touch "$L"; say "NOTE $n (system service, pid $p) at ${c}% CPU, cannot throttle without admin rights"; fi
done

# 3. Remember how big each app in FW_APPS is right after it starts: the baseline for its growth limit.
while IFS='|' read -r app age mb grow args port <&3; do [ -z "$grow" ] && continue
  mp=$(pgrep -x "$app" | head -1); [ -z "$mp" ] && continue
  B=$(app_base_file "$app"); [ -f "$B" ] && [ "$(cut -d' ' -f1 "$B")" = "$mp" ] && continue
  echo "$mp $(app_mb "$app")" > "$B"; say "baseline $app pid $mp = $(cut -d' ' -f2 "$B") MB"
done 3<<<"$FW_APPS"
exit 0
