import CoreGraphics
import Foundation

let reportAfterSeconds = 1.0
let perfwatchPath = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("perfwatch").path

while true {
    let start = ProcessInfo.processInfo.systemUptime
    _ = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
    let elapsed = ProcessInfo.processInfo.systemUptime - start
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
