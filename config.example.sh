# Personal settings. install.sh copies this to ~/Library/FreezeWatch/config.sh, which stays on your Mac.
# Everything is optional.

# Days of logs to keep.
FW_KEEP_DAYS=14

# Apps to record next to every Stage Manager sample, one "label=Process Name" per line.
# Each adds LABEL_cpu (percent) and LABEL_h (hours running). End a name with * to match everything that starts with it.
FW_WATCH="
"
# FW_WATCH="
# browser=firefox
# chat=Slack*
# "

# Apps the twice-daily maintenance may quit and reopen while you are away. One per line:
#   name | max hours running | max MB | max growth in MB since it started | arguments for reopening | port to check
# Leave a field empty to skip it. Growth also triggers when the app doubled and is over 1500 MB.
# Arguments: empty opens it normally, "same" reuses the ones it was running with. No spaces around the bars.
FW_APPS="
"
# FW_APPS="
# Slack|24|1500|||
# Some Editor|||800|same|
# "

# Never quit apps in this window: days (1 = Monday), from, to. The example is Monday to Friday, 9 to 5.
FW_QUIET=""
# FW_QUIET="1-5 0900 1700"

# Apps that must never be restarted, even if they end up in FW_APPS by mistake. Separate with commas.
FW_NEVER=""
