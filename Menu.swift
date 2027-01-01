import AppKit
import QuartzCore
import SwiftUI
import Foundation

struct Check: Equatable {
    let name: String
    let problem: String?
}

func freshness(_ date: Date?, now: Date, limit: TimeInterval) -> Bool {
    guard let date = date else { return false }
    let age = now.timeIntervalSince(date)
    return age >= 0 && age <= limit
}

func sampleSummary(_ log: String) -> String {
    for line in log.components(separatedBy: .newlines).reversed() {
        guard let cpu = line.range(of: " | cpu "),
              let mem = line.range(of: " | mem ", range: cpu.upperBound..<line.endIndex),
              let end = line.range(of: " | pressure ", range: mem.upperBound..<line.endIndex) else { continue }
        return "CPU \(line[cpu.upperBound..<mem.lowerBound]), memory \(line[mem.upperBound..<end.lowerBound])"
    }
    return "CPU and memory unavailable"
}

func restartEnabled(_ output: String) -> Bool {
    output.range(of: #"(?m)^\s*PERFWATCH_RESTART_EVENTS\s*=>\s*1\s*$"#, options: .regularExpression) != nil
}

func isRunning(_ output: String) -> Bool {
    output.range(of: #"(?m)^\s*state\s*=\s*running\s*$"#, options: .regularExpression) != nil
}

func command(_ executable: String, _ arguments: [String], timeout: TimeInterval? = nil) -> (Int32, String) {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do {
        try process.run()
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        if let timeout { DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline) }
        defer { deadline.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    } catch { return (-1, "") }
}

func tail(_ url: URL) -> String {
    guard let file = try? FileHandle(forReadingFrom: url) else { return "" }
    defer { try? file.close() }
    guard let size = try? file.seekToEnd() else { return "" }
    try? file.seek(toOffset: size > 131072 ? size - 131072 : 0)
    return String(decoding: file.readDataToEndOfFile(), as: UTF8.self)
}

func modified(_ url: URL) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
}

func checks(state: URL, now: Date, main: (Int32, String), ui: (Int32, String), heartbeat: (Int32, String), permission: Bool?) -> [Check] {
    func marker(_ file: String, _ limit: TimeInterval) -> Bool {
        freshness(modified(state.appendingPathComponent(file)), now: now, limit: limit)
    }
    return [
        Check(name: "Sampler agent", problem: main.0 == 0 ? nil : "not loaded"),
        Check(name: "Samples", problem: marker("last-success", 720) ? nil : "missing or stale"),
        Check(name: "UI probe", problem: ui.0 == 0 && isRunning(ui.1) && marker("ui-alive", 240) ? nil : "not running or stale"),
        Check(name: "Heartbeat", problem: heartbeat.0 == 0 && isRunning(heartbeat.1) && marker("heartbeat-alive", 240) ? nil : "not running or stale"),
        Check(name: "Event recovery", problem: permission == false ? "permission unavailable" : nil)
    ]
}

func selfTest() {
    func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }
    let now = Date(timeIntervalSince1970: 10000)
    expect(freshness(now.addingTimeInterval(-240), now: now, limit: 240), "fresh boundary")
    expect(!freshness(now.addingTimeInterval(-241), now: now, limit: 240), "stale boundary")
    expect(!freshness(nil, now: now, limit: 720), "missing marker")
    expect(!freshness(now.addingTimeInterval(1), now: now, limit: 720), "future marker")
    expect(restartEnabled("\tPERFWATCH_RESTART_EVENTS => 1\n"), "enabled environment")
    expect(!restartEnabled("PERFWATCH_RESTART_EVENTS => 0\n"), "disabled environment")
    expect(isRunning(" state = running\n") && !isRunning(" state = waiting\n"), "agent state")
    let log = "date | cpu 60% idle | mem 5G used | pressure 0 | disk 1\nnoise\ndate | cpu 40% idle | mem 6G used | pressure 1 | disk 1\n"
    expect(sampleSummary(log) == "CPU 40% idle, memory 6G used", "latest sample")
    expect(sampleSummary("empty") == "CPU and memory unavailable", "missing sample")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    do {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = GrowthIdentity.current(getpid())!
        try identity.ignore(true, in: root)
        expect(identity.ignored(in: root), "mute only this process")
        let recycled = GrowthIdentity(pid: getpid(), start: identity.start + 1)
        expect(!recycled.ignored(in: root) && (try? recycled.ignore(false, in: root)) == nil, "reject reused PID")
        try identity.ignore(false, in: root)
        expect(!identity.ignored(in: root), "restore growth alerts")
        let id = String(repeating: "a", count: 64)
        let web = Container("\(id)|web|running|demo|web:1"[...])!
        let db = Container("\(String(repeating: "b", count: 64))|db|paused|demo|postgres"[...])!
        expect(Container("--bad|web|running|demo|web"[...]) == nil && db.state == "paused", "validate container identity")
        expect(Engine.detect(getpid()) == nil, "only Apple VM processes qualify for engine controls")
        expect(Engine.podman("lab").restartArguments == ["machine","restart","lab"] &&
               Engine.docker.restartArguments.prefix(2) == ["desktop","restart"], "restart only the named local engine")
        let listed = try Engine.active("\(db.id)|db|paused|demo|postgres\n\(id)|web|exited|demo|web:1")
        expect(listed == [db], "paused containers remain available for resume")
        let config = root.appendingPathComponent("config.plist")
        try PropertyListEncoder().encode(["PROTECTED_CONTAINERS": ["db"]]).write(to: config)
        expect((try? checkProtection(process: "vm", rows: [web,db], target: web, config: config)) == nil, "protected sibling")
        expect((try? checkProtection(process: "vm", rows: [db], target: nil, config: config)) == nil, "protected VM")
        try checkProtection(process: "vm", rows: [web], target: web, config: config)
        for name in ["last-success", "ui-alive", "heartbeat-alive"] {
            let url = root.appendingPathComponent(name)
            try Data().write(to: url)
            try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
        }
        let good = checks(state: root, now: now, main: (0, ""), ui: (0, "state = running"), heartbeat: (0, "state = running"), permission: true)
        expect(good.allSatisfy { $0.problem == nil }, "healthy checks")
        let bad = checks(state: root, now: now.addingTimeInterval(721), main: (1, ""), ui: (0, "state = waiting"), heartbeat: (1, ""), permission: false)
        expect(bad.allSatisfy { $0.problem != nil }, "unhealthy checks")
    } catch { fputs("FAIL: isolated fixture\n", stderr); exit(1) }
    let timestamp = DateFormatter()
    timestamp.locale = Locale(identifier: "en_US_POSIX")
    timestamp.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let date = timestamp.date(from: "2026-01-02 12:00:00")!
    let example = Timeline(log: """
    2026-01-01 11:30:00 ALERT old
    2026-01-02 11:30:00 load 1 | cpu 65% idle | mem 4G used | pressure 1 | disk 55 GB free | top: searchpartyd 723989509%, Example App 156.5%
    2026-01-02 11:31:00 EXTRA idle 42.5% | used 512M | pressure 2 | top: Example App 90.0%
    2026-01-02 11:33:00 load malformed
    2026-01-02 11:35:00 UI_STALL 5.5s | top: Example App 56%
    2026-01-02 11:35:00 ALERT The screen froze for 5.5 seconds
    2026-01-02 11:45:00 VERIFY docker example stopped | idle 1 -> 2
    2026-01-02 11:46:00 VERIFY server 1 still-running | idle 1 -> 2
    """, now: date)
    expect(example.samples.count == 2 && example.samples.first?.cpu == 35, "CPU used")
    expect(example.samples.last?.memory == 0.5 && example.samples.last?.cpu == 57.5, "extra samples")
    expect(example.peaks["searchpartyd"] == nil && example.samples.first?.top == "Example App 156.5%", "exclude impossible CPU from chart and hover")
    expect(example.disk == "55 GB free" && example.peaks["Example App"] == 156.5, "disk and CPU peaks")
    expect(example.incidents.count == 2 && example.stalls == 1, "event deduplication and date filter")
    expect(example.verified == 1 && example.unconfirmed == 1, "recovery outcomes")
    func level(_ cpu: Double, pressure: Int = 1, thermal: String = "Nominal",
               failures: Int = 0, events: Int = 0, age: TimeInterval = 0) -> Level {
        var timeline = Timeline(log: "", now: date)
        timeline.samples = [Sample(date: date.addingTimeInterval(-age), cpu: cpu, memory: 8, pressure: pressure, top: "")]
        timeline.recent = events
        return Condition(timeline, now: date, thermal: thermal, problems: Array(repeating: "failed", count: failures)).level
    }
    expect(level(74.9) == .good && level(75) == .caution && level(90) == .high, "load boundaries")
    expect(level(5, pressure: 2) == .caution && level(5, pressure: 4) == .critical, "pressure")
    expect(level(0, thermal: "Critical") == .critical && level(0, failures: 1) == .caution, "health")
    expect(level(2, events: 3) == .caution && level(99, age: 721) == .caution, "recent and stale")
    expect(example.recent == 0, "past events expire")
    let growthLog = """
    2026-01-02 11:51:00 GROWTH 501 Example +696 MiB RSS across 3 increases
    2026-01-02 11:53:00 GROWTH 502 Example 2 +519 MiB RSS across 3 increases
    2026-01-02 11:54:00 GROWTH 503 Example 3 +672 MiB RSS across 3 increases
    2026-01-02 11:55:00 GROWTH 501 Example +918 MiB RSS across 4 increases | muted
    2026-01-02 11:59:00 EXTRA idle 78% | used 61G | pressure 1
    """
    let growth = Timeline(log: growthLog, now: date)
    expect(growth.attentionCount == 3 && growth.growth[501]?.increase == 918 && growth.growth[501]?.count == 2, "group rolling increases by process")
    expect(Condition(growth, now: date, thermal: "Nominal", problems: []).level == .caution, "growth alone is not critical")
    var card = growth.growth[501]!
    card.resident = 1024
    card.change = 0
    expect(card.advice(pressure: 1).contains("stable"), "stable memory")
    card.change = 50
    expect(card.advice(pressure: 2).contains("under pressure") && card.advice(pressure: nil).contains("unavailable"), "pressure and stale data")
    card.change = -10
    expect(card.advice(pressure: 1).contains("falling"), "falling memory")
    let later = Timeline(log: growthLog, now: date.addingTimeInterval(601))
    expect(later.attentionCount == 0 && later.growth.count == 3, "history remains after attention expires")
    expect(level(2, failures: 3) == .critical, "multiple active failures")
    let meter = MeterView(frame: NSRect(x: 0, y: 0, width: 28, height: 22))
    meter.display(.good, animate: true)
    expect(meter.bars.count == 5 && meter.bars.allSatisfy { $0.animation(forKey: "pulse") != nil }, "animated bars")
    meter.display(.caution, animate: false)
    expect(meter.bars.allSatisfy { $0.animation(forKey: "pulse") == nil }, "reduce motion")
    let countries = CountryIndex(v4: Data([1,0,0,0,1,0,0,255,65,85, 2,0,0,0,2,0,0,1,71,66]),
                                 v6: Data([32,1] + Array(repeating: 0, count: 14) + [32,1] + Array(repeating: 255, count: 14) + [68,69]))
    expect(countries.code("1.0.0.0") == "AU" && countries.code("1.0.0.255") == "AU", "country boundaries")
    expect(countries.code("1.0.1.1") == nil && countries.code("2.0.0.1") == "GB", "missing range")
    expect(countries.code("2001:db8::1") == "DE" && countries.code("::ffff:2.0.0.1") == "GB", "IPv6 country")
    expect(countries.code("192.168.0.1") == "local" && countries.code("fe80::1") == "local", "private addresses")
    expect(countries.code("invalid") == nil && CountryIndex(v4: Data([1]), v6: Data()).code("8.8.8.8") == nil, "invalid data")
    let connections = NetworkApp.parse("""
    ,interface,state,bytes_in,bytes_out,
    Example, Inc.123,,,2000,800,
    tcp4 192.0.2.1:5678<->198.51.100.10:443,en0,Established,1800,700,
    tcp4 127.0.0.1:5678<->127.0.0.1:80,lo0,Established,200,100,
    udp6 *.*<->*.*,,,,,
    Example.456,,,100,200,
    udp6 2001:db8::2.5555<->2001:db8::1.443,en0,,100,200,
    bad.123,,,invalid,0,
    """)
    expect(connections.count == 2 && connections["Example, Inc.123"]?.peers.count == 1, "app grouping")
    expect(connections["Example.456"]?.peers.first?.address == "2001:db8::1", "IPv6 and UDP")
    let feed = NetworkFeed()
    feed.accept(connections, details: true, now: date)
    expect(feed.history.isEmpty && feed.apps.isEmpty, "private background baseline")
    let next = NetworkApp.parse("Example, Inc.123,,,4000,1400,")
    feed.accept(next, details: false, now: date.addingTimeInterval(2))
    expect(feed.history.last?.speed.received == 1000 && feed.history.last?.speed.sent == 300, "network rate")
    feed.accept(connections, details: false, now: date.addingTimeInterval(3))
    expect(feed.history.last?.speed.received == 0, "counter reset")
    feed.paused = true
    feed.paused = false
    feed.accept(next, details: false, now: date.addingTimeInterval(4))
    expect(feed.history.count == 2, "resume resets baseline")
    feed.accept(next, details: false, now: date.addingTimeInterval(4000))
    expect(feed.history.isEmpty, "sleep and history expiry")
    let folder = root.appendingPathComponent("usage")
    defer { try? FileManager.default.removeItem(at: root) }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let midnight = calendar.startOfDay(for: date)
    let store = UsageStore(folder: folder, now: midnight, calendar: calendar)
    func traffic(_ n: Int) -> [String: NetworkApp] {
        NetworkApp.parse("""
        Browser.12,,,\(n),30,
        tcp4 192.0.2.1:1234<->198.51.100.2:443,en0,Established,\(n),30,
        Browser.13,,,20,\(n),
        tcp4 192.0.2.1:4321<->198.51.100.2:80,en0,Established,20,\(n),
        Editor.22,,,\(n),50,
        udp6 2001:db8::1.1234<->2001:db8::2.443,en0,,\(n),50,
        """)
    }
    store.record(traffic(5000), now: midnight.addingTimeInterval(-10))
    store.record(traffic(5010), now: midnight.addingTimeInterval(-5))
    store.record(traffic(5020), now: midnight)
    store.record(traffic(5025), now: midnight.addingTimeInterval(5))
    store.record(traffic(5030), now: midnight.addingTimeInterval(15))
    let today = store.summary(.today, ips: false, now: date)
    expect(today.totals["Browser"]?.received == 20 && today.totals["Browser"]?.sent == 20, "combine processes")
    expect(store.summary(.yesterday, ips: true, now: date).totals["198.51.100.2"]?.total == 20, "midnight and multiple ports")
    let shared = store.breakdown("198.51.100.2", period: .today, now: date)
    expect(shared["Browser"]?.received == 20 && shared["Browser"]?.sent == 20, "per-IP port aggregation")
    expect(store.breakdown("198.51.100.2", period: .yesterday, now: date)["Browser"]?.total == 20, "previous day")
    expect(store.breakdown("198.51.100.2", period: .week, now: date)["Browser"]?.total == 60, "weekly address totals")
    expect(AddressRule("127.0.0.1") == nil && AddressRule("::1") == nil && AddressRule("example.org") == nil, "literal unicast addresses only")
    expect(AddressRule("192.0.2.1/24") == nil && AddressRule("192.0.2.1; echo") == nil, "no ranges or shell input")
    expect(AddressRule("2001:db8::1")?.filter == "block drop out quick inet6 from any to 2001:db8::1", "IPv6 rule")
    let restored = UsageStore(folder: folder, now: date, calendar: calendar)
    expect(restored.breakdown("198.51.100.2", period: .today, now: date)["Browser"]?.total == 40, "attribution survives reload")
    let browser = restored.addresses(for: "Browser", period: .week, now: date)
    expect(browser.count == 1 && browser["198.51.100.2"]?.received == 30 && browser["198.51.100.2"]?.sent == 30, "reverse lookup across ports and days")
    expect(restored.addresses(for: "Editor", period: .yesterday, now: date)["2001:db8::2"]?.total == 10, "IPv6 app history")
    expect(restored.addresses(for: "Absent", period: .month, now: date).isEmpty, "unknown app")
    restored.record(traffic(100000), now: date)
    let extra = NetworkApp.parse("""
    Browser.12,,,100000,30,
    tcp4 192.0.2.1:1234<->198.51.100.2:443,en0,Established,100000,30,
    tcp4 192.0.2.1:8888<->203.0.113.7:443,en0,Established,0,0,
    """)
    restored.record(extra, now: date.addingTimeInterval(5))
    let endpoints = restored.addresses(for: "Browser", period: .today, now: date)
    expect(endpoints.count == 2 && endpoints["203.0.113.7"]?.total == 0 && endpoints["198.51.100.2"]?.total == 40, "multiple IPs and zero-byte peers")
    expect(restored.summary(.week, ips: true, now: date).totals["2001:db8::2"]?.total == 30, "restart baseline")
    expect(restored.summary(.week, ips: false, now: date.addingTimeInterval(6*86400)).days == 1, "inclusive seven days")
    expect(restored.summary(.month, ips: false, now: date.addingTimeInterval(29*86400)).days == 1, "inclusive month")
    let expired = UsageStore(folder: folder, now: date.addingTimeInterval(30*86400), calendar: calendar)
    expect(expired.failure == nil && (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true, "expiry")
    let legacy = try? JSONDecoder().decode(UsageDay.self, from: Data(#"{"start":0,"apps":{},"ips":{}}"#.utf8))
    expect(legacy != nil && legacy?.byAddress == nil, "legacy totals")
    let bot = Release.Actor(login: "github-actions[bot]")
    let archive = Data("example".utf8)
    let asset = Release.Asset(id: 1, name: "test", size: archive.count, digest: "sha256:" + Release.digest(archive), uploader: bot)
    let release = Release(tag_name: "v1.0.10", target_commitish: String(repeating: "a", count: 40), author: bot, draft: false, prerelease: false, assets: [asset])
    expect((try? release.newer(than: "1.0.9")) == true, "numeric version comparison")
    expect((try? release.newer(than: "1.0.10")) == false && (try? release.newer(than: "2.0.0")) == false, "no downgrades")
    expect(!Release.valid("1.0.1-beta") && !Release.valid("../1.2.3"), "reject invalid versions")
    expect((try? release.verify(archive, asset: asset)) != nil, "authentic archive")
    expect((try? release.verify(Data("changed".utf8), asset: asset)) == nil, "tampered archive")
    print("Self-test passed")
}

// The compositor animates the five layers. Clicks still go to the status button.
final class MeterView: NSView {
    let bars = (0..<5).map { _ in CALayer() }
    private var current: Level?
    private var animated = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        for (index, bar) in bars.enumerated() {
            bar.position = CGPoint(x: bounds.midX + CGFloat(index - 2) * 4, y: bounds.midY)
        }
    }

    func display(_ level: Level, animate: Bool) {
        guard current != level || animate != animated else { return }
        current = level
        animated = animate
        wantsLayer = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            if bar.superlayer == nil { layer?.addSublayer(bar) }
            bar.bounds = CGRect(x: 0, y: 0, width: 3.5, height: [7, 12, 16, 12, 7][index])
            bar.cornerRadius = 1.75
            bar.borderWidth = 0.5
            bar.borderColor = NSColor.black.withAlphaComponent(0.38).cgColor
            bar.backgroundColor = level.color.cgColor
            bar.removeAnimation(forKey: "pulse")
            if animate {
                let pulse = CABasicAnimation(keyPath: "transform.scale.y")
                pulse.fromValue = 0.48
                pulse.toValue = 1.0
                pulse.autoreverses = true
                pulse.duration = 1.2
                pulse.timeOffset = Double(index) * 0.44
                pulse.repeatCount = .infinity
                pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                bar.add(pulse, forKey: "pulse")
            }
        }
        CATransaction.commit()
        needsLayout = true
    }
}

final class MenuController: NSObject, NSPopoverDelegate {
    func popoverDidShow(_ notification: Notification) {
        data.isOpen = true
        if data.tab == 3 { data.network.watch(true) }
    }

    func popoverDidClose(_ notification: Notification) {
        data.isOpen = false
        if data.tab == 3 { data.network.watch(false) }
    }

    let status = NSStatusBar.system.statusItem(withLength: 28)
    let state = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/perfwatch")
    let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/perfwatch.log")
    let label: String
    var previous: [String: String] = [:]
    var initialized = false
    var busy = false
    var timer: Timer?
    let data = DashboardData()
    let popover = NSPopover()
    let meter = MeterView(frame: .zero)

    func updateIcon() {
        let condition = data.condition
        let description = "Perfwatch · \(condition.level.rawValue) · \(condition.reason)"
        status.button?.toolTip = description
        status.button?.setAccessibilityLabel(description)
        meter.display(condition.level, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func sizeDashboard(available: NSSize) {
        let size = NSSize(width: min(448, available.width - 20), height: min(638, available.height - 28))
        popover.contentViewController?.preferredContentSize = size
        popover.contentViewController?.view.setFrameSize(size)
        popover.contentSize = size
    }

    @objc func toggle() {
        guard let button = status.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        data.cursor = nil
        data.error = nil
        refresh()
        if let screen = button.window?.screen ?? NSScreen.main {
            sizeDashboard(available: screen.visibleFrame.size)
        }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func open(_ key: String) {
        let url: URL
        switch key {
        case "activity": url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
        case "log": url = log
        default: url = state.appendingPathComponent(key)
        }
        if NSWorkspace.shared.open(url) { popover.performClose(nil) }
        else { data.error = "Could not open \(url.lastPathComponent)." }
    }

    init(label: String) { self.label = label; super.init() }
    func start() {
        if let button = status.button {
            button.title = ""
            meter.frame = button.bounds
            meter.autoresizingMask = [.width, .height]
            button.addSubview(meter)
            updateIcon()
        }
        status.button?.target = self
        status.button?.action = #selector(toggle)
        data.refresh = { [weak self] in self?.refresh() }
        data.open = { [weak self] key in self?.open(key) }
        popover.delegate = self
        data.network.usage = UsageStore(folder: state.appendingPathComponent("network-usage"))
        data.network.watch(false)
        data.updates.start()
        popover.behavior = .transient
        let host = NSHostingController(rootView: Dashboard(data: data))
        host.sizingOptions = []
        popover.contentViewController = host
        sizeDashboard(available: NSScreen.main?.visibleFrame.size ?? NSSize(width: 800, height: 720))
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.refresh() }
    }
    func refresh() {
        guard !busy else { return }
        busy = true
        data.refreshing = true
        let state = self.state, log = self.log, label = self.label
        let previousTimeline = data.timeline
        data.copied = nil
        DispatchQueue.global(qos: .utility).async {
            let prefix = "gui/\(getuid())/"
            let main = command("/bin/launchctl", ["print", prefix + label])
            let ui = command("/bin/launchctl", ["print", prefix + label + ".uiprobe"])
            let heartbeat = command("/bin/launchctl", ["print", prefix + label + ".heartbeat"])
            let permission: Bool? = main.0 == 0 && restartEnabled(main.1) ? command("/usr/bin/sudo", ["-n", "-l", "/usr/bin/killall", "fseventsd"]).0 == 0 : nil
            let results = checks(state: state, now: Date(), main: main, ui: ui, heartbeat: heartbeat, permission: permission)
            let now = Date()
            let text = (try? String(contentsOf: log, encoding: .utf8)) ?? tail(log)
            var readings = Timeline(log: text, now: now)
            readings.measureGrowth(previous: previousTimeline)
            let timeline = readings
            DispatchQueue.main.async {
                self.data.now = now
                self.data.timeline = timeline
                self.show(results, summary: sampleSummary(text), recovery: permission)
            }
        }
    }
    func show(_ results: [Check], summary: String, recovery: Bool?) {
        busy = false
        let problems = results.filter { $0.problem != nil }
        data.refreshing = false
        data.problems = problems.map { "\($0.name) · \($0.problem ?? "")" }
        var health = [problems.isEmpty ? "Health: OK" : "Health: attention needed"]
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "Nominal"
        case .fair: thermal = "Fair"
        case .serious: thermal = "Serious"
        case .critical: thermal = "Critical"
        @unknown default: thermal = "Unknown"
        }
        data.thermal = thermal
        updateIcon()
        health += ["Thermal: \(thermal)", summary]
        for check in results {
            let value = check.problem ?? (check.name == "Event recovery" && recovery == nil ? "disabled or unknown" : "OK")
            health.append("\(check.name): \(value)")
            if initialized, let old = previous[check.name], old != value {
                let message = "\(check.name): \(value)"
                DispatchQueue.global(qos: .utility).async {
                    _ = command("/usr/bin/osascript", ["-e", "display notification \"\(message)\" with title \"Perfwatch\""])
                }
            }
            previous[check.name] = value
        }
        initialized = true
        data.checks = Array(health.dropFirst(3))
        health.append("Indicator: \(data.condition.level.rawValue) · \(data.condition.reason)")
        try? (health.joined(separator: "\n") + "\n").write(to: state.appendingPathComponent("health.txt"), atomically: true, encoding: .utf8)
    }
}

@main struct MenuApp {
    static func main() {
        if CommandLine.arguments.count == 2 && CommandLine.arguments[1] == "--test" {
            selfTest()
        } else if CommandLine.arguments == [CommandLine.arguments[0], "--install-latest"] {
            umask(0o077)
            do {
                let release = try Updater.latest()
                let version = Updater.current ?? "1.0.0"
                guard try release.newer(than: version) else { print("No newer stable release"); return }
                let executable = try Updater.prepare(release, current: version)
                try Updater.install(executable, version: release.version)
                print("Submitted verified update to " + release.version)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        } else if CommandLine.arguments.count == 2 && !CommandLine.arguments[1].isEmpty && !CommandLine.arguments[1].hasPrefix("-") {
            umask(0o077)
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let controller = MenuController(label: CommandLine.arguments[1])
            controller.start()
            app.run()
        } else {
            fputs("Usage: perfwatch-menu <main-launchd-label> | --test\n", stderr)
            exit(2)
        }
    }
}
