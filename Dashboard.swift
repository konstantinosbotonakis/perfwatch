import SwiftUI

final class DashboardData: ObservableObject {
    @Published var monitoring = Set<GrowthIdentity>()
    @Published var copied: Int32?
    let network = NetworkFeed()
    let updates = UpdateSettings()
    let apps = AppFeed()
    let mac = MacFeed()
    let scrub = Scrub()
    var settling = true
    var closed = Date.distantPast
    var isOpen = false {
        didSet {
            // A quick second look returns to the same tab. Later, start with the answer.
            if isOpen && !oldValue && Date().timeIntervalSince(closed) > 120 {
                var change = Transaction()
                change.disablesAnimations = true  // the old tab must not fade through the answer
                withTransaction(change) { tab = .overview }
            }
            if !isOpen && oldValue { closed = Date() }
            watch()
        }
    }
    @Published var tab = Tab.overview { didSet { watch() } }
    private func watch() {
        network.watch(isOpen && tab == .network)
        apps.watch(isOpen)
        mac.watch(isOpen, measuring: isOpen && tab == .mac)
    }
    @Published var focusedEvent: Int?
    @Published var notice: Phrase?
    @Published var error: Phrase?
    @Published var hours = 6
    @Published var timeline = Timeline(log: "", now: Date())
    @Published var checks = [Check]()
    @Published var thermal = ProcessInfo.processInfo.thermalState
    @Published var refreshing = false
    @Published var now = Date()
    @Published var welcomed = UserDefaults.standard.bool(forKey: "welcomed") { didSet { UserDefaults.standard.set(welcomed, forKey: "welcomed") } }
    var refresh: () -> Void = {}
    var open: (String) -> Void = { _ in }

    var fresh: Sample? { timeline.latest.flatMap { freshness($0.date, now: now, limit: 720) ? $0 : nil } }
    var condition: Condition { Condition(timeline, now: now, thermal: thermal, checks: checks, live: apps.steady, shown: apps.live?.cpu, settling: settling) }
    var pressure: Int? { apps.live?.pressure ?? fresh?.pressure }

    // Safe to paste into a support request. Causes that could name an app are described in general words.
    var summary: String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(1, size))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        let machine = ProcessInfo.processInfo
        let condition = self.condition
        let reason = [.growth, .event].contains(condition.cause) ? L("summary.cause.\(condition.cause)") : condition.headline.text
        let sample = timeline.latest.map {
            L("summary.reading", ["cpu": .text($0.cpu.percent()), "memory": .text($0.memory.map { amount($0 * 1_073_741_824) } ?? "—"),
                                  "pressure": .count($0.pressure), "age": .text(elapsed($0.date, now: now))])
        }
        let free = mac.details.free.map(disk) ?? L("summary.unknown")
        return ([L("summary.title", ["version": .text(updates.version ?? L("summary.source"))]),
                 L("summary.system", ["version": .text(machine.operatingSystemVersionString), "model": .text(String(cString: model))]),
                 L("summary.hardware", ["count": .count(machine.processorCount), "memory": .text(Int64(clamping: machine.physicalMemory).size(.memory))]),
                 L("summary.status", ["level": .text(L("level.\(condition.level)")), "reason": .text(reason)]),
                 L("summary.sample", ["sample": .text(sample ?? L("summary.none"))]),
                 L("summary.thermal", ["thermal": .text(L("heat.\(heat(thermal))")), "disk": .text(free)]),
                 L("summary.today", ["stalls": .phrase(Phrase("summary.stalls", ["count": .count(timeline.stalls)])),
                                     "events": .phrase(Phrase("summary.events", ["count": .count(timeline.incidents.count)])),
                                     "growth": .phrase(Phrase("summary.growth", ["count": .count(timeline.growth.count)]))])]
                + checks.map(\.phrase.text)).joined(separator: "\n")
    }

    private var panels = [GrowthIdentity: GrowthPanel]()
    // Results of an action must survive a refresh and a change of tab.
    func panel(_ item: Growth) -> GrowthPanel {
        let key = item.identity ?? GrowthIdentity(pid: item.pid, start: 0)
        if let panel = panels[key] { return panel }
        let panel = GrowthPanel()
        panels[key] = panel
        return panel
    }
    func prunePanels() {
        let live = Set(timeline.growth.values.map { $0.identity ?? GrowthIdentity(pid: $0.pid, start: 0) })
        panels = panels.filter { live.contains($0.key) || $0.value.busy }
    }

    func show(_ sort: AppFeed.Sort) { apps.sort = sort; tab = .apps }
}

