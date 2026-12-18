import SwiftUI

enum UsagePeriod: String, CaseIterable {
    case today = "Today", yesterday = "Yesterday", week = "7 days", month = "30 days"

    func includes(_ age: Int) -> Bool {
        switch self {
        case .today: return age == 0
        case .yesterday: return age == 1
        case .week: return (0..<7).contains(age)
        case .month: return (0..<30).contains(age)
        }
    }
}

struct UsageDay: Codable {
    let start: Date
    var apps = [String: Traffic]()
    var ips = [String: Traffic]()
    var byAddress: [String: [String: Traffic]]?
}

extension Traffic {
    var total: UInt64 { received + sent }

    func delta(_ old: Traffic) -> Traffic {
        Traffic(received: received >= old.received ? received - old.received : received,
                sent: sent >= old.sent ? sent - old.sent : sent)
    }

    static func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .decimal)
    }
}

struct UsageSummary {
    var first: Date?
    var days = 0
    var totals = [String: Traffic]()
}

final class UsageStore {
    private let folder: URL
    private let calendar: Calendar
    private var days = [String: UsageDay]()
    private var previous = [String: NetworkApp]()
    private var last: Date?
    private var current = ""
    private var saved: Date?
    private(set) var failure: String?

    init(folder: URL, now: Date = Date(), calendar: Calendar = .current) {
        self.folder = folder
        self.calendar = calendar
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            for file in files where file.lastPathComponent.range(of: #"^\d{4}-\d{2}-\d{2}\.json$"#, options: .regularExpression) != nil {
                let key = file.deletingPathExtension().lastPathComponent
                let day = try JSONDecoder().decode(UsageDay.self, from: Data(contentsOf: file))
                guard validDay(key) != nil else { continue }
                days[key] = day
            }
            try prune(now)
        } catch { failure = "Could not load network history. Recording suspended to protect saved totals." }
    }

    private func dayKey(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    private func validDay(_ key: String) -> Date? {
        let components = key.split(separator: "-").compactMap { Int($0) }
        guard components.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: components[0], month: components[1], day: components[2]))
    }

    private func age(_ key: String, _ now: Date) -> Int {
        guard let day = validDay(key) else { return -1 }
        return calendar.dateComponents([.day], from: day, to: calendar.startOfDay(for: now)).day ?? -1
    }

    private func prune(_ now: Date) throws {
        for key in days.keys where age(key, now) >= 30 {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(key + ".json"))
            days[key] = nil
        }
    }

    private func save(_ now: Date) throws {
        guard let day = days[current] else { return }
        let url = folder.appendingPathComponent(current + ".json")
        try JSONEncoder().encode(day).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        saved = now
    }

    func record(_ snapshot: [String: NetworkApp], now: Date) {
        guard failure == nil else { return }
        do {
            let key = dayKey(now)
            if key != current {
                try save(now)
                try prune(now)
                current = key
                saved = nil
                if days[key] == nil { days[key] = UsageDay(start: now) }
            }
            let elapsed = now.timeIntervalSince(last ?? now)
            let continuous = elapsed > 0 && elapsed <= 15
            if days[key]?.byAddress == nil { days[key]?.byAddress = [:] }
            for (id, app) in snapshot {
                for peer in app.peers {
                    let ip = String(peer.address.prefix { $0 != "%" })
                    if days[key]?.byAddress?[ip]?[app.filename] == nil {
                        days[key]?.byAddress?[ip, default: [:]][app.filename] = Traffic()
                        if days[key]?.apps[app.filename] == nil { days[key]?.apps[app.filename] = Traffic() }
                        if days[key]?.ips[ip] == nil { days[key]?.ips[ip] = Traffic() }
                    }
                }
                if continuous {
                    let prior = previous[id]
                    var known = Traffic()
                    for (flow, counter) in app.flows {
                        let diff = counter.bytes.delta(prior?.flows[flow]?.bytes ?? Traffic())
                        guard diff.total > 0 else { continue }
                        days[key]?.ips[counter.ip, default: Traffic()].add(diff)
                        days[key]?.byAddress?[counter.ip, default: [:]][app.filename, default: Traffic()].add(diff)
                        known.add(diff)
                    }
                    // Process counters can fall when a socket closes. Prefer surviving
                    // socket deltas in that case and never add both totals together.
                    let old = prior?.total ?? Traffic()
                    let down = app.total.received >= old.received ? app.total.received - old.received : 0
                    let up = app.total.sent >= old.sent ? app.total.sent - old.sent : 0
                    let diff = Traffic(received: max(known.received, down), sent: max(known.sent, up))
                    if diff.total > 0 { days[key]?.apps[app.filename, default: Traffic()].add(diff) }
                }
            }
            previous = snapshot
            last = now
            if saved == nil || now.timeIntervalSince(saved!) >= 15 { try save(now) }
        } catch { failure = "Could not save network history. Check free space and restart Perfwatch." }
    }

    func breakdown(_ ip: String, period: UsagePeriod, now: Date) -> [String: Traffic] {
        var totals = [String: Traffic]()
        for (key, day) in days where period.includes(age(key, now)) {
            for (name, bytes) in day.byAddress?[ip] ?? [:] {
                totals[name, default: Traffic()].add(bytes)
            }
        }
        return totals
    }

    func addresses(for app: String, period: UsagePeriod, now: Date) -> [String: Traffic] {
        var totals = [String: Traffic]()
        for (key, day) in days where period.includes(age(key, now)) {
            for (ip, apps) in day.byAddress ?? [:] {
                if let bytes = apps[app] { totals[ip, default: Traffic()].add(bytes) }
            }
        }
        return totals
    }

    func summary(_ period: UsagePeriod, ips: Bool, now: Date) -> UsageSummary {
        var result = UsageSummary()
        for (key, day) in days where period.includes(age(key, now)) {
            result.first = min(result.first ?? day.start, day.start)
            result.days += 1
            for (key, value) in ips ? day.ips : day.apps {
                result.totals[key, default: Traffic()].add(value)
            }
        }
        return result
    }
}

