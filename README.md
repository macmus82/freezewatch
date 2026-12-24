# FreezeWatch

**Find out what makes your Mac stutter, freeze or crackle, with evidence instead of guesses.**

FreezeWatch is a small set of shell scripts that run in the background on macOS. Once a minute they write down what the system is doing: which processes use the CPU, how fast the window system answers, whether audio is dropping out, how long Stage Manager takes to switch, whether graphics memory is leaking. When the Mac slows down, you can look back and see what was different in exactly that minute.

Activity Monitor shows you *now*. By the time you open it, the freeze is usually over. FreezeWatch shows you 14:32 yesterday.

- No app to install, no account, no admin rights. Bash, awk and Perl, all included with macOS.
- **Nothing leaves your Mac.** There is no network code in it. Logs are plain text in your home folder.
- Light: a run takes a few seconds once a minute, and the expensive parts run at low priority.

---

## What it finds

| Symptom | What FreezeWatch records |
|---|---|
| Everything stutters | Load, exact CPU per process, memory pressure, swap |
| Windows and the pointer freeze | WindowServer's answer time, missed frame deadlines ("timed out fence"), apps it could not reach |
| Audio crackles or drops | `coreaudiod` load, audio overloads, the app that missed its deadline, buffer size, sample rate drift |
| Stage Manager feels slow | The duration of every switch: typical, 90th percentile, worst, how many never finished |
| Fine after a restart, slow after days | Memory footprint and window count per app over time, graphics memory against uptime |
| Browser or video hangs | GPU process hangs, GPU faults and the apps behind them |

## Install

```bash
git clone https://github.com/macmus82/freezewatch.git
cd freezewatch
./install.sh
```

