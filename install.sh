#!/bin/bash
# Installs FreezeWatch for the current user. No admin rights needed. Run it again to update.
#   ./install.sh                 scripts, the logger, the guard and the daily report
#   ./install.sh --maintenance   also the twice-daily maintenance, which restarts background macOS components
#   ./install.sh --uninstall     removes the jobs and scripts, keeps your logs
set -e
cd "$(dirname "$0")"
S="$HOME/Library/Scripts"; D="$HOME/Library/FreezeWatch"; A="$HOME/Library/LaunchAgents"; U="gui/$(id -u)"
ALL="local.freezewatch local.freezewatch.guard local.freezewatch.report local.freezewatch.maint"
stop() { launchctl bootout "$U/$1" 2>/dev/null || true; for i in 1 2 3 4 5 6 7 8 9 10; do launchctl print "$U/$1" >/dev/null 2>&1 || return 0; sleep 0.5; done; }

if [ "$1" = --uninstall ]; then
  for j in $ALL; do stop "$j"; rm -f "$A/$j.plist"; done
  for f in scripts/*; do rm -f "$S/$(basename "$f")"; done
  echo "FreezeWatch is removed. Your logs are still in $D"; exit 0
fi

JOBS="local.freezewatch local.freezewatch.guard local.freezewatch.report"
if [ "$1" = --maintenance ] || [ -f "$A/local.freezewatch.maint.plist" ]; then JOBS="$JOBS local.freezewatch.maint"; fi
mkdir -p "$S" "$D" "$A"; chmod 700 "$D"
# Keep a copy of whatever is replaced.
B="$D/backup-$(date '+%Y%m%d-%H%M%S')"
for f in scripts/*; do o="$S/$(basename "$f")"; [ -f "$o" ] && ! cmp -s "$f" "$o" && { mkdir -p "$B"; cp -p "$o" "$B/"; }; done
[ -f "$D/config.sh" ] || cp config.example.sh "$D/config.sh"
for j in $JOBS; do
  T=$(mktemp); sed "s#__HOME__#$HOME#g" "launchd/$j.plist" > "$T"; plutil -lint -s "$T"
  if [ -f "$A/$j.plist" ] && ! cmp -s "$T" "$A/$j.plist"; then mkdir -p "$B"; cp -p "$A/$j.plist" "$B/"; fi
  stop "$j"; mv "$T" "$A/$j.plist"; chmod 644 "$A/$j.plist"
done
for f in scripts/*; do install -m 755 "$f" "$S/"; done
for j in $JOBS; do launchctl bootstrap "$U" "$A/$j.plist"; done
echo "FreezeWatch is running: $JOBS"
[ -d "$B" ] && echo "Replaced files were saved in $B"
echo "Settings: $D/config.sh"
echo "Report:   $S/fw_report.sh 24"
