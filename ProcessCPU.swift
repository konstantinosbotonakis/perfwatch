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

// Memory in use, in GB, counted like Activity Monitor: apps, wired and compressed.
// top also counts cached files, so a healthy Mac looks full there.
func usedMemory() -> Double? {
    var memory = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    let host = mach_host_self()
    defer { mach_port_deallocate(mach_task_self_, host) }
    let status = withUnsafeMutablePointer(to: &memory) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
    }
    guard status == KERN_SUCCESS else { return nil }
    let pages = Double(memory.internal_page_count) - Double(memory.purgeable_count) + Double(memory.wire_count) + Double(memory.compressor_page_count)
    return pages * Double(getpagesize()) / 1_073_741_824
}
