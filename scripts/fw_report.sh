#!/bin/bash
# FreezeWatch report: ranks which processes track GUI stalls and which ones grow over time.
# Usage: fw_report.sh [hours=24]
. "$(dirname "$0")/fw_common.sh"
H=${1:-24}; DIR="$FW_HOME"
W=$(mktemp -d "${TMPDIR:-/tmp}/freezewatch.XXXXXX") || exit 1; trap 'rm -rf "$W"' EXIT
SINCE=$(date -v-"$H"H '+%Y-%m-%d %H:%M')
BOOT=$(boot_epoch); BOOTS=$(date -r "$BOOT" '+%Y-%m-%d %H:%M')
echo "FreezeWatch report: last $H h (since $SINCE), Mac up since $BOOTS"
echo

# Stall score per minute = fence + cursor + ping + 50*gpuhang (+100 when the log could not be read)
cat "$DIR"/vitals-*.log 2>/dev/null | awk -v s="$SINCE" "$AWK_SCORE"'{m=$1" "substr($2,1,5); if(m>=s) print m, score(1)}' > "$W/score"
TOT=$(wc -l < "$W/score" | tr -d ' '); BAD=$(awk '$3>=20' "$W/score" | wc -l | tr -d ' ')
echo "Minutes logged: $TOT | stall minutes (score >= 20): $BAD"
echo "Worst hours (sum of stall score):"
awk '{h=$1" "substr($2,1,2)":00"; s[h]+=$3} END{for(k in s) if(s[k]>0) print s[k], k}' "$W/score" | sort -rn | head -6 | awk '{printf "  %-17s %6d\n", $2" "$3, $1}'
echo

echo "=== SUSPECTS: CPU during stall minutes vs calm minutes (processes on >=10% of minutes)"
cat "$DIR"/procs-*.csv 2>/dev/null | awk -F, -v s="$SINCE" '$1>=s' > "$W/procs"
awk 'NR==FNR{score[$1" "$2]=$3; next}
  { split($0,f,","); m=f[1]; if(!(m in score)) next; n=f[3]; cpu[n, (score[m]>=20)]+=f[4]; seen[n]++ }
  END{ for (m in score) { if (score[m]>=20) B++; else G++ }
       for (n in seen) if (seen[n] >= 0.1*(B+G)) { b=(B? cpu[n,1]/B:0); g=(G? cpu[n,0]/G:0); printf "%-34s calm=%6.1f%%  stall=%6.1f%%  ratio=%5.1fx  minutes=%d\n", n, g, b, (g>0.5? b/g : b), seen[n] } }' \
  "$W/score" "$W/procs" | sort -t= -k4 -rn | head -15
echo

echo "=== HEAVIEST CPU users overall (average % across all logged minutes)"
awk -F, '{c[$3]+=$4; if(!($1 in M)){M[$1]=1; T++}} END{for(n in c) printf "%7.1f%%  %s\n", c[n]/T, n}' "$W/procs" | sort -rn | head -12
echo

echo "=== MEMORY GROWTH since first seen (possible leaks, >=100 MB growth)"
awk -F, '{k=$2"|"$3; if(!(k in first)){first[k]=$5; ft[k]=$1} last[k]=$5; lt[k]=$1}
  END{for(k in first){g=last[k]-first[k]; if(g>=100){split(k,p,"|"); printf "%+7d MB  %-30s pid %-6s %s -> %s (%d -> %d MB)\n", g, p[2], p[1], ft[k], lt[k], first[k], last[k]}}}' "$W/procs" | sort -rn | head -10
echo

echo "=== MEMORY FOOTPRINT GROWTH incl. GPU buffers (same process, since it was first logged; >=150 MB)"
cat "$DIR"/mem-*.csv 2>/dev/null | awk -F, '{k=$2"|"$3; if(!(k in f)){f[k]=$4; ft[k]=$1} l[k]=$4; lt[k]=$1}
  END{for(k in f){g=l[k]-f[k]; if(g>=150){split(k,p,"|"); printf "%+7d MB  %-28s pid %-6s %s (%d MB) -> %s (%d MB)\n", g, p[2], p[1], ft[k], f[k], lt[k], l[k]}}}' | sort -rn | head -10
echo "  biggest footprints now:"; ls -t "$DIR"/mem-*.csv 2>/dev/null | head -1 | xargs tail -25 2>/dev/null | sort -t, -k4 -rn | head -8 | awk -F, '{printf "    %6d MB  %s\n", $4, $3}'
echo

