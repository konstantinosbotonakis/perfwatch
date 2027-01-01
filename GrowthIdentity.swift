import Foundation

// A process can exit and its PID can be reused between two dashboard checks.
struct GrowthIdentity: Hashable {
    let pid: Int32
    let start: UInt64

    static func current(_ pid: Int32) -> Self? {
        var usage = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        guard result == 0 else { return nil }
        return Self(pid: pid, start: usage.ri_proc_start_abstime)
    }

    private func marker(_ state: URL) -> URL {
        state.appendingPathComponent("ignore-growth-\(pid)")
    }

    func ignored(in state: URL) -> Bool {
        (try? String(contentsOf: marker(state), encoding: .utf8)) == String(start)
    }

    func ignore(_ value: Bool, in state: URL) throws {
        guard Self.current(pid) == self else { throw CocoaError(.fileNoSuchFile) }
        if value { try Data(String(start).utf8).write(to: marker(state), options: .atomic) }
        else if ignored(in: state) { try FileManager.default.removeItem(at: marker(state)) }
    }
}
