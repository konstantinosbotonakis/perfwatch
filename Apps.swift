import SwiftUI

// Plain words for macOS helpers that often look alarming. top and nettop can cut long names.
func explanation(_ process: String) -> String? {
    let known = [
        "kernel_task": "kernel", "WindowServer": "windowServer",
        "mds": "spotlight", "mds_stores": "spotlight", "mdworker_shared": "spotlight", "corespotlightd": "spotlightApps",
        "mediaanalysisd": "photosAnalysis", "photoanalysisd": "photosAnalysis", "photolibraryd": "photosLibrary",
        "cloudd": "icloud", "bird": "icloudDrive", "deleted": "cleanup", "backupd": "timeMachine",
        "softwareupdated": "update", "syspolicyd": "policy", "XprotectService": "malware",
        "fseventsd": "fseventsd", "searchpartyd": "findMy", "com.apple.Virtualization.VirtualMachine": "vm"
    ]
    let key = known[process] ?? (process.utf8.count < 15 ? nil : known.first { $0.key.hasPrefix(process) }?.value)
    return key.map { L("process.\($0)") }
}

// Names that only a developer would recognise.
func friendly(_ process: String) -> String {
    if process.utf8.count >= 15 && "com.apple.Virtualization.VirtualMachine".hasPrefix(process) { return L("name.virtualMachine") }
    if ["mds", "mds_stores", "mdworker_shared", "corespotlightd"].contains(process) { return "Spotlight" }
    if let key = ["kernel_task": "name.kernel", "WindowServer": "name.graphics"][process] { return L(key) }
    // Bundle identifiers such as com.eset.endpoint mean nothing to most people. Name their maker.
    let parts = process.split(separator: ".")
    if parts.count >= 3, ["com", "org", "net", "io", "gr"].contains(parts[0]), !process.contains(" ") {
        return L("name.service", ["name": .text(String(parts[1]))])
    }
    return process == "bun.exe" ? L("name.bun") : process
}

// A live figure needs no more precision than people can use.
func amount(_ bytes: Double) -> String {
    let gigabytes = bytes / 1_073_741_824
    return gigabytes >= 1 ? gigabytes.decimal(gigabytes < 10 ? 1 : 0) + " GB" : (bytes / 1_048_576).decimal(0) + " MB"
}

// Offer Quit and Restart only for ordinary apps, which can still ask about unsaved work.
func ordinary(_ app: NSRunningApplication) -> Bool {
    guard app.activationPolicy == .regular, app.processIdentifier != getpid(), let path = app.bundleURL?.path else { return false }
    return installed(path)
}

// Safari lives on a separate system volume.
func installed(_ path: String) -> Bool {
    ["/Applications/", "/System/Applications/", "/System/Volumes/Preboot/Cryptexes/App/System/Applications/",
     "/System/Cryptexes/App/System/Applications/", NSHomeDirectory() + "/Applications/"].contains(where: path.hasPrefix)
}

struct AppUsage: Identifiable {
    let id: String
    let name: String
    var processes = 0
    var cpu = 0.0       // percent of the whole Mac
    var memory: UInt64 = 0
    var watts = 0.0
    var written = 0.0   // bytes per second
    var identity: GrowthIdentity?  // set when the app can be asked to quit
    var icon: NSImage?

    // Helpers belong to the outermost app. Tools installed by version use the folder above.
    static func owner(_ path: String) -> (id: String, name: String) {
        if let range = path.range(of: ".app/") {
            let bundle = String(path[..<range.lowerBound])
            return (bundle + ".app", (bundle as NSString).lastPathComponent)
        }
        let parts = path.split(separator: "/").map(String.init)
        let name = parts.last { $0.contains(where: \.isLetter) && !["bin", "versions", "Versions"].contains($0) }
        return (path, name ?? path)
    }
}

// Reads counters in this process, without starting helpers. Use from one queue.
final class AppSampler {
    struct Reading {
        let apps: [AppUsage]
        let rated: Bool  // false for the first reading, which has nothing to compare with
        let live: Live?
    }

