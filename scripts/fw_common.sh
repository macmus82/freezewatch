# Shared helpers for the FreezeWatch scripts. Sourced, never run on its own.
FW_HOME="${FW_HOME:-$HOME/Library/FreezeWatch}"
FW_SCRIPTS="${FW_SCRIPTS:-$HOME/Library/Scripts}"

# Defaults. Override them in ~/Library/FreezeWatch/config.sh (see config.example.sh).
FW_KEEP_DAYS=14
FW_WATCH=""
FW_APPS=""
FW_QUIET=""
FW_NEVER=""
[ -f "$FW_HOME/config.sh" ] && . "$FW_HOME/config.sh"

# Prefix for the expensive helpers (log show, top, system_profiler): lower priority than anything you are using.
# The probe must NOT use it, or it measures its own throttling instead of the window system.
LOW="/usr/bin/nice -n 5 /usr/sbin/taskpolicy -c utility"

# tl SECONDS COMMAND...: run a command, stop it after SECONDS. Exit code 124 means it was stopped.
tl() { local s=$1; shift; perl -e '
  my $t = shift; my $p = fork; defined $p or exit 126;
  if (!$p) { exec @ARGV; exit 127 }
  $SIG{ALRM} = sub { kill "TERM", $p; select undef, undef, undef, 0.3; kill "KILL", $p; waitpid $p, 0; exit 124 };
  alarm $t; waitpid $p, 0; exit($? & 127 ? 128 + ($? & 127) : $? >> 8)' "$s" "$@" 2>/dev/null; }

now_ms() { perl -MTime::HiRes=time -e 'printf "%d", time*1000'; }
age_of() { echo $(( $(date +%s) - $(stat -f %m "$1" 2>/dev/null || echo 0) )); }   # seconds since a file changed
boot_epoch() { sysctl -n kern.boottime | sed -E 's/^\{ sec = ([0-9]+),.*/\1/'; }
uptime_h() { echo $(( ( $(date +%s) - $(boot_epoch) ) / 3600 )); }

# Hours a process has been running (-1 when it is not running). Whole process name, as a pattern.
app_hours() { local p; p=$(pgrep -x "$1" | head -1); [ -z "$p" ] && { echo -1; return; }
  ps -o etime= -p "$p" | awk '{d=0; x=$1; if(index(x,"-")){split(x,z,"-"); d=z[1]; x=z[2]} n=split(x,y,":"); print d*24+((n==3)?y[1]:0)}'; }

# Total memory footprint in MB, GPU buffers included, of every process inside an app bundle.
app_mb() { local p args=""; for p in $(pgrep -f "/$1.app/"); do args="$args -pid $p"; done; [ -z "$args" ] && { echo 0; return; }
  tl 15 top -l 1 $args -stats pid,mem | awk '/^PID/{f=1;next} f && $1 ~ /^[0-9]+$/ {v=$2; sub(/[+-]$/,"",v); u=substr(v,length(v)); n=substr(v,1,length(v)-1)+0; t+=(u=="G"? n*1024 : u=="M"? n : u=="K"? n/1024 : 0)} END{print int(t)}'; }
app_base_file() { echo "$FW_HOME/.app_base_${1// /_}"; }

# quiet_at DAY HHMM: is this moment inside FW_QUIET? FW_QUIET="1-5 0900 1700" means Monday to Friday, 9 to 5.
quiet_at() { local day=$1 hm=$2; set -- $FW_QUIET; [ $# -eq 3 ] || return 1
  [ "$day" -ge "${1%-*}" ] && [ "$day" -le "${1#*-}" ] && [ "$hm" -ge "$2" ] && [ "$hm" -lt "$3" ]; }
quiet_now() { quiet_at "$(date +%u)" "$(date +%H%M)"; }
never_touch() { local n; while IFS= read -r n; do [ -n "$n" ] && [ "$n" = "$1" ] && return 0; done <<<"${FW_NEVER//,/$'\n'}"; return 1; }

# awk: local date and time to seconds. Only differences are used, so the time zone does not matter.
AWK_EP='function ep(y,mo,d,H,M,S,  a,b){ a=int((14-mo)/12); b=y+4800-a; return (d+int((153*(mo+12*a-3)+2)/5)+365*b+int(b/4)-int(b/100)+int(b/400))*86400+H*3600+M*60+S }'
# awk: stall signs per minute in one vitals line. A line can cover more than a minute (logsec), so scale it down.
AWK_SCORE='function score(full,  i,kv,sc,ls){ sc=0; ls=60; for(i=3;i<=NF;i++){split($i,kv,"="); if(kv[1]=="fence"||kv[1]=="cursor"||kv[1]=="ping") sc+=kv[2]; if(full&&kv[1]=="gpuhang") sc+=50*kv[2]; if(kv[1]=="logsec"&&kv[2]>60) ls=kv[2]; if(full&&kv[1]=="logshow"&&kv[2]!="ok") sc+=100}; return sc*60/ls }'
