import SwiftUI

struct Traffic: Codable {
    var received: UInt64 = 0
    var sent: UInt64 = 0

    func rate(since old: Traffic?, seconds: Double) -> Traffic {
        guard let old, seconds > 0, received >= old.received, sent >= old.sent else { return Traffic() }
        return Traffic(received: UInt64(Double(received - old.received) / seconds),
                       sent: UInt64(Double(sent - old.sent) / seconds))
    }

    mutating func add(_ other: Traffic) {
        received += other.received
        sent += other.sent
    }

    static func format(_ bytes: UInt64) -> String {
        let unit = bytes < 1000 ? 0 : bytes < 1_000_000 ? 1 : bytes < 1_000_000_000 ? 2 : 3
        let size = (Double(bytes) / pow(1000, Double(unit))).decimal(unit == 0 ? 0 : 1) + " " + ["B", "kB", "MB", "GB"][unit]
        return L("rate.perSecond", ["size": .text(size)])
    }
}

struct Peer: Hashable {
    let address: String
    let port: UInt16
    let transport: String

    init?(_ line: String) {
        let parts = line.components(separatedBy: "<->")
        guard parts.count == 2, let kind = parts[0].split(separator: " ").first,
              ["tcp4","tcp6","udp4","udp6"].contains(kind) else { return nil }
        let ipv6 = kind.last == "6"
        let remote = parts[1]
        guard let split = remote.lastIndex(of: ipv6 ? "." : ":"),
              let port = UInt16(remote[remote.index(after: split)...]), port > 0 else { return nil }
        let host = String(remote[..<split])
        var bytes = in6_addr()
        let ip = String(host.prefix { $0 != "%" })
        guard inet_pton(ipv6 ? AF_INET6 : AF_INET, ip, &bytes) == 1,
              ip != "::1", ip != "::", ip != "0.0.0.0", !ip.hasPrefix("127.") else { return nil }
        self.address = host
        self.port = port
        transport = kind.prefix(3).uppercased()
    }

    static func hostname(_ address: String) -> String? {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(address, nil, &hints, &result) == 0, let info = result else { return nil }
        defer { freeaddrinfo(info) }
        var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(info.pointee.ai_addr, info.pointee.ai_addrlen, &name, socklen_t(name.count),
                          nil, 0, NI_NAMEREQD) == 0 else { return nil }
        return String(cString: name)
    }
}

struct NetworkApp: Identifiable {
    let id: String
    let name: String
    var executable: String?
    var filename: String { executable ?? name }
    var title: String?  // a readable name for tools whose file name is only a version
    var flows = [String: (ip: String, bytes: Traffic)]()
    var peers = Set<Peer>()
    var total = Traffic()
    var speed = Traffic()

    static func parse(_ csv: String) -> [String: NetworkApp] {
        var apps = [String: NetworkApp]()
        var key = ""
        for line in csv.split(separator: "\n") {
            var fields = line.components(separatedBy: ",")
            if fields.last == "" { fields.removeLast() }
            guard fields.count >= 5 else { key = ""; continue }
            let title = fields.dropLast(4).joined(separator: ",")
            if !title.contains("<->") {
                key = ""
                guard let dot = title.lastIndex(of: "."), Int(title[title.index(after: dot)...]) != nil else { continue }
                key = title
                guard let down = UInt64(fields[fields.count-2]), let up = UInt64(fields[fields.count-1]) else { key = ""; continue }
                // nettop cuts names at 15 bytes, which can split a letter. Drop the broken half.
                let name = String(title[..<dot]).replacingOccurrences(of: "\u{FFFD}", with: "")
                apps[key] = NetworkApp(id: key, name: name, total: Traffic(received: down, sent: up))
                if let pid = Int32(title[title.index(after: dot)...]), pid > 0 {
                    var path = [CChar](repeating: 0, count: 4096)
                    if proc_pidpath(pid, &path, UInt32(path.count)) > 0 {
                        let file = URL(fileURLWithPath: String(cString: path)).lastPathComponent
                        if file.hasPrefix(name) {
                            apps[key]?.executable = file
                            if !file.contains(where: \.isLetter) { apps[key]?.title = AppUsage.owner(String(cString: path)).name }
                        }
                    }
                }
                continue
            }
            guard !key.isEmpty, fields[fields.count-4] != "lo0", let peer = Peer(title) else { continue }
            apps[key]?.peers.insert(peer)
            if let down = UInt64(fields[fields.count-2]), let up = UInt64(fields[fields.count-1]) {
                let ip = String(peer.address.prefix { $0 != "%" })
                apps[key]?.flows[title] = (ip, Traffic(received: down, sent: up))
            }
        }
        return apps
    }
}