func heat(_ state: ProcessInfo.ThermalState) -> String {
    switch state {
    case .nominal: return "normal"
    case .fair: return "warm"
    case .serious: return "hot"
    case .critical: return "critical"
    @unknown default: return "normal"
    }
}

struct Dashboard: View {
    @ObservedObject var data: DashboardData
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            // The tabs stay at the top, so they never move under the pointer when the state changes.
            TabBar(tab: $data.tab, badge: data.timeline.attentionCount + data.checks.filter(\.failed).count)
                .padding(.horizontal, Gap.edge).padding(.vertical, Gap.small).background(shortcuts)
            Header(data: data, apps: data.apps)
            ZStack {
                ScrollView {
                    Group {
                        switch data.tab {
                        case .overview: Overview(data: data, apps: data.apps, mac: data.mac)
                        case .apps: AppsView(feed: data.apps) { data.open("activity") }
                        case .today: TodayView(data: data)
                        case .network: NetworkView(feed: data.network)
                        case .mac: MacView(feed: data.mac, now: data.now, pressure: data.pressure)
                        }
                    }.padding(.horizontal, Gap.edge).padding(.vertical, Gap.medium).frame(maxWidth: .infinity, alignment: .topLeading)
                }.id(data.tab).transition(.opacity)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .animation(.easeOut(duration: 0.15), value: data.tab)
            VStack(spacing: Gap.small) {
                UpdateNotice(settings: data.updates)
                AppMessage(feed: data.apps)
                if let notice = data.notice { message(notice.text) { data.notice = nil } }
                if let error = data.error { HStack { Notice(text: error.text); Spacer(); dismiss { data.error = nil } }.padding(.bottom, Gap.small) }
            }.padding(.horizontal, Gap.edge)
                .background(alignment: .top) { MessageLine(data: data, updates: data.updates, apps: data.apps) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea()).background(FocusFollower())
        .animation(.easeOut(duration: 0.2), value: data.notice)
        .transaction { if reduceMotion || !data.isOpen { $0.animation = nil; $0.disablesAnimations = true } }
    }

    private func dismiss(_ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "xmark").frame(width: 24, height: 24).contentShape(Rectangle()) }
            .buttonStyle(RowButtonStyle(outset: 0)).accessibilityLabel(L("action.dismiss"))
    }
    private func message(_ text: String, _ close: @escaping () -> Void) -> some View {
        HStack { Text(text).font(.callout); Spacer(); dismiss(close) }.padding(.bottom, Gap.small).transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private var shortcuts: some View {
        ForEach(Tab.allCases, id: \.self) { tab in
            Button("") { data.tab = tab }.keyboardShortcut(KeyEquivalent(Character(String(tab.rawValue + 1))))
        }.focusable(false).opacity(0).accessibilityHidden(true)
    }
}

// Observes the live reading, so the verdict stays current without redrawing the rest of the panel.
private struct Header: View {
    @ObservedObject var data: DashboardData
    @ObservedObject var apps: AppFeed

    var body: some View {
        let condition = data.condition
        Group {
            if data.tab == .overview {
                VStack(spacing: Gap.hair) {
                    HStack(spacing: Gap.small) {
                        Text("Perfwatch").font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(age).font(.subheadline).monospacedDigit()
                        tools
                    }
                    Hero(level: condition.level, headline: condition.headline.text, evidence: condition.evidence.text, advice: condition.advice?.text)
                }
            } else {
                HStack(spacing: Gap.small) {
                    StatusStrip(level: condition.level, headline: condition.headline.text)
                    Spacer(minLength: 0)
                    tools
                }
            }
        }.padding(.horizontal, Gap.edge).padding(.top, Gap.small).padding(.bottom, data.tab == .overview ? Gap.medium : Gap.small).band(condition.level)
    }

