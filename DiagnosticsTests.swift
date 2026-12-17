import Foundation

@main struct DiagnosticsTests {
    static func main() {
        func point(_ step: Int, _ mib: Int, start: UInt64 = 5) -> Reading {
            Reading(started: start, written: 0, read: 0, rss: mib * 1024,
                    time: step * 300, baseline: mib * 1024, rises: 0)
        }
        var previous = point(0, 100)
        for step in 1...3 {
            var current = point(step, 100 + step * 200)
            precondition(current.compare(previous) == (step == 3))
            previous = current
        }
        for var current in [point(4, 1000, start: 7), point(4, 500), point(8, 1000)] {
            precondition(!current.compare(previous) && current.rises == 0)
        }
        var noisy = point(0, 200)
        for (i, value) in [400, 390, 600, 590, 800].enumerated() {
            var current = point(i + 1, value)
            precondition(current.compare(noisy) == (i == 4))
            noisy = current
        }
        var small = point(0, 100)
        for step in 1...5 {
            var current = point(step, 100 + step)
            precondition(!current.compare(small))
            small = current
        }
    }
}
