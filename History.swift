import Foundation

// The caller must hold the same exclusive lock used by every log writer.
func updateHistory(state: URL, log: URL, now: Date) throws {
    let fm = FileManager.default
    let history = state.appendingPathComponent("history", isDirectory: true)
    try fm.createDirectory(at: history, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: history.path)
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = .current
    formatter.dateFormat = "yyyy-MM-dd"
    let today = formatter.string(from: now)
    let marker = history.appendingPathComponent("day")
    let imported = history.appendingPathComponent("legacy-imported")

    func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    func gzip(_ input: URL, _ output: URL) throws {
        let temp = history.appendingPathComponent(".gzip-" + UUID().uuidString)
        guard fm.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? fm.removeItem(at: temp) }
        let handle = try FileHandle(forWritingTo: temp)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        process.arguments = ["-c", "--", input.path]
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        do { try process.run(); process.waitUntilExit(); try handle.close() }
        catch { try? handle.close(); throw error }
        guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        // A retry after interruption replaces only the archive for this exact spool.
        let data = try Data(contentsOf: temp)
        try write(data, to: output)
    }
    func files() throws -> [URL] {
        try fm.contentsOfDirectory(at: history, includingPropertiesForKeys: nil).sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    let legacy = URL(fileURLWithPath: log.path + ".1")
    if !fm.fileExists(atPath: imported.path), fm.fileExists(atPath: legacy.path) {
        // The fixed name makes retrying the import idempotent; the original is never removed.
        let prior = try files().first { $0.lastPathComponent.range(of: #"^legacy-[0-9]{4}-[0-9]{2}-[0-9]{2}\.gz$"#, options: .regularExpression) != nil }
        if prior == nil { try gzip(legacy, history.appendingPathComponent("legacy-\(today).gz")) }
        try write(Data(today.utf8), to: imported)
    }
    let previous = try fm.fileExists(atPath: marker.path) ? String(contentsOf: marker, encoding: .utf8) : nil
    if let previous, (previous.count != 10 || formatter.date(from: previous) == nil) {
        throw CocoaError(.fileReadCorruptFile)
    }
    let report = state.appendingPathComponent("daily.txt")
    if let previous, previous != today, fm.fileExists(atPath: report.path) {
        try write(Data(contentsOf: report), to: history.appendingPathComponent("\(previous).txt"))
    }
    if fm.fileExists(atPath: log.path) {
        let rotate: Bool
        if let previous {
            rotate = previous != today
        } else {
            let contents = try String(contentsOf: log, encoding: .utf8)
            rotate = contents.split(separator: "\n").contains { line in
                let date = String(line.prefix(10))
                return date.count == 10 && formatter.date(from: date) != nil && date < today
            }
        }
        if rotate {
            // Copy first. Until compression and replacement both succeed the active log is intact.
            let date = previous ?? today
            let spool = history.appendingPathComponent("pending-\(date)-\(UUID().uuidString)")
            try write(Data(contentsOf: log), to: spool)
        }
    }
    let pendingPattern = #"^pending-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9A-Fa-f-]{36}$"#
    for spool in try files() where spool.lastPathComponent.range(of: pendingPattern, options: .regularExpression) != nil {
        let suffix = String(spool.lastPathComponent.dropFirst(8))
        guard formatter.date(from: String(suffix.prefix(10))) != nil,
              UUID(uuidString: String(suffix.dropFirst(11))) != nil else { continue }
        let archive = history.appendingPathComponent(String(spool.lastPathComponent.dropFirst("pending-".count)) + ".gz")
        try gzip(spool, archive)
        // Preserve current and future records, and undated lines whose ownership is unknown.
        // Retry after a crash applies the same filter to the then-current log.
        if fm.fileExists(atPath: log.path) {
            let current = try Data(contentsOf: log)
            if current != (try Data(contentsOf: spool)) {
                // Writers may have appended while a previous attempt was interrupted.
                let extra = history.appendingPathComponent("\(today)-\(UUID().uuidString).gz")
                try gzip(log, extra)
            }
            guard let contents = String(data: current, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
            let kept = contents.components(separatedBy: "\n").filter { line in
                let date = String(line.prefix(10))
                return date.count != 10 || formatter.date(from: date) == nil || date >= today
            }.joined(separator: "\n")
            try write(Data(kept.utf8), to: log)
        } else {
            // If the active file disappeared after the snapshot, recover it intact.
            try write(Data(contentsOf: spool), to: log)
        }
        try fm.removeItem(at: spool)
    }
    if !fm.fileExists(atPath: log.path) { try write(Data(), to: log) }
    try write(Data(today.utf8), to: marker)

    let texts = [try String(contentsOf: log, encoding: .utf8)]
    var offenders: [String: (count: Int, peak: Double)] = [:]
    var memories: [Double] = []
    var pressures: [Int] = []
    var growth = 0, stalls = 0, uiStalls = 0
    var longest = 0.0, longestUI = 0.0
    var recovery: [String: Int] = [:], thermals: [String: Int] = [:]
    func number(_ pattern: String, _ value: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let range = Range(match.range(at: 1), in: value) else { return nil }
        return String(value[range])
    }
    for text in texts {
        for line in text.split(separator: "\n") where line.hasPrefix(today + " ") {
            guard line.count >= 20 else { continue }
            let body = String(line.dropFirst(20))
            if body.hasPrefix("GROWTH ") { growth += 1 }
            if body.hasPrefix("STALL ") || body.hasPrefix("UI_STALL ") {
                let seconds = Double(number(#"^(?:UI_)?STALL ([0-9.]+)s"#, body) ?? "") ?? 0
                if body.hasPrefix("UI_STALL ") { uiStalls += 1; longestUI = max(longestUI, seconds) }
                else { stalls += 1; longest = max(longest, seconds) }
            }
            if body.hasPrefix("VERIFY ") {
                let words = body.split(separator: " ")
                if words.count >= 4 { recovery[String(words[3]), default: 0] += 1 }
            }
            if body.hasPrefix("THERMAL ") {
                let value = String(body.dropFirst(8)).trimmingCharacters(in: .whitespaces)
                if ["nominal", "fair", "serious", "critical"].contains(value) { thermals[value, default: 0] += 1 }
            }
            if body.hasPrefix("load ") || body.hasPrefix("EXTRA ") {
                if let p = number(#"\| pressure ([0-9]+)"#, body).flatMap(Int.init) { pressures.append(p) }
                if let raw = number(#"(?:mem |used )([0-9.]+[GMK])"#, body), let n = Double(raw.dropLast()) {
                    memories.append(n * (raw.hasSuffix("G") ? 1024 : raw.hasSuffix("K") ? 1 / 1024 : 1))
                }
                if let range = body.range(of: "| top: ") {
                    for item in body[range.upperBound...].split(separator: ",") {
                        let s = item.trimmingCharacters(in: .whitespaces)
                        guard let cpu = number(#" ([0-9.]+)%$"#, s).flatMap(Double.init),
                              let split = s.range(of: #" [0-9.]+%$"#, options: .regularExpression) else { continue }
                        let name = String(s[..<split.lowerBound])
                        guard !name.isEmpty else { continue }
                        let old = offenders[name] ?? (0, 0)
                        offenders[name] = (old.count + 1, max(old.peak, cpu))
                    }
                }
            }
        }
    }
    func counts(_ values: [String: Int]) -> String {
        values.isEmpty ? "none recorded" : values.keys.sorted().map { "\($0): \(values[$0]!)" }.joined(separator: ", ")
    }
    let top = offenders.sorted { $0.value.peak == $1.value.peak ? $0.key < $1.key : $0.value.peak > $1.value.peak }.prefix(5)
    var lines = ["Perfwatch daily health — \(today)", "Top CPU observations:"]
    lines += top.isEmpty ? ["  none recorded"] : top.map { "  \($0.key): peak \(String(format: "%.1f", $0.value.peak))%, \($0.value.count) observations" }
    if let first = memories.first, let last = memories.last, let high = memories.max() {
        lines.append("Memory used: first \(Int(first)) MiB, last \(Int(last)) MiB, peak \(Int(high)) MiB (\(memories.count) samples)")
    } else { lines.append("Memory used: unavailable") }
    lines.append("Memory pressure: \(pressures.max().map(String.init) ?? "unavailable") peak; growth alerts: \(growth)")
    lines.append("Stalls: \(stalls), longest \(String(format: "%.1f", longest))s; screen freezes: \(uiStalls), longest \(String(format: "%.1f", longestUI))s")
    lines.append("Recovery outcomes: \(counts(recovery))")
    lines.append("Thermal observations: \(counts(thermals))")
    try write(Data((lines.joined(separator: "\n") + "\n").utf8), to: state.appendingPathComponent("daily.txt"))

    // Keep the current local day and the preceding 29 days. Unknown files are untouched.
    guard let cutoffDate = formatter.calendar.date(byAdding: .day, value: -29, to: now) else { return }
    let cutoff = formatter.string(from: cutoffDate)
    let archivePattern = #"^(?:legacy-)?[0-9]{4}-[0-9]{2}-[0-9]{2}(?:-[0-9A-Fa-f-]{36})?\.gz$"#
    let snapshotPattern = #"^[0-9]{4}-[0-9]{2}-[0-9]{2}\.txt$"#
    for file in try files() {
        let name = file.lastPathComponent
        guard name.range(of: archivePattern, options: .regularExpression) != nil ||
              name.range(of: snapshotPattern, options: .regularExpression) != nil else { continue }
        // Only legacy-DATE.gz, DATE-UUID.gz and DATE.txt are owned.
        let isLegacy = name.hasPrefix("legacy-") && name.count == 20
        let isArchive = !name.hasPrefix("legacy-") && name.count == 50 && name.hasSuffix(".gz") && UUID(uuidString: String(name.dropFirst(11).prefix(36))) != nil
        let isSnapshot = name.count == 14 && name.hasSuffix(".txt")
        guard isLegacy || isArchive || isSnapshot else { continue }
        let date = isLegacy ? String(name.dropFirst(7).prefix(10)) : String(name.prefix(10))
        if formatter.date(from: date) != nil, date < cutoff { try fm.removeItem(at: file) }
    }
}
