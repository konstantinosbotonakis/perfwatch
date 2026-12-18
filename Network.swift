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
        if bytes < 1000 { return "\(bytes) B/s" }
        let unit = bytes < 1_000_000 ? 1 : bytes < 1_000_000_000 ? 2 : 3
        return String(format: "%.1f ", Double(bytes) / pow(1000, Double(unit))) + ["B","KB","MB","GB"][unit] + "/s"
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

    func hostname() -> String? {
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
                apps[key] = NetworkApp(id: key, name: String(title[..<dot]), total: Traffic(received: down, sent: up))
                if let pid = Int32(title[title.index(after: dot)...]), pid > 0 {
                    var path = [CChar](repeating: 0, count: 4096)
                    if proc_pidpath(pid, &path, UInt32(path.count)) > 0 {
                        let file = URL(fileURLWithPath: String(cString: path)).lastPathComponent
                        if file.hasPrefix(String(title[..<dot])) { apps[key]?.executable = file }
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

struct Bandwidth {
    let time: Date
    let speed: Traffic
}

final class NetworkFeed: ObservableObject {
    var usage: UsageStore?
    @Published var blocked = AddressRule.paused()
    @Published var changing: String?
    @Published var accessMessage: String?

    func change(_ rule: AddressRule, pause: Bool) {
        guard changing == nil else { return }
        let alert = NSAlert()
        alert.messageText = (pause ? "Pause access to " : "Resume access to ") + rule.ip + "?"
        alert.informativeText = pause
            ? "This blocks outbound traffic to this IP for all apps and users on this Mac until resumed or restarted. Existing connections may drop. Other IPs remain reachable."
            : "This removes only Perfwatch’s block for this address. Other firewall rules still apply."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: pause ? "Pause IP" : "Resume IP")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        changing = rule.ip
        accessMessage = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = rule.apply(pause: pause)
            let paused = AddressRule.paused()
            DispatchQueue.main.async {
                self.changing = nil
                self.blocked = paused
                if !ok || paused.contains(rule.ip) != pause {
                    self.accessMessage = "No confirmed change for " + rule.ip + ". Approval cancelled or packet filter unavailable."
                }
            }
        }
    }

    @Published var selectedUsage: String?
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

    @Published var usageTime = Date()
    @Published var section = 0 {
        didSet { query = ""; paused = false; selectedUsage = nil }
    }
    @Published var period = UsagePeriod.today
    @Published var query = ""
    @Published var sort = 0
    @Published var history = [Bandwidth]()
    @Published var apps = [NetworkApp]()
    @Published var expanded = Set<String>()
    @Published var names = [String: String]()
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
    @Published var failure: String?
    @Published var detailsTime: Date?
    @Published var appTime: Date?
    private var previous = [String: Traffic]()
    private var last: Date?
    private var busy = false
    private var visible = false
    private var generation = 0
    private var timer: Timer?
    deinit { timer?.invalidate() }

    func watch(_ show: Bool) {
        visible = show
        generation += 1
        if !show {
            paused = false
            query = ""
            selectedUsage = nil
            expanded.removeAll()
            names.removeAll()
            apps.removeAll()
            detailsTime = nil
            appTime = nil
        }
        timer?.invalidate()
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: show ? 1 : 5, repeats: true) { [weak self] _ in self?.tick() }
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

                guard code == 0, csv.contains("bytes_in") else {
                    self.failure = "Network counters unavailable. Retrying…"
                    return
                }
                self.failure = nil
                let now = Date()
                if details {
                    self.usage?.record(snapshot, now: now)
                    self.usageTime = now
                    self.detailsTime = now
                }
                guard self.generation == token, !self.paused else { return }
                self.accept(snapshot, details: details, now: now)
            }
        }
    }

    func accept(_ snapshot: [String: NetworkApp], details: Bool, now: Date) {
        let elapsed = now.timeIntervalSince(last ?? now)
        if last != nil && elapsed >= 0 && elapsed < 0.4 { return }
        let continuous = elapsed > 0 && elapsed < 12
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
        apps = rows.sorted {
            if !expanded.isEmpty {
                let a = order[$0.id] ?? Int.max
                let b = order[$1.id] ?? Int.max
                if a != b { return a < b }
            }
            let a = $0.speed.received + $0.speed.sent
            let b = $1.speed.received + $1.speed.sent
            return a == b ? $0.id < $1.id : a > b
        }
    }

    func resolve(_ peer: Peer) {
        guard names[peer.address] == nil else { return }
        names[peer.address] = "Looking up…"
        let token = generation
        DispatchQueue.global(qos: .utility).async {
            let host = peer.hostname() ?? "No reverse DNS name"
            DispatchQueue.main.async {
                if self.generation == token { self.names[peer.address] = host }
            }
        }
    }
}

