#!/bin/bash
# FreezeWatch maintenance. Runs twice a day through launchd (local.freezewatch.maint).
# Restarts background macOS components that the last 12 hours of logs tie to a slow GUI, and only from a list of ones macOS
# starts again by itself. It never quits your apps, except the ones you list in FW_APPS. It waits until you have been away
# for 10 minutes and gives up after 3 hours. Every decision goes to maint.log.
#
# Dock and WindowManager (Stage Manager) are deliberately NOT restarted: over two dozen logged restarts did not make the GUI
# any faster. They are only reported.
#
# FW_DRYRUN=1 fw_maint.sh shows what it would do and changes nothing.
. "$(dirname "$0")/fw_common.sh"
DIR="$FW_HOME"; LOG="$DIR/maint.log"; mkdir -p "$DIR"; HOURS=12; DRY=${FW_DRYRUN:-0}
W=$(mktemp -d "${TMPDIR:-/tmp}/freezewatch.XXXXXX") || exit 1; trap 'rm -rf "$W"' EXIT
# component:memory limit in MB
ALLOW="ControlCenter:400 SystemUIServer:200 NotificationCenter:400 MenuBarAgent:300
TGOnDeviceInferenceProviderService:900 textunderstandingd:400 nsattributedstringagent:200 intelligencecontextd:400
suggestd:500 siriactionsd:500 biomesyncd:400 mediaanalysisd:1000 photoanalysisd:1000 spotlightknowledged:600
universalaccessd:200 AXVisualSupportAgent:300 CursorUIViewService:200"
REPORT_ONLY="Dock:400 WindowManager:250"
pid_of() { pgrep -f "/${1}( |\$)" | head -1; }
say() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }
idle() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print int($NF/1000000000); exit}'; }
cpu_over() { local p a b; p=$(pid_of "$1"); [ -z "$p" ] && { echo 0; return; }
  a=$(ps -o time= -p "$p"); sleep "$2"; b=$(ps -o time= -p "$p")
  awk -v a="$a" -v b="$b" -v s="$2" 'function t(x, d,y,n,z){d=0; if(index(x,"-")){split(x,z,"-"); d=z[1]; x=z[2]} n=split(x,y,":"); return n==3? d*86400+y[1]*3600+y[2]*60+y[3] : d*86400+y[1]*60+y[2]} BEGIN{printf "%.0f", (t(b)-t(a))*100/s}'; }
fp_mb() { local p; p=$(pid_of "$1"); [ -z "$p" ] && { echo 0; return; }
  tl 10 top -l 1 -pid "$p" -stats mem | awk '/^MEM/{f=1; next} f{v=$1; sub(/[+-]$/,"",v); u=substr(v,length(v)); n=substr(v,1,length(v)-1)+0; print int(u=="G"? n*1024 : u=="M"? n : u=="K"? n/1024 : 0); exit}'; }
probe() { local t0; t0=$(now_ms); tl 15 osascript -l JavaScript "$FW_SCRIPTS/fw_windows.js" compact >/dev/null; echo $(( $(now_ms) - t0 )); }
SECS=30; [ "$DRY" = 1 ] && SECS=5

# 1. Wait until you are away.
if [ "$DRY" != 1 ]; then
  for i in $(seq 1 90); do [ "$(idle)" -ge 600 ] && break; sleep 120; done
  [ "$(idle)" -ge 600 ] || { say "SKIPPED: user active for 3 h, nothing restarted"; exit 0; }
fi

# 2. Evidence from the last 12 hours.
SINCE=$(date -v-"$HOURS"H '+%Y-%m-%d %H:%M')
cat "$DIR"/vitals-*.log 2>/dev/null | awk -v s="$SINCE" "$AWK_SCORE"' {m=$1" "substr($2,1,5); if(m>=s) print m"|"score(0)}' > "$W/score"
STALLMIN=$(awk -F'|' '$2>=20' "$W/score" | wc -l | tr -d ' ')
# CPU during stall minutes against calm minutes, per process name (means something from 10 stall minutes up)
awk -F'|' 'NR==FNR{sc[$1]=$2; next} {split($0,f,","); m=f[1]; if(!(m in sc)) next; b=(sc[m]>=20); c[f[3],b]+=f[4]; seen[f[3]]++}
  END{for(m in sc){if(sc[m]>=20)B++; else G++} for(n in seen) if(seen[n]>=0.1*(B+G)){g=(G?c[n,0]/G:0); s=(B?c[n,1]/B:0); printf "%s|%.1f|%.1f|%.1f\n", n, g, s, (g>0.5? s/g : s)}}' \
  "$W/score" <(cat "$DIR"/procs-*.csv 2>/dev/null | awk -F, -v s="$SINCE" '$1>=s') > "$W/ratio"
