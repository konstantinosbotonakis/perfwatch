# Perfwatch

Perfwatch samples CPU, memory pressure and free disk space every five minutes while you are signed in to macOS. A heartbeat tracks scheduling delays. A Swift probe times requests to WindowServer once a second. A slow reply can explain why the screen felt stuck even when the heartbeat ran on time.

The sampler takes a short snapshot. A process using 100% CPU occupies roughly one core. The busiest process after a delay may have had nothing to do with it.

## Read the local log

The sampler wakes once a minute. Normally it takes a full sample every five minutes. High CPU, low idle time, memory pressure, sustained growth or a stall prompt extra observations for about two minutes. These observations never advance restart or idle counters.

- `PROCESS` traces busy processes back through their parents. When available, the last directory name helps distinguish projects running the same tool.
- `GROWTH` flags a rise of at least 512 MiB in resident memory across at least three consecutive increases. A fall, a process restart or a gap over twelve minutes resets the trend. Check whether memory falls again after the workload finishes.
- `ESET` records scanner activity alongside busy processes and the largest observable disk transfers since the last regular sample. An active `odfeeder` suggests an on-demand scan. These records cannot identify a particular scanned file. macOS can restrict access to process counters.
- `VERIFY` checks the target on the next sample after a recovery action. It compares system CPU idle, used memory and pressure before and after. More idle CPU or lower memory use suggests relief. Other workloads can affect the comparison. Unconfirmed actions trigger a notification.

## Build and test

Install the Xcode Command Line Tools and run `./test`. It compiles the probe, checks the launch agents and runs the sampler with a temporary home directory and simulated notifications. It leaves launchd alone.

## Install for the current user

Check for an older installation first with `launchctl list | grep perfwatch`. Running two copies can corrupt counters and repeat recovery actions. These instructions assume a fresh installation.

```sh
./build
mkdir -p "$HOME/Library/Application Support/perfwatch/bin" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
install -m 755 build-output/bin/* "$HOME/Library/Application Support/perfwatch/bin/"
for file in build-output/*.plist; do
  dest="$HOME/Library/LaunchAgents/${file##*/}"
  install -m 600 "$file" "$dest"
  launchctl bootstrap "gui/$(id -u)" "$dest"
done
```

The agents load at each login. Check the sampler with `launchctl print "gui/$(id -u)/local.perfwatch"`. It exits between samples. The heartbeat and probe stay running. Allow notifications from the script host if macOS asks.

To uninstall, run the following. This keeps your logs and counters.

```sh
for label in local.perfwatch local.perfwatch.heartbeat local.perfwatch.uiprobe; do
  launchctl bootout "gui/$(id -u)/$label"
  rm -f "$HOME/Library/LaunchAgents/$label.plist"
done
rm -f "$HOME/Library/Application Support/perfwatch/bin/perfwatch" "$HOME/Library/Application Support/perfwatch/bin/perfwatch-uiprobe"
```

## Recovery is off by default

Review the thresholds at the top of `perfwatch` before enabling any action. To opt in, add the relevant string to the generated sampler plist before installation. For example, to enable event service recovery only, run these commands after building.

```sh
plutil -insert EnvironmentVariables -dictionary build-output/local.perfwatch.plist
plutil -insert EnvironmentVariables.PERFWATCH_RESTART_EVENTS -string 1 build-output/local.perfwatch.plist
```

- `PERFWATCH_RESTART_EVENTS` asks sudo to run `/usr/bin/killall fseventsd` without prompting after high memory use or sustained CPU. This can trigger rescans. If the command lacks permission, Perfwatch sends an alert. The build never changes sudo policy.
- `PERFWATCH_STOP_DEV` sends TERM to matching development servers and their children after a day under PID 1. It skips listed launch agents. A detached server may still be serving requests.
- `PERFWATCH_STOP_DOCKER` stops crash loops and groups with a day of low sampled CPU on Docker Desktop's desktop-linux context. Check that the context points to your local engine first. Quiet databases can still be in use. Set `PERFWATCH_DOCKER_BIN` if Docker is outside the default path.

## Privacy and release

The monitor writes to `~/Library/Logs/perfwatch.log` and keeps one rotated copy. Counters live under `~/Library/Application Support/perfwatch`. Logs can include process, project directory and container names. Notifications may show process or container names. The local baseline stores process IDs, start times and resource counters. Generated agents contain absolute paths. Keep all of these private. Use synthetic examples in bug reports.

This project has no open-source licence yet. Choose a licence and review the full Git history for private data before publishing.
