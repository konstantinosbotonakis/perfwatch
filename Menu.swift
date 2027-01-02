import AppKit
import QuartzCore
import SwiftUI
import Foundation
import Combine

func freshness(_ date: Date?, now: Date, limit: TimeInterval) -> Bool {
    guard let date = date else { return false }
    let age = now.timeIntervalSince(date)
    return age >= 0 && age <= limit
}

func restartEnabled(_ output: String) -> Bool {
    output.range(of: #"(?m)^\s*PERFWATCH_RESTART_EVENTS\s*=>\s*1\s*$"#, options: .regularExpression) != nil
}

func isRunning(_ output: String) -> Bool {
    output.range(of: #"(?m)^\s*state\s*=\s*running\s*$"#, options: .regularExpression) != nil
}

// A hung helper would stop a view from updating, so every call has a limit unless the user has to answer it.
func command(_ executable: String, _ arguments: [String], timeout: TimeInterval? = 20, keeping: ((String) -> Bool)? = nil) -> (Int32, String) {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    // launchd sets no locale, and ps and lsof then garble names that are not ASCII.
    process.environment = ProcessInfo.processInfo.environment.merging(["LC_CTYPE": "UTF-8"]) { _, new in new }
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do {
        try process.run()
        let deadline = DispatchWorkItem {
            guard process.isRunning else { return }
            process.terminate()
            // Some helpers ignore the polite request.
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        }
        if let timeout { DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline) }
        defer { deadline.cancel() }
        let data: Data
        if let keeping {
            // The open files of a virtual machine fill 20 MB. Keep only the lines that matter.
            var kept = Data(), rest = Data(), open = true
            func check(_ line: Data) { if keeping(String(decoding: line, as: UTF8.self)) { kept.append(line); kept.append(10) } }
            while open {
                autoreleasepool {
                    let chunk = pipe.fileHandleForReading.availableData
                    open = !chunk.isEmpty
                    var start = chunk.startIndex
                    while let end = chunk[start...].firstIndex(of: 10) {
                        check(rest + chunk[start..<end])
                        rest.removeAll(keepingCapacity: true)
                        start = end + 1
                    }
                    rest.append(chunk[start...])
                }
            }
            if !rest.isEmpty { check(rest) }
            data = kept
        } else { data = pipe.fileHandleForReading.readDataToEndOfFile() }
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    } catch { return (-1, "") }
}

func modified(_ url: URL) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
}

