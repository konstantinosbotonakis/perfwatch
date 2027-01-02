import SwiftUI

// What the log says and what it means. No view and no wording lives here, only keys.

struct Sample {
    let date: Date
    let cpu: Double  // percent of the whole Mac
    let memory: Double?  // in GB. Older lines counted cached files too, so they have no comparable figure.
    let pressure: Int
    let top: String
    var memoryPercent: Double? { memory.map { min(100, $0 * 100 * 1_073_741_824 / Double(ProcessInfo.processInfo.physicalMemory)) } }
}

// Process tools count 100 per core. People expect a share of their Mac, as in the total beside it.
func share(_ coreCPU: Double) -> Double { coreCPU * 100 / processCPUCapacity }

enum EventKind { case freeze, cpu, memory, heat, disk, report, monitor, fixed, other }

struct Incident: Identifiable {
    let id: Int
    let date: Date?
    let time: String
    let kind: EventKind
    let title: Phrase
    let detail: Phrase?
}

struct Growth {
    let pid: Int32
    let name: String
    let date: Date
    let increase: Int
    let count: Int
    var resident: Int?
    var change: Int?
    var identity: GrowthIdentity?
    var engine: Engine?
    var ignored = false
    var measurements: [Int] = []

    var displayName: String { engine?.title ?? friendly(name) }

    mutating func measure(previous: Growth?) {
        var info = proc_taskallinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard let live = GrowthIdentity.current(pid), proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, size) == size,
              Double(info.pbsd.pbi_start_tvsec) <= date.timeIntervalSince1970 else { return }
        let current = Int(info.ptinfo.pti_resident_size / 1_048_576)
        guard GrowthIdentity.current(pid) == live else { return }
        identity = live
        ignored = live.ignored(in: Updater.state)
        resident = current
        if let previous, previous.identity == live, let before = previous.resident {
            change = current - before
            measurements = Array(previous.measurements.suffix(59))
            engine = previous.engine
        }
        measurements.append(current)
        if engine == nil && ["com.apple.Virtualization.VirtualMachine", "Docker VM", "Podman VM"].contains(name) {
            engine = Engine.detect(pid)
        }
    }
}

struct Timeline {
    var samples = [Sample]()
    var evening = [Sample]()  // the six hours before midnight, for a chart that looks back over it
    var latest: Sample? { samples.last ?? evening.last }
    var incidents = [Incident]()  // newest first
    var peaks = [String: Double]()  // as logged, 100 per core
    var recent = 0
    var stalls = 0
    var verified = 0
    var unconfirmed = 0
    var growth = [Int32: Growth]()
    var recentGrowth: [Growth] = []
    var attentionCount: Int { recent + recentGrowth.count }

    mutating func measureGrowth(previous: Timeline) {
        for pid in growth.keys { growth[pid]?.measure(previous: previous.growth[pid]) }
        recentGrowth = recentGrowth.compactMap { growth[$0.pid] }.filter { !$0.ignored && $0.resident != nil }
    }

    // Recent counts depend on the time, so they also change when the log does not.
    mutating func age(to now: Date) {
        recent = incidents.filter { $0.kind != .fixed && ($0.date.map { (0...600).contains(now.timeIntervalSince($0)) } ?? false) }.count
        recentGrowth = growth.values.filter { now.timeIntervalSince($0.date) <= 600 }.sorted { $0.increase > $1.increase }
    }