struct NetworkView: View {
    @ObservedObject var feed: NetworkFeed
    private let inbound = Color.blue
    private let outbound = Color.purple

    var body: some View {
        VStack(spacing: 12) {
            Picker("Network view", selection: $feed.section) {
                Text("Live").tag(0)
                Text("By app").tag(1)
                Text("By IP").tag(2)
            }.labelsHidden().pickerStyle(.segmented)
            if let message = feed.accessMessage {
                Text(message).foregroundStyle(.orange).font(.callout)
            }
            if let ip = feed.changing { Text("Waiting for approval · " + ip) }
            if !feed.blocked.isEmpty {
                ForEach(feed.blocked.sorted(), id: \.self) { ip in
                    HStack {
                        Image(systemName: "pause.circle.fill").foregroundStyle(.orange)
                        Text(ip).font(.callout).textSelection(.enabled)
                        Spacer()
                        CopyControl(feed: feed, value: ip, label: "Copy IP")
                        AddressControl(feed: feed, ip: ip)
                    }.padding(8).background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            if feed.section == 0 { live } else { UsageView(feed: feed) }
        }
    }

    private var live: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Circle().fill(feed.paused ? Color.secondary : Color.green).frame(width: 7, height: 7)
                Text(feed.paused ? "Paused" : "Live").font(.headline)
                Button(feed.paused ? "Resume graph" : "Pause graph") { feed.paused.toggle() }.controlSize(.small)
                Spacer()
                Picker("Range", selection: $feed.range) {
                    Text("1 min").tag(60)
                    Text("5 min").tag(300)
                    Text("1 hr").tag(3600)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 170).controlSize(.small)
            }
            if feed.failure == nil {
                HStack {
                    metric("Incoming", symbol: "arrow.down.circle.fill", color: inbound, rate: feed.history.last?.speed.received)
                    metric("Outgoing", symbol: "arrow.up.circle.fill", color: outbound, rate: feed.history.last?.speed.sent)
                }
                graph
            }
            Divider()
            HStack {
                Text("Connected apps").font(.headline)
                Spacer()
                if let time = feed.appTime { Text(time, format: .dateTime.hour().minute().second()).monospacedDigit().foregroundStyle(.secondary) }
            }
            Text("Observed external traffic. Expand an app for remote IPs and ports, refreshed about every 5 seconds.").font(.caption).foregroundStyle(.secondary)
            if let failure = feed.failure { Text(failure).foregroundStyle(.orange) }
            else if feed.apps.isEmpty { Text(feed.appTime == nil ? "Reading connections…" : "No visible remote connections").foregroundStyle(.secondary) }
            else {
                LazyVStack(spacing: 0) {
                    ForEach(feed.apps) { app in
                        appRow(app)
                        Divider()
                    }
                }
            }
        }.padding(.trailing, 5)
    }

    private func metric(_ name: String, symbol: String, color: Color, rate: UInt64?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(name, systemImage: symbol).foregroundStyle(color).font(.callout.weight(.medium))
            Text(rate.map(Traffic.format) ?? "—").font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var graph: some View {
        let end = feed.history.last?.time ?? Date()
        let span = Double(feed.range)
        let points = feed.history.filter { end.timeIntervalSince($0.time) <= span }
        let peak = max(1000, points.map { max($0.speed.received, $0.speed.sent) }.max() ?? 0)
        return VStack(spacing: 5) {
            HStack {
                Text("Scale · " + Traffic.format(peak))
                Spacer()
                Text(points.count < 2 ? "Collecting samples…" : "Bytes per second")
            }.font(.caption).foregroundStyle(.secondary)
            Canvas { ctx, size in
                for i in 0...4 {
                    let y = size.height * Double(i) / 4
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: y))
                    line.addLine(to: CGPoint(x: size.width, y: y))
                    ctx.stroke(line, with: .color(.secondary.opacity(0.2)), lineWidth: 0.7)
                }
                func series(_ key: KeyPath<Traffic, UInt64>, _ color: Color) {
                    var line = Path()
                    var last: CGPoint?
                    for sample in points {
                        let point = CGPoint(x: size.width * (1 - end.timeIntervalSince(sample.time) / span),
                                            y: size.height * (1 - Double(sample.speed[keyPath: key]) / Double(peak)))
                        if let last, point.x - last.x <= size.width * 12 / span {
                            line.addLine(to: point)
                            var area = Path()
                            area.move(to: last)
                            area.addLine(to: point)
                            area.addLine(to: CGPoint(x: point.x, y: size.height))
                            area.addLine(to: CGPoint(x: last.x, y: size.height))
                            area.closeSubpath()
                            ctx.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.24),color.opacity(0.02)]),
                                     startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                        } else { line.move(to: point) }
                        last = point
                    }
                    guard let last else { return }
                    ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                    ctx.fill(Path(ellipseIn: CGRect(x: last.x - 3, y: last.y - 3, width: 6, height: 6)), with: .color(color))
                }
                series(\.received, inbound)
                series(\.sent, outbound)
            }.frame(height: 102).padding(.horizontal, 3)
            HStack {
                Text(end.addingTimeInterval(-span), format: .dateTime.hour().minute().second())
                Spacer()
                Text(end, format: .dateTime.hour().minute().second())
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private func appRow(_ app: NetworkApp) -> some View {
        let open = feed.expanded.contains(app.id)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                if open { feed.expanded.remove(app.id) } else { feed.expanded.insert(app.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption).frame(width: 12)
                    Text(app.name).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                    Text(String(app.peers.count)).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                    Text("↓ " + Traffic.format(app.speed.received)).foregroundStyle(inbound)
                    Text("↑ " + Traffic.format(app.speed.sent)).foregroundStyle(outbound)
                }.font(.callout).monospacedDigit().contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open {
                HStack {
                    Text(app.filename).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    CopyControl(feed: feed, value: app.filename, label: "Copy filename")
                    Button("IP history") {
                        feed.section = 1
                        feed.selectedUsage = app.filename
                    }.controlSize(.small)
                }
                Text("PID " + (app.id.split(separator: ".").last.map(String.init) ?? "—") + " · Lookup sends a reverse DNS query. Names may differ from requested sites.")
                    .foregroundStyle(.secondary).font(.caption)
                if app.peers.isEmpty { Text("No remote address visible in the latest snapshot.").font(.caption) }
                ForEach(app.peers.sorted { ($0.address, $0.port, $0.transport) < ($1.address, $1.port, $1.transport) }, id: \.self) { peer in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(peer.address).font(.system(.caption, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 3)
                            Text(peer.transport + " " + String(peer.port)).font(.caption).foregroundStyle(.secondary)
                            CopyControl(feed: feed, value: peer.address, label: "Copy IP")
                            if feed.names[peer.address] == nil {
                                Button("Lookup") { feed.resolve(peer) }.controlSize(.small)
                            }
                        }
                        if let name = feed.names[peer.address] { Text(name).font(.callout).textSelection(.enabled) }
                        HStack {
                            Button("View app traffic") {
                                feed.section = 2
                                feed.selectedUsage = peer.address
                            }.controlSize(.small)
                            Spacer()
                            AddressControl(feed: feed, ip: peer.address)
                        }
                    }.padding(7).background(feed.blocked.contains(peer.address) ? Color.orange.opacity(0.14) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                }
            }
        }.padding(.vertical, 8)
    }
}