echo "=== GPU MEMORY vs UPTIME (one sample per 6 h; steady climb = graphics memory leak)"
cat "$DIR"/gpu-*.log 2>/dev/null | awk '{h=substr($2,1,2); k=$1" "sprintf("%02d",int(h/6)*6)":00"; if(!(k in n)) o[++N]=k; n[k]++; for(i=3;i<=NF;i++){split($i,kv,"="); v[kv[1]]=kv[2]} al[k]+=v["gpu_alloc_mb"]; iu[k]+=v["gpu_inuse_mb"]; gf[k]+=v["gpu_faults_5m"]; so[k]+=v["surface_orphans_5m"]; gr[k]+=v["gpu_resets_5m"]; up[k]=v["uptime_h"]; delete v} END{for(i=1;i<=N;i++){k=o[i]; printf "  %s  uptime %3sh  GPU alloc avg %6d MB  in use %5d MB  GPU faults %4d  orphaned surfaces %4d  GPU resets %d\n", k, up[k], al[k]/n[k], iu[k]/n[k], gf[k], so[k], gr[k]}}' | tail -16
echo "  apps causing GPU faults:"; cat "$DIR"/gpu-*.log 2>/dev/null | grep -oE 'fault_apps=\[[^]]*\]' | sed -E 's/fault_apps=\[//; s/\]//' | tr ' ' '\n' | awk -F: 'NF==2{c[$1]+=$2} END{for(k in c) printf "    %5d  %s\n", c[k], k}' | sort -rn | head -5
echo

echo "=== GUI RESPONSIVENESS (WindowServer probe, ms; median and worst per 3 h; rising medians over days = degradation)"
cat "$DIR"/vitals-*.log 2>/dev/null | awk -v s="$SINCE" '{m=$1" "substr($2,1,5); if(m<s || index($0,"wsprobe_ms=")==0 || index($0," pv=2 ")==0) next
  for(i=3;i<=NF;i++){split($i,kv,"="); if(kv[1]=="wsprobe_ms") v=kv[2]; if(kv[1]=="WS") {split(kv[2],w,"%"); c=w[1]}}
  k=$1" "sprintf("%02d",int(substr($2,1,2)/3)*3)":00"; print k"|"v"|"c}' | sort | awk -F'|' '{k=$1; if(k!=p && p!=""){out()} p=k; a[++n]=$2; cs+=$3} END{if(n) out(); else print "  no samples from this version yet"}
  function out(  i,j,t,med,mx){ for(i=1;i<=n;i++) for(j=i+1;j<=n;j++) if(a[j]<a[i]){t=a[i];a[i]=a[j];a[j]=t}; med=a[int((n+1)/2)]; mx=a[n]; printf "  %-16s median=%5d ms  worst=%6d ms  WindowServer avg=%3.0f%%  (%d samples)\n", p, med, mx, cs/n, n; delete a; n=0; cs=0 }'
echo

echo "=== TRENDS OVER UPTIME (per 6 h since boot; what grows here is what a restart 'fixes')"
BOOTS=$(date -r "$BOOT" '+%Y %m %d %H %M %S')
cat "$DIR"/vitals-*.log 2>/dev/null | awk -v bs="$BOOTS" "$AWK_EP"' BEGIN{split(bs,q," "); b=ep(q[1],q[2],q[3],q[4],q[5],q[6])} { split($1,d,"-"); split($2,t,":"); e=ep(d[1],d[2],d[3],t[1],t[2],t[3]); if(e<b) next; blk=int((e-b)/21600)
  ws=""; c=""; for(i=3;i<=NF;i++){split($i,kv,"="); if(kv[1]=="ws_ms" && index($0," pv=2 ")) ws=kv[2]; if(kv[1]=="WS"){split(kv[2],w,"%"); c=w[1]}}
  if(ws!="") {n[blk]++; v[blk,n[blk]]=ws+0} if(c!=""){cs[blk]+=c; cn[blk]++} if(blk>mx) mx=blk }
  END{ for(k=0;k<=mx;k++){ if(!cn[k]) continue; m=n[k]; for(i=1;i<=m;i++) a[i]=v[k,i]; for(i=1;i<=m;i++) for(j=i+1;j<=m;j++) if(a[j]<a[i]){x=a[i];a[i]=a[j];a[j]=x}
    printf "  uptime %3d-%3dh  WindowServer answer median %s ms  CPU avg %3.0f%%\n", k*6, k*6+6, (m? a[int((m+1)/2)] : "n/a"), cs[k]/cn[k]; delete a } }'