    private var age: String {
        if apps.live != nil { return L("ago.live") }
        return data.timeline.latest.map { elapsed($0.date, now: data.now) } ?? ""
    }

    @ViewBuilder private var tools: some View {
        Button(action: data.refresh) { Image(systemName: "arrow.clockwise").frame(width: 24, height: 24).contentShape(Rectangle()) }
            .buttonStyle(RowButtonStyle(outset: 0)).disabled(data.refreshing).help(L("action.refresh.help")).accessibilityLabel(L("action.refresh")).keyboardShortcut("r")
        Menu {
            UpdateMenu(settings: data.updates)
            Divider()
            LanguageMenu { data.error = $0.phrase }
            Button(L("action.copySummary")) {
                NSPasteboard.general.clearContents()
                data.notice = Phrase(NSPasteboard.general.setString(data.summary, forType: .string) ? "summary.copied" : "summary.copyFailed")
            }
            Divider()
            Button(L("action.activityMonitor")) { data.open("activity") }
            Button(L("action.openDaily")) { data.open("daily.txt") }
            Button(L("action.openHistory")) { data.open("history") }
            Button(L("action.openLog")) { data.open("log") }
            Button(L("action.openHealth")) { data.open("health.txt") }
            Button(L("action.openSettings")) { data.open("config.plist") }
        } label: { Image(systemName: "ellipsis.circle").frame(width: 24, height: 24).contentShape(Rectangle()).accessibilityLabel(L("action.more")) }
            .menuStyle(.button).buttonStyle(RowButtonStyle(outset: 0)).menuIndicator(.hidden).fixedSize().help(L("action.more"))
    }
}

private struct Overview: View {
    @ObservedObject var data: DashboardData
    @ObservedObject var apps: AppFeed
    @ObservedObject var mac: MacFeed

    private var start: Date {
        data.hours == 0 ? Calendar.current.startOfDay(for: data.now) : data.now.addingTimeInterval(-Double(data.hours * 3600))
    }

