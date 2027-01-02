import SwiftUI

// Draws each screen from made-up data, without reading this Mac. Used for design checks and README images.
// A name is screen-state-options, for example overview-busy-dark-en. Greek is the default language.
// States: calm, full, busy, load, critical, memory, hot, heat, growth, event, cluster, stale, missing, helper, midnight, waiting. Options: dark, en, quit,
// hover, detail, question, failure, expanded, update, tall, first.
private final class ActiveWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

@main struct Preview {
    static var now = Date()
    static func clock(_ state: String) -> Date { Calendar.current.date(bySettingHour: state == "midnight" ? 0 : 15, minute: state == "midnight" ? 30 : 42, second: 10, of: Date())! }

    static let gigabyte = 1_073_741_824.0
    static let installed = Double(ProcessInfo.processInfo.physicalMemory) / gigabyte

    static func log(_ state: String) -> String {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH:mm:ss"
        func line(_ minutes: Double, _ text: String) -> String { stamp.string(from: now.addingTimeInterval(-minutes * 60)) + " " + text }
        // Logged values count 100 per core, so scale the shares to this Mac.
        func top(_ items: [(String, Double)]) -> String { items.map { $0.0 + String(format: " %.1f%%", $0.1 * processCPUCapacity / 100) }.joined(separator: ", ") }
        var lines = [String]()
        for step in stride(from: 90, through: state == "stale" ? 5 : 0, by: -1) where !(40...43).contains(step) {
            let t = Double(step)
            var cpu = 22 + 9 * sin(t / 5) + 5 * sin(t / 2.3)
            if (14...19).contains(step) { cpu += 46 }
            if state == "busy" && step < 3 { cpu = 93 }
            let full = ["critical", "memory"].contains(state) && step < 4
            if state == "load" && step < 3 { cpu = 81 }
            let memory = installed * (full || state == "full" ? 0.93 : 0.58 + 0.06 * sin(t / 11))
            let busy = cpu > 60 ? [("Video Editor", cpu * 0.72), ("WindowServer", 4.0), ("kernel_task", 2.0)] : [("mds_stores", 6.0), ("Browser", 3.1), ("WindowServer", 1.2)]
            lines.append(line(t * 5 + 2, String(format: "load 2 2 2 | cpu %.1f%% idle | mem %.1fG used (2G wired) | in use %.1fG | pressure %d | disk 182 GB free | stalls 0 | top: %@", 100 - cpu, min(installed, memory + installed * 0.3), memory, full ? (state == "critical" ? 4 : 2) : 1, top(busy))))
        }
        if !["calm", "full", "waiting", "midnight"].contains(state) {
            lines.append(line(84, "UI_STALL 5.5s | pressure 1 | top: " + top([("Video Editor", 38), ("WindowServer", 4)])))
            lines.append(line(76, "ALERT Video Editor (PID 4120) has used 412.5% CPU for about 15 minutes | alert.cpu | name=Video Editor | pid=4120 | cpu=412.5% | minutes=15"))
            lines.append(line(200, "VERIFY docker example stopped | idle 1 -> 2"))
            lines.append(line(state == "growth" ? 6 : 130, "GROWTH \(getpid()) Browser +696 MiB RSS across 3 increases"))
        }
        if state == "cluster" {
            for (minutes, name) in [(16.0, "UI_STALL 3.1s"), (11, "STALL 4.0s"), (7, "UI_STALL 2.6s"), (3, "UI_STALL 5.0s")] { lines.append(line(minutes, name + " | pressure 1 | top: " + top([("Video Editor", 30)]))) }
        }
        if state == "event" { lines.append(line(4, "STALL 7.2s | pressure 1 | top: " + top([("Video Editor", 31), ("kernel_task", 12)]))) }
        return lines.sorted().joined(separator: "\n")  // the log is always in order of time
    }