    private var previous = [GrowthIdentity: rusage_info_v6]()
    private var owners = [GrowthIdentity: (id: String, name: String)]()
    private var last: UInt64 = 0
    private var ticks: host_cpu_load_info?
    private let scale: Double = {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return Double(base.numer) / Double(base.denom)
    }()

    // The whole Mac, including the system processes that are hidden from the list below.
    private func system() -> Live? {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        var pressure: Int32 = 0, size = MemoryLayout<Int32>.size
        guard status == KERN_SUCCESS, sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, nil, 0) == 0 else { return nil }
        defer { ticks = load }
        guard let old = ticks else { return nil }
        // The counters are 32 bits wide and wrap around.
        let user = load.cpu_ticks.0 &- old.cpu_ticks.0, system = load.cpu_ticks.1 &- old.cpu_ticks.1
        let idle = load.cpu_ticks.2 &- old.cpu_ticks.2, nice = load.cpu_ticks.3 &- old.cpu_ticks.3
        let busy = Double(user) + Double(system) + Double(nice), total = busy + Double(idle)
        return total > 0 ? Live(cpu: busy / total * 100, pressure: Int(pressure), memory: usedMemory()) : nil
    }

    private func owner(_ pid: Int32, _ identity: GrowthIdentity) -> (id: String, name: String)? {
        // Read the path every time, because a process can replace itself with another program.
        var path = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(pid, &path, UInt32(path.count)) > 0 { return AppUsage.owner(String(cString: path)) }
        if let known = owners[identity] { return known }
        // An upgrade can delete the file of a running program.
        var name = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &name, UInt32(name.count)) > 0 else { return nil }
        return (String(cString: name), String(cString: name))
    }

    func read() -> Reading {
        let live = system()
        var pids = [Int32](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size)))
        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed = Double(now - last)
        let rated = last != 0 && elapsed > 0
        var usage = [GrowthIdentity: rusage_info_v6]()
        var names = [GrowthIdentity: (id: String, name: String)]()
        var apps = [String: AppUsage]()
        for pid in pids.prefix(max(0, count)) where pid > 0 {
            var info = rusage_info_v6()
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            }
            guard result == 0 else { continue }  // macOS hides some system processes
            let identity = GrowthIdentity(pid: pid, start: info.ri_proc_start_abstime)
            guard let owner = owner(pid, identity) else { continue }
            usage[identity] = info
            names[identity] = owner
            var app = apps[owner.id] ?? AppUsage(id: owner.id, name: owner.name)
            app.processes += 1
            app.memory += info.ri_phys_footprint
            if rated {
                // A process that started since the last reading counts from zero.
                let old = previous[identity] ?? rusage_info_v6()
                func rise(_ key: KeyPath<rusage_info_v6, UInt64>) -> Double { Double(info[keyPath: key]) - Double(old[keyPath: key]) }
                app.cpu += share(max(0, rise(\.ri_user_time) + rise(\.ri_system_time)) * scale / elapsed * 100)
                app.watts += max(0, rise(\.ri_energy_nj)) / elapsed
                app.written += max(0, rise(\.ri_diskio_byteswritten)) / elapsed * 1_000_000_000
            }
            apps[owner.id] = app
        }
        (previous, owners, last) = (usage, names, now)
        return Reading(apps: Array(apps.values), rated: rated, live: live)
    }
}

final class AppFeed: ObservableObject {
    enum Sort: CaseIterable {
        case cpu, memory, energy, disk
        func value(_ app: AppUsage) -> Double {
            switch self {
            case .cpu: return app.cpu
            case .memory: return Double(app.memory)
            case .energy: return app.watts
            case .disk: return app.written
            }
        }
        var color: Color {
            switch self {
            case .cpu: return Ink.cpu
            case .memory: return Ink.memory
            case .energy, .disk: return Ink.calm
            }
        }
        func text(_ app: AppUsage) -> String {
            switch self {
            case .cpu: return app.cpu < 10 ? app.cpu.percent(1) : app.cpu.percent()
            case .memory: return amount(Double(app.memory))
            case .energy: return app.watts > 0 ? L("apps.watts", ["watts": .number(app.watts, app.watts < 10 ? 1 : 0)]) : "—"
            case .disk: return L("rate.perSecond", ["size": .text(Int64(app.written).size(.decimal))])
            }
        }
    }

