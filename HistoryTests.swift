import Foundation

@main struct HistoryTests {
    static func main() throws {
        Catalog.missing = { preconditionFailure("missing text " + $0) }
        Catalog.current = Catalog(.en)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("perfwatch-test-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let state = root.appendingPathComponent("state")
        let log = root.appendingPathComponent("perfwatch.log")
        let legacy = URL(fileURLWithPath: log.path + ".1")
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let day1 = f.date(from: "2026-05-01 12:00:00")!
        let day2 = f.date(from: "2026-05-02 12:00:00")!
        let old = "2026-05-01 11:00:00 THERMAL fair\n"
        try old.write(to: legacy, atomically: true, encoding: .utf8)
        let sample = """
        2026-05-01 12:00:00 load 1 2 3 | cpu 30 idle | mem 12G used | in use 10.0G | pressure 2 | top: Example 90.0%, Other 20.0%, searchpartyd 723989509%
        2026-05-01 12:01:00 EXTRA idle 20 | used 13G | in use 11.0G | pressure 4 | top: Example 110.0%
        2026-05-01 12:02:00 GROWTH 5 Example +600 MiB RSS across 3 increases
        2026-05-01 12:03:00 STALL 3.0s | pressure 2
        2026-05-01 12:04:00 UI_STALL 7.0s | pressure 2
        2026-05-01 12:05:00 VERIFY events 5 restarted pid=6 | idle 1 -> 2
        2026-05-01 12:06:00 THERMAL serious

        """
        try sample.write(to: log, atomically: true, encoding: .utf8)
        try updateHistory(state: state, log: log, now: day1)
        let report = state.appendingPathComponent("daily.txt")
        var output = try String(contentsOf: report, encoding: .utf8)
        precondition(!output.contains("searchpartyd"), "impossible CPU in daily report")
        precondition(output.contains("Example: peak 110.0%, 2 observations"))
        precondition(output.contains("first 10,240 MiB, last 11,264 MiB"))
        precondition(output.contains("growth alerts: 1"))
        precondition(output.contains("screen freezes: 1, longest 7.0s"))
        precondition(output.contains("restarted: 1") && output.contains("Serious: 1"))
        try updateHistory(state: state, log: log, now: day1)
        output = try String(contentsOf: report, encoding: .utf8)
        precondition(output.contains("Serious: 1"))
        // Greek words and decimals in the report, and an untouched log.
        Catalog.current = Catalog(.el)
        try updateHistory(state: state, log: log, now: day1)
        output = try String(contentsOf: report, encoding: .utf8)
        precondition(output.contains("Example: μέγιστο 110,0%, 2 εμφανίσεις") && output.contains("έγινε επανεκκίνηση: 1"))
        let untouched = try String(contentsOf: log, encoding: .utf8)
        precondition(untouched == sample)
        Catalog.current = Catalog(.en)
        try updateHistory(state: state, log: log, now: day1)
        let nextLine = "2026-05-02 00:01:00 THERMAL nominal\n"
        let handle = try FileHandle(forWritingTo: log)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(nextLine.utf8))
        try handle.close()
        try updateHistory(state: state, log: log, now: day2)
        let rotated = try String(contentsOf: log, encoding: .utf8)
        precondition(rotated.contains(nextLine) && !rotated.contains("GROWTH"))
        let savedLegacy = try String(contentsOf: legacy, encoding: .utf8)
        precondition(savedLegacy == old)
        let snapshot = try String(contentsOf: state.appendingPathComponent("history/2026-05-01.txt"), encoding: .utf8)
        precondition(snapshot.contains("growth alerts: 1"))
        output = try String(contentsOf: report, encoding: .utf8)
        precondition(output.contains("Memory used: unavailable"))
        try "2026-05-02 12:01:00 THERMAL nominal\n".write(to: log, atomically: true, encoding: .utf8)
        try updateHistory(state: state, log: log, now: day2)
        output = try String(contentsOf: report, encoding: .utf8)
        precondition(output.contains("Nominal: 1"))
        let history = state.appendingPathComponent("history")
        let archives = try fm.contentsOfDirectory(at: history, includingPropertiesForKeys: nil).filter { $0.pathExtension == "gz" }
        precondition(archives.count == 2)
        let permissions = try fm.attributesOfItem(atPath: history.path)[.posixPermissions] as! NSNumber
        precondition(permissions.intValue & 0o077 == 0)
        let foreign = history.appendingPathComponent("2026-01-01-not-owned.gz")
        try Data("keep".utf8).write(to: foreign)
        let later = f.date(from: "2026-06-02 12:00:00")!
        try updateHistory(state: state, log: log, now: later)
        let remaining = try fm.contentsOfDirectory(at: history, includingPropertiesForKeys: nil).filter { $0.pathExtension == "gz" }
        precondition(remaining.count == 1 && remaining[0].lastPathComponent == foreign.lastPathComponent)
        let pending = history.appendingPathComponent("pending-2026-06-02-" + UUID().uuidString)
        try Data("2026-06-02 11:00:00 THERMAL fair\n".utf8).write(to: pending)
        try "2026-06-02 12:02:00 THERMAL critical\n".write(to: log, atomically: true, encoding: .utf8)
        try updateHistory(state: state, log: log, now: later)
        let recoveredLog = try String(contentsOf: log, encoding: .utf8)
        precondition(recoveredLog.contains("critical"))
        precondition(!fm.fileExists(atPath: pending.path))
        let stillLegacy = try String(contentsOf: legacy, encoding: .utf8)
        precondition(stillLegacy == old)
        // A name cut in the middle of a letter leaves an invalid byte behind.
        var damaged = Data("2026-06-02 12:03:00 load 1 | cpu 30 idle | mem 10G used | pressure 1 | top: a".utf8)
        damaged.append(0xCE)
        damaged.append(Data(" 90.0%\n".utf8))
        try damaged.write(to: log)
        try updateHistory(state: state, log: log, now: later)
        output = try String(contentsOf: report, encoding: .utf8)
        precondition(output.contains("peak 90.0%"), "damaged name in report")
        try updateHistory(state: state, log: log, now: later.addingTimeInterval(86400))
        let rotatedLog = try Data(contentsOf: log)
        precondition(rotatedLog.isEmpty, "damaged log still rotates")
        // Just after midnight, the last six hours stay for the chart and older lines go.
        let night = f.date(from: "2026-06-04 00:10:00")!
        try "2026-06-03 12:00:00 THERMAL fair\n2026-06-03 23:50:00 THERMAL serious\n".write(to: log, atomically: true, encoding: .utf8)
        try updateHistory(state: state, log: log, now: night)
        let evening = try String(contentsOf: log, encoding: .utf8)
        precondition(evening.contains("23:50:00") && !evening.contains("12:00:00"), "the evening survives rotation")
        output = try String(contentsOf: report, encoding: .utf8)
        precondition(output.contains("serious: 1") == false, "yesterday does not count for today")
        print("History tests passed")
    }
}