// Background readings are 10 seconds apart. Allow one late reading before starting a new baseline.
let networkGap = 25.0

struct Bandwidth {
    let time: Date
    let speed: Traffic
}

final class NetworkFeed: ObservableObject {
    var usage: UsageStore?
    @Published var blocked = AddressRule.paused()
    @Published var changing: String?
    @Published var accessMessage: Phrase?
    struct Question: Equatable { let rule: AddressRule, place: String }
    @Published var question: Question?

    func ask(_ rule: AddressRule, at place: String) {
        guard changing == nil else { return }
        question = question?.place == place ? nil : Question(rule: rule, place: place)
    }

    func change(_ rule: AddressRule, block: Bool) {
        question = nil
        guard changing == nil else { return }
        changing = rule.ip
        accessMessage = nil
        let prompt = L(block ? "address.block.prompt" : "address.unblock.prompt", ["ip": .text(rule.ip)])
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = rule.apply(pause: block, prompt: prompt)
            let blocked = AddressRule.paused()
            DispatchQueue.main.async {
                self.changing = nil
                self.blocked = blocked
                if !ok || blocked.contains(rule.ip) != block {
                    self.accessMessage = Phrase("address.unconfirmed", ["ip": .text(rule.ip)])
                }
            }
        }
    }

    @Published var selectedUsage: String? { didSet { question = nil } }
    @Published var copied: String?

    func copy(_ value: String) {
        let board = NSPasteboard.general
        board.clearContents()
        if board.setString(value, forType: .string) {
            copied = value
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                if self?.copied == value { self?.copied = nil }
            }
        }
    }

    // These change in the background too. Only announce them while someone is looking,
    // or the closed panel would be laid out again after every reading.
    var usageTime = Date()
    var history = [Bandwidth]()
    var failure: Phrase?
    private(set) var detailsTime: Date?
    @Published var section = 0 {
        didSet { query = ""; paused = false; selectedUsage = nil; showAll = false; question = nil }
    }
    @Published var period = UsagePeriod.today { didSet { showAll = false; question = nil } }
    @Published var query = ""
    @Published var showAll = false
    var hovering = false
    @Published var sort = TrafficColumn.total
    @Published var apps = [NetworkApp]()
    @Published var expanded = Set<String>()
    let directory = AddressDirectory()
    @Published var range = 60
    @Published var paused = false {
        didSet {
            if oldValue && !paused {
                previous.removeAll()
                last = nil
                detailsTime = nil
            }
        }
    }
    @Published var appTime: Date?
    private var previous = [String: Traffic]()
    private var last: Date?
    private var busy = false
    private var visible = false
    private var generation = 0
    private var timer: Timer?
    deinit { timer?.invalidate() }

    func watch(_ show: Bool) {
        guard show != visible || timer == nil else { return }
        objectWillChange.send()
        visible = show
        directory.active = show
        generation += 1
        if !show {
            paused = false
            hovering = false
            showAll = false
            query = ""
            selectedUsage = nil  // also drops an open question
            usage?.release()
            expanded.removeAll()
            directory.clear()
            apps.removeAll()
            detailsTime = nil
            appTime = nil
        }
        timer?.invalidate()
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: show ? 1 : 10, repeats: true) { [weak self] _ in self?.tick() }
        timer?.tolerance = show ? 0.1 : 1
    }

    func tick() {
        guard !busy else { return }
        let token = generation
        let details = Date().timeIntervalSince(usageTime) >= 4 || !visible || detailsTime == nil
        guard details || (!paused && section == 0) else { return }
        busy = true
        DispatchQueue.global(qos: .utility).async {
            let args = ["-n","-x","-t","external","-L","1","-J","interface,state,bytes_in,bytes_out"]
            let (code, csv) = command("/usr/bin/nettop", details ? args : args + ["-P"])
            let snapshot = NetworkApp.parse(csv)
            DispatchQueue.main.async {
                self.busy = false
                // Rows must not move under an open question. Recording goes on without a redraw.
                if self.visible && self.question == nil { self.objectWillChange.send() }
                guard code == 0, csv.contains("bytes_in") else {
                    self.failure = Phrase("network.failed")
                    return
                }
                self.failure = nil
                let now = Date()
                if details {
                    self.usage?.record(snapshot, now: now)
                    self.usageTime = now
                    self.detailsTime = now
                }
                guard self.generation == token, !self.paused, self.question == nil else { return }
                self.accept(snapshot, details: details, now: now)
            }
        }
    }

    func accept(_ snapshot: [String: NetworkApp], details: Bool, now: Date) {
        let elapsed = now.timeIntervalSince(last ?? now)
        if last != nil && elapsed >= 0 && elapsed < 0.4 { return }
        let continuous = elapsed > 0 && elapsed < networkGap
        var total = Traffic()
        var rows = [NetworkApp]()
        let existing = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        for (id, var app) in snapshot {
            if continuous {
                app.speed = app.total.rate(since: previous[id], seconds: elapsed)
                total.add(app.speed)
            }
            if visible {
                if !details { app.peers = existing[id]?.peers ?? [] }
                rows.append(app)
            }
        }
        previous = snapshot.mapValues(\.total)
        last = now
        if continuous { history.append(Bandwidth(time: now, speed: total)) }
        history.removeAll { now.timeIntervalSince($0.time) > 3600 }
        guard visible else { return }
        if details { detailsTime = now }
        appTime = now
        expanded.formIntersection(snapshot.keys)
        let order = Dictionary(uniqueKeysWithValues: apps.enumerated().map { ($0.element.id, $0.offset) })
        // Reorder every few seconds, and never under the pointer, so clicks land on the intended app.
        let hold = !details || hovering || !expanded.isEmpty
        apps = rows.sorted {
            if hold {
                let a = order[$0.id] ?? Int.max
                let b = order[$1.id] ?? Int.max
                if a != b { return a < b }
            }
            let a = $0.speed.received + $0.speed.sent
            let b = $1.speed.received + $1.speed.sent
            return a == b ? $0.id < $1.id : a > b
        }
    }
}

