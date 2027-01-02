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

**What is slowing your Mac down, and what can you do about it?** Perfwatch watches CPU, memory pressure, heat and screen freezes while you work. Click the coloured bars to read the answer in one sentence, see which apps are behind it and quit them from the same place. In Greek and English.

<p align="center">
  <a href="docs/images/overview.png"><img src="docs/images/overview.png" width="32%" alt="Overview saying the Mac is working very hard, with the busiest apps and a Quit button"></a>
  <a href="docs/images/today.png"><img src="docs/images/today.png" width="32%" alt="Today showing a strip of the whole day with load, freezes and a growing app"></a>
  <a href="docs/images/network.png"><img src="docs/images/network.png" width="32%" alt="Live network speeds and connected apps in dark mode"></a>
</p>

<p align="center"><sub>Overview · Today · Live network — click a screenshot to enlarge. All readings are examples.</sub></p>

| When you notice… | Open… |
| --- | --- |
| 📈 The fans spin up | **Overview** to see which apps are busy now, and quit one if it helps. |
| 🟡 The menu icon changes | **Overview** for the reason in plain words. |
| 🕓 A freeze earlier in the day | **Today** and click its mark to see what was busy around it. |
| 🌐 A large upload | **Network** to compare traffic by app or remote IP over up to 30 days. |
| 🚫 An unfamiliar connection | **By IP** to see which apps share the address before you block it. |
| 💾 Little space, or a tired battery | **Mac** for storage, large folders, battery health and what keeps it awake. |

