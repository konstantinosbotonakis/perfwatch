import SwiftUI
import IOKit
import IOKit.pwr_mgt

struct Battery {
    let charge: Int
    let health: Int?
    let cycles: Int?
    let rated: Int?

    static func read() -> Battery? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var raw: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &raw, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let values = raw?.takeRetainedValue() as? [String: Any] else { return nil }
        return Battery(values)
    }

    init(charge: Int, health: Int?, cycles: Int?, rated: Int?) { (self.charge, self.health, self.cycles, self.rated) = (charge, health, cycles, rated) }

    init?(_ values: [String: Any]) {
        // The capacities moved into BatteryData on newer systems. Hide health if neither place has them.
        let nested = values["BatteryData"] as? [String: Any] ?? [:]
        func number(_ key: String) -> Int? { (values[key] ?? nested[key]) as? Int }
        // Apple silicon reports the charge in percent and Intel in mAh. Both are a share of MaxCapacity.
        guard let charge = values["CurrentCapacity"] as? Int, let full = values["MaxCapacity"] as? Int, full > 0 else { return nil }
        var health: Int?
        if let full = number("NominalChargeCapacity"), let design = number("DesignCapacity"), design > 0 {
            health = min(100, Int((Double(full) / Double(design) * 100).rounded()))
        }
        self.init(charge: min(100, charge * 100 / full), health: health, cycles: number("CycleCount"), rated: number("DesignCycleCount9C"))
    }
}

struct SleepBlocker: Hashable {
    let name: String?  // nil for audio, which macOS reports as a system process
    let since: Date?

    static func read() -> [SleepBlocker] {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess,
              let table = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        return blockers(table.values.flatMap { $0 })
    }

    // powerd keeps an assertion whenever the display is on, so it says nothing useful.
    static func blockers(_ assertions: [[String: Any]]) -> [SleepBlocker] {
        let types: Set = ["PreventUserIdleSystemSleep", "PreventSystemSleep", "NoIdleSleepAssertion", "PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion"]
        var found = [String?: Date?]()
        for item in assertions {
            guard let type = item["AssertType"] as? String, types.contains(type),
                  let process = item["Process Name"] as? String, process != "powerd" else { continue }
            let since = item["AssertStartWhen"] as? Date
            let name = process == "coreaudiod" ? nil : process
            found[name] = [found[name] ?? nil, since].compactMap { $0 }.min()
        }
        return found.map { SleepBlocker(name: $0.key, since: $0.value) }.sorted { ($0.name ?? "") < ($1.name ?? "") }
    }
}

struct MacDetails {
    var free: Int64?
    var total: Int64?
    var battery: Battery?
    var swap: UInt64?
    var compressed: UInt64?
    var started: Date?
    var blockers = [SleepBlocker]()

    static func read() -> MacDetails {
        func sysctl<T>(_ name: String, _ value: T) -> T? {
            var value = value, size = MemoryLayout<T>.size
            let status = withUnsafeMutableBytes(of: &value) { sysctlbyname(name, $0.baseAddress, &size, nil, 0) }
            return status == 0 ? value : nil
        }
        var result = MacDetails()
        let volume = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        result.free = volume?.volumeAvailableCapacityForImportantUsage
        result.total = volume?.volumeTotalCapacity.map(Int64.init)
        result.battery = Battery.read()
        result.swap = sysctl("vm.swapusage", xsw_usage())?.xsu_used
        result.started = sysctl("kern.boottime", timeval()).map { Date(timeIntervalSince1970: Double($0.tv_sec)) }
        var memory = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &memory) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        if status == KERN_SUCCESS { result.compressed = UInt64(memory.compressor_page_count) * UInt64(getpagesize()) }
        result.blockers = SleepBlocker.read()
        return result
    }
}

struct FolderSize: Identifiable {
    let id: String  // path below the home folder
    var bytes: Int64 = 0
    var complete = true

    static let places = ["Library/Caches", ".cache", ".npm", ".bun/install/cache", "Library/pnpm", ".gradle/caches", ".cargo/registry",
                         "go/pkg/mod", ".ollama/models", "Library/Developer/Xcode/DerivedData", "Library/Developer/CoreSimulator/Devices"]

