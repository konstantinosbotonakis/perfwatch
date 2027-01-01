<p align="center">
  <img src="docs/images/banner.png" width="100%" alt="Perfwatch — Mac health in your menu bar">
</p>

<p align="center">
  <strong><a href="https://github.com/konstantinosbotonakis/perfwatch/releases/latest">⬇ Download for macOS</a></strong>
  &nbsp; · &nbsp; <a href="#install-from-source">Build from source</a>
  &nbsp; · &nbsp; <a href="#ip-filtering">IP filtering</a>
  &nbsp; · &nbsp; <a href="#network">Network history</a>
  &nbsp; · &nbsp; <a href="#automatic-recovery">Recovery settings</a>
</p>

**What was your Mac doing when it slowed down?** Perfwatch records CPU, memory pressure and screen freezes while you work. Click the coloured bars to see which processes were busy, check whether a problem is still happening and decide what to do next.

<p align="center">
  <a href="docs/images/overview.png"><img src="docs/images/overview.png" width="32%" alt="Overview showing a CPU spike, memory usage and the busiest processes"></a>
  <a href="docs/images/network.png"><img src="docs/images/network.png" width="32%" alt="Live network traffic and connected apps in dark mode"></a>
  <a href="docs/images/issues.png"><img src="docs/images/issues.png" width="32%" alt="Issues showing a memory increase, a screen freeze and suggested action"></a>
</p>

<p align="center"><sub>Overview · Live network · Issues — click a screenshot to enlarge. All readings are examples.</sub></p>

| When you notice… | Open… |
| --- | --- |
| 📈 The fans spin up | **Overview** to inspect the CPU graph and see which apps were busy at that moment. |
| 🟡 The menu icon changes colour | **Issues** for an explanation and a fresh memory check. |
| 🌐 A large upload | **Network** to compare traffic by app or remote IP over up to 30 days. |
| ⏸ An unfamiliar connection | **By IP** to see which apps share the address before you pause it. |
| 🕓 A freeze earlier in the day | **Today** for peak usage, stalls and recovery results. |