    var body: some View {
        let condition = data.condition
        VStack(alignment: .leading, spacing: Gap.medium) {
            if !data.welcomed { welcome }
            // A question or a running request keeps the list in place, even if the Mac recovers meanwhile.
            let sort = apps.holdsUrgent ? apps.focus : condition.sort
            if let sort { leaders(sort, urgent: true) }
            switch condition.cause {
            case .growth:
                if let item = data.timeline.recentGrowth.first { GrowthCard(item: item, data: data, panel: data.panel(item)) }
                Button(L(data.refreshing ? "growth.checking" : "growth.check"), action: data.refresh).disabled(data.refreshing)
            case .event:
                LinkButton(text: L("overview.seeEvent")) { data.focusedEvent = data.timeline.incidents.first { $0.kind != .fixed }?.id; data.tab = .today }
            case .stale, .missing, .helper:
                Button(L(data.refreshing ? "issues.checking" : "issues.check"), action: data.refresh).disabled(data.refreshing)
            default: EmptyView()
            }
            tiles
            history
            if sort == nil { leaders(.cpu, urgent: false) }
            if let words = today { LinkButton(text: words) { data.tab = .today } }
        }
        .onAppear { apps.focus = condition.sort ?? .cpu }
        // While a question is open, the list keeps its order even if the Mac recovers or has other trouble.
        .onChange(of: apps.holdsUrgent ? apps.focus : condition.sort ?? .cpu) { _, sort in apps.focus = sort }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("intro.title")).font(.headline).accessibilityAddTraits(.isHeader)
            Text(L("intro.text")).font(.callout).fixedSize(horizontal: false, vertical: true)
            Button(L("intro.done")) { data.welcomed = true }
        }.padding(Gap.medium).frame(maxWidth: .infinity, alignment: .leading).background(Ink.surface, in: RoundedRectangle(cornerRadius: Corner.card))
    }

    // The apps behind the current state. With trouble they come first, with the action spelled out.
    private func leaders(_ sort: AppFeed.Sort, urgent: Bool) -> some View {
        let whole = sort == .cpu ? 100 : sort == .memory ? Double(ProcessInfo.processInfo.physicalMemory) : max(apps.leaders.map(sort.value).max() ?? 0, .leastNonzeroMagnitude)
        let quiet = urgent && sort == .cpu && apps.rated && (apps.leaders.first?.cpu ?? 0) < 10
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L(urgent ? "overview.cause.\(sort)" : "overview.busiest")).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                LinkButton(text: L("overview.allApps")) { data.show(sort) }
            }
            if quiet, let sample = data.timeline.latest, let name = processReadings(sample.top).first?.name {
                Text(L("overview.nothingStandsOut", ["time": .text(clock(sample.date)), "name": .text(friendly(name))])).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if apps.leaders.isEmpty { Text(L("apps.reading")).foregroundStyle(Ink.quiet).frame(height: 100, alignment: .top) }  // the height of three rows
            VStack(spacing: 2) {
                // With trouble, leave out apps that hardly contribute. Quitting them would not help.
                let least = urgent ? (apps.leaders.map(sort.value).max() ?? 0) / 10 : 0
                ForEach(quiet ? [] : apps.leaders.filter { sort.value($0) >= least }) { app in
                    AppLine(app: app, share: sort.value(app) / whole, columns: [sort], urgent: urgent, feed: apps)
                }
            }.onHover { apps.hovering = $0 }
        }
    }

    private var tiles: some View {
        let cpu = apps.live?.cpu ?? data.fresh?.cpu
        let memory = apps.live?.memory ?? data.fresh?.memory, pressure = data.pressure
        let details = mac.details
        let used = details.free.flatMap { free in details.total.map { 1 - Double(free) / Double(max(1, $0)) } }
        let total = amount(Double(ProcessInfo.processInfo.physicalMemory))
        return Grid(horizontalSpacing: Gap.small, verticalSpacing: Gap.small) {
            GridRow {
                tile({ data.show(.cpu) }, symbol: "cpu", key: "cpu", value: cpu.map { $0.percent() } ?? "—",
                     meaning: cpu == nil ? "" : L("tile.cpu.meaning"), level: (apps.steady?.cpu ?? cpu).map { [.good, .caution, .high][Condition.band($0)] } ?? .waiting, scale: .share(cpu.map { $0 / 100 }))
                tile({ data.show(.memory) }, symbol: "memorychip", key: "memory",
                     value: pressure.map { L($0 >= 4 ? "tile.memory.critical" : $0 >= 2 ? "tile.memory.low" : "tile.memory.enough") } ?? "—",
                     meaning: memory.map { L("tile.memory.meaning", ["used": .text(amount($0 * 1_073_741_824)), "total": .text(total)]) } ?? total,
                     level: pressure.map { $0 >= 4 ? .critical : $0 >= 2 ? .caution : .good } ?? .waiting, scale: .share(memory.map { $0 * 1_073_741_824 / Double(ProcessInfo.processInfo.physicalMemory) }))
                tile({ data.show(.energy) }, symbol: "thermometer.medium", key: "heat", value: L("heat.\(heat(data.thermal))"),
                     meaning: L("heat.\(heat(data.thermal)).meaning"), level: data.thermal == .critical ? .critical : data.thermal == .serious ? .caution : .good, scale: .steps(data.thermal.rawValue + 1, of: 4))
                tile({ data.tab = .mac }, symbol: "internaldrive", key: "storage", value: details.free.map(disk) ?? "—",
                     meaning: details.total.map { L((used ?? 0) > 0.9 ? "tile.storage.full" : "tile.storage.meaning", ["total": .text(disk($0))]) } ?? "",
                     level: (used ?? 0) > 0.9 ? .caution : .good, scale: .share(used))
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func tile(_ action: @escaping () -> Void, symbol: String, key: String, value: String, meaning: String, level: Level, scale: Meter.Scale) -> some View {
        Button(action: action) { Tile(symbol: symbol, label: L("tile.\(key)"), value: value, meaning: meaning, level: level, scale: scale) }
            .buttonStyle(RowButtonStyle(corner: Corner.card, outset: 0)).help(L("tile.\(key).help"))
    }

    private var history: some View {
        let samples = (data.timeline.evening + data.timeline.samples).filter { $0.date >= start }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("overview.history")).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Picker(L("overview.range"), selection: $data.hours) {
                    Text(L("overview.range.1")).tag(1); Text(L("overview.range.6")).tag(6); Text(L("overview.range.today")).tag(0)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if samples.isEmpty { Text(L("chart.emptyPeriod")).foregroundStyle(Ink.quiet) }
            else {
                StoryChart(samples: samples, moments: data.timeline.moments, start: start, end: data.now, scrub: data.scrub) { data.focusedEvent = $0; data.tab = .today }
            }
        }
    }

    private var today: String? {
        let freezes = data.timeline.stalls, busy = data.timeline.incidents.filter { $0.kind == .cpu }.count
        let parts = [freezes > 0 ? L("overview.freezes", ["count": .count(freezes)]) : nil, busy > 0 ? L("overview.busySpells", ["count": .count(busy)]) : nil].compactMap { $0 }
        return parts.isEmpty ? nil : L("overview.todayLine", ["events": .text(parts.joined(separator: ", "))])
    }
}

// Separates the messages at the bottom from rows that scroll beneath them.
private struct MessageLine: View {
    @ObservedObject var data: DashboardData
    @ObservedObject var updates: UpdateSettings
    @ObservedObject var apps: AppFeed
    var body: some View { if data.notice != nil || data.error != nil || updates.message != nil || apps.message != nil { Divider() } }
}

// The result of a request to quit. It stays at the bottom of the panel on every tab, whatever happens to the lists.
private struct AppMessage: View {
    @ObservedObject var feed: AppFeed
    var body: some View {
        if let message = feed.message {
            HStack {
                Text(message.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button { feed.message = nil } label: { Image(systemName: "xmark").frame(width: 24, height: 24).contentShape(Rectangle()) }
                    .buttonStyle(RowButtonStyle(outset: 0)).accessibilityLabel(L("action.dismiss"))
            }.padding(.bottom, Gap.small)
        }
    }
}

// Names the reading under the pointer, for the day strip. One fixed line, so nothing below it moves.
struct ScrubLine: View {
    let samples: [Sample]
    @ObservedObject var scrub: Scrub
    var body: some View {
        let sample = scrub.date.flatMap { date in samples.first { $0.date == date } }
        let top = sample.map { processReadings($0.top).prefix(3).map { friendly($0.name) + " " + share($0.cpu).percent() }.joined(separator: ", ") }
        Text(sample.map { L("chart.reading", ["time": .text(clock($0.date)), "cpu": .text($0.cpu.percent()), "top": .text(top ?? "")]) } ?? L("chart.hint"))
            .font(.subheadline).foregroundStyle(sample == nil ? Ink.quiet : .primary).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct UpdateMenu: View {
    @ObservedObject var settings: UpdateSettings

    var body: some View {
        if let version = settings.version {
            Text(L("update.version", ["version": .text(version)]))
            Toggle(L("update.automatic"), isOn: $settings.automatic).disabled(settings.busy)
            Button(L("update.check")) { settings.check(install: false) }.disabled(settings.busy)
            if let release = settings.available {
                Button(L("update.installVersion", ["version": .text(release.version)])) { settings.check(install: true) }.disabled(settings.busy)
            }
            if let message = settings.message { Text(message.text) }
        } else {
            Text(L("update.source"))
        }
    }
}

private struct UpdateNotice: View {
    @ObservedObject var settings: UpdateSettings
    var body: some View {
        if let message = settings.message {
            HStack {
                Text(message.text).font(.callout).lineLimit(2)
                Spacer()
                if !settings.busy {
                    if settings.available != nil { Button(L("update.install")) { settings.check(install: true) } }
                    Button { settings.message = nil } label: { Image(systemName: "xmark").frame(width: 24, height: 24).contentShape(Rectangle()) }
                        .buttonStyle(RowButtonStyle(outset: 0)).accessibilityLabel(L("update.dismiss"))
                }
            }.padding(.bottom, Gap.small)
        }
    }
}