    static func measure(_ place: String, home: String = NSHomeDirectory(), seconds: Double = 6, cancelled: () -> Bool) -> FolderSize {
        var result = FolderSize(id: place)
        var paths: [UnsafeMutablePointer<CChar>?] = [strdup(home + "/" + place), nil]
        defer { free(paths[0]) }
        guard let tree = fts_open(&paths, FTS_PHYSICAL | FTS_COMFOLLOW | FTS_XDEV | FTS_NOCHDIR, nil) else { result.complete = false; return result }
        defer { fts_close(tree) }
        let end = Date().addingTimeInterval(seconds)
        struct Link: Hashable { let device: Int32, file: UInt64 }
        var visited = 0, linked = Set<Link>()
        while let entry = fts_read(tree) {
            switch Int32(entry.pointee.fts_info) {
            case FTS_DP: continue
            case FTS_DNR, FTS_ERR, FTS_NS: result.complete = false
            default:
                // Package caches use hard links. Count each file once.
                let file = entry.pointee.fts_statp.pointee
                if file.st_nlink < 2 || linked.insert(Link(device: file.st_dev, file: file.st_ino)).inserted { result.bytes += Int64(file.st_blocks) * 512 }
            }
            visited += 1
            if visited % 512 == 0, cancelled() || Date() > end { result.complete = false; break }
        }
        return result
    }
}

final class MacFeed: ObservableObject {
    @Published var details = MacDetails()
    @Published var folders = [FolderSize]()
    @Published private(set) var measuring: String?
    private var visible = false
    private let stop = NSLock()
    private var stopped = false

    // Overview shows storage too, so details are read on opening. Measuring continues only on the Mac tab.
    func watch(_ show: Bool, measuring keep: Bool) {
        if !keep { stop.withLock { stopped = true } }
        guard show != visible else { return }
        visible = show
        read()
    }

    func read() {
        guard visible else { return }
        DispatchQueue.global(qos: .utility).async {
            let details = MacDetails.read()
            DispatchQueue.main.async { self.details = details }
        }
    }

    // Runs only on request. Folders that macOS guards with a permission prompt are left out.
    func measure() {
        guard measuring == nil else { return }
        let places = FolderSize.places.filter { FileManager.default.fileExists(atPath: NSHomeDirectory() + "/" + $0) }
        stop.withLock { stopped = false }
        folders = []
        measuring = places.first
        DispatchQueue.global(qos: .utility).async {
            _ = setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD, IOPOL_UTILITY)
            defer { _ = setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD, IOPOL_DEFAULT) }
            for place in places {
                DispatchQueue.main.async { self.measuring = place }
                let size = FolderSize.measure(place) { self.stop.withLock { self.stopped } }
                if self.stop.withLock({ self.stopped }) { break }
                DispatchQueue.main.async { self.folders = (self.folders + [size]).sorted { $0.bytes > $1.bytes } }
            }
            DispatchQueue.main.async { self.measuring = nil }
        }
    }
}

struct MacView: View {
    @ObservedObject var feed: MacFeed
    let now: Date
    let pressure: Int?