    init(log: String, now: Date) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let today = formatter.string(from: now).prefix(10)
        // After midnight, the previous evening still belongs to the last hours.
        let midnight = Calendar.current.startOfDay(for: now)
        let yesterday = now.timeIntervalSince(midnight) < 21600 ? formatter.string(from: midnight.addingTimeInterval(-1)).prefix(10) : nil
        func stamp(_ line: Substring) -> Date? {
            let text = String(line.prefix(19))
            guard let date = formatter.date(from: text) else { return nil }
            // When the clocks go back, one hour occurs twice and parses as the later one.
            let earlier = date.addingTimeInterval(-3600)
            return date > now && formatter.string(from: earlier) == text ? earlier : date
        }
        for line in log.split(separator: "\n") where line.utf8.count > 20 {
            let current = line.hasPrefix(today)
            if !current {
                guard let yesterday, line.hasPrefix(yesterday), let date = stamp(line), now.timeIntervalSince(date) <= 21600 else { continue }
            }
            let body = String(line.dropFirst(20))
            let fields = body.components(separatedBy: " | ")
            let first = fields[0]
            if !current && !(first.hasPrefix("load ") || first.hasPrefix("EXTRA ")) {
                guard let date = stamp(line), now.timeIntervalSince(date) <= 720 else { continue }  // recent events only
            }
            func field(_ key: String) -> String? {
                fields.first { $0.hasPrefix(key) }.map { String($0.dropFirst(key.count)) }
            }
            func incident(_ kind: EventKind, _ title: Phrase, _ detail: Phrase? = nil) {
                incidents.append(Incident(id: incidents.count, date: stamp(line), time: String(line.dropFirst(11).prefix(8)), kind: kind, title: title, detail: detail))
            }
            switch first.split(separator: " ").first {
            case "load", "EXTRA":
                guard let date = stamp(line), date <= now,
                      let idleText = field("cpu ") ?? field("EXTRA idle "),
                      let idle = Double(idleText.prefix { $0 != "%" }), (0...100).contains(idle),
                      let pressure = Int(field("pressure ") ?? "") else { continue }
                let readings = processReadings(field("top: ") ?? "")
                let sample = Sample(date: date, cpu: 100-idle, memory: field("in use ").flatMap { Double($0.dropLast()) }.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil },
                                    pressure: pressure, top: readings.map(\.raw).joined(separator: ", "))
                guard current else { evening.append(sample); continue }
                for item in readings where item.cpu > 0 {
                    peaks[item.name] = max(peaks[item.name] ?? 0, item.cpu)
                }
                samples.append(sample)
            case "STALL", "UI_STALL":
                if current { stalls += 1 }
                let seconds = Double(first.split(separator: " ").dropFirst().first?.dropLast() ?? "") ?? 0
                let busiest = processReadings(field("top: ") ?? "").prefix(3).map { friendly($0.name) + " " + share($0.cpu).percent() }.joined(separator: ", ")
                incident(.freeze, Phrase(first.hasPrefix("UI") ? "event.freeze" : "event.stall", ["seconds": .number(seconds, seconds == seconds.rounded() ? 0 : 1)]),
                         busiest.isEmpty ? nil : Phrase("event.busiest", ["top": .text(busiest)]))
            case "ALERT":
                let text = String(first.dropFirst(6))
                // These have their own lines in the log.
                let phrase = Phrase(logged: fields)
                if phrase?.key != "alert.cpu", ["The screen froze", "The Mac froze", "Sustained memory growth", "Stopped ", "Requested ", "Could not confirm"].contains(where: text.hasPrefix) { continue }
                alert(text, phrase, incident)
            case "GROWTH":
                let parts = first.dropFirst(7).split(separator: " ", maxSplits: 1)
                guard parts.count == 2, let pid = Int32(parts[0]), pid > 0,
                      let date = stamp(line), date <= now,
                      let split = parts[1].range(of: " +", options: .backwards),
                      let increase = Int(parts[1][split.upperBound...].prefix(while: { $0.isNumber })) else { continue }
                let name = String(parts[1][..<split.lowerBound]).components(separatedBy: " <- ")[0]
                let count = growth[pid]?.name == name ? (growth[pid]?.count ?? 0) + 1 : 1
                growth[pid] = Growth(pid: pid, name: name, date: date, increase: increase, count: count)
            case "ERROR":
                incident(.monitor, Phrase("event.error"), Phrase(logged: fields) ?? Phrase("event.raw", ["text": .text(String(first.dropFirst(6)))]))
            case "VERIFY":
                let words = first.split(separator: " ").map(String.init)
                let actions = ["docker", "events", "server"]
                let known = words.count > 1 && actions.contains(words[1])
                if ["unknown", "still-running", "restart-unconfirmed"].contains(where: first.contains) {
                    if current { unconfirmed += 1 }
                    incident(.monitor, Phrase("event.unconfirmed"), known ? Phrase("recovery.action.\(words[1])") : nil)
                } else {
                    if current { verified += 1 }
                    incident(.fixed, Phrase("event.fixed"), known ? Phrase("recovery.done.\(words[1])") : nil)
                }
            default: break
            }
        }
        // The clock can move back, so the log is not always in order of time.
        samples.sort { $0.date < $1.date }
        evening.sort { $0.date < $1.date }
        incidents.reverse()
        age(to: now)
    }

    // Lines written before the log carried neutral fields are shown as they are.
    private func alert(_ text: String, _ phrase: Phrase?, _ incident: (EventKind, Phrase, Phrase?) -> Void) {
        func value(_ key: String) -> String { phrase?.values[key]?.text(in: .current) ?? "" }
        switch phrase?.key {
        case "alert.cpu":
            let name = value("name")
            incident(.cpu, Phrase("event.cpu", ["name": .text(friendly(name)), "minutes": .text(value("minutes"))]), explanation(name).map { Phrase("event.raw", ["text": .text($0)]) })
        case "alert.memory": incident(.memory, Phrase("event.memory"), Phrase("event.largest", ["top": .reading(value("top"))]))
        case "alert.thermal.serious", "alert.thermal.critical": incident(.heat, Phrase("event.heat"), nil)
        case "alert.disk": incident(.disk, Phrase("event.disk", ["free": .text(value("free"))]), nil)
        case "alert.report": incident(.report, Phrase("event.report"), nil)
        case "alert.fseventsd": incident(.other, Phrase("event.fseventsd"), nil)
        default:
            if let old = text.wholeMatch(of: #/(.+) \(PID [0-9]+\) has used [0-9.]+% CPU for about ([0-9]+) minutes/#) {
                incident(.cpu, Phrase("event.cpu", ["name": .text(friendly(String(old.1))), "minutes": .text(String(old.2))]), nil)
                return
            }
            incident(text.contains("% CPU") ? .cpu : .other, Phrase("event.other"), Phrase("event.raw", ["text": .text(text)]))
        }
    }
}