That installs the logger, the guard and the daily report for your user. To also turn on the optional maintenance, which restarts some background macOS components (read [what it does](#maintenance-optional) first):

```bash
./install.sh --maintenance
```

Run `./install.sh` again to update. Files it replaces are saved in `~/Library/FreezeWatch/backup-…`. To remove everything except your logs, run `./install.sh --uninstall`.

Written for and tested on macOS 27 on Apple silicon. It reads messages from the macOS system log, and Apple changes those between versions, so on other versions some counters may stay at zero.

## Read the results

```bash
~/Library/Scripts/fw_report.sh        # last 24 hours
~/Library/Scripts/fw_report.sh 3      # last 3 hours
```

The report is also written every night at 23:55 to `~/Library/FreezeWatch/report-DATE.txt`. The parts to look at first:

1. **SUSPECTS** compares each process in stall minutes with calm minutes. One that uses 5% normally and 60% while the Mac stutters is at the top. That ratio is a lead, not proof: a process can be busy *because* the system is struggling.
2. **WINDOWSERVER ANSWER TIME** is how long the window system takes to answer a simple question. It is the best single number for "does the Mac feel fast".
3. **MEMORY FOOTPRINT GROWTH** and **WINDOW COUNT GROWTH** show leaks.
4. **STAGE MANAGER switches** shows whether switching really got slower.
5. **HOW COMPLETE IS THIS DATA** tells you how far to trust the rest: how much log was read, and how much was missed.

**Mark a bad moment.** Run `~/Library/Scripts/fw_lag.sh "what I was doing"` the second things feel slow. It saves a detailed snapshot, and the report then lists what was busier than usual at each mark. Put it behind a keyboard shortcut with the Shortcuts app ("Run Shell Script").

## The parts

| Script | Runs | What it does | Changes anything? |
|---|---|---|---|
| `freezewatch.sh` | every minute | Writes the logs, and a detailed snapshot when a real stall builds up | No |
| `fw_guard.sh` | every 10 minutes | Moves hungry macOS background services to background priority | Priority only |
| `fw_report.sh` | nightly, or by hand | Turns the logs into the report | No |
| `fw_lag.sh` | by hand | Saves a snapshot of this exact moment | No |
| `fw_maint.sh` | 03:30 and 13:30, **optional** | Restarts background components that the logs tie to stalls | Yes |

### Guard

Photo analysis, Spotlight indexing and Siri suggestions sometimes take several cores while you work. When one of them averages 10% CPU or peaks at 25% over ten minutes, the guard moves it to background priority. It keeps working but gives way to you. It never quits anything, never touches your apps, and logs every action in `guard.log`.

### Maintenance (optional)

It waits until you have been away for 10 minutes, and gives up after 3 hours. Then it looks at the last 12 hours of logs and restarts a component only when all of this is true:

- it is on a fixed list of background components that macOS starts again by itself, and
- the logs tie it to trouble: at least three times the CPU in stall minutes, 20 or more failed attempts by WindowServer to reach it, or memory over its limit.

It can also quit and reopen apps that leak, but **only the ones you list** in the settings. Each decision and its reason go to `maint.log`. To see what it would do without changing anything:

```bash
FW_DRYRUN=1 ~/Library/Scripts/fw_maint.sh
```

It does **not** restart the Dock or Stage Manager. An earlier version did when the window system got slower, and over two dozen logged restarts brought no measurable gain.

## Settings

`~/Library/FreezeWatch/config.sh` is created on first install and never overwritten. [`config.example.sh`](config.example.sh) explains each setting:

| Setting | Meaning |
|---|---|
| `FW_KEEP_DAYS` | Days of logs to keep (14) |
| `FW_WATCH` | Apps to record next to every Stage Manager sample |
| `FW_APPS` | Apps the maintenance may restart, with limits for age, size and growth |
| `FW_QUIET` | Days and hours in which no app is ever quit |
| `FW_NEVER` | Apps that must never be restarted |

## The logs

Everything is in `~/Library/FreezeWatch`, one file per day, and is deleted after 14 days (marked moments and reports after 30).

| File | Contents |
|---|---|
| `vitals-DAY.log` | One line per run: load, memory, swap, WindowServer, audio, stall signs |
| `procs-DAY.csv` | `minute, pid, process, CPU %, memory MB` for the 25 busiest |
| `windows-DAY.log` | Number of windows per app |
| `mem-DAY.csv` | Every 5 minutes: `minute, pid, process, footprint MB`, graphics memory included |
| `stage-DAY.log` | Every 5 minutes: Stage Manager switch times and display modes |
| `gpu-DAY.log` | Every 5 minutes: GPU use, memory, faults |
| `state-DAY.log` | Hourly: settings that affect windows and Spaces |
| `snapshots/`, `lagmarks/` | Detailed snapshots |

<details>
<summary>Fields in <code>vitals</code> and <code>stage</code></summary>

| Field | Meaning |
|---|---|
| `load` | Load average over 1, 5 and 15 minutes. Compare it with your number of cores |
| `fence` | Times an app missed WindowServer's frame deadline |
| `cursor`, `nodisp` | Pointer switched off, display not found |
| `ping`, `unresponsive` | Apps WindowServer could not reach |
| `gpuhang` | Browser GPU process reported unresponsive |
| `audio` | Audio overloads. `audio_apps`, `audio_types`, `audio_minbuf` and `audio_drift` say who and why |
| `logsec` | Seconds of system log this line covers. Counts are totals over that time |
| `logmiss` | Seconds of log that were given up on, after a gap of more than 5 minutes |
| `logshow` | `ok`, or `logshow_timeout` when the log could not be read. The next run tries that part again |
| `wsprobe_ms`, `ws_ms` | Responsiveness probe: the whole call, and WindowServer's part of it |
| `pv=2` | The probe ran unthrottled. Don't compare it with lines that lack this |
| `took` | Seconds this run took |
| `st_n`, `st_med`, `st_p90`, `st_max` | Stage Manager switches: how many, typical, 90th percentile, worst (ms) |
| `st_slow`, `st_short`, `st_unfinished` | 800 ms and up, cancelled (under 300 ms), no end within 10 minutes |

</details>

## Measuring without fooling yourself

Four mistakes this project made and fixed, in case you write something similar.

**A throttled thermometer.** The logger ran as a launchd job with `ProcessType` set to `Background`, which sounds polite. But macOS throttles such jobs, so the responsiveness probe mostly measured its own throttling. The same call took about 270 ms there and 113 ms in a normal job, side by side. Lifting the throttle from inside the job with `taskpolicy -B` did not bring it back to normal speed. Now the job is `Standard`, and only the expensive helpers run at low priority.

**Throwing away the worst cases.** Switches of 5 seconds or more were dropped as bad data. Those are exactly the ones you want to hear about. There is no upper limit now, and a switch that never ends is counted too.

**Fixed windows on an uneven clock.** Each run read "the last 65 seconds" of the log. On a busy Mac the runs come late, so events fell into the gaps just when they mattered, and were counted twice when runs were close together. Now each run continues where the last one stopped, and says how many seconds it covered.

**Blind to newcomers.** CPU use was only calculated for processes that already existed in the previous run, so a job that had just started was invisible in its first minute. It counts now. A process that starts *and* ends between two runs is still missed.

## Privacy

The logs contain names of processes and apps, window counts per app (never titles or contents), display names, and lines from the macOS system log. Snapshots contain more of that log. All of it stays in a folder only your user can open. **Look through a log before you share it.** Personal settings live in `config.sh`, outside this repository.

## Tests

```bash
tests/run.sh
```

They use made-up data in a temporary folder and take a few seconds. They cover the switch timing, CPU math, stall score, timeouts, quiet hours and the report.

## License

[MIT](LICENSE)