    var body: some View {
        let mac = feed.details
        VStack(alignment: .leading, spacing: Gap.edge) {
            storage(mac)
            if let battery = mac.battery {
                section("mac.battery") {
                    stats([("mac.charge", Double(battery.charge).percent()),
                           ("mac.capacity", battery.health.map { Double($0).percent() } ?? "—"),
                           ("mac.cycles", battery.cycles.map { cycles in battery.rated.map { L("mac.cyclesOf", ["cycles": .count(cycles), "rated": .count($0)]) } ?? String(cycles) } ?? "—")])
                    if let health = battery.health, health < 80 { Notice(text: L("mac.batteryWorn")) }
                }
            }
            section("mac.awake") {
                if mac.blockers.isEmpty { Text(L("mac.awake.none")).foregroundStyle(Ink.quiet) }
                ForEach(mac.blockers, id: \.self) { item in
                    HStack {
                        Text(item.name ?? L("mac.audio")).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if let since = item.since, now.timeIntervalSince(since) >= 60 {
                            Text(L("mac.awake.for", ["duration": .text(duration(now.timeIntervalSince(since)))])).foregroundStyle(Ink.quiet)
                        }
                    }.accessibilityElement(children: .combine)
                }
                if !mac.blockers.isEmpty { note("mac.awake.note") }
            }
            section("mac.memory") {
                stats([("mac.compressed", mac.compressed.map { Int64(clamping: $0).size(.memory) } ?? "—"),
                       ("mac.swap", mac.swap.map { Int64(clamping: $0).size(.memory) } ?? "—"),
                       ("mac.uptime", mac.started.map { duration(now.timeIntervalSince($0)) } ?? "—")])
                note(shortMemory(mac) ? "mac.restartAdvice" : "mac.memoryAdvice")
            }
            HStack {
                Button(L("mac.loginItems")) { settings("com.apple.LoginItems-Settings.extension") }
                Button(L("mac.storageSettings")) { settings("com.apple.settings.Storage") }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func section<Content: View>(_ key: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Gap.small) {
            Text(L(key)).font(.headline).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func note(_ key: String) -> some View {
        Text(L(key)).font(.subheadline).foregroundStyle(Ink.quiet).fixedSize(horizontal: false, vertical: true)
    }

    // Equal columns, so values line up between sections.
    private func stats(_ items: [(key: String, value: String)]) -> some View {
        HStack(alignment: .top, spacing: Gap.small) {
            ForEach(items, id: \.key) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(L(item.key)).font(.subheadline).foregroundStyle(Ink.quiet)
                    Text(item.value).font(.system(size: 15, weight: .semibold, design: .rounded))
                }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder private func storage(_ mac: MacDetails) -> some View {
        section("tile.storage") {
            if let free = mac.free, let total = mac.total, total > 0 {
                let used = 1 - Double(free) / Double(total)
                Text(L("mac.available", ["free": .text(disk(free)), "total": .text(disk(total))]))
                Meter(scale: .share(used), color: used > 0.9 ? Level.caution.ink : Ink.calm).accessibilityHidden(true)
            }
            HStack {
                Button(L(feed.folders.isEmpty ? "mac.measure" : "mac.measureAgain"), action: feed.measure).disabled(feed.measuring != nil)
                if let place = feed.measuring { ProgressView().controlSize(.small); Text(folderName(place)).foregroundStyle(Ink.quiet).lineLimit(1) }
            }
            if !feed.folders.isEmpty {
                let largest = Double(max(1, feed.folders.map(\.bytes).max() ?? 1))
                VStack(spacing: 6) {
                    ForEach(feed.folders) { folder in
                        HStack(spacing: Gap.small) {
                            Text(folderName(folder.id)).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                            Meter(scale: .share(Double(folder.bytes) / largest), color: Ink.calm).frame(width: 80).accessibilityHidden(true)
                            let size = disk(folder.bytes)
                            Text(folder.complete ? size : L("mac.atLeast", ["size": .text(size)])).monospacedDigit().frame(width: 130, alignment: .trailing)
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: NSHomeDirectory() + "/" + folder.id)])
                            } label: { Image(systemName: "folder").frame(width: 24, height: 24).contentShape(Rectangle()) }
                                .buttonStyle(RowButtonStyle(outset: 0)).help(L("mac.show.label", ["name": .text("~/" + folder.id)]))
                                .accessibilityLabel(L("mac.show.label", ["name": .text(folderName(folder.id))]))
                        }.help("~/" + folder.id)
                    }
                }.animation(.snappy(duration: 0.25), value: feed.folders.map(\.id))
                note("mac.foldersNote")
            }
        }
    }

    private func folderName(_ path: String) -> String {
        let names = ["Library/Caches": "caches", ".cache": "tools", ".npm": "npm", ".bun/install/cache": "bun", "Library/pnpm": "pnpm",
                     ".gradle/caches": "gradle", ".cargo/registry": "rust", "go/pkg/mod": "go", ".ollama/models": "ollama",
                     "Library/Developer/Xcode/DerivedData": "xcode", "Library/Developer/CoreSimulator/Devices": "simulators"]
        return names[path].map { L("folder.\($0)") } ?? path
    }

    private func shortMemory(_ mac: MacDetails) -> Bool {
        let days = mac.started.map { now.timeIntervalSince($0) / 86400 } ?? 0
        return (pressure ?? 1) >= 2 && Double(mac.swap ?? 0) > Double(ProcessInfo.processInfo.physicalMemory) / 4 && days > 14
    }

    private func settings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
    }
}

// Disks count in thousands, as Finder does. One decimal is enough below 100 GB.
func disk(_ bytes: Int64) -> String {
    let gigabytes = Double(bytes) / 1_000_000_000
    return gigabytes < 1 ? bytes.size(.file) : gigabytes.decimal(gigabytes < 100 ? 1 : 0) + " GB"
}

func duration(_ seconds: Double) -> String {
    let minutes = Int(max(0, seconds) / 60)
    if minutes < 60 { return L("duration.minutes", ["count": .count(minutes)]) }
    return minutes < 2880 ? L("duration.hours", ["count": .count(minutes / 60)]) : L("duration.days", ["count": .count(minutes / 1440)])
}