enum Level: CaseIterable {
    case waiting, good, caution, high, critical
    var color: NSColor {
        switch self {
        case .waiting: return .systemGray
        case .good: return .systemGreen
        case .caution: return .systemYellow
        case .high: return .systemOrange
        case .critical: return .systemRed
        }
    }
}

struct Check: Equatable {
    enum Name: CaseIterable { case sampler, samples, probe, heartbeat, recovery }
    enum State: CaseIterable { case ok, off, notLoaded, notRunning, stale, noPermission }
    let name: Name
    let state: State
    var failed: Bool { state != .ok && state != .off }
    var phrase: Phrase { Phrase("check.\(name)." + (state == .off ? "off" : failed ? "failed" : "ok")) }
}

// After waking or starting, markers are old because nothing could run. A helper that is not loaded is still a fault.
func settle(_ results: [Check]) -> [Check] {
    results.map { $0.state == .stale ? Check(name: $0.name, state: .ok) : $0 }
}

// Read every few seconds while the panel is open.
struct Live: Equatable {
    let cpu: Double
    let pressure: Int
    let memory: Double?  // in GB
}

// One ordered decision, so the headline, the icon and the action always describe the same problem.
// Trouble on the Mac comes before trouble in Perfwatch itself.
struct Condition {
    enum Cause: CaseIterable {
        case memoryCritical, heatCritical, cpuHigh, memoryHigh, heatHigh, cpuBusy
        case waiting, stale, missing, helper, growth, event, calmFull, calm
    }

    let cause: Cause
    let headline: Phrase
    let evidence: Phrase
    let advice: Phrase?

