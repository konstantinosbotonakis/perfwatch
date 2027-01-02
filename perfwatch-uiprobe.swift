import CoreGraphics
import Foundation

@main struct Probe {
    static func main() {
        let args = CommandLine.arguments
        if args.count > 1 {
            do {
                let paths = args.dropFirst(2).map { URL(fileURLWithPath: $0) }
                switch args[1] {
                case "diagnose" where args.count >= 4:
                    try diagnostics(paths[0], regular: args[3] == "regular",
                                    growthMB: Int(ProcessInfo.processInfo.environment["GROWTH_MB"] ?? "") ?? 512,
                                    lowDisk: args.last == "low")
                    print("THERMAL \(thermal())")
                case "config" where paths.count == 2:
                    for line in try settings(defaults: paths[0], overrides: paths[1]) { print(line) }
                case "history" where paths.count == 2:
                    Catalog.current = Catalog(Language.saved(in: paths[0]))
                    try updateHistory(state: paths[0], log: paths[1], now: Date())
                case "say" where args.count >= 4:
                    Catalog.current = Catalog(Language.saved(in: paths[0]))
                    guard let phrase = Phrase(logged: Array(args.dropFirst(3))) else { exit(1) }
                    print(phrase.text)
                case "memory":
                    guard let used = usedMemory() else { exit(1) }
                    print(String(format: "%.1fG", used))
                case "activity" where paths.count > 0:
                    for arg in args.dropFirst(2) {
                        guard let pid = Int32(arg), let sample = reading(pid, rss: 0, now: 0) else { exit(1) }
                        print("\(pid):\(sample.started):\(sample.read):\(sample.written)")
                    }
                default: exit(2)
                }
            } catch {
                fputs("Failed Perfwatch operation: \(args[1])\n", stderr)
                exit(1)
            }
            return
        }
        let reportAfterSeconds = 1.0
        let perfwatchPath = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("perfwatch").path

        let marker = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/perfwatch/ui-alive")
        // The menu checks this file's age, so time it by the clock. Uptime stops during sleep.
        var lastHeartbeat = Date.distantPast
        while true {
            let start = ProcessInfo.processInfo.systemUptime
            _ = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            if abs(lastHeartbeat.timeIntervalSinceNow) >= 60 {
                try? Data().write(to: marker)
                lastHeartbeat = Date()
            }
            if elapsed >= reportAfterSeconds {
                let report = Process()
                report.executableURL = URL(fileURLWithPath: "/bin/zsh")
                report.arguments = ["-f", perfwatchPath, "ui-stall", String(format: "%.1f", elapsed)]
                do {
                    try report.run()
                    report.waitUntilExit()
                } catch {
                    fputs("Unable to start the stall reporter\n", stderr)
                }
            }
            Thread.sleep(forTimeInterval: 1)
        }
    }
}