    @Published var apps = [AppUsage]()     // the Apps tab
    @Published var leaders = [AppUsage]()  // the three that matter most for the current state
    @Published var live: Live?    // what the tiles show
    @Published var steady: Live?  // what the verdict uses
    @Published var rated = false
    @Published private(set) var closing: String?
    @Published var pending: String?
    private(set) var urgent = false  // asked from the list of a problem, which then stays where it is
    var holdsUrgent: Bool { urgent && (pending != nil || closing != nil) }
    @Published var message: Phrase?
    // Animate what the user changes, not every reading. Animating live rows used 15% of a core.
    @Published var sort = Sort.cpu { didSet { pending = nil; withAnimation(.snappy(duration: 0.3)) { arrange(hold: false) } } }
    var focus = Sort.cpu { didSet { if focus != oldValue && !holdsUrgent { arrange(hold: hovering || pending != nil) } } }
    var hovering = false
    private var all = [AppUsage]()
    private var loads = [Double]()
    private var changes = 0
    private var readings = 0
    private var rates = 0
    private var average: Double? { loads.isEmpty ? nil : loads.reduce(0, +) / Double(loads.count) }
    private var sampler = AppSampler()
    private let queue = DispatchQueue(label: "perfwatch.apps", qos: .utility)
    private var timer: Timer?
    private var generation = 0

