import AppKit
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

func command(_ executable: String, _ arguments: [String]) -> (Int32, String) {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do {
        try process.run()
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
    print("Self-test passed")
}

final class MenuController: NSObject {
    let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let state = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/perfwatch")
    let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/perfwatch.log")
    let label: String
    var previous: [String: String] = [:]
    var initialized = false
    var busy = false
    var timer: Timer?

    init(label: String) { self.label = label; super.init() }
    func start() {
        status.button?.title = "◌"
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.refresh() }
    }
    func refresh() {
        guard !busy else { return }
        busy = true
        let state = self.state, log = self.log, label = self.label
        DispatchQueue.global(qos: .utility).async {
            let prefix = "gui/\(getuid())/"
            let main = command("/bin/launchctl", ["print", prefix + label])
            let ui = command("/bin/launchctl", ["print", prefix + label + ".uiprobe"])
            let heartbeat = command("/bin/launchctl", ["print", prefix + label + ".heartbeat"])
            let permission: Bool? = main.0 == 0 && restartEnabled(main.1) ? command("/usr/bin/sudo", ["-n", "-l", "/usr/bin/killall", "fseventsd"]).0 == 0 : nil
            let results = checks(state: state, now: Date(), main: main, ui: ui, heartbeat: heartbeat, permission: permission)
            let summary = sampleSummary(tail(log))
            DispatchQueue.main.async { self.show(results, summary: summary, recovery: permission) }
        }
    }
    func show(_ results: [Check], summary: String, recovery: Bool?) {
        busy = false
        let problems = results.filter { $0.problem != nil }
        let icon = problems.isEmpty ? "waveform.path.ecg" : "exclamationmark.triangle"
        status.button?.title = ""
        status.button?.image = NSImage(systemSymbolName: icon, accessibilityDescription: "Perfwatch")
        status.button?.toolTip = problems.isEmpty ? "Perfwatch healthy" : "Perfwatch needs attention"
        let menu = NSMenu()
        func info(_ title: String) { let item = NSMenuItem(title: title, action: nil, keyEquivalent: ""); item.isEnabled = false; menu.addItem(item) }
        info(problems.isEmpty ? "Health: OK" : "Health: attention needed")
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "Nominal"
        case .fair: thermal = "Fair"
        case .serious: thermal = "Serious"
        case .critical: thermal = "Critical"
        @unknown default: thermal = "Unknown"
        }
        info("Thermal: \(thermal)")
        info(summary)
        for check in results {
            let value = check.problem ?? (check.name == "Event recovery" && recovery == nil ? "disabled or unknown" : "OK")
            info("\(check.name): \(value)")
            if initialized, let old = previous[check.name], old != value {
                let message = "\(check.name): \(value)"
                DispatchQueue.global(qos: .utility).async {
                    _ = command("/usr/bin/osascript", ["-e", "display notification \"\(message)\" with title \"Perfwatch\""])
                }
            }
            previous[check.name] = value
        }
        initialized = true
        menu.addItem(.separator())
        for (title, action) in [("Open daily report", #selector(openDaily)), ("Open log", #selector(openLog)), ("Open config", #selector(openConfig)), ("Open history", #selector(openHistory))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        status.menu = menu
        let health = menu.items.filter { !$0.isSeparatorItem && $0.action == nil }.map(\.title)
        try? (health.joined(separator: "\n") + "\n").write(to: state.appendingPathComponent("health.txt"), atomically: true, encoding: .utf8)
    }
    @objc func openDaily() { NSWorkspace.shared.open(state.appendingPathComponent("daily.txt")) }
    @objc func openLog() { NSWorkspace.shared.open(log) }
    @objc func openConfig() { NSWorkspace.shared.open(state.appendingPathComponent("config.plist")) }
    @objc func openHistory() { NSWorkspace.shared.open(state.appendingPathComponent("history")) }
}

if CommandLine.arguments.count == 2 && CommandLine.arguments[1] == "--test" {
    selfTest()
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
