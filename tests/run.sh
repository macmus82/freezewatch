#!/bin/bash
# Tests with made-up data in a temporary folder. Restarts nothing, installs nothing, does not touch your logs.
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export FW_HOME="$T/data" FW_SCRIPTS="$PWD/scripts"; mkdir -p "$FW_HOME"
. scripts/fw_common.sh
FAILED=0; is() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: expected [$3], got [$2]"; FAILED=1; fi; }
has() { case "$2" in *"$3"*) echo "ok    $1";; *) echo "FAIL  $1: [$3] not found"; FAILED=1;; esac; }

for f in scripts/*.sh install.sh config.example.sh; do bash -n "$f" || FAILED=1; done; is "every script parses" "$FAILED" 0
for f in launchd/*.plist; do plutil -lint -s "$f" || FAILED=1; done; is "every launchd job parses" "$FAILED" 0

# --- Stage Manager switches
sw() { echo "$1 Df WindowManager[1:2] [com.apple.windowmanagement:activity] [$2] 'stageTransition' activity did $3"; }
stage() { awk -v open="$T/open" -v out="$T/open.new" -v now="$1" "$AWK_EP $(cat scripts/fw_stage.awk)"; mv "$T/open.new" "$T/open"; }
: > "$T/open"
is "a normal switch" "$( { sw '2026-03-01 10:00:00.000' AA begin; sw '2026-03-01 10:00:00.658' AA complete; } | stage '2026-03-01 10:00:05')" "ms 658"
is "a 7.5 s switch is kept" "$( { sw '2026-03-01 10:00:00.000' AA begin; sw '2026-03-01 10:00:07.500' AA complete; } | stage '2026-03-01 10:00:09')" "ms 7500"
is "a cancelled one is counted apart" "$( { sw '2026-03-01 10:00:00.000' AA begin; sw '2026-03-01 10:00:00.120' AA complete; } | stage '2026-03-01 10:00:05')" "short 120"
is "begins in one slice" "$(sw '2026-03-01 10:00:58.500' BB begin | stage '2026-03-01 10:01:00')" ""
is "and ends in the next" "$(sw '2026-03-01 10:01:01.000' BB complete | stage '2026-03-01 10:02:00')" "ms 2500"
is "across new year's midnight" "$( { sw '2026-12-31 23:59:59.500' CC begin; sw '2027-01-01 00:00:00.500' CC complete; } | stage '2027-01-01 00:00:05')" "ms 1000"
is "across Feb 29" "$( { sw '2028-02-29 23:59:59.000' CD begin; sw '2028-03-01 00:00:01.000' CD complete; } | stage '2028-03-01 00:00:05')" "ms 2000"
sw '2026-03-01 10:00:00.000' DD begin | stage '2026-03-01 10:00:01' >/dev/null
is "one that never ends is reported" "$(stage '2026-03-01 10:11:00' </dev/null)" "unfinished"
is "and only once" "$(stage '2026-03-01 10:12:00' </dev/null)" ""

# --- CPU per process
procs() { awk -v ts="$1" -v boot="$2" -v min=M -v state="$T/cpu" -v out="$T/cpu.new" -f scripts/fw_procs.awk; mv "$T/cpu.new" "$T/cpu"; }
printf '10 0:10.00 2048 /usr/bin/a b\n11 1:00.00 1024 /x/old\n' | procs 1000 1 >/dev/null
is "CPU since the last run" "$(printf '10 0:40.00 2048 /usr/bin/a b\n11 1:00.00 1024 /x/old\n' | procs 1060 1)" "M,10,a b,50.0,2"
is "a process that just started counts" "$(printf '12 0:30.00 1024 /x/new\n' | procs 1120 1)" "M,12,new,50.0,1"
is "a reused process id counts from zero" "$(printf '12 0:06.00 1024 /x/other\n' | procs 1180 1)" "M,12,other,10.0,1"
is "nothing is compared across a restart" "$(printf '12 5:00.00 1024 /x/other\n' | procs 1240 1200)" ""
is "days in CPU time" "$(printf '12 1-00:05:06.00 1024 /x/other\n' | procs 1300 1200 | cut -d, -f4)" "144010.0"

# --- Stall score per minute
sc() { echo "2026-03-01 10:00:00 $1" | awk "$AWK_SCORE {print score($2)}"; }
is "score of one minute" "$(sc 'fence=30 cursor=0 ping=10 logshow=ok logsec=60' 1)" 40
is "a 3 minute slice is scaled down" "$(sc 'fence=30 cursor=0 ping=30 logshow=ok logsec=180' 1)" 20
is "old lines without logsec still work" "$(sc 'fence=30 cursor=1 ping=0 logshow=ok' 1)" 31

# --- Helpers
S0=$SECONDS; tl 1 sleep 20; is "tl stops a slow command" "$?" 124; is "in time" "$(( SECONDS - S0 <= 3 ))" 1
tl 5 sh -c 'exit 3'; is "tl passes the exit code on" "$?" 3
is "tl works with the low priority prefix" "$(tl 5 $LOW /bin/echo hi)" hi
tl 1 $LOW /bin/sleep 21; is "and stops that too" "$? $(pgrep -f '/bin/sleep 21' | wc -l | tr -d ' ')" "124 0"
FW_QUIET="1-5 0900 1700"; q() { quiet_at "$1" "$2" && echo quiet || echo free; }
is "quiet hours" "$(q 1 0900) $(q 5 1659) $(q 5 1700) $(q 3 0859) $(q 6 1000)" "quiet quiet free free free"
FW_QUIET=""; is "no quiet hours by default" "$(q 1 1000)" free
FW_NEVER="App One,Two"; n() { never_touch "$1" && echo never || echo may; }; is "never list" "$(n 'App One') $(n Two) $(n App)" "never never may"

# --- Rules that must not come back
is "Dock and Stage Manager are not on the restart list" "$(sed -n '/^ALLOW=/,/"$/p' scripts/fw_maint.sh | grep -cE '(^|[" ])(Dock|WindowManager):')" 0
is "the logger is not throttled" "$(plutil -extract ProcessType raw launchd/local.freezewatch.plist)" Standard

# --- Report on made-up logs
D=$(date +%F); P=$(date -v-2M '+%H:%M')
echo "$D $P:00 load=5/5/5 memfree=80% swap=0.00M WS=30%cpu,100MB fence=40 cursor=0 ping=0 gpuhang=0 audio=0 logshow=ok logsec=60 logmiss=0 pv=2 wsprobe_ms=110 ws_ms=30 took=4 ai=0 top=[x:1 ] unresponsive=[foo:2 ] ai_use=[]" > "$FW_HOME/vitals-$D.log"
echo "$D $P,5,busyapp,88.0,100" > "$FW_HOME/procs-$D.csv"
echo "$D $P st_n=4 st_med=650 st_p90=700 st_max=6200 st_slow=1 st_short=0 st_unfinished=0 st_sec=300 ws_cpu=9 displays=[]" > "$FW_HOME/stage-$D.log"
R=$(scripts/fw_report.sh 1 2>"$T/err"); is "the report runs without errors" "$(cat "$T/err")" ""
has "it finds the busy app" "$R" busyapp; has "the stall minute" "$R" "stall minutes (score >= 20): 1"; has "the slow switch" "$R" "worst   6200 ms"; has "and the answer time" "$R" "median=  30 ms"
sed -i '' 's/ pv=2 / /' "$FW_HOME/vitals-$D.log"; scripts/fw_report.sh 1 >/dev/null 2>"$T/err"; is "logs from before the new probe do not break it" "$(cat "$T/err")" ""
rm "$FW_HOME"/*; scripts/fw_report.sh 1 >/dev/null 2>"$T/err"; is "nor do empty ones" "$(cat "$T/err")" ""
[ "$FAILED" = 0 ] && echo "All tests passed." || echo "Some tests FAILED."
exit $FAILED