    func watch(_ show: Bool) {
        guard show != (timer != nil) else { return }
        generation += 1
        timer?.invalidate()
        timer = nil
        guard show else {
            (apps, leaders, all, loads, live, steady, rated, pending, hovering, readings, rates) = ([], [], [], [], nil, nil, false, nil, false, 0, 0)
            return
        }
        message = nil
        sampler = AppSampler()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.tick() }
        timer?.tolerance = 0.3
        tick()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.tick() }
    }

    private func tick() {
        guard timer != nil else { return }
        let token = generation, sampler = self.sampler
        queue.async {
            let reading = sampler.read()
            DispatchQueue.main.async {
                guard self.generation == token else { return }
                self.accept(reading, running: NSWorkspace.shared.runningApplications.filter(ordinary))
            }
        }
    }

    func accept(_ reading: AppSampler.Reading, running: [NSRunningApplication]) {
        let running = Dictionary(running.map { ($0.bundleURL!.path, $0) }) { first, _ in first }
        let icons = Dictionary(all.compactMap { item in item.icon.map { (item.id, $0) } }) { first, _ in first }
        all = reading.apps.map { item in
            var item = item
            item.icon = icons[item.id] ?? running[item.id]?.icon
            item.identity = running[item.id].flatMap { GrowthIdentity.current($0.processIdentifier) }
            return item
        }
        rated = reading.rated
        if let now = reading.live {
            loads = loads.suffix(3) + [now.cpu]
            let average = Live(cpu: loads.reduce(0, +) / Double(loads.count), pressure: now.pressure, memory: now.memory)
            live = now
            readings += 1
            // The first two readings decide at once, because opening the panel is a short burst of work itself.
            // After that, a new verdict needs about 15 steady seconds. macOS already smooths memory pressure.
            changes = steady.map { Condition.band($0.cpu) == Condition.band(average.cpu) } == true ? 0 : changes + 1
            if readings <= 2 || changes == 0 || changes >= 5 { steady = average; changes = 0 }
            else { steady = Live(cpu: steady!.cpu, pressure: now.pressure, memory: now.memory) }
        }
        if let id = pending, !all.contains(where: { $0.id == id && $0.identity != nil }) { pending = nil }
        // The list has been on screen for two seconds when the second rates arrive. Do not move it that soon.
        rates = rated ? rates + 1 : 0
        arrange(hold: hovering || pending != nil || rates == 2)
    }

    private func arrange(hold: Bool) {
        // Without rates there is no order by CPU, energy or disk, only a list that would jump a second later.
        apps = rated || sort == .memory ? pick(sort, 15, hold ? apps : []) : []
        leaders = rated || focus == .memory ? pick(focus, 3, hold ? leaders : []) : []
    }

    // Keep rows still while the pointer is over them, so a click cannot land on another app.
    private func pick(_ sort: Sort, _ limit: Int, _ shown: [AppUsage]) -> [AppUsage] {
        let order = Dictionary(uniqueKeysWithValues: shown.enumerated().map { ($0.element.id, $0.offset) })
        return Array(all.sorted {
            let a = order[$0.id] ?? .max, b = order[$1.id] ?? .max
            if a != b { return a < b }
            let left = sort.value($0), right = sort.value($1)
            return left == right ? $0.id < $1.id : left > right
        }.prefix(limit))
    }

    // Say only what was measured: whether the app closed, and how the load changed.
    static func outcome(_ name: String, copies: Int, before: Double?, after: Double?) -> Phrase {
        let name = Phrase.Value.text(name)
        if copies > 0 { return Phrase("quit.copy", ["name": name]) }
        guard let before, let after, before - after >= 5 else { return Phrase("quit.done", ["name": name]) }
        return Phrase("quit.helped", ["name": name, "before": .text(before.percent()), "after": .text(after.percent())])
    }

    func ask(_ item: AppUsage, urgent: Bool) { (self.urgent, pending) = (urgent, item.id) }

    func quit(_ item: AppUsage) {
        pending = nil
        guard closing == nil else { return }
        do {
            guard let identity = item.identity, GrowthIdentity.current(identity.pid) == identity,
                  let app = NSRunningApplication(processIdentifier: identity.pid), ordinary(app), app.bundleURL?.path == item.id
            else { throw WorkloadError.changed }
            for name in Set([item.name, app.executableURL?.lastPathComponent ?? item.name]) {
                try checkProtection(process: name, rows: [], target: nil)
            }
            let before = average
            guard app.terminate() else { throw WorkloadError.failed }
            closing = item.id
            message = nil
            Task { @MainActor in
                for _ in 0..<60 where !app.isTerminated { try? await Task.sleep(nanoseconds: 250_000_000) }
                closing = nil
                guard app.isTerminated else { say(Phrase("quit.open", ["name": .text(item.name)])); return }
                let copies = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == item.id && !$0.isTerminated }.count
                if copies == 0 { withAnimation(.snappy(duration: 0.3)) { all.removeAll { $0.id == item.id }; arrange(hold: true) } }
                say(Self.outcome(item.name, copies: copies, before: nil, after: nil))
                guard copies == 0, before != nil else { return }
                // Two more readings show whether it helped.
                loads = []
                try? await Task.sleep(nanoseconds: 7_000_000_000)
                if timer != nil { say(Self.outcome(item.name, copies: 0, before: before, after: average)) }
            }
        } catch { say(error.phrase) }
    }

    private func say(_ phrase: Phrase) {
        guard phrase != message else { return }
        message = phrase
        AccessibilityNotification.Announcement(phrase.text).post()
    }
}