Monitoring starts at login. History stays on your Mac. Automatic recovery is off by default. [Network lookups](#network) and [update checks](#automatic-updates) can contact external services.

## IP filtering

**Which app sent that data?** In the example below, the browser downloaded the most, but Sync Helper uploaded 41 MB. Both used the same address. Pausing it would interrupt both apps and Mail.

<p align="center">
  <a href="docs/images/ip-list.png"><img src="docs/images/ip-list.png" width="32%" alt="By IP view with country estimates, hostnames and received and sent totals"></a>
  <a href="docs/images/ip-apps.png"><img src="docs/images/ip-apps.png" width="32%" alt="Traffic for one shared IP broken down by Browser, Sync Helper and Mail"></a>
  <a href="docs/images/ip-paused.png"><img src="docs/images/ip-paused.png" width="32%" alt="Orange paused IP row and Resume IP button in app history"></a>
</p>

<p align="center"><sub>Find the address · Check who uses it · Resume from the orange row<br>Illustrative traffic and hostnames. The paused state is simulated.</sub></p>

1. **Find an address.** Open **Network → By IP**, select a period and sort by **Sent** or **Received**. Click an IP to see its apps. To start with an app instead, select its name in **By app** or choose **IP history** in the live view.
2. **Check the impact.** Choose **View all apps** beside an IP. A shared server can host several unrelated services. A country estimate or reverse DNS name alone cannot tell you whether an address is safe.
3. **Pause or resume.** Choose **Pause IP**, review the address and approve the macOS administrator prompt. The orange row stays visible even after the connection disappears. Choose **Resume IP** there to remove the rule.

> [!IMPORTANT]
> A pause blocks outbound traffic to one IP for **every app and user on this Mac**. Other addresses remain reachable. Rules clear on reboot. **Pause graph** only freezes the chart. [Read how the packet filter works](#inspect-or-pause-an-address).

## <img src="docs/images/icon.png" width="32" alt=""> Download the macOS app

[Open the latest release](https://github.com/konstantinosbotonakis/perfwatch/releases/latest). The universal ZIP works on Apple silicon and Intel Macs running macOS 14 or later. No Xcode, Python or Git installation is needed.

1. Download the **Perfwatch macOS universal ZIP** from Assets and unzip it. The source archives are for developers.
2. Move **Perfwatch.app** to Applications, open it and choose **Install**. The coloured bars appear in the menu bar. Perfwatch starts at login for your account.
3. If you have version 1.0.0 or 1.0.1, replace the installer once with version 1.0.2 or later and choose **Update**. Choose **Remove** to stop the login agents and remove the installed tools. Settings and history remain on your Mac.

These builds have an ad hoc signature. Apple has not notarised them. If macOS blocks the first launch, verify the download and its source before using **System Settings → Privacy & Security → Open Anyway**. Managed Macs may require administrator approval.

To check the archive, download its matching `.sha256` file into the same folder. In Terminal, open that folder and run `shasum -a 256 -c Perfwatch-*-macOS-universal.zip.sha256`. The checksum detects a damaged or mismatched download.

## Automatic updates

Release installations from 1.0.2 check GitHub daily while signed in to macOS. The menu and login agents restart automatically after a verified update. Settings, recovery choices and history stay in place. The standalone installer in Applications is separate and stays at its original version.

Open the **•••** menu to see your installed version, turn **Automatic updates** on or off, or choose **Check for updates**. A manual check lets you review the available version before choosing Install. Source builds stay on the Git workflow below.

The updater reads public releases directly from GitHub. You do not need a GitHub account, token or command-line client. If GitHub is unavailable, Perfwatch keeps running.

The updater trusts this GitHub repository and its release workflow. It checks for a stable, newer version published by GitHub Actions, a successful main workflow on the same commit, matching GitHub asset digests and ZIP checksum, bundle identity, version and signature. It runs the packaged self-tests before installation. If installation or launch-agent registration fails, the installer attempts to restore the previous files and jobs. These checks do not provide Apple notarisation.

## Install from source

Use a Mac with the Xcode Command Line Tools. If needed, run `xcode-select --install` and finish the installation first.

```sh
git clone https://github.com/konstantinosbotonakis/perfwatch.git
cd perfwatch
./manage install
```

Click the coloured bars in the menu bar. Allow one full sample for the first report. Fresh installations monitor only. You can review the [optional recovery settings](#automatic-recovery) before turning them on.

To update an existing clean checkout, open its folder in Terminal and run `git pull --ff-only && ./manage upgrade`. The upgrade keeps your settings. Run `./manage uninstall` from the same folder to remove the agents and installed tools.

## Open the dashboard

Click the animated bars in the macOS menu bar. The header explains the colour. Reduce Motion keeps the icon still.

- Green means the latest checks and load are normal.
- Yellow flags CPU use of at least 75%, elevated memory or thermal pressure, a failed check, missing or stale data, or a recent incident.
- Red flags CPU use of at least 90%, critical memory or thermal pressure, or three currently failed monitor checks.

CPU and memory come from the latest sample. The bars animate between checks. High RAM usage alone is normal when macOS reports low memory pressure.

**Overview** plots CPU and memory as percentages of system capacity. Choose the last hour, six hours or today. The graph starts at midnight at the earliest. Hover to see the nearest reading and busiest processes. Gaps longer than twelve minutes stay blank.

**Issues** counts failed checks and events from the last ten minutes. Memory growth counts once per process. The latest increase replaces earlier readings because they can share a baseline. Growth alone never triggers a red indicator.

Use **Check now** to compare a flagged process’s RAM with the previous check. Each card suggests what to do based on the change and the latest memory pressure reading. If pressure is normal and memory has settled, you can leave the process running.

Open **Actions** on a live process.

- **Inspect** shows the PID, executable and working directory when available. For a recognised local Docker Desktop or Podman VM, it also lists active containers, images and Compose projects. Use **Refresh** to update the list.
- **Monitor** pins the card and plots up to 60 checks from the current menu session. Perfwatch checks every minute and when you refresh.
- **Ignore growth alerts** silences growth notifications for this instance of the process. Its readings stay in history. Choose **Restore growth alerts** to undo this, or let the process exit.
- **Pause** suspends one container. It keeps its RAM and requests may time out. Choose **Resume** to continue.
- **Restart** can interrupt active work. Restart a single container from the inspection list when possible. Restarting a VM affects every workload inside it, and some may need starting again. For supported Mac apps, save your work first. Perfwatch asks the app to quit and reopens it only after it exits.

Perfwatch asks for confirmation before pausing, resuming or restarting anything. Container controls require the local engine’s CLI. Background processes without a supported restart method still have **Copy PID** for use in Activity Monitor.

**Today** shows peak usage and recovery results. Individual processes can use multiple cores and exceed 100%.

The refresh button reads the latest data and reruns health checks. It leaves the sampler schedule and recovery counters alone. Open Activity Monitor, the daily report or the log from the bottom row. The ellipsis menu opens history, configuration and health checks.

## Network

Open **Network** to see incoming and outgoing bytes per second. The menu keeps up to one hour of rates in memory, sampling about every five seconds in the background and every second while Live is open. Choose a one-minute, five-minute or one-hour view. **Pause graph** freezes the live display. Usage history continues to accumulate.

Expand a process to see remote IP addresses, TCP or UDP ports and its process ID. Addresses refresh roughly every five seconds. **Hostnames** is on by default. Visible public addresses trigger background reverse DNS lookups through your system resolver, which can see the queried addresses. Turn off **Hostnames** to stop lookups. Results stay in memory until you leave Network. A reverse name may be unavailable or belong to a shared server. It cannot establish the exact website or URL an app requested.

Country estimates use a local IPv4 and IPv6 index. Installation and upgrades download the [IP Location DB geo-whois-asn-country ranges](https://github.com/sapics/ip-location-db) (CC0) via jsDelivr. The download sends no monitored addresses. If unavailable, the previous index stays in place. To refresh manually, run `./update-countries` and restart the menu. The country describes the address allocation and can differ from the server location, especially for VPNs and distributed networks.

Perfwatch reads external TCP and UDP counters from macOS `nettop`. Rates are estimates. Brief connections, unconnected UDP and processes hidden by macOS may be missing. Connections can include inbound peers. The menu clears the live connection list and DNS results when you leave Network. It never reads packet contents.

### Usage history

Choose **Network → By app** or **Network → By IP**, then **Today**, **Yesterday**, **7 days** or **30 days**. The longer periods include today. Each row shows received, sent and combined bytes. Filter by name or address to see a subtotal, or sort by either direction. App totals group processes with the same name. The IP view combines all visible connections to each remote address across ports and apps.

History begins with the first sample after installation. The first observation after a restart or a long gap establishes a baseline. Subsequent changes count towards the local day on which they were observed. The first day can be partial. No samples means missing coverage, not zero usage. App and IP totals may differ when macOS does not expose a connection’s address or individual counters. Use these estimates for troubleshooting, not billing.

Perfwatch keeps the current day and 29 previous days in `~/Library/Application Support/perfwatch/network-usage`. Each private file holds the start time, daily totals and the bytes attributed to each executable at each remote IP. It stores no ports or hostnames. Files are saved about every 15 seconds and retained on uninstall. Keep this folder private.

### Inspect or pause an address

Click an executable in **By app** or choose **IP history** on a live app to see its remote addresses. Each row combines all ports for that app and IP. A zero means Perfwatch saw the connection but measured no bytes. Use **View all apps** to see which other apps used that address. Missing addresses and traffic from before attribution started appear as **Unattributed**.

Click an IP in **By IP** to see which apps used it in the selected period. Earlier totals without app names appear as **Unattributed**. The copy buttons copy the numeric address or executable filename. When macOS hides the executable path, Perfwatch uses the name reported by nettop.

**Pause IP** asks for confirmation and macOS administrator approval. It adds an outbound packet filter rule for one address across all apps and users. It can interrupt existing connections and unrelated services sharing that IP. Other addresses remain reachable. It requires the standard macOS packet filter anchor. Perfwatch does not edit the system configuration or change ESET.

Paused addresses appear in orange above the network view. Use **Resume IP** there before uninstalling. Rules are temporary and clear on reboot. The display reflects locally recorded rules. An external firewall reset can invalidate them.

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

## Release builds

A successful push to `main` triggers the macOS tests and a universal build. GitHub Actions checks the extracted app, then publishes a ZIP and SHA-256 file with the next patch version. Manual runs on main skip previously tagged commits. Release installations pick up the new version on their next automatic check.

Run `./package-app 1.0.0` on a Mac with the Command Line Tools to build the same bundle in `build-output/release`. The package includes offline country data. It generates user-specific launch paths during installation.

## Privacy and release

The monitor writes to `~/Library/Logs/perfwatch.log`. Counters live under `~/Library/Application Support/perfwatch`. Logs can include process, project directory and container names. Notifications may show process or container names. The local baseline stores process IDs, start times and resource counters. Generated agents contain absolute paths. Keep all of these private. Use synthetic examples in bug reports.

This public repository does not yet have an open-source licence.