Monitoring starts at login. History stays on your Mac. Automatic recovery is off by default. [Network lookups](#network) and [update checks](#automatic-updates) can contact external services.

## IP filtering

**Which app sent that data?** In the example below, the browser downloaded the most, but Sync Helper uploaded 41 MB. Both used the same address. Blocking it would interrupt both apps and Mail.

<p align="center">
  <a href="docs/images/ip-list.png"><img src="docs/images/ip-list.png" width="32%" alt="By IP view with received and sent totals for each address"></a>
  <a href="docs/images/ip-apps.png"><img src="docs/images/ip-apps.png" width="32%" alt="Traffic for one shared address broken down by Browser, Sync Helper and Mail"></a>
  <a href="docs/images/ip-blocked.png"><img src="docs/images/ip-blocked.png" width="32%" alt="A blocked address in orange with an Unblock button"></a>
</p>

<p align="center"><sub>Find the address · Check who uses it · Unblock from the orange row<br>Illustrative traffic. The blocked state is simulated.</sub></p>

1. **Find an address.** Open **Network → By IP**, select a period and click **Sent** or **Received** to sort. Click an address to see its apps. To start with an app instead, click its name in **By app**.
2. **Check the impact.** A shared server can host several unrelated services. A country estimate or server name alone cannot tell you whether an address is safe.
3. **Block or unblock.** Choose **Block**, read the question in the panel and approve the macOS administrator prompt. The orange row stays visible even after the connection disappears. Choose **Unblock** there to remove the rule.

> [!IMPORTANT]
> A block stops outbound traffic to one address for **every app and user on this Mac**. Other addresses remain reachable. Rules clear on reboot. **Pause graph** only freezes the chart. [Read how the packet filter works](#inspect-or-block-an-address).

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

Click the coloured bars in the macOS menu bar. The panel opens with one sentence about your Mac, the reason and, when something is wrong, the apps behind it. The same five bars appear beside the sentence. Each state has its own shape, so you do not need to tell the colours apart.

- **Green, an arch:** everything is running well.
- **Yellow, rising bars:** worth a look. CPU use of at least 75%, high memory pressure, a hot Mac, an app that keeps using more memory, a recent freeze, or a part of Perfwatch that has stopped.
- **Orange, all tall:** CPU use of at least 90%.
- **Red, uneven:** critical memory pressure or heat.
- **Grey, flat:** Perfwatch has just started or the Mac has just woken.

Trouble on the Mac comes before trouble in Perfwatch itself. While the panel is open, CPU and memory pressure are read live every three seconds, and the sentence changes only when a new state lasts about 15 seconds. The menu bar icon uses the latest recorded reading. It moves once when the state changes and is still otherwise. High memory use alone is normal when macOS reports low memory pressure.

Reopening the panel within two minutes returns to the same tab. Later it starts with Overview. Use ⌘1 to ⌘5 to change tabs and ⌘R to refresh.

**Overview** shows CPU, memory, heat and storage, each with a link to more detail, and a chart of the last hour, six hours or the day. Freezes and alerts are marked on the chart. Click a mark to open it in Today. Move the pointer over the chart to see what was busy at that time. Times without readings are marked and never joined by a line. Memory is counted like Activity Monitor: apps, wired and compressed memory, without cached files. Readings from before version 1.0.5 counted the cache too, so the chart leaves their memory out.

**Apps** lists the 15 busiest apps right now. Sort by CPU, memory, energy or disk writes. CPU is a share of the whole Mac. Activity Monitor counts 100% for each core, so its numbers are higher. Helper processes count towards their app, and common macOS helpers such as Spotlight have a short explanation. **Quit** appears for ordinary apps in an Applications folder. It asks for confirmation, respects `PROTECTED_PROCESSES` and lets the app save your work. It never forces an app to close. Afterwards Perfwatch shows the CPU load before and after. macOS hides the counters of some system processes here. Power is an estimate from macOS and may be missing on Intel Macs.

**Today** tells the story of the day: a strip from midnight to midnight, the peaks, apps that kept using more memory and everything that happened. Click an event to see the closest reading. Failed Perfwatch checks are listed at the end.

Memory growth counts once per process. The latest increase replaces earlier readings because they can share a baseline. Use **Check again** to compare with the previous check, and **Actions** for more.

- **Details** shows the process ID, executable and working directory when available. For a recognised local Docker Desktop or Podman VM, it also lists active containers, images and Compose projects.
- **Keep watching** pins the card and plots up to 60 checks from the current menu session.
- **Stop alerts until it quits** silences growth notifications for this instance of the process. Its readings stay in history.
- **Pause** suspends one container. It keeps its memory and requests may time out. Choose **Resume** to continue.
- **Restart** can interrupt active work. Restarting a VM affects every workload inside it, and some may need starting again. For supported Mac apps, save your work first. Perfwatch asks the app to quit and reopens it only after it exits.

Perfwatch asks for confirmation before pausing, resuming or restarting anything. Container controls require the local engine’s CLI.

**Mac** shows available storage, battery capacity and charge cycles, what keeps the Mac awake, compressed memory, swap and the time since the last restart. **Measure large folders** adds up common cache, package and model folders for at most six seconds each. Incomplete results say “at least”. Perfwatch only opens these folders in Finder and never deletes files.

The **•••** menu changes the language, checks for updates and opens the daily report, log, history, settings and checks. **Copy health summary** copies the macOS version, Mac model, totals and check results for a support request, without app names, folders or addresses.

### Language

New installations start in Greek. Updates keep your language, and versions up to 1.0.4 stay in English. Switch in the installer or in the **•••** menu. The panel changes at once, and notifications and the daily report follow. The log keeps its neutral English lines, so existing scripts that read it continue to work.

## Network

Open **Network** to see incoming and outgoing bytes per second. The menu keeps up to one hour of rates in memory, sampling about every ten seconds in the background and every second while Live is open. Choose the last minute, five minutes or hour. **Pause graph** freezes the live display. Usage history continues to accumulate.

Click an app to see remote IP addresses, TCP or UDP ports and its process ID. Addresses refresh roughly every five seconds. **Look up server names** is on by default. Visible public addresses trigger background reverse DNS lookups through your system resolver, which can see the queried addresses. Turn off **Look up server names** to stop lookups. Results stay in memory until you leave Network. A reverse name may be unavailable or belong to a shared server. It cannot establish the exact website or URL an app requested.

Country estimates use a local IPv4 and IPv6 index. Installation and upgrades download the [IP Location DB geo-whois-asn-country ranges](https://github.com/sapics/ip-location-db) (CC0) via jsDelivr. The download sends no monitored addresses. If unavailable, the previous index stays in place. To refresh manually, run `./update-countries` and restart the menu. The country describes the address allocation and can differ from the server location, especially for VPNs and distributed networks.

Perfwatch reads external TCP and UDP counters from macOS `nettop`. Rates are estimates. Brief connections, unconnected UDP and processes hidden by macOS may be missing. Connections can include inbound peers. The menu clears the live connection list and DNS results when you leave Network. It never reads packet contents.

### Usage history

Choose **Network → By app** or **Network → By IP**, then **Today**, **Yesterday**, **7 days** or **30 days**. The longer periods include today. Each row shows received, sent and combined bytes. Click a column heading to sort. Longer lists can be filtered by name or address, with a subtotal. App totals group processes with the same name. The IP view combines all visible connections to each remote address across ports and apps.

History begins with the first sample after installation. The first observation after a restart or a long gap establishes a baseline. Subsequent changes count towards the local day on which they were observed. The first day can be partial. No samples means missing coverage, not zero usage. App and IP totals may differ when macOS does not expose a connection’s address or individual counters. Use these estimates for troubleshooting, not billing.

Perfwatch keeps the current day and 29 previous days in `~/Library/Application Support/perfwatch/network-usage`. Each private file holds the start time, daily totals and the bytes attributed to each executable at each remote IP. It stores no ports or hostnames. Files are saved about every two minutes and when the menu quits, so a crash can lose the last two minutes. They are retained on uninstall. Keep this folder private.

### Inspect or block an address

Click an app in **By app** to see its remote addresses. Each row combines all ports for that app and address. A zero means Perfwatch saw the connection but measured no bytes. Missing addresses and traffic from before attribution started appear as **Unattributed**.

Click an address in **By IP** to see which apps used it in the selected period. Right-click a row to copy the numeric address or executable filename. When macOS hides the executable path, Perfwatch uses the name reported by nettop.

**Block** asks for confirmation and macOS administrator approval. It adds an outbound packet filter rule for one address across all apps and users. It can interrupt existing connections and unrelated services sharing that address. Other addresses remain reachable. It requires the standard macOS packet filter anchor. Perfwatch does not edit the system configuration or change ESET.

Blocked addresses appear in orange above the network view. Use **Unblock** there before uninstalling. Rules are temporary and clear on reboot. The display reflects locally recorded rules. An external firewall reset can invalidate them.

## Read the local log

The sampler wakes once a minute. Normally it takes a full sample every five minutes. Low idle time, memory pressure, a stall, or a process that newly shows high CPU or sustained growth prompts extra observations for about two minutes. These observations never advance restart or idle counters.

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

Open `config.plist` from the menu. The installed copy lives in `~/Library/Application Support/perfwatch`. See [the defaults](config.example.plist) for the available positive integer thresholds. The sampler reads changes on its next invocation. Upgrade to reload settings in the continuous heartbeat too. With invalid settings, monitoring continues with the defaults, recovery is suspended and the log records an error once a day.

Use exact names in these arrays. A protected child protects the entire development server tree. A protected container protects its Compose group, even while that container is stopped.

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