echo "  processes whose CPU keeps rising (avg % in first vs last 6 h of this boot's data, >= +3 points):"
cat "$DIR"/procs-*.csv 2>/dev/null | awk -F, -v bs="$BOOTS" "$AWK_EP"' BEGIN{split(bs,q," "); b=ep(q[1],q[2],q[3],q[4],q[5],q[6])} { split($1,d,/[- :]/); e=ep(d[1],d[2],d[3],d[4],d[5],0); if(e<b) next; blk=int((e-b)/21600); if(!(blk in seenb)){seenb[blk]=1; if(blk<lo||lo=="") lo=blk; if(blk>hi) hi=blk}
  key=blk SUBSEP $3; s[key]+=$4; M[blk,$1]=1 }
  END{ for(k in M){split(k,q,SUBSEP); N[q[1]]++} if(hi<=lo){print "    (need at least 12 h of data)"; exit}
    for(k in s){split(k,q,SUBSEP); if(q[1]==lo) f[q[2]]=s[k]/N[lo]; if(q[1]==hi) l[q[2]]=s[k]/N[hi]}
    for(p in l){ g=l[p]-f[p]; if(g>=3) printf "    %+5.1f pts  %s (%.1f%% -> %.1f%%)\n", g, p, f[p], l[p] } }' | sort -rn | head -8
echo "  memory footprint growth over this boot (first vs last sample, same process, >= 200 MB):"
cat "$DIR"/mem-*.csv 2>/dev/null | awk -F, -v bs="$BOOTS" "$AWK_EP"' BEGIN{split(bs,q," "); b=ep(q[1],q[2],q[3],q[4],q[5],q[6])} { split($1,d,/[- :]/); e=ep(d[1],d[2],d[3],d[4],d[5],0); if(e<b) next; k=$2"|"$3; if(!(k in f)){f[k]=$4; ft[k]=$1} l[k]=$4; lt[k]=$1 }
  END{ for(k in f){g=l[k]-f[k]; if(g>=200){split(k,p,"|"); printf "    %+6d MB  %s  (%s %d MB -> %s %d MB)\n", g, p[2], ft[k], f[k], lt[k], l[k]}} }' | sort -rn | head -8
echo

echo "=== WINDOWSERVER ANSWER TIME (ms, measured inside the call, no script start-up; per 3 h; this is the number to watch)"
cat "$DIR"/vitals-*.log 2>/dev/null | awk -v s="$SINCE" '{m=$1" "substr($2,1,5); if(m<s || index($0," ws_ms=")==0 || index($0," pv=2 ")==0) next; v=""
  for(i=3;i<=NF;i++){split($i,kv,"="); if(kv[1]=="ws_ms") v=kv[2]} if(v=="") next
  print $1" "sprintf("%02d",int(substr($2,1,2)/3)*3)":00|"v}' | sort | awk -F'|' '{if($1!=p && p!="") out(); p=$1; a[++n]=$2+0} END{if(n) out(); else print "  no samples from this version yet"}
  function out(  i,j,t,s90){ for(i=1;i<=n;i++) for(j=i+1;j<=n;j++) if(a[j]<a[i]){t=a[i];a[i]=a[j];a[j]=t}; s90=a[int(n*0.9)>0?int(n*0.9):1]
    printf "  %-16s median=%4d ms  90th pct=%5d ms  worst=%6d ms  (%d samples)\n", p, a[int((n+1)/2)], s90, a[n], n; delete a; n=0 }'
echo

echo "=== STAGE MANAGER switches (per 6 h; slow = 800 ms and up, unfinished = no end within 10 min)"
cat "$DIR"/stage-*.log 2>/dev/null | awk -v s="$SINCE" '{m=$1" "$2; if(m<s) next; k=$1" "sprintf("%02d",int(substr($2,1,2)/6)*6)":00"; delete v; for(i=3;i<=NF;i++){split($i,kv,"="); v[kv[1]]=kv[2]}
  if(!v["st_n"] && !v["st_unfinished"]) next; if(!(k in n)) o[++N]=k; n[k]+=v["st_n"]; md[k]+=v["st_med"]*v["st_n"]; if(v["st_max"]>mx[k]) mx[k]=v["st_max"]; sl[k]+=v["st_slow"]; un[k]+=v["st_unfinished"]}
  END{if(!N) print "  none logged"; for(i=1;i<=N;i++){k=o[i]; printf "  %s  %4d switches  typical %4d ms  worst %6d ms  slow %d  unfinished %d\n", k, n[k], (n[k]?md[k]/n[k]:0), mx[k], sl[k], un[k]}}'
echo