# How often WindowServer could not reach each process
cat "$DIR"/vitals-*.log 2>/dev/null | awk -v s="$SINCE" '{m=$1" "substr($2,1,5); if(m<s || index($0,"unresponsive=[")==0) next; l=$0; sub(/.*unresponsive=\[/,"",l); sub(/\].*/,"",l); n=split(l,a," "); for(i=1;i<=n;i++){split(a[i],b,":"); c[b[1]]+=b[2]}} END{for(k in c) print k"|"c[k]}' > "$W/unresp"

BEFORE_CPU=$(cpu_over WindowServer $SECS); BEFORE_P=$(probe)
# For the log only: WindowServer's answer time over the last 3 hours against the best 3 hours since the Mac started.
BOOTS=$(date -r "$(boot_epoch)" '+%Y %m %d %H %M %S')
DEGR=$(cat "$DIR"/vitals-*.log 2>/dev/null | grep ' pv=2 ' | awk -v bs="$BOOTS" "$AWK_EP"'
  function med(arr,n,  i,j,t){ for(i=1;i<=n;i++) for(j=i+1;j<=n;j++) if(arr[j]<arr[i]){t=arr[i];arr[i]=arr[j];arr[j]=t}; return arr[int((n+1)/2)] }
  BEGIN{split(bs,q," "); b=ep(q[1],q[2],q[3],q[4],q[5],q[6])}
  { v=""; for(i=3;i<=NF;i++){split($i,kv,"="); if(kv[1]=="ws_ms") v=kv[2]} if(v==""||v==0) next
    split($1,d,"-"); split($2,t,":"); e=ep(d[1],d[2],d[3],t[1],t[2],t[3]); if(e<b) next
    blk=int((e-b)/10800); n[blk]++; x[blk,n[blk]]=v+0; if(blk>mx) mx=blk; L[++nl]=v+0 }
  END{ if(nl<120) exit; best=-1; for(k=0;k<mx;k++){ if(n[k]<30) continue; delete a; for(i=1;i<=n[k];i++) a[i]=x[k,i]; m=med(a,n[k]); if(best<0||m<best) best=m }
    if(best<0) exit; delete a; c=0; for(i=(nl>180? nl-179 : 1); i<=nl; i++) a[++c]=L[i]; last=med(a,c)
    if(last>=1.5*best && last-best>=20) printf "GUI answer time: best %d ms since boot, last 3 h %d ms", best, last }')

# 3. Decide per component.
DID=""; WHY=""; NOTE=""
for entry in $ALLOW $REPORT_ONLY; do
  n=${entry%%:*}; lim=${entry##*:}; P=$(pid_of "$n"); [ -z "$P" ] && continue
  reason=""
  r=$(awk -F'|' -v n="$n" '$1==n{print $4" "$3; exit}' "$W/ratio"); ratio=${r%% *}; scpu=${r##* }
  if [ "$STALLMIN" -ge 10 ] && [ -n "$r" ] && awk -v x="$ratio" -v y="$scpu" 'BEGIN{exit !(x>=3 && y>=2)}'; then reason="${ratio}x CPU during stalls"; fi
  u=$(awk -F'|' -v n="$n" '$1==n{print $2; exit}' "$W/unresp")
  [ "${u:-0}" -ge 20 ] && reason="${reason:+$reason, }WindowServer could not reach it ${u}x"
  fp=$(fp_mb "$n"); [ "${fp:-0}" -ge "$lim" ] && reason="${reason:+$reason, }memory ${fp}MB (limit ${lim})"
  [ -z "$reason" ] && continue
  case " $REPORT_ONLY " in *" $entry "*) NOTE="$NOTE $n: $reason (never restarted automatically);"; continue;; esac
  if [ "$DRY" = 1 ]; then DID="$DID $n"; WHY="$WHY | $n: $reason"
  elif kill "$P" 2>/dev/null; then DID="$DID $n"; WHY="$WHY | $n: $reason"
  else WHY="$WHY | $n: wanted ($reason) but could not restart"; fi
done

# 4. The apps you listed in FW_APPS: "name|max hours|max MB|max growth MB|open arguments|port", see config.example.sh.
#    A polite quit, then reopened in the background the way it was started. Never inside FW_QUIET, never one in FW_NEVER.
relaunch() { local app="$1" args="$2"; set -f
  case "$args" in "") /usr/bin/open -ga "$app";; *) /usr/bin/open -g -n -a "$app" --args $args;; esac; set +f; }   # split on spaces, never evaluated