struct NetworkView: View {
    @ObservedObject var feed: NetworkFeed
    private static let firstRows = 5

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.medium) {
            HStack(spacing: 0) {
                if let back = feed.selectedUsage == nil ? nil : feed.section == 2 ? "usage.allIPs" : "usage.allApps" {
                    Button { feed.selectedUsage = nil } label: { Label(L(back), systemImage: "chevron.left") }.buttonStyle(.bordered)
                } else { Picker(L("network.picker"), selection: $feed.section) {
                    Text(L("network.live")).tag(0)
                    Text(L("network.byApp")).tag(1)
                    Text(L("network.byIP")).tag(2)
                }.labelsHidden().pickerStyle(.segmented) }
                Spacer(minLength: Gap.small)
                if feed.section != 0 {
                    Picker(L("usage.period"), selection: $feed.period) {
                        ForEach(UsagePeriod.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden().fixedSize()
                }
            }
            if let message = feed.accessMessage { Notice(text: message.text) }
            if let ip = feed.changing { Text(L("address.approval", ["ip": .text(ip)])).font(.callout) }
            if feed.section == 0 { live } else { UsageView(feed: feed) }
            Divider()
            DNSControl(directory: feed.directory)
        }
    }

    private var live: some View {
        VStack(alignment: .leading, spacing: Gap.medium) {
            if let failure = feed.failure {
                Notice(text: [failure.text, feed.appTime.map { L("network.old", ["time": .text(clock($0))]) }].compactMap { $0 }.joined(separator: " "))
            }
            Group {
                HStack {
                    metric(L("network.incoming"), symbol: "arrow.down.circle.fill", color: TrafficColumn.received.color, rate: feed.history.last?.speed.received)
                    metric(L("network.outgoing"), symbol: "arrow.up.circle.fill", color: TrafficColumn.sent.color, rate: feed.history.last?.speed.sent)
                }
                BlockedList(feed: feed)
                apps
                graph
            }
        }
    }

    private func metric(_ name: String, symbol: String, color: Color, rate: UInt64?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label { Text(name) } icon: { Image(systemName: symbol).foregroundStyle(color) }.font(.callout)
            Text(rate.map(Traffic.format) ?? "—").font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    @ViewBuilder private var apps: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L("network.apps")).font(.headline).accessibilityAddTraits(.isHeader)
            Text(L("network.note")).font(.subheadline).foregroundStyle(Ink.quiet)
        }
        if feed.apps.isEmpty {
            Text(L(feed.appTime == nil ? "network.reading" : "network.none")).foregroundStyle(Ink.quiet)
        } else {
            LazyVStack(spacing: 0) {
                ForEach(feed.apps.prefix(feed.showAll ? feed.apps.count : Self.firstRows)) { app in
                    appRow(app)
                    Divider()
                }
            }.onHover { feed.hovering = $0 }
            if feed.apps.count > Self.firstRows && !feed.showAll {
                Button(L("network.showAll", ["count": .count(feed.apps.count)])) { feed.showAll = true }.buttonStyle(.bordered)
            }
        }
    }

    // A round scale changes less often and is easier to read.
    static func scale(_ peak: UInt64) -> Double {
        let unit = pow(10, floor(log10(Double(max(1000, peak)))))
        return [1, 2, 5, 10].map { $0 * unit }.first { $0 >= Double(peak) } ?? Double(peak)
    }

    private var graph: some View {
        let end = feed.history.last?.time ?? Date()
        let span = Double(feed.range)
        let points = feed.history.filter { end.timeIntervalSince($0.time) <= span }
        let peak = Self.scale(points.map { max($0.speed.received, $0.speed.sent) }.max() ?? 0)
        func runs(_ key: KeyPath<Traffic, UInt64>) -> [[CGPoint]] {
            Plot.split(points.map { CGPoint(x: 1 - end.timeIntervalSince($0.time) / span, y: Double($0.speed[keyPath: key]) / peak) }, gap: networkGap / span)
        }
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(L("network.graph")).font(.headline).accessibilityAddTraits(.isHeader)
                if feed.paused { Text(L("network.paused")).font(.subheadline).foregroundStyle(Ink.quiet) }
                Spacer()
                Picker(L("network.graph"), selection: $feed.range) {
                    ForEach([60, 300, 3600], id: \.self) { Text(L("network.range.\($0)")).tag($0) }
                }.labelsHidden().fixedSize()
                Button { feed.paused.toggle() } label: { Image(systemName: feed.paused ? "play.fill" : "pause.fill").frame(height: 16) }
                    .buttonStyle(.bordered).help(L(feed.paused ? "network.resumeGraph" : "network.pauseGraph"))
                    .accessibilityLabel(L(feed.paused ? "network.resumeGraph" : "network.pauseGraph"))
            }
            Text(points.count < 2 ? L("network.collecting") : Traffic.format(UInt64(peak))).font(.subheadline).foregroundStyle(Ink.quiet)
                .accessibilityHidden(points.count >= 2)
            ZStack {
                GridLines()
                Series(runs: runs(\.received), color: TrafficColumn.received.color)
                Series(runs: runs(\.sent), color: TrafficColumn.sent.color, dash: [5, 4])
            }.opacity(feed.failure == nil ? 1 : 0.4).frame(height: 102)
                .accessibilityElement(children: .ignore).accessibilityLabel(L("network.chart")).accessibilityAddTraits(.isImage)
                .accessibilityValue(feed.history.last.map { L("network.chart.value", ["received": .text(Traffic.format($0.speed.received)), "sent": .text(Traffic.format($0.speed.sent))]) } ?? L("chart.empty"))
            HStack {
                Text(end.addingTimeInterval(-span), format: .dateTime.hour().minute().second())
                Spacer()
                Text(end, format: .dateTime.hour().minute().second())
            }.font(.subheadline).foregroundStyle(Ink.quiet).accessibilityHidden(true)
            HStack(spacing: Gap.medium) {
                ForEach([TrafficColumn.received, .sent], id: \.self) { column in
                    HStack(spacing: 5) {
                        Plot(runs: [[CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5)]], kind: .line)
                            .stroke(column.color, style: StrokeStyle(lineWidth: 2, dash: column == .sent ? [5, 4] : [])).frame(width: 18, height: 8)
                        Text(L(column == .sent ? "network.outgoing" : "network.incoming"))
                    }
                }
                Spacer(minLength: 0)
                if let top = points.max(by: { max($0.speed.received, $0.speed.sent) < max($1.speed.received, $1.speed.sent) }), points.count > 1 {
                    Text(L("network.peak", ["rate": .text(Traffic.format(max(top.speed.received, top.speed.sent))), "time": .text(top.time.formatted(Date.FormatStyle().hour().minute().second(), in: .current))]))
                }
            }.font(.subheadline).foregroundStyle(Ink.quiet)
        }
    }

    private func appRow(_ app: NetworkApp) -> some View {
        let open = feed.expanded.contains(app.id), name = app.title ?? app.name
        let received = Traffic.format(app.speed.received), sent = Traffic.format(app.speed.sent)
        return VStack(alignment: .leading, spacing: Gap.hair) {
            Button {
                if open { feed.expanded.remove(app.id) } else { feed.expanded.insert(app.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption).foregroundStyle(Ink.quiet).frame(width: 12)
                    Text(name).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                    Spacer(minLength: 2)
                    Text("\(Text("↓").foregroundStyle(TrafficColumn.received.color)) \(received)").frame(width: 96, alignment: .trailing)
                    Text("\(Text("↑").foregroundStyle(TrafficColumn.sent.color)) \(sent)").frame(width: 96, alignment: .trailing)
                }.font(.callout).monospacedDigit().lineLimit(1).frame(minHeight: 28).contentShape(Rectangle())
            }.buttonStyle(RowButtonStyle())
                .accessibilityLabel(L("network.row", ["name": .text(name), "peers": .phrase(Phrase("network.peers", ["count": .count(app.peers.count)])),
                                                      "received": .text(received), "sent": .text(sent)]))
                .accessibilityValue(L(open ? "network.expanded" : "network.collapsed"))
            if open { connections(app) }
        }
    }

    private func connections(_ app: NetworkApp) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(app.filename).lineLimit(1).truncationMode(.middle)
                Text(L("growth.pid", ["pid": .text(app.id.split(separator: ".").last.map(String.init) ?? "—")])).foregroundStyle(Ink.quiet).fixedSize()
                CopyControl(feed: feed, value: app.filename, label: L("address.copyFilename"))
                Spacer()
                Button(L("network.history")) {
                    feed.section = 1
                    feed.selectedUsage = app.filename
                }.buttonStyle(.bordered)
            }.font(.callout)
            if app.peers.isEmpty { Text(L("network.noPeers")).font(.subheadline).foregroundStyle(Ink.quiet) }
            LazyVStack(spacing: 6) {
                ForEach(app.peers.sorted { ($0.address, $0.port, $0.transport) < ($1.address, $1.port, $1.transport) }, id: \.self) { peer in
                    let place = "\(app.id) \(peer.address) \(peer.transport) \(peer.port)"
                    VStack(spacing: 6) {
                        HStack(spacing: 6) {
                            Button {
                                feed.section = 2
                                feed.selectedUsage = String(peer.address.prefix { $0 != "%" })
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(peer.address).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(peer.address)
                                        Text(peer.transport + " " + String(peer.port)).foregroundStyle(Ink.quiet).fixedSize()
                                    }.font(.callout)
                                    AddressInfo(directory: feed.directory, address: peer.address)
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(RowButtonStyle()).help(L("usage.viewByApp"))
                                .accessibilityLabel(L("network.peer", ["ip": .text(peer.address), "place": .text(AddressInfo.summary(peer.address, feed.directory)),
                                                                       "transport": .text(peer.transport), "port": .text(String(peer.port))]))
                                .accessibilityHint(L("usage.viewByApp"))
                            CopyControl(feed: feed, value: peer.address, label: L("address.copy"))
                            AddressControl(feed: feed, ip: peer.address, place: place)
                        }
                        AddressQuestion(feed: feed, place: place)
                    }.padding(6).background(feed.blocked.contains(peer.address) ? Level.caution.ink.opacity(0.14) : Ink.surface, in: RoundedRectangle(cornerRadius: Corner.row))
                }
            }
        }.padding(.leading, 18).padding(.bottom, Gap.small)
    }
}