func checks(state: URL, now: Date, main: (Int32, String), ui: (Int32, String), heartbeat: (Int32, String), permission: Bool?) -> [Check] {
    func marker(_ file: String, _ limit: TimeInterval) -> Bool {
        freshness(modified(state.appendingPathComponent(file)), now: now, limit: limit)
    }
    func helper(_ name: Check.Name, _ result: (Int32, String), _ file: String) -> Check {
        Check(name: name, state: result.0 != 0 ? .notLoaded : !isRunning(result.1) ? .notRunning : marker(file, 240) ? .ok : .stale)
    }
    return [
        Check(name: .sampler, state: main.0 == 0 ? .ok : .notLoaded),
        Check(name: .samples, state: marker("last-success", 720) ? .ok : .stale),
        helper(.probe, ui, "ui-alive"),
        helper(.heartbeat, heartbeat, "heartbeat-alive"),
        Check(name: .recovery, state: permission.map { $0 ? .ok : .noPermission } ?? .off)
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
    Catalog.missing = { fputs("FAIL: missing text \($0)\n", stderr); exit(1) }
    let catalogs = Language.allCases.map(Catalog.init)
    let gaps = StringTests.problems(catalogs[0].entries, catalogs[1].entries)
    expect(gaps.isEmpty, gaps.joined(separator: ", "))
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
        let listed = try Engine.parse("\(db.id)|db|paused|demo|postgres\n\(id)|web|exited|demo|web:1")
        expect(listed.count == 2 && Engine.active(listed) == [db], "paused containers remain available for resume")
        let config = root.appendingPathComponent("config.plist")
        try PropertyListEncoder().encode(["PROTECTED_CONTAINERS": ["db"]]).write(to: config)
        expect((try? checkProtection(process: "vm", rows: [web,db], target: web, config: config)) == nil, "protected sibling")
        expect((try? checkProtection(process: "vm", rows: [db], target: nil, config: config)) == nil, "protected VM")
        let stopped = Container("\(String(repeating: "b", count: 64))|db|exited|demo|postgres"[...])!
        expect((try? checkProtection(process: "vm", rows: [web,stopped], target: nil, config: config)) == nil, "a stopped protected container protects its running group from a VM restart")
        expect((try? checkProtection(process: "vm", rows: [stopped], target: nil, config: config)) != nil, "a VM restart interrupts nothing that is stopped")
        try checkProtection(process: "vm", rows: [web], target: web, config: config)
        for name in ["last-success", "ui-alive", "heartbeat-alive"] {
            let url = root.appendingPathComponent(name)
            try Data().write(to: url)
            try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
        }
        let good = checks(state: root, now: now, main: (0, ""), ui: (0, "state = running"), heartbeat: (0, "state = running"), permission: true)
        expect(good.allSatisfy { !$0.failed }, "healthy checks")
        let bad = checks(state: root, now: now.addingTimeInterval(721), main: (1, ""), ui: (0, "state = waiting"), heartbeat: (1, ""), permission: false)
        expect(bad.allSatisfy(\.failed), "unhealthy checks")
        expect(settle(bad).filter(\.failed).map(\.name) == [.sampler, .probe, .heartbeat, .recovery], "after waking, only old markers are forgiven")
        expect(command("/bin/sh", ["-c", "printf 'ok\\316'"]).1.hasPrefix("ok"), "a cut letter keeps the output")
        expect(command("/bin/sh", ["-c", "seq 1 20000; printf last"], keeping: { $0.hasSuffix("9999") || $0 == "last" }).1 == "9999\n19999\nlast\n", "long output is filtered while it arrives")
        let began = Date()
        expect(command("/bin/sleep", ["20"], timeout: 0.2).0 != 0 && Date().timeIntervalSince(began) < 5, "time limit")
        let stubborn = Date()
        expect(command("/bin/sh", ["-c", "trap '' TERM; while :; do :; done"], timeout: 0.2).0 != 0 && Date().timeIntervalSince(stubborn) < 6, "time limit for a helper that ignores it")
        // Resume must finish when pf no longer knows the saved token.
        let stub = root.appendingPathComponent("stub"), rules = root.appendingPathComponent("rules")
        for folder in [stub, rules] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for (tool, body) in ["pfctl": "[ \"$1\" != -X ]", "stat": "echo 0"] {
            let url = stub.appendingPathComponent(tool)
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        let rule = AddressRule("198.51.100.7")!
        for name in [rule.key, rule.key + ".ref"] { try Data("1".utf8).write(to: rules.appendingPathComponent(name)) }
        let resume = rule.script(pause: false).replacingOccurrences(of: AddressRule.directory, with: rules.path)
            .replacingOccurrences(of: "PATH=", with: "PATH='\(stub.path)':")
        expect(command("/bin/sh", ["-c", resume]).0 == 0, "resume after a firewall reset")
        let markers = try FileManager.default.contentsOfDirectory(atPath: rules.path)
        expect(markers.isEmpty, "no stuck pause")
        // Measured folders count allocated blocks, and missing ones are reported as incomplete.
        try Data(repeating: 1, count: 300_000).write(to: rules.appendingPathComponent("file"))
        try FileManager.default.linkItem(at: rules.appendingPathComponent("file"), to: rules.appendingPathComponent("link"))
        let folder = FolderSize.measure("rules", home: root.path) { false }
        expect(folder.complete && (300_000..<600_000).contains(folder.bytes), "folder size, with a hard link counted once")
        expect(!FolderSize.measure("absent", home: root.path) { false }.complete, "missing folder")
    } catch { fputs("FAIL: isolated fixture\n", stderr); exit(1) }
    let timestamp = DateFormatter()
    timestamp.locale = Locale(identifier: "en_US_POSIX")
    timestamp.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let date = timestamp.date(from: "2026-01-02 12:00:00")!
    let example = Timeline(log: """
    2026-01-01 11:30:00 ALERT old
    2026-01-02 11:30:00 load 1 | cpu 65% idle | mem 4G used | pressure 1 | disk 55 GB free | top: searchpartyd 723989509%, Example App 156.5%
    2026-01-02 11:31:00 EXTRA idle 42.5% | used 512M | in use 0.5G | pressure 2 | top: Example App 90.0%
    2026-01-02 11:33:00 load malformed
    2026-01-02 11:35:00 UI_STALL 5.5s | top: Example App 56%
    2026-01-02 11:35:00 ALERT The screen froze for 5.5 seconds
    2026-01-02 11:45:00 VERIFY docker example stopped | idle 1 -> 2
    2026-01-02 11:46:00 VERIFY server 1 still-running | idle 1 -> 2
    """, now: date)
    expect(example.samples.count == 2 && example.samples.first?.cpu == 35, "CPU used")
    expect(example.samples.last?.memory == 0.5 && example.samples.first?.memory == nil && example.samples.last?.cpu == 57.5, "extra samples, and no memory figure from older lines")
    expect(example.peaks["searchpartyd"] == nil && example.samples.first?.top == "Example App 156.5%", "exclude impossible CPU from chart and hover")
    expect(example.peaks["Example App"] == 156.5, "CPU peaks")
    expect(example.incidents.map(\.kind) == [.monitor, .fixed, .freeze] && example.stalls == 1, "event deduplication and date filter")
    expect(example.verified == 1 && example.unconfirmed == 1, "recovery outcomes")
    let broken = [Check(name: .samples, state: .stale), Check(name: .probe, state: .notLoaded), Check(name: .heartbeat, state: .notRunning)]
    func cause(_ cpu: Double, pressure: Int = 1, thermal: ProcessInfo.ThermalState = .nominal,
               failures: Int = 0, events: Int = 0, age: TimeInterval = 0, live: Live? = nil) -> Condition.Cause {
        var timeline = Timeline(log: "", now: date)
        timeline.samples = [Sample(date: date.addingTimeInterval(-age), cpu: cpu, memory: 2, pressure: pressure, top: "")]
        timeline.recent = events
        if events > 0 { timeline.incidents = [Incident(id: 0, date: date, time: "", kind: .freeze, title: Phrase("event.memory"), detail: nil)] }
        return Condition(timeline, now: date, thermal: thermal, checks: Array(broken.prefix(failures)), live: live).cause
    }
    expect(cause(74.9) == .calm && cause(75) == .cpuBusy && cause(90) == .cpuHigh, "load boundaries")
    expect(cause(5, pressure: 2) == .memoryHigh && cause(5, pressure: 4) == .memoryCritical, "pressure")
    expect(cause(0, thermal: .critical) == .heatCritical && cause(0, thermal: .serious) == .heatHigh, "heat")
    expect(cause(0, failures: 1) == .helper && cause(99, age: 721) == .stale && cause(2, events: 3) == .event, "monitor trouble and events")
    expect(cause(5, pressure: 4, failures: 3) == .memoryCritical, "trouble on the Mac comes first")
    expect(cause(95, live: Live(cpu: 12, pressure: 1, memory: 2)) == .calm && cause(5, live: Live(cpu: 95, pressure: 1, memory: 2)) == .cpuHigh, "a live reading replaces the sample")
    let empty = Timeline(log: "", now: date)
    func early(_ settling: Bool, _ live: Live? = nil) -> Condition.Cause { Condition(empty, now: date, thermal: .nominal, checks: [], live: live, settling: settling).cause }
    let held = Condition(empty, now: date, thermal: .nominal, checks: [], live: Live(cpu: 95, pressure: 1, memory: 2), shown: 21)
    expect(held.cause == .cpuHigh && held.evidence.key == "cause.cpuFalling" && held.evidence.text.contains("21"), "a held verdict says that the load is falling")
    expect(early(true) == .waiting && early(false) == .missing && early(true, Live(cpu: 4, pressure: 1, memory: 2)) == .calm, "start and missing sampler")
    expect(example.recent == 0, "past events expire")
    let late = """
    2026-01-01 17:30:00 load 1 | cpu 90% idle | mem 4G used | in use 3.0G | pressure 1 | disk 55 GB free | top: Example 5.0%
    2026-01-01 23:58:00 load 1 | cpu 65% idle | mem 4G used | in use 3.0G | pressure 1 | disk 55 GB free | top: Example 156.5%
    2026-01-01 23:59:00 UI_STALL 5.5s | top: Example 56%
    """
    func night(_ time: String) -> Date { timestamp.date(from: "2026-01-02 " + time)! }
    let overnight = Timeline(log: late, now: night("00:01:00"))
    expect(overnight.recent == 1 && overnight.latest?.cpu == 35 && overnight.samples.isEmpty && overnight.stalls == 0, "status carries over midnight")
    expect(overnight.evening.count == 1, "only six hours of the evening")
    let turned = Timeline(log: """
    2026-01-01 23:50:00 EXTRA idle 40% | used 4G | in use 3.0G | pressure 2 | top: Example 5.0%
    2026-01-01 23:10:00 EXTRA idle 40% | used 4G | in use 3.0G | pressure 2 | top: Example 5.0%
    """, now: night("00:30:00"))
    expect(turned.evening.map(\.date) == turned.evening.map(\.date).sorted(), "readings are in order after the clock moves back")
    _ = DateInterval(start: night("00:30:00").addingTimeInterval(-21600), end: night("00:30:00")).spans(turned.evening) { $0.pressure >= 2 }
    let small = Timeline(log: late, now: night("00:20:00"))
    expect(small.incidents.isEmpty && small.evening.count == 1, "the evening stays on the chart")
    expect(Condition(small, now: night("00:20:00"), thermal: .nominal, checks: []).cause == .stale, "an old evening is not the current state")
    let zone = NSTimeZone.default
    NSTimeZone.default = TimeZone(identifier: "Europe/Athens")!
    // 00:25 UTC is 03:25 for the first time. The clocks go back at 01:00 UTC.
    let twice = Timeline(log: "2026-10-25 03:20:00 EXTRA idle 42.5% | used 512M | pressure 1 | top: Example 9.0%", now: Date(timeIntervalSince1970: 1_792_887_900))
    NSTimeZone.default = zone
    expect(twice.samples.count == 1, "samples in the repeated hour")
    let odd = Timeline(log: "2026-01-02 11:50:00 ALERT Stopped Clock (PID 7) has used 95% CPU for about 15 minutes | alert.cpu | name=Stopped Clock | pid=7 | cpu=95% | minutes=15\n2026-01-02 11:51:00 ALERT a | alert.report | b has used 9% CPU | alert.cpu | name=a   b | pid=8 | cpu=95% | minutes=15", now: date)
    expect(odd.incidents.map(\.kind) == [.cpu, .cpu], "odd process names keep their alerts")
    let kinds = Timeline(log: """
    2026-01-02 11:40:00 ALERT Memory pressure is high (level 2). Largest: Example 9.0 GB | alert.memory | level=2 | top=Example 9.0 GB
    2026-01-02 11:41:00 ALERT Mac thermal pressure is serious. Performance may be limited. | alert.thermal.serious
    2026-01-02 11:42:00 ALERT Only 12 GB free on the startup disk | alert.disk | free=12
    2026-01-02 11:43:00 ALERT Check DiagnosticReports for a new hang, panic or memory report | alert.report
    2026-01-02 11:44:00 ALERT fseventsd is using 900 MB. Busy for 0 minutes. | alert.fseventsd | memory=900 | minutes=0
    2026-01-02 11:45:00 ALERT Requested shutdown of idle development server PID 5 | alert.server | pid=5
    """, now: date)
    expect(kinds.incidents.map(\.kind) == [.other, .report, .disk, .heat, .memory], "every alert is listed, except those with their own log line")
    let growthLog = """
    2026-01-02 11:51:00 GROWTH 501 Example +696 MiB RSS across 3 increases
    2026-01-02 11:53:00 GROWTH 502 Example 2 +519 MiB RSS across 3 increases
    2026-01-02 11:54:00 GROWTH 503 Example 3 +672 MiB RSS across 3 increases
    2026-01-02 11:55:00 GROWTH 501 Example +918 MiB RSS across 4 increases | muted
    2026-01-02 11:59:00 EXTRA idle 78% | used 61G | pressure 1
    """
    let growth = Timeline(log: growthLog, now: date)
    expect(growth.attentionCount == 3 && growth.growth[501]?.increase == 918 && growth.growth[501]?.count == 2, "group rolling increases by process")
    expect(Condition(growth, now: date, thermal: .nominal, checks: []).level == .caution, "growth alone is not critical")
    let secret = DashboardData()
    secret.now = date
    secret.timeline = Timeline(log: "2026-01-02 11:55:00 GROWTH 501 SecretClient +918 MiB RSS across 4 increases\n2026-01-02 11:58:00 ALERT x | alert.cpu | name=SecretClient | pid=501 | cpu=90% | minutes=15\n2026-01-02 11:59:00 EXTRA idle 78% | used 1G | pressure 1", now: date)
    expect(secret.condition.headline.text.contains("SecretClient") && !secret.summary.contains("SecretClient"), "the summary names no app")
    for language in Language.allCases {
        Catalog.current = Catalog(language)
        // Every state, check and event must have its words in both languages.
        for check in Check.Name.allCases { for state in [Check.State.ok, .stale] { _ = Check(name: check, state: state).phrase.text } }
        _ = Check(name: .recovery, state: .off).phrase.text
        for level in Level.allCases { _ = L("level.\(level)") }
        for tab in Tab.allCases { _ = tab.title }
        let all: [Condition] = [(99.0, 4, 0, 0.0), (99, 1, 0, 0), (5, 2, 0, 0), (80, 1, 0, 0), (5, 1, 1, 0), (5, 1, 3, 0), (5, 1, 0, 800), (5, 1, 0, 0)].map { cpu, pressure, failures, age in
            var timeline = Timeline(log: "", now: date)
            timeline.samples = [Sample(date: date.addingTimeInterval(-age), cpu: cpu, memory: 2, pressure: pressure, top: "")]
            return Condition(timeline, now: date, thermal: .nominal, checks: Array(broken.prefix(failures)))
        } + [Condition(empty, now: date, thermal: .critical, checks: []), Condition(empty, now: date, thermal: .serious, checks: []),
             Condition(empty, now: date, thermal: .nominal, checks: []), Condition(empty, now: date, thermal: .nominal, checks: [], settling: true), Condition(growth, now: date, thermal: .nominal, checks: [])]
        for condition in all { _ = (condition.headline.text, condition.evidence.text, condition.advice?.text) }
        for state in [ProcessInfo.ThermalState.nominal, .fair, .serious, .critical] { _ = (L("heat.\(heat(state))"), L("heat.\(heat(state)).meaning")) }
        for event in example.incidents + secret.timeline.incidents { _ = (event.title.text, event.detail?.text) }
        for (copies, after) in [(1, nil), (0, nil), (0, 20.0)] as [(Int, Double?)] { _ = AppFeed.outcome("Example", copies: copies, before: 90, after: after).text }
    }
    Catalog.current = Catalog(.en)
    var card = growth.growth[501]!
    card.resident = 1024
    func advice(_ change: Int?, _ pressure: Int?) -> Phrase { card.change = change; return card.advice(pressure: pressure) }
    expect(Set([advice(0, 1), advice(50, 1), advice(-10, 1), advice(nil, 1), advice(50, 2), advice(0, 2), advice(0, nil)]).count == 7, "growth advice differs by situation")
    let later = Timeline(log: growthLog, now: date.addingTimeInterval(601))
    expect(later.attentionCount == 0 && later.growth.count == 3, "history remains after attention expires")
    expect(AppUsage.owner("/Applications/Example.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper").name == "Example", "helpers belong to their app")
    expect(AppUsage.owner("/Users/me/.local/share/tool/versions/2.1.3").name == "tool" && AppUsage.owner("/opt/bin/node").name == "node", "tool names")
    let sampler = AppSampler()
    expect(!sampler.read().rated, "first reading has no rates")
    Thread.sleep(forTimeInterval: 1.1)  // the kernel refreshes its CPU counters about once a second
    expect(sampler.read().live.map { (0...100).contains($0.cpu) && $0.pressure > 0 && $0.memory! > 1 && $0.memory! <= Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 } == true, "live reading of the whole Mac")
    let own = AppUsage.owner(CommandLine.arguments[0]).name
    expect(sampler.read().apps.contains { $0.name == own && $0.memory > 1_000_000 }, "own process is measured")
    expect(installed("/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app") && !installed("/System/Library/CoreServices/Finder.app"), "where ordinary apps live")
    let feed2 = AppFeed()
    func apps(_ names: [(String, Double)]) -> AppSampler.Reading {
        AppSampler.Reading(apps: names.map { var app = AppUsage(id: $0.0, name: $0.0); app.cpu = $0.1; return app }, rated: true, live: nil)
    }
    feed2.accept(apps([("a", 5), ("b", 9)]), running: [])
    expect(feed2.apps.map(\.id) == ["b", "a"] && feed2.leaders.count == 2, "busiest first")
    func burst(_ cpu: Double) -> AppSampler.Reading { AppSampler.Reading(apps: [], rated: true, live: Live(cpu: cpu, pressure: 1, memory: 2)) }
    let calm = AppFeed()
    for _ in 0..<4 { calm.accept(burst(10), running: []) }
    for _ in 0..<3 { calm.accept(burst(100), running: []) }
    expect(calm.steady!.cpu < 75 && calm.live!.cpu == 100, "a short burst keeps the verdict, while the figure is current")
    let opening = AppFeed()
    for cpu in [100.0, 10] { opening.accept(burst(cpu), running: []) }
    expect(opening.steady!.cpu < 75, "the work of opening the panel is not a verdict")
    for _ in 0..<8 { calm.accept(burst(100), running: []) }
    expect(calm.steady!.cpu == 100, "a lasting load changes it")
    feed2.accept(AppSampler.Reading(apps: [AppUsage(id: "a", name: "a")], rated: false, live: nil), running: [])
    expect(feed2.apps.isEmpty && feed2.leaders.isEmpty, "no order before there are rates")
    feed2.accept(apps([("a", 5), ("b", 9)]), running: [])
    feed2.ask(feed2.apps[0], urgent: true)
    expect(feed2.holdsUrgent, "the question keeps its list in place")
    feed2.pending = nil
    feed2.hovering = true
    feed2.accept(apps([("a", 50), ("b", 9), ("c", 70)]), running: [])
    expect(feed2.apps.map(\.id) == ["b", "a", "c"], "rows hold still under the pointer")
    feed2.focus = .memory
    expect(feed2.leaders.map(\.id) == ["b", "a", "c"], "the leaders hold still when the state changes")
    feed2.focus = .cpu
    feed2.pending = "a"
    feed2.sort = .memory
    expect(feed2.pending == nil, "sorting closes an open question")
    feed2.sort = .cpu
    feed2.hovering = false
    feed2.pending = "b"
    feed2.accept(apps([("a", 50), ("c", 70)]), running: [])
    expect(feed2.pending == nil && feed2.apps.map(\.id) == ["c", "a"], "a question about an app that has gone is dropped")
    expect(Battery(["CurrentCapacity": 4500, "MaxCapacity": 6000])?.charge == 75 && Battery(["CurrentCapacity": 84, "MaxCapacity": 100])?.charge == 84 && Battery([:]) == nil, "battery charge")
    Catalog.current = Catalog(.el)
    expect(disk(186_140_000_000) == "186 GB" && disk(41_300_000_000) == "41,3 GB" && amount(6.4 * 1_073_741_824) == "6,4 GB", "figures are rounded in the chosen language")
    Catalog.current = Catalog(.en)
    expect(explanation("mds_stores") != nil && explanation("com.apple.Virtua") != nil && explanation("node") == nil && explanation("com") == nil, "helper explanations")
    let awake = SleepBlocker.blockers([["AssertType": "PreventUserIdleSystemSleep", "Process Name": "powerd"],
        ["AssertType": "PreventSystemSleep", "Process Name": "caffeinate", "AssertStartWhen": date],
        ["AssertType": "PreventUserIdleSystemSleep", "Process Name": "caffeinate", "AssertStartWhen": now],
        ["AssertType": "UserIsActive", "Process Name": "WindowServer"]])
    expect(awake == [SleepBlocker(name: "caffeinate", since: now)], "sleep blockers")
    expect(Plot.split([0, 0.1, 0.5, 0.55].map { CGPoint(x: $0, y: 0) }, gap: 0.2).map(\.count) == [2, 2], "gaps stay blank")
    expect(NetworkView.scale(282_800) == 500_000 && NetworkView.scale(0) == 1000 && NetworkView.scale(1_000_000) == 1_000_000, "round scale")
    let meter = MeterView(frame: NSRect(x: 0, y: 0, width: 28, height: 22))
    func moving() -> Bool { meter.bars.contains { $0.animation(forKey: "pulse") != nil } }
    meter.display(.good, animate: true)
    expect(meter.bars.count == 5 && !moving(), "the icon appears without motion")
    meter.display(.caution, animate: true)
    expect(moving() && meter.bars.allSatisfy { ($0.animation(forKey: "pulse")?.repeatCount ?? 2) == 2 }, "a change of state moves once")
    meter.display(.high, animate: false)
    expect(!moving(), "reduce motion")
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
    expect(NetworkApp.parse("Ημερολ\u{FFFD}.77,,,1,2,")["Ημερολ\u{FFFD}.77"]?.name == "Ημερολ", "cut Greek name")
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
    store.flush()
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

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        for (index, bar) in bars.enumerated() {
            bar.position = CGPoint(x: bounds.midX + CGFloat(index - 2) * 4, y: bounds.midY)
        }
    }

    // Each level has its own shape, because colour alone is not visible to everyone.
    private func heights(_ level: Level) -> [CGFloat] { level.bars.map { $0 * 17 } }

    func display(_ level: Level, animate: Bool) {
        guard current != level else { return }
        let changed = current != nil
        current = level
        wantsLayer = true
        CATransaction.begin()
        CATransaction.setDisableActions(!animate)
        for (index, bar) in bars.enumerated() {
            if bar.superlayer == nil { layer?.addSublayer(bar) }
            bar.bounds = CGRect(x: 0, y: 0, width: 3.5, height: heights(level)[index])
            bar.cornerRadius = 1.75
            bar.borderWidth = 0.5
            bar.borderColor = NSColor.black.withAlphaComponent(0.38).cgColor
            bar.backgroundColor = level.color.cgColor
            // The shape is the message, so it stays still. One wave marks a change of state.
            bar.removeAnimation(forKey: "pulse")
            if animate && changed {
                let pulse = CABasicAnimation(keyPath: "transform.scale.y")
                pulse.fromValue = 1.0
                pulse.toValue = 0.4
                pulse.autoreverses = true
                pulse.duration = 0.3
                pulse.beginTime = CACurrentMediaTime() + Double(index) * 0.08
                pulse.repeatCount = 2
                pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                bar.add(pulse, forKey: "pulse")
            }
        }
        CATransaction.commit()
        needsLayout = true
    }
}

