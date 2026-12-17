# Perfwatch

Perfwatch samples CPU, memory pressure and free disk space every five minutes while you are signed in to macOS. A heartbeat tracks scheduling delays. A Swift probe times requests to WindowServer once a second. A slow reply can explain why the screen felt stuck even when the heartbeat ran on time.

The sampler takes a short snapshot. A process using 100% CPU occupies roughly one core. The busiest process after a delay may have had nothing to do with it.

## Open the dashboard

Click the animated bars in the macOS menu bar. The header explains the colour. Reduce Motion keeps the icon still.

- Green means the latest checks and load are normal.
- Yellow flags CPU use of at least 75%, elevated memory or thermal pressure, a failed check, missing or stale data, or a recent incident.
- Red flags CPU use of at least 90%, critical memory or thermal pressure, or three currently failed monitor checks.

CPU and memory come from the latest sample. The bars animate between checks. High RAM usage alone is normal when macOS reports low memory pressure.

**Overview** plots CPU and memory as percentages of system capacity. Choose the last hour, six hours or today. The graph starts at midnight at the earliest. Hover to see the nearest reading and busiest processes. Gaps longer than twelve minutes stay blank.

**Issues** counts failed checks and events from the last ten minutes. Memory growth counts once per process. The latest increase replaces earlier readings because they can share a baseline. Growth alone never triggers a red indicator.

Use **Check now** to reread current memory for flagged processes without waiting for the next scheduled sample. The delta compares resident memory with the previous dashboard check. To investigate a process, copy its PID and look for that number in Activity Monitor. A process that exited or cannot be inspected is marked unavailable. The dashboard never terminates processes.

**Today** shows peak usage and recovery results. Individual processes can use multiple cores and exceed 100%.

The refresh button reads the latest data and reruns health checks. It leaves the sampler schedule and recovery counters alone. Open Activity Monitor, the daily report or the log from the bottom row. The ellipsis menu opens history, configuration and health checks.

## Read the local log

The sampler wakes once a minute. Normally it takes a full sample every five minutes. High CPU, low idle time, memory pressure, sustained growth or a stall prompt extra observations for about two minutes. These observations never advance restart or idle counters.

- `PROCESS` traces busy processes back through their parents. When available, the last directory name helps distinguish projects running the same tool.
- `GROWTH` flags a rise of at least 512 MiB in resident memory across at least three increases. Up to two flat or falling readings can interrupt growth. A fall over 64 MiB, a return to baseline, a process restart or a gap over twelve minutes resets the trend. Check whether memory falls again after the workload finishes.
- `ESET` records scanner activity alongside busy processes and the largest observable disk transfers since the last regular sample. An active `odfeeder` suggests an on-demand scan. These records cannot identify a particular scanned file. macOS can restrict access to process counters.
- `VERIFY` checks the target on the next sample after a recovery action. It compares system CPU idle, used memory and pressure before and after. More idle CPU or lower memory use suggests relief. Other workloads can affect the comparison. Unconfirmed actions trigger a notification.
- `THERMAL` shows the pressure macOS reports. Serious or critical pressure can limit performance. It does not identify which process caused the heat.
- `DISK` lists up to five applications with the most observed writes when free space falls below 40 GiB. Writes include overwrites and can exceed the space actually consumed.

## Install and manage

Install the Xcode Command Line Tools. Run one command from this folder for each operation.

| Task | Command |
| --- | --- |
| Install for your account | `./manage install` |
| Build and upgrade, keeping local settings | `./manage upgrade` |
| Remove agents and installed binaries, keeping local data | `./manage uninstall` |
| Test with temporary data and simulated recovery | `./test` |

The four agents load at login. The sampler exits between checks. The indicator warns when the sampler is missing, a full sample is over twelve minutes late, a probe stops reporting for four minutes, or event service recovery loses permission. Allow one full sample after an upgrade. Open the menu for the latest reading, daily report, history and settings.

The daily report ranks the five highest CPU peaks and counts appearances among the busiest processes. It tracks memory use, stalls, thermal pressure and recovery results. Perfwatch saves the report and compresses logs at the first full sample after midnight. It retains the current day and 29 previous days. Migration preserves the original legacy rotated log separately.

## Configure thresholds and exclusions

Open `config.plist` from the menu. The installed copy lives in `~/Library/Application Support/perfwatch`. See [the defaults](config.example.plist) for the available positive integer thresholds. The sampler reads changes on its next invocation. Upgrade to reload settings in the continuous heartbeat too. Invalid settings suspend recovery and produce a log error.

Use exact names in these arrays. A protected child protects the entire development server tree. A protected container protects its Compose group.

- `PROTECTED_PROCESSES` accepts executable names such as `node` or `fseventsd`.
- `PROTECTED_CONTAINERS` accepts Docker container names.
- `PROTECTED_PROJECTS` accepts Compose project names.

For example, to protect a Compose project called `example`, run the following once.

```sh
plutil -insert PROTECTED_PROJECTS.0 -string example "$HOME/Library/Application Support/perfwatch/config.plist"
```

## Automatic recovery

Fresh installs only monitor. To opt in, set the corresponding string to `1` in the sampler launch agent's `EnvironmentVariables` dictionary and run `./manage upgrade`. The default agent is `~/Library/LaunchAgents/local.perfwatch.plist`. Upgrades preserve existing agent labels and recovery choices. The default cooldown is one hour per target, including failed attempts.

- `PERFWATCH_RESTART_EVENTS` asks sudo to run `/usr/bin/killall fseventsd` without prompting after high memory use or sustained CPU. This can trigger rescans. Perfwatch never changes sudo policy.
- `PERFWATCH_STOP_DEV` checks development servers older than a day with parent PID 1. A candidate needs an hour of quiet samples across the process tree. Active connections, changing disk counters, CPU activity and listed launch jobs block cleanup.
- `PERFWATCH_STOP_DOCKER` stops repeated crash loops or groups quiet for 24 hours on a local Docker Desktop engine. Idle checks use CPU and changes in Docker's displayed network and block I/O totals. Docker rounds these values and sampling can miss brief activity. Protect any service that must stay available. Set `PERFWATCH_DOCKER_BIN` in the agent if Docker is outside the default path.

## Privacy and release

The monitor writes to `~/Library/Logs/perfwatch.log`. Counters live under `~/Library/Application Support/perfwatch`. Logs can include process, project directory and container names. Notifications may show process or container names. The local baseline stores process IDs, start times and resource counters. Generated agents contain absolute paths. Keep all of these private. Use synthetic examples in bug reports.

This project has no open-source licence yet. Choose a licence and review the full Git history for private data before publishing.