struct UsageView: View {
    @ObservedObject var feed: NetworkFeed
    private var ips: Bool { feed.section == 2 }

    var body: some View {
        let summary = feed.usage?.summary(feed.period, ips: ips, now: feed.usageTime) ?? UsageSummary()
        let rows = summary.totals.filter { feed.query.isEmpty || $0.key.localizedCaseInsensitiveContains(feed.query) }
            .sorted { a, b in
                let left = volume(a.value), right = volume(b.value)
                return left == right ? a.key < b.key : left > right
            }
        let total = rows.reduce(into: Traffic()) { $0.add($1.value) }
        VStack(alignment: .leading, spacing: 12) {
            Picker("Period", selection: $feed.period) {
                ForEach(UsagePeriod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).controlSize(.small)
            if let failure = feed.usage?.failure ?? feed.failure {
                Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let selection = feed.selectedUsage {
                detail(selection, total: summary.totals[selection] ?? Traffic())
            } else if let first = summary.first {
                HStack {
                    metric("Received", total.received, .blue)
                    metric("Sent", total.sent, .purple)
                    metric(feed.query.isEmpty ? "Total" : "Matched", total.total, .primary)
                }.padding(10).background(.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                Text("Observed from \(first.formatted(date: .abbreviated, time: .shortened)) · \(summary.days) \(summary.days == 1 ? "day" : "days") sampled")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField(ips ? "Filter IP addresses" : "Filter apps", text: $feed.query)
                    Picker("Sort by", selection: $feed.sort) {
                        Text("Total").tag(0)
                        Text("Received").tag(1)
                        Text("Sent").tag(2)
                    }.labelsHidden().frame(width: 108)
                }
                HStack {
                    Text(ips ? "IP address" : "Application").frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(["Received", "Sent", "Total"], id: \.self) { Text($0).frame(width: 72, alignment: .trailing) }
                }.font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                if rows.isEmpty {
                    Text(feed.query.isEmpty ? "No traffic measured in this period." : "No matches.").foregroundStyle(.secondary)
                }
                LazyVStack(spacing: 0) {
                    ForEach(rows, id: \.key) { name, bytes in
                        VStack(spacing: 6) {
                            HStack {
                                Button { feed.selectedUsage = name } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: ips && feed.blocked.contains(name) ? "pause.circle.fill" : "chevron.right")
                                        Text(name).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain).help(ips ? "View traffic by app" : "View traffic by IP")
                                CopyControl(feed: feed, value: name, label: ips ? "Copy IP" : "Copy filename")
                                cell(bytes.received, .blue)
                                cell(bytes.sent, .purple)
                                cell(bytes.total, .primary)
                            }.font(.callout)
                            if ips { AddressInfo(directory: feed.directory, address: name) }
                            GeometryReader { proxy in
                                let scale = proxy.size.width / Double(max(1, total.total))
                                HStack(spacing: 0) {
                                    Color.blue.frame(width: scale * Double(bytes.received))
                                    Color.purple.frame(width: scale * Double(bytes.sent))
                                }
                            }.frame(height: 4).background(.secondary.opacity(0.1)).clipShape(Capsule())
                        }.padding(.vertical, 8)
                            .background(ips && feed.blocked.contains(name) ? Color.orange.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
                    }
                }
                Text(ips ? "Only connections with a visible remote IP are included." : "Processes with the same name are combined.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "clock").font(.title)
                    Text("No recorded samples").font(.headline)
                    Text("Perfwatch can only show traffic observed while it was running.").multilineTextAlignment(.center)
                }.foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 44)
            }
        }.padding(.trailing, 5)
    }