final class MenuController: NSObject, NSPopoverDelegate {
    // Before the first frame, so the panel never shows the old tab and then jumps.
    func popoverWillShow(_ notification: Notification) { data.isOpen = true }

    func popoverDidClose(_ notification: Notification) { data.isOpen = false }

    let status = NSStatusBar.system.statusItem(withLength: 28)
    let state = Updater.state
    let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/perfwatch.log")
    let label: String
    var previous = [Check.Name: Check.State]()
    var initialized = false
    var busy = false
    var timer: Timer?
    let data = DashboardData()
    let popover = NSPopover()
    let meter = MeterView(frame: .zero)
    private struct LogStamp: Equatable { let size: Int?, date: Date?, day: Date, language: Language }
    private var parsed: (stamp: LogStamp, timeline: Timeline)?
    private var awake = Date()
    private var asleep = false
    private var observers = [NSObjectProtocol]()
    private var termination: DispatchSourceSignal?
    private var language: AnyCancellable?

    func updateIcon() {
        let condition = data.condition
        let description = L("status.description", ["level": .text(L("level.\(condition.level)")), "reason": .text(condition.headline.text)])
        status.button?.toolTip = description
        status.button?.setAccessibilityLabel(description)
        meter.display(condition.level, animate: !asleep && !ProcessInfo.processInfo.isLowPowerModeEnabled
                      && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func sizeDashboard(available: NSSize) {
        let size = NSSize(width: min(480, available.width - 20), height: min(638, available.height - 28))
        popover.contentViewController?.preferredContentSize = size
        popover.contentViewController?.view.setFrameSize(size)
        popover.contentSize = size
    }

    @objc func toggle() {
        guard let button = status.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        data.scrub.date = nil
        data.error = nil
        refresh()
        sizeDashboard(available: (button.window?.screen ?? NSScreen.main)?.visibleFrame.size ?? NSSize(width: 800, height: 720))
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
        else { data.error = Phrase("action.openFailed", ["name": .text(url.lastPathComponent)]) }
    }

    init(label: String) { self.label = label; super.init() }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping (MenuController) -> Void) {
        observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            if let self { action(self) }
        })
    }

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
        popover.behavior = .transient
        // Keep one view for the life of the app. Creating one per opening leaked about 5 MB each time.
        let host = NSHostingController(rootView: Root { [data] in Dashboard(data: data) })
        host.sizingOptions = []
        popover.contentViewController = host
        data.network.usage = UsageStore(folder: state.appendingPathComponent("network-usage"))
        data.network.watch(false)
        data.updates.start()

        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification) { $0.updateIcon() }
        observe(.default, .NSProcessInfoPowerStateDidChange) { $0.updateIcon() }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.asleep = true; $0.updateIcon() }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.asleep = false; $0.updateIcon() }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.awake = Date(); $0.refresh() }

        // launchd stops the menu with SIGTERM. Save the last minutes of network history first.
        // An empty handler, unlike SIG_IGN, is not inherited by the helpers we start.
        signal(SIGTERM) { _ in }
        termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termination?.setEventHandler { [data] in data.network.usage?.flush(); exit(0) }
        termination?.resume()

        // Names and event texts are made while reading the log, so read it again in the new language.
        language = LanguageSetting.shared.$language.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            NSApp.mainMenu = editMenu()
            self?.parsed = nil
            self?.updateIcon()
            self?.refresh()
        }

        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 5
    }

    func refresh() {
        guard !busy else { return }
        busy = true
        data.refreshing = true
        data.mac.read()
        let state = self.state, log = self.log, label = self.label, parsed = self.parsed
        let language = LanguageSetting.shared.language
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
            // The log changes every few minutes, so most checks can reuse the last reading.
            let file = try? FileManager.default.attributesOfItem(atPath: log.path)
            let stamp = LogStamp(size: file?[.size] as? Int, date: file?[.modificationDate] as? Date, day: Calendar.current.startOfDay(for: now), language: language)
            let reading: (stamp: LogStamp, timeline: Timeline)
            if let parsed, parsed.stamp == stamp { reading = parsed }
            else {
                let text = (try? Data(contentsOf: log)).map { String(decoding: $0, as: UTF8.self) } ?? ""
                reading = (stamp, Timeline(log: text, now: now))
            }
            var timeline = reading.timeline
            timeline.age(to: now)
            timeline.measureGrowth(previous: previousTimeline)
            let current = timeline
            DispatchQueue.main.async {
                // The language may have changed while the log was being read.
                guard language == LanguageSetting.shared.language else { self.busy = false; self.refresh(); return }
                self.parsed = reading
                self.data.now = now
                self.data.settling = (0..<180).contains(now.timeIntervalSince(self.awake))
                self.data.timeline = current
                self.data.prunePanels()
                self.show(self.data.settling ? settle(results) : results)
            }
        }
    }

    func show(_ results: [Check]) {
        busy = false
        data.refreshing = false
        data.checks = results
        data.thermal = ProcessInfo.processInfo.thermalState
        updateIcon()
        // Just after waking, a marker that is only old says nothing yet. Keep the earlier state until it does.
        if !data.settling {
            for check in results where initialized && previous[check.name] != nil && previous[check.name] != check.state {
                let text = check.phrase.text
                DispatchQueue.global(qos: .utility).async {
                    _ = command("/usr/bin/osascript", ["-e", "on run argv", "-e", "display notification (item 1 of argv) with title \"Perfwatch\"", "-e", "end run", "--", text])
                }
            }
            previous = Dictionary(uniqueKeysWithValues: results.map { ($0.name, $0.state) })
            initialized = true
        }
        let condition = data.condition
        let health = [L("status.description", ["level": .text(L("level.\(condition.level)")), "reason": .text(condition.headline.text)]), condition.evidence.text]
            + [condition.advice?.text].compactMap { $0 } + results.map(\.phrase.text)
        try? (health.joined(separator: "\n") + "\n").write(to: state.appendingPathComponent("health.txt"), atomically: true, encoding: .utf8)
    }
}

// A menu bar app has no main menu, and without one ⌘C, ⌘V and ⌘A do nothing in text fields.
func editMenu() -> NSMenu {
    let edit = NSMenu(title: L("edit.menu"))
    edit.addItem(withTitle: L("edit.cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: L("edit.copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: L("edit.paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: L("edit.selectAll"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    let item = NSMenuItem(title: L("edit.menu"), action: nil, keyEquivalent: "")
    item.submenu = edit
    let menu = NSMenu()
    menu.addItem(item)
    return menu
}

#if !PREVIEW
@main
#endif
struct MenuApp {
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
            LanguageSetting.start()  // before the first word is shown
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            app.mainMenu = editMenu()
            let controller = MenuController(label: CommandLine.arguments[1])
            controller.start()
            app.run()
        } else {
            fputs("Usage: perfwatch-menu <main-launchd-label> | --test\n", stderr)
            exit(2)
        }
    }
}