// Blocked addresses stay in view after their connection has gone. They come after the figures.
struct BlockedList: View {
    @ObservedObject var feed: NetworkFeed
    var body: some View {
        if !feed.blocked.isEmpty { VStack(spacing: Gap.hair) { ForEach(feed.blocked.sorted(), id: \.self) { BlockedLine(feed: feed, ip: $0) } } }
    }
}

private struct BlockedLine: View {
    @ObservedObject var feed: NetworkFeed
    let ip: String
    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "nosign").foregroundStyle(Level.caution.ink)
                Text(ip).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle).help(ip).layoutPriority(1)
                AddressInfo(directory: feed.directory, address: ip)
                Spacer(minLength: 0)
            }.accessibilityElement(children: .ignore)
                .accessibilityLabel([L("address.blocked"), ip, AddressInfo.summary(ip, feed.directory)].joined(separator: ", ")).accessibilityAddTraits(.isStaticText)
            AddressControl(feed: feed, ip: ip, place: "blocked " + ip)
        }.padding(.leading, Gap.small).padding(2).background(Level.caution.ink.opacity(0.14), in: RoundedRectangle(cornerRadius: Corner.row))
            .contextMenu { Button(L("address.copy")) { feed.copy(ip) } }
        AddressQuestion(feed: feed, place: "blocked " + ip)
    }
}