    var level: Level {
        switch cause {
        case .memoryCritical, .heatCritical: return .critical
        case .cpuHigh: return .high
        case .memoryHigh, .heatHigh, .cpuBusy, .stale, .missing, .helper, .growth, .event: return .caution
        case .waiting: return .waiting
        case .calm, .calmFull: return .good
        }
    }

    // Which apps to list first. Nil when quitting an app would not help.
    var sort: AppFeed.Sort? {
        switch cause {
        case .memoryCritical, .memoryHigh: return .memory
        case .cpuHigh, .cpuBusy: return .cpu
        case .heatCritical, .heatHigh: return .energy
        default: return nil
        }
    }

    static func band(_ cpu: Double) -> Int { cpu >= 90 ? 2 : cpu >= 75 ? 1 : 0 }

    init(_ timeline: Timeline, now: Date, thermal: ProcessInfo.ThermalState, checks: [Check], live: Live? = nil, shown: Double? = nil, settling: Bool = false) {
        let sample = timeline.latest.flatMap { freshness($0.date, now: now, limit: 720) ? $0 : nil }
        let pressure = live?.pressure ?? sample?.pressure ?? 0
        let cpu = live?.cpu ?? sample?.cpu ?? 0
        let failed = checks.filter(\.failed)
        func decide() -> Cause {
            if pressure >= 4 { return .memoryCritical }
            if thermal == .critical { return .heatCritical }
            if Self.band(cpu) == 2 { return .cpuHigh }
            if pressure >= 2 { return .memoryHigh }
            if thermal == .serious { return .heatHigh }
            if Self.band(cpu) == 1 { return .cpuBusy }
            if sample == nil && settling { return live == nil ? .waiting : .calm }
            if sample == nil { return timeline.latest == nil ? .missing : .stale }
            if !failed.isEmpty { return .helper }
            if !timeline.recentGrowth.isEmpty { return .growth }
            if timeline.recent > 0 { return .event }
            return (sample!.memoryPercent ?? 0) >= 80 ? .calmFull : .calm
        }
        cause = decide()
        var values: [String: Phrase.Value] = ["cpu": .text((shown ?? cpu).percent())]
        if let date = timeline.latest?.date { values["time"] = .text(clock(date)) }
        var title = Phrase("cause.\(cause)", values)
        if cause == .growth, let first = timeline.recentGrowth.first {
            title = timeline.recentGrowth.count == 1 ? Phrase("cause.growth.one", ["name": .text(first.displayName)])
                : Phrase("cause.growth.many", ["count": .count(timeline.recentGrowth.count)])
        } else if cause == .event, let event = timeline.incidents.first(where: { $0.kind != .fixed }) { title = event.title }
        headline = title
        // A verdict lasts a few seconds longer than the load. Say so instead of showing two numbers that disagree.
        let falling = [.cpuHigh, .cpuBusy].contains(cause) && Self.band(shown ?? cpu) < Self.band(cpu)
        evidence = falling ? Phrase("cause.cpuFalling", values) : cause == .helper && failed.count == 1 ? failed[0].phrase : Phrase("cause.\(cause).evidence", values)
        let words = Phrase("cause.\(cause).advice", values)
        advice = Catalog.current.entries[words.key] == nil ? nil : words
    }
}

enum Tab: Int, CaseIterable {
    case overview, apps, today, network, mac
    var title: String { L("tab.\(self)") }
}

// Only charts observe the pointer, so moving it does not redraw the whole dashboard.
final class Scrub: ObservableObject { @Published var date: Date? }

func clock(_ date: Date) -> String { date.formatted(Date.FormatStyle(date: .omitted, time: .shortened), in: .current) }

func elapsed(_ date: Date, now: Date) -> String {
    let minutes = Int(now.timeIntervalSince(date) / 60)
    return minutes < 1 ? L("ago.now") : minutes < 60 ? L("ago.minutes", ["count": .count(minutes)]) : L("ago.hours", ["count": .count(minutes / 60)])
}
