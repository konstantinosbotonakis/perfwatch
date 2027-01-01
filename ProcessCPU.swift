import Foundation

// macOS reports 100% per logical CPU. Older logs can contain corrupt top counters.
let processCPUCapacity = Double(ProcessInfo.processInfo.processorCount) * 100

func processReadings(_ text: String) -> [(name: String, cpu: Double, raw: String)] {
    text.components(separatedBy: ", ").compactMap { item in
        guard let space = item.lastIndex(of: " "), item.hasSuffix("%"),
              let cpu = Double(item[item.index(after: space)...].dropLast()),
              (0...processCPUCapacity).contains(cpu) else { return nil }
        let name = String(item[..<space])
        guard !name.isEmpty, name != "top" else { return nil }
        return (name, cpu, item)
    }
}