while IFS='|' read -r app maxh maxmb maxgrow args port <&3; do [ -z "$app" ] && continue
  if never_touch "$app"; then WHY="$WHY | $app: in FW_NEVER, skipped"; continue; fi
  mp=$(pgrep -x "$app" | head -1); [ -z "$mp" ] && continue
  now=$(app_mb "$app"); why=""; B=$(app_base_file "$app")
  [ -n "$maxh" ] && { h=$(app_hours "$app"); [ "$h" -ge "$maxh" ] && why="running ${h} h"; }
  [ -n "$maxmb" ] && [ "$now" -ge "$maxmb" ] && why="${why:+$why, }footprint ${now} MB"
  if [ -n "$maxgrow" ]; then bpid=""; bmb=0; [ -f "$B" ] && read -r bpid bmb < "$B"
    if [ "$bpid" != "$mp" ]; then echo "$mp $now" > "$B"
    elif [ $(( now - bmb )) -ge "$maxgrow" ] || { [ "$now" -ge 1500 ] && [ "$now" -ge $(( bmb * 2 )) ]; }; then why="${why:+$why, }grew ${bmb}->${now} MB"; fi; fi
  [ -z "$why" ] && continue
  if [ "$DRY" = 1 ]; then DID="$DID $app"; WHY="$WHY | $app: $why, would restart"; continue; fi
  if quiet_now; then WHY="$WHY | $app: $why, restart deferred (quiet hours)"; continue; fi
  [ "$args" = same ] && args=$(ps -o args= -p "$mp" | sed -E 's#^.*/Contents/MacOS/[^ ]+ ?##')
  osascript -e 'on run a' -e 'tell application (item 1 of a) to quit' -e 'end run' "$app" >/dev/null 2>&1
  for i in 1 2 3 4 5 6; do pgrep -x "$app" >/dev/null || break; sleep 5; done
  if pgrep -x "$app" >/dev/null; then WHY="$WHY | $app: $why, quit did not complete, left running"; continue; fi
  relaunch "$app" "$args"; sleep 30; np=$(pgrep -x "$app" | head -1)
  if [ -z "$np" ]; then WHY="$WHY | $app: $why, quit but WARNING did not reopen"; continue; fi
  new=$(app_mb "$app"); [ -n "$maxgrow" ] && echo "$np $new" > "$B"; extra=""
  [ -n "$port" ] && { lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1 && extra=", port $port ok" || extra=", WARNING port $port NOT listening"; }
  DID="$DID $app"; WHY="$WHY | $app: $why, restarted -> ${new} MB${extra}"
done 3<<<"$FW_APPS"
[ -n "$DID" ] && [ "$DRY" != 1 ] && sleep 30
AFTER_CPU=$(cpu_over WindowServer $SECS); AFTER_P=$(probe)

# 5. Things only you can fix.
CA=$(cpu_over coreaudiod 5); [ "$CA" -ge 80 ] && NOTE="$NOTE coreaudiod stuck at ${CA}% (fix: sudo killall coreaudiod);"
APPS=$(awk -F'|' '$4>=3 && $3>=5 {print $1"("$4"x)"}' "$W/ratio" | grep -vE "^($(echo $ALLOW $REPORT_ONLY | sed -E 's/:[0-9]+//g; s/ /|/g'))\(" | head -5 | tr '\n' ' ')
[ -n "$APPS" ] && NOTE="$NOTE apps tracking stalls (not touched): $APPS;"
[ "$DRY" = 1 ] && DID="DRYRUN would restart:$DID"
say "stall_min_${HOURS}h=$STALLMIN degradation=[${DEGR:-none}] restarted=[${DID# }] WindowServer cpu ${BEFORE_CPU}%->${AFTER_CPU}% probe ${BEFORE_P}->${AFTER_P}ms${WHY:+ reasons:${WHY}}${NOTE:+ notes:${NOTE}}"
[ "$DRY" = 1 ] && tail -1 "$LOG"
exit 0