    private func detail(_ selection: String, total: Traffic) -> some View {
        let breakdown = ips
            ? feed.usage?.breakdown(selection, period: feed.period, now: feed.usageTime)
            : feed.usage?.addresses(for: selection, period: feed.period, now: feed.usageTime)
        let rows = (breakdown ?? [:]).sorted {
            let a = volume($0.value), b = volume($1.value)
            return a == b ? $0.key < $1.key : a > b
        }
        let known = rows.reduce(into: Traffic()) { $0.add($1.value) }
        let paused = ips && feed.blocked.contains(selection)
        return VStack(alignment: .leading, spacing: 12) {
            Button { feed.selectedUsage = nil } label: {
                Label(ips ? "All IPs" : "All apps", systemImage: "chevron.left")
            }.buttonStyle(.link)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: paused ? "pause.circle.fill" : ips ? "network" : "app").foregroundStyle(paused ? .orange : .blue)
                    Text(selection).font(.headline).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    CopyControl(feed: feed, value: selection, label: ips ? "Copy IP" : "Copy filename")
                    Spacer()
                    if ips { AddressControl(feed: feed, ip: selection) }
                }
                if ips { AddressInfo(directory: feed.directory, address: selection) }
                HStack {
                    metric("Received", total.received, .blue)
                    metric("Sent", total.sent, .purple)
                    metric("Total", total.total, .primary)
                }
                Text(ips ? (paused ? "Paused for every app on this Mac" : "Pausing this IP affects every app on this Mac.") : "\(rows.count) remote IPs observed · Pausing an IP affects all apps.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(10).background(paused ? Color.orange.opacity(0.14) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Text(ips ? "Application" : "Remote IP").frame(maxWidth: .infinity, alignment: .leading)
                ForEach(["Received","Sent","Total"], id: \.self) { Text($0).frame(width: 72, alignment: .trailing) }
            }.font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            LazyVStack(spacing: 8) {
                ForEach(rows, id: \.key) { name, bytes in
                    let blocked = !ips && feed.blocked.contains(name)
                    VStack(spacing: 6) {
                        HStack {
                            Text(name).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            CopyControl(feed: feed, value: name, label: ips ? "Copy filename" : "Copy IP")
                            cell(bytes.received, .blue)
                            cell(bytes.sent, .purple)
                            cell(bytes.total, .primary)
                        }.font(.callout)
                        if !ips {
                            AddressInfo(directory: feed.directory, address: name)
                            HStack {
                                Button("View all apps") {
                                    feed.section = 2
                                    feed.selectedUsage = name
                                }.buttonStyle(.link)
                                Spacer()
                                if blocked { Label("Paused", systemImage: "pause.circle.fill").foregroundStyle(.orange) }
                                AddressControl(feed: feed, ip: name)
                            }.controlSize(.small)
                        }
                    }.padding(.vertical, 4).background(blocked ? Color.orange.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
                    Divider()
                }
            }
            if known.total < total.total {
                let missing = total.delta(known)
                HStack {
                    Text("Unattributed").frame(maxWidth: .infinity, alignment: .leading)
                    cell(missing.received, .blue)
                    cell(missing.sent, .purple)
                    cell(missing.total, .primary)
                }.font(.callout)
                Text(ips ? "Earlier totals were recorded without app names." : "These bytes had no recorded remote IP.").font(.caption).foregroundStyle(.secondary)
            } else if rows.isEmpty {
                Text("No traffic recorded for this selection in this period.").foregroundStyle(.secondary)
            }
        }
    }

    private func volume(_ value: Traffic) -> UInt64 {
        feed.sort == 1 ? value.received : feed.sort == 2 ? value.sent : value.total
    }

    private func metric(_ label: String, _ bytes: UInt64, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(color)
            Text(Traffic.bytes(bytes)).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func cell(_ bytes: UInt64, _ color: Color) -> some View {
        Text(Traffic.bytes(bytes)).foregroundStyle(color).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.75).frame(width: 72, alignment: .trailing)
    }
}
