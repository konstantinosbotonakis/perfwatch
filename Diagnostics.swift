import Foundation

struct Reading: Codable {
    let started: UInt64
    let written: UInt64
    let read: UInt64
    let rss: Int
    let time: Int
    var baseline: Int
    var rises: Int
}

func reading(_ pid: Int32, rss: Int, now: Int) -> Reading? {
    var usage = rusage_info_v2()
    let result = withUnsafeMutablePointer(to: &usage) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
        }
    }
    guard result == 0 else { return nil }
    return Reading(started: usage.ri_proc_start_abstime, written: usage.ri_diskio_byteswritten,
                   read: usage.ri_diskio_bytesread, rss: rss, time: now, baseline: rss, rises: 0)
}

extension Reading {
    mutating func compare(_ previous: Reading) -> Bool {
        guard started == previous.started, time > previous.time, time - previous.time <= 720,
              rss > previous.rss else { return false }
        baseline = previous.baseline
        rises = previous.rises + 1
        return rises >= 3 && rss - baseline >= 512 * 1024
    }
}

func diagnostics(_ file: URL, regular: Bool) throws {
    let now = Int(Date().timeIntervalSince1970)
    var old: [Int32: Reading] = [:]
    if FileManager.default.fileExists(atPath: file.path) {
        let data = try Data(contentsOf: file)
        do {
            old = try JSONDecoder().decode([Int32: Reading].self, from: data)
        } catch {
            fputs("Discarding an unreadable process baseline\n", stderr)
        }
    }
    var next: [Int32: Reading] = [:]
    var names: [Int32: String] = [:]
    var parents: [Int32: Int32] = [:]
    var busy: [(Int32, Double)] = []
    var io: [(Int32, UInt64)] = []
    var growth: [(Int32, Int)] = []
    var scanners: [String] = []
    var feederActive = false
    while let line = readLine() {
        let fields = line.split(maxSplits: 4, whereSeparator: { $0.isWhitespace })
        guard fields.count == 5, let pid = Int32(fields[0]), let parent = Int32(fields[1]),
              let rss = Int(fields[2]), let cpu = Double(fields[3]) else { continue }
        let path = String(fields[4])
        let name = (path as NSString).lastPathComponent
        names[pid] = name
        parents[pid] = parent
        if name == "odfeeder" && path.contains("/ESET ") {
            feederActive = cpu > 0
        } else if (name == "scand" && path.contains("/ESET ")) || name == "com.eset.endpoint" {
            if cpu >= 30 { scanners.append("\(name)=\(cpu)%") }
        } else if cpu >= 20 && name != "top" {
            busy.append((pid, cpu))
        }
        guard var current = reading(pid, rss: rss, now: now) else { continue }
        if let previous = old[pid], previous.started == current.started,
           now > previous.time, now - previous.time <= 720 {
            if current.compare(previous) { growth.append((pid, rss - current.baseline)) }
            let bytes = current.written + current.read
            let prior = previous.written + previous.read
            if bytes > prior { io.append((pid, bytes - prior)) }
        }
        next[pid] = current
    }
    guard !next.isEmpty else { throw CocoaError(.fileReadUnknown) }
    if regular { try JSONEncoder().encode(next).write(to: file, options: .atomic) }

    func describe(_ pid: Int32) -> String {
        var chain: [String] = []
        var id = pid
        while id > 1, let name = names[id], chain.count < 8 {
            chain.append(name)
            id = parents[id] ?? 0
        }
        return "\(pid) " + chain.joined(separator: " <- ")
    }
    for (pid, delta) in growth where regular {
        guard let sample = next[pid] else { continue }
        print("GROWTH \(describe(pid)) +\(delta / 1024) MiB RSS across \(sample.rises) intervals")
    }
    let peers = busy.sorted { $0.1 > $1.1 }.prefix(3)
    if !scanners.isEmpty {
        let disk = io.sorted { $0.1 > $1.1 }.prefix(3).map {
            "\(describe($0.0)) \($0.1 / 1024) KiB"
        }
        let feeder = feederActive ? "active" : "not observed"
        print("ESET \(scanners.joined(separator: ", ")) | odfeeder: \(feeder) | disk since baseline: \(disk.isEmpty ? "unavailable" : disk.joined(separator: ", ")) | CPU peers: \(peers.map { describe($0.0) }.joined(separator: ", "))")
    }
    let attributed = busy.filter { pid, cpu in
        let name = names[pid]?.lowercased() ?? ""
        return cpu >= 80 || ["node", "git", "bun", "bun.exe"].contains(name) || name.hasPrefix("python")
    }
    for (pid, cpu) in attributed.sorted(by: { $0.1 > $1.1 }).prefix(4) {
        print("PROCESS \(describe(pid)) | \(cpu)% CPU")
    }
}