    static func fill(_ data: DashboardData, state: String) {
        now = clock(state)
        data.now = now
        data.settling = state == "waiting"
        data.thermal = state == "hot" ? .serious : state == "heat" ? .critical : .nominal
        if state != "waiting" && state != "missing" {
            var timeline = Timeline(log: log(state), now: now)
            timeline.measureGrowth(previous: timeline)
            data.timeline = timeline
        }
        data.checks = Check.Name.allCases.map { Check(name: $0, state: $0 == .recovery ? .off : state == "helper" && $0 == .probe ? .notLoaded : .ok) }
        data.hours = 6
        data.welcomed = true

        func app(_ name: String, _ path: String?, _ n: Int, _ cpu: Double, _ gb: Double, _ watts: Double, _ written: Double) -> AppUsage {
            var item = AppUsage(id: path ?? name, name: name, processes: n, cpu: cpu, memory: UInt64(gb * 1_073_741_824), watts: watts, written: written)
            if let path { item.icon = NSWorkspace.shared.icon(forFile: path); item.identity = GrowthIdentity(pid: 1, start: 1) }
            return item
        }
        let busy = state == "busy", load = state == "load"
        let items = [
            app("Video Editor", "/System/Applications/Photo Booth.app", 14, busy ? 61 : load ? 52 : 2.1, ["critical", "memory"].contains(state) ? installed * 0.52 : 4.1, 18.4, 8_400_000),
            app("mds_stores", nil, 1, 4.2, 0.21, 0.9, 2_100_000), app("Browser", "/System/Applications/Maps.app", 23, 3.1, 6.4, 1.1, 320_000),
            app("Mail", "/System/Applications/Mail.app", 3, 1.4, 0.62, 0.3, 90_000), app("com.apple.Virtualization.VirtualMachine", nil, 1, 1.1, 4.0, 0.2, 40_000),
            app("Music", "/System/Applications/Music.app", 2, 0.9, 0.31, 0.12, 0), app("node", nil, 6, 0.6, 0.88, 0.1, 12_000),
            app("Calendar", "/System/Applications/Calendar.app", 1, 0.2, 0.14, 0.02, 0), app("Notes", "/System/Applications/Notes.app", 1, 0.1, 0.19, 0.01, 0)]
        func top(_ sort: AppFeed.Sort) -> [AppUsage] { items.sorted { sort.value($0) > sort.value($1) } }
        data.apps.rated = true
        if state != "waiting" {
            let short = ["critical", "memory", "full"].contains(state)
            data.apps.live = Live(cpu: busy ? 93 : load ? 81 : 21, pressure: state == "critical" ? 4 : state == "memory" ? 2 : 1, memory: installed * (short ? 0.93 : 0.58))
            data.apps.steady = data.apps.live
        }
        data.apps.focus = data.condition.sort ?? .cpu
        data.apps.apps = top(.cpu)
        data.apps.leaders = Array(top(data.condition.sort ?? .cpu).prefix(3))

        var mac = MacDetails()
        mac.free = 182_000_000_000; mac.total = 994_000_000_000
        mac.battery = Battery(charge: 84, health: 93, cycles: 117, rated: 1000)
        mac.swap = 1_288_490_188; mac.compressed = 2_362_232_012
        mac.started = now.addingTimeInterval(-6.4 * 86400)
        mac.blockers = [SleepBlocker(name: nil, since: now.addingTimeInterval(-1500)), SleepBlocker(name: "caffeinate", since: now.addingTimeInterval(-91000))]
        data.mac.details = mac
        data.mac.folders = [FolderSize(id: "Library/Developer/Xcode/DerivedData", bytes: 41_300_000_000, complete: false),
                            FolderSize(id: ".cache", bytes: 12_800_000_000), FolderSize(id: "Library/Caches", bytes: 9_200_000_000, complete: false), FolderSize(id: ".npm", bytes: 2_100_000_000)]

        let feed = data.network
        feed.blocked = state == "busy" ? ["203.0.113.24"] : []
        feed.history = (0..<60).map { i in
            let t = Double(i), burst = (30...41).contains(i) ? 2_400_000 * sin((t - 30) / 11 * .pi) : 0
            return Bandwidth(time: now.addingTimeInterval(t - 59), speed: Traffic(received: UInt64(420_000 + 180_000 * sin(t / 4) + burst), sent: UInt64(160_000 + 70_000 * cos(t / 5))))
        }
        let csv = """
        Browser.501,,,48000000,2400000,
        tcp4 192.0.2.10:5001<->198.51.100.12:443,en0,Established,44000000,1400000,
        tcp6 2001:db8::1.5002<->2001:db8::beef.443,en0,Established,4000000,1000000,
        Sync Helper.733,,,6000000,41000000,
        tcp4 192.0.2.10:5003<->198.51.100.12:443,en0,Established,6000000,41000000,
        Music.901,,,9100000,210000,
        tcp4 192.0.2.10:5005<->198.51.100.77:443,en0,Established,9100000,210000,
        Calendar.902,,,310000,90000,
        tcp4 192.0.2.10:5006<->203.0.113.24:443,en0,Established,310000,90000,
        Mail.812,,,900000,120000,
        tcp4 192.0.2.10:5004<->198.51.100.12:993,en0,Established,900000,120000,
        """
        let store = UsageStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent("perfwatch-preview-" + UUID().uuidString), now: now)
        store.record(NetworkApp.parse("Browser.501,,,0,0,\nSync Helper.733,,,0,0,\nMail.812,,,0,0,\nMusic.901,,,0,0,\nCalendar.902,,,0,0,"), now: now.addingTimeInterval(-20))
        store.record(NetworkApp.parse(csv), now: now.addingTimeInterval(-10))
        feed.usage = store
        feed.apps = NetworkApp.parse(csv).values.sorted { $0.total.total > $1.total.total }.map { item in
            var item = item
            item.speed = Traffic(received: item.total.received / 114, sent: item.total.sent / 209)  // adds up to the totals above
            return item
        }
        feed.appTime = now
        feed.directory.enabled = false
    }

    // preview <output folder> [name ...]  Names look like apps-calm-dark. Without names, draws the usual set.
    static func main() {
        let arguments = CommandLine.arguments
        guard arguments.count > 1 else { fputs("Usage: preview <output folder> [screen-state-appearance ...]\n", stderr); exit(2) }
        let folder = URL(fileURLWithPath: arguments[1])
        var names = Array(arguments.dropFirst(2))
        if names.isEmpty {
            names = Tab.allCases.flatMap { ["\($0)-busy", "\($0)-busy-dark-en"] }
                + ["calm", "critical", "hot", "growth", "event", "stale", "helper", "waiting"].map { "overview-" + $0 }
                + ["overview-calm-dark-en", "overview-calm-first", "overview-critical-dark", "overview-busy-quit", "overview-calm-hover-en", "apps-busy-quit-en", "today-calm", "today-helper-en", "byapp-busy", "byip-busy-dark-en", "byip-busy", "byip-busy-detail-en", "byapp-calm-detail", "overview-cluster-en", "overview-growth-dark-en", "overview-critical-en", "overview-busy-en", "overview-calm-en", "network-calm-en", "today-busy-en", "apps-calm-en", "mac-calm-en",
                   "overview-memory", "overview-memory-dark-en", "overview-heat", "overview-load", "overview-load-dark-en", "overview-missing", "overview-full", "overview-midnight", "today-midnight",
                   "overview-calm-update", "byip-calm-question", "byip-calm-question-dark-en", "network-calm-failure", "network-calm-expanded", "today-growth-detail", "apps-critical", "mac-critical-dark"]
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        try? FileManager.default.createDirectory(at: Updater.state, withIntermediateDirectories: true)
        for name in names {
            let parts = name.split(separator: "-").map(String.init)
            do { try LanguageSetting.shared.choose(parts.contains("en") ? .en : .el) }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
            let data = DashboardData()
            data.tab = Tab.allCases.first { "\($0)" == parts[0] } ?? .network
            fill(data, state: parts.count > 1 ? parts[1] : "calm")
            if parts.contains("first") { data.welcomed = false }
            if parts.contains("update") { data.updates.message = Phrase("update.available", ["version": "1.1.0"]) }
            if parts.contains("failure") { data.network.failure = Phrase("network.failed") }
            if parts.contains("expanded") { data.network.expanded = ["Browser.501"] }
            if parts[1] == "growth" && parts.contains("detail"), let item = data.timeline.recentGrowth.first ?? data.timeline.growth.values.first {
                data.panel(item).details = [Phrase("growth.pid", ["pid": "4120"]), Phrase("event.raw", ["text": "/Applications/Browser.app/Contents/MacOS/Browser"])]
            }
            if parts.contains("quit") { data.apps.pending = (parts[0] == "apps" ? data.apps.apps : data.apps.leaders).first { $0.identity != nil }?.id }
            if parts.contains("hover") { data.scrub.date = data.timeline.samples.dropLast(16).last?.date }
            if parts[0] == "byapp" { data.network.section = 1 }
            if parts[0] == "byip" { data.network.section = 2 }
            data.network.usageTime = now
            if parts.contains("question") { data.network.selectedUsage = "198.51.100.12"; data.network.ask(AddressRule("198.51.100.12")!, at: "detail") }
            if parts.contains("detail") { if ["byip", "byapp"].contains(parts[0]) { data.network.selectedUsage = parts[0] == "byip" ? "198.51.100.12" : "Browser" } }
            let size = NSSize(width: 480, height: parts.contains("tall") ? 1400 : 638)
            let host = NSHostingController(rootView: Dashboard(data: data).environment(\.locale, Catalog.current.locale))
            host.sizingOptions = []
            let window = ActiveWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height), styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: parts.contains("dark") ? .darkAqua : .aqua)
            window.contentViewController = host
            window.setFrame(NSRect(x: -4000, y: -4000, width: size.width, height: size.height), display: true)
            window.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(0.9))
            let view = window.contentView!
            guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
            view.cacheDisplay(in: view.bounds, to: image)
            do { try image.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name + ".png")) }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
            window.orderOut(nil)
        }
        exit(0)
    }
}