echo "=== HOW COMPLETE IS THIS DATA"
cat "$DIR"/vitals-*.log 2>/dev/null | grep ' pv=2 ' | awk -v s="$SINCE" '{m=$1" "substr($2,1,5); if(m<s) next; n++; for(i=3;i<=NF;i++){split($i,kv,"="); if(kv[1]=="logsec") c+=kv[2]; if(kv[1]=="logmiss") l+=kv[2]; if(kv[1]=="logshow"&&kv[2]!="ok") t++; if(kv[1]=="took"){k+=kv[2]; if(kv[2]>mx) mx=kv[2]}}}
  END{if(!n){print "  no samples from this version yet"; exit} printf "  %d samples, system log read for %.1f h, %.1f min missed, %d log timeouts, a run takes %.0f s (longest %d s)\n", n, c/3600, l/60, t, k/n, mx}'
echo

echo "=== APPLE INTELLIGENCE activity (model requests/min) during stall vs calm minutes"
cat "$DIR"/vitals-*.log 2>/dev/null | awk -v s="$SINCE" "$AWK_SCORE"'{m=$1" "substr($2,1,5); if(m<s || index($0," ai=")==0) next; sc=score(0); ai=0
  for(i=3;i<=NF;i++){split($i,kv,"="); if(kv[1]=="ai") ai=kv[2]}
  if(sc>=20){B++; bs+=ai} else {G++; gs+=ai}
  line=$0; if(sub(/.*ai_use=\[/,"",line)){sub(/\].*/,"",line); n=split(line,a," "); for(j=1;j<=n;j++){split(a[j],b,":"); u[b[1]]+=b[2]}}}
  END{printf "  calm minutes: %.1f req/min (%d min)   stall minutes: %.1f req/min (%d min)\n", (G?gs/G:0), G, (B?bs/B:0), B; for(k in u) printf "  %6d  %s\n", u[k], k}' | sort -k1,1 | head -12
echo

echo "=== USER LAG MARKS (moments you clicked Mark Lag): what was busier than usual"
if [ -s "$DIR/marks.log" ]; then
  awk -v s="$SINCE" 'substr($0,1,16)>=s' "$DIR/marks.log" | while read -r d t note; do
    M="$d ${t:0:5}"; echo "  $d $t  ${note}"
    awk -F, -v m="$M" '$1==m {printf "     now %5.1f%%  %s\n", $4, $3}' "$W/procs" | head -6
    grep "^$M" "$DIR"/vitals-*.log 2>/dev/null | head -1 | grep -oE '(WS|wsprobe_ms|fence|ai)=[^ ]+' | tr '\n' ' ' | sed 's/^/     /'; echo
  done
  echo "  details: ~/Library/FreezeWatch/lagmarks/"
else echo "  none yet: open 'FreezeWatch Mark Lag' (Spotlight) the next time the GUI feels slow"; fi
echo

echo "=== GUI SETTINGS / STATE (hourly; changes only)"
cat "$DIR"/state-*.log 2>/dev/null | awk -v s="$SINCE" '{k=$0; sub(/^[^ ]+ [^ ]+ /,"",k); sub(/ uptime_h=.*/,"",k); sub(/ foreground_apps=[0-9]+/,"",k); if(k!=p){print "  "$0; p=k}}' | tail -6
echo

echo "=== MAINTENANCE runs (if enabled)"
[ -s "$DIR/maint.log" ] && tail -6 "$DIR/maint.log" | sed 's/^/  /' || echo "  none"
echo

echo "=== WINDOW COUNT GROWTH per app (first vs last sample in window)"
cat "$DIR"/windows-*.log 2>/dev/null | awk -v s="$SINCE" '{m=$1" "$2; if(m<s) next; line=$0; sub(/.*top=\[/,"",line); sub(/\].*/,"",line); n=split(line,a," ")
  for(i=1;i<=n;i++){split(a[i],b,":"); if(!(b[1] in f)) f[b[1]]=b[2]; l[b[1]]=b[2]} t=$3; sub("total=","",t); if(t0==""){t0=t}; t1=t}
  END{print "  total windows: " t0 " -> " t1; for(k in f) if(l[k]-f[k]>=5) printf "  %+4d  %s (%d -> %d)\n", l[k]-f[k], k, f[k], l[k]}'
echo

echo "=== Apps WindowServer could not reach during stalls (most frequent)"
cat "$DIR"/vitals-*.log 2>/dev/null | awk -v s="$SINCE" '{m=$1" "substr($2,1,5); if(m<s || index($0,"unresponsive=[")==0) next; line=$0; sub(/.*unresponsive=\[/,"",line); sub(/\].*/,"",line); n=split(line,a," "); for(i=1;i<=n;i++){split(a[i],b,":"); c[b[1]]+=b[2]}} END{for(k in c) print c[k], k}' | sort -rn | head -10 | awk '{printf "  %5d  %s\n", $1, $2}'