// One app with its value and, for ordinary apps, a way to quit it. Shared by Overview and Apps.
struct AppLine: View {
    let app: AppUsage
    let share: Double
    let columns: [AppFeed.Sort]
    var urgent = false  // spell out the action while there is a problem
    @ObservedObject var feed: AppFeed
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.hair) {
            AppRow(icon: app.icon, name: friendly(app.name), count: app.processes, note: explanation(app.name), share: share, color: columns.first?.color ?? Ink.calm) {
                ForEach(columns, id: \.self) { column in
                    Text(feed.rated || column == .memory ? column.text(app) : "…").fontWeight(column == columns.first ? .semibold : .regular)
                        .lineLimit(1).minimumScaleFactor(0.8).frame(width: 74, alignment: .trailing)
                        .accessibilityLabel(L("sort.\(column)") + " " + column.text(app))
                }
                action
            }
            if feed.pending == app.id {
                VStack(alignment: .leading, spacing: Gap.small) {
                    Text(L("quit.ask", ["name": .text(app.name)])).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        CancelButton { feed.pending = nil }
                        Button(L("quit.confirm")) { feed.quit(app) }.buttonStyle(.bordered)
                    }
                }.padding(Gap.small).background(Ink.surface, in: RoundedRectangle(cornerRadius: Corner.row))
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }.animation(.easeOut(duration: 0.15), value: feed.pending)
            .onChange(of: feed.pending) { old, new in if old == app.id && new == nil { soon { focused = true } } }  // back to the button that asked
    }

    @ViewBuilder private var action: some View {
        Group {
        if feed.closing == app.id { ProgressView().controlSize(.small) }
        else if app.identity != nil && feed.pending != app.id {
            Button { feed.ask(app, urgent: urgent) } label: {
                if urgent { Text(L("quit.button")) } else { Image(systemName: "xmark.circle").frame(width: 24, height: 24).contentShape(Rectangle()) }
            }
            .modifier(QuietUnless(urgent: urgent)).focused($focused).disabled(feed.closing != nil)
            .help(L("quit.label", ["name": .text(app.name)])).accessibilityLabel(L("quit.label", ["name": .text(app.name)]))
        } else { Color.clear.frame(height: 1) }
        }.frame(width: urgent ? 104 : 24, alignment: .trailing)  // the same width in every row keeps the bars in line
    }

    private struct QuietUnless: ViewModifier {
        let urgent: Bool
        func body(content: Content) -> some View {
            if urgent { content.buttonStyle(.bordered) } else { content.buttonStyle(RowButtonStyle(outset: 0)).foregroundStyle(Ink.quiet) }
        }
    }
}

struct AppsView: View {
    @ObservedObject var feed: AppFeed
    let openMonitor: () -> Void

    // The value being sorted comes first. Memory is always worth seeing.
    private var columns: [AppFeed.Sort] { feed.sort == .memory ? [.memory, .cpu] : [feed.sort, .memory] }

    private func share(_ app: AppUsage) -> Double {
        switch feed.sort {
        case .cpu: return app.cpu / 100
        case .memory: return Double(app.memory) / Double(ProcessInfo.processInfo.physicalMemory)
        // Energy and disk have no natural whole, so compare with the busiest app.
        case .energy, .disk: return feed.sort.value(app) / max(feed.apps.map(feed.sort.value).max() ?? 0, .leastNonzeroMagnitude)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.medium) {
            Picker(L("sort.picker"), selection: $feed.sort) {
                ForEach(AppFeed.Sort.allCases, id: \.self) { Text(L("sort.\($0)")).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            if feed.apps.isEmpty { Text(L("apps.reading")).foregroundStyle(Ink.quiet) }
            else {
                HStack(spacing: Gap.small) {
                    Text(L("apps.column.app")).padding(.leading, 30).frame(maxWidth: .infinity, alignment: .leading)  // above the names
                    ForEach(columns, id: \.self) { Text(L("apps.column.\($0)")).frame(width: 74, alignment: .trailing) }
                    Color.clear.frame(width: 24, height: 1)
                }.font(.subheadline.weight(.semibold)).foregroundStyle(Ink.quiet).accessibilityHidden(true)
            }
            VStack(spacing: 2) {
                ForEach(feed.apps) { AppLine(app: $0, share: share($0), columns: columns, feed: feed) }
            }.onHover { feed.hovering = $0 }
            Text(L("apps.note")).font(.subheadline).foregroundStyle(Ink.quiet).fixedSize(horizontal: false, vertical: true)
            Button(L("action.activityMonitor"), action: openMonitor)
        }
    }
}
