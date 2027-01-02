import SwiftUI

enum UsagePeriod: CaseIterable {
    case today, yesterday, week, month
    var title: String { L("period.\(self)") }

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
        Int64(clamping: value).size(.decimal)
    }
}

enum TrafficColumn: CaseIterable {
    case received, sent, total
    var title: String { L("usage.\(self)") }
    var color: Color { self == .received ? .blue : self == .sent ? .purple : .primary }
    func value(_ traffic: Traffic) -> UInt64 {
        switch self { case .received: return traffic.received; case .sent: return traffic.sent; case .total: return traffic.total }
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
    private var days = [String: UsageDay]()  // today, and older days only while they are being viewed
    private var stored = Set<String>()
    private(set) var warning: Phrase?
    private var previous = [String: NetworkApp]()
    private var last: Date?
    private var current = ""
    private var saved: Date?
    private(set) var failure: Phrase?

    init(folder: URL, now: Date = Date(), calendar: Calendar? = nil) {
        self.folder = folder
        // File names are Gregorian dates, whatever calendar this Mac shows.
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = .autoupdatingCurrent
        self.calendar = calendar ?? gregorian
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            for file in files where file.lastPathComponent.range(of: #"^\d{4}-\d{2}-\d{2}\.json$"#, options: .regularExpression) != nil {
                let key = file.deletingPathExtension().lastPathComponent
                if validDay(key) != nil { stored.insert(key) }
            }
            try prune(now)
            if stored.contains(dayKey(now)) { days[dayKey(now)] = try read(dayKey(now)) }
        } catch { failure = Phrase("usage.loadFailed") }
    }

    private func read(_ key: String) throws -> UsageDay {
        try JSONDecoder().decode(UsageDay.self, from: Data(contentsOf: folder.appendingPathComponent(key + ".json")))
    }

    private func selected(_ period: UsagePeriod, _ now: Date) -> [UsageDay] {
        warning = nil
        return stored.union(days.keys).filter { period.includes(age($0, now)) }.compactMap { key in
            if days[key] == nil {
                days[key] = try? read(key)
                if days[key] == nil { warning = Phrase("usage.dayFailed", ["day": .text(key)]) }
            }
            return days[key]
        }
    }

    // Older days take several megabytes, so drop them when the panel closes.
    func release() { days = days.filter { $0.key == current } }
    func flush() {
        guard failure == nil else { return }
        do { try save(Date()) } catch { failure = Phrase("usage.saveFailed") }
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
        for key in stored where age(key, now) >= 30 {
            do { try FileManager.default.removeItem(at: folder.appendingPathComponent(key + ".json")) }
            catch CocoaError.fileNoSuchFile {}  // already removed by hand
            stored.remove(key)
            days[key] = nil
        }
    }

    private func save(_ now: Date) throws {
        guard let day = days[current] else { return }
        let url = folder.appendingPathComponent(current + ".json")
        try JSONEncoder().encode(day).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        stored.insert(current)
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
                if days[key] == nil { days[key] = stored.contains(key) ? try read(key) : UsageDay(start: now) }
            }
            let elapsed = now.timeIntervalSince(last ?? now)
            let continuous = elapsed > 0 && elapsed <= networkGap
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
            if saved == nil || abs(now.timeIntervalSince(saved!)) >= 120 { try save(now) }
        } catch { failure = Phrase("usage.saveFailed") }
    }

    func breakdown(_ ip: String, period: UsagePeriod, now: Date) -> [String: Traffic] {
        var totals = [String: Traffic]()
        for day in selected(period, now) {
            for (name, bytes) in day.byAddress?[ip] ?? [:] {
                totals[name, default: Traffic()].add(bytes)
            }
        }
        return totals
    }

    func addresses(for app: String, period: UsagePeriod, now: Date) -> [String: Traffic] {
        var totals = [String: Traffic]()
        for day in selected(period, now) {
            for (ip, apps) in day.byAddress ?? [:] {
                if let bytes = apps[app] { totals[ip, default: Traffic()].add(bytes) }
            }
        }
        return totals
    }

    func summary(_ period: UsagePeriod, ips: Bool, now: Date) -> UsageSummary {
        var result = UsageSummary()
        for day in selected(period, now) {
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

    private func sorted(_ totals: [String: Traffic]) -> [(key: String, value: Traffic)] {
        totals.sorted { a, b in
            let left = feed.sort.value(a.value), right = feed.sort.value(b.value)
            return left == right ? a.key < b.key : left > right
        }
    }

    var body: some View {
        let summary = feed.usage?.summary(feed.period, ips: ips, now: feed.usageTime) ?? UsageSummary()
        VStack(alignment: .leading, spacing: Gap.medium) {
            if let failure = feed.usage?.failure ?? feed.usage?.warning ?? feed.failure { Notice(text: failure.text) }
            if let selection = feed.selectedUsage {
                detail(selection, total: summary.totals[selection] ?? Traffic())
            } else if let first = summary.first {
                list(summary, since: first)
            } else {
                VStack(spacing: Gap.small) {
                    Image(systemName: "clock").font(.title).accessibilityHidden(true)
                    Text(L("usage.empty")).font(.headline)
                    Text(L("usage.empty.detail")).multilineTextAlignment(.center)
                }.foregroundStyle(Ink.quiet).frame(maxWidth: .infinity).padding(.vertical, 44)
            }
        }
    }

    @ViewBuilder private func list(_ summary: UsageSummary, since first: Date) -> some View {
        let rows = sorted(summary.totals.filter { feed.query.isEmpty || $0.key.localizedCaseInsensitiveContains(feed.query) })
        let total = rows.reduce(into: Traffic()) { $0.add($1.value) }
        figures(total, label: feed.query.isEmpty ? L("usage.total") : L("usage.matched"))
        BlockedList(feed: feed)
        if summary.totals.count > 10 || !feed.query.isEmpty { TextField(L(ips ? "usage.filterIPs" : "usage.filterApps"), text: $feed.query).accessibilityLabel(L(ips ? "usage.filterIPs" : "usage.filterApps")) }
        VStack(alignment: .leading, spacing: 0) {
            header(L(ips ? "usage.column.ip" : "usage.column.app"))
            if rows.isEmpty { Text(L(feed.query.isEmpty ? "usage.none" : "usage.noMatches")).foregroundStyle(Ink.quiet).padding(.vertical, Gap.small) }
            LazyVStack(spacing: 0) {
                ForEach(rows.prefix(feed.showAll ? rows.count : 200), id: \.key) { name, bytes in
                    let blocked = ips && feed.blocked.contains(name)
                    Button { feed.selectedUsage = name } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            line(name, bytes, symbol: blocked ? "nosign" : "chevron.right", tint: blocked ? Level.caution.ink : Ink.quiet)
                            if ips { AddressInfo(directory: feed.directory, address: name).padding(.leading, 18) }
                            GeometryReader { proxy in
                                let scale = proxy.size.width / Double(max(1, total.total))
                                HStack(spacing: 0) {
                                    TrafficColumn.received.color.frame(width: scale * Double(bytes.received))
                                    TrafficColumn.sent.color.frame(width: scale * Double(bytes.sent))
                                }
                            }.frame(height: 4).background(Ink.track).clipShape(Capsule())
                        }.padding(.vertical, 5)
                            .background(blocked ? Level.caution.ink.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: Corner.row).inset(by: -4))
                    }.buttonStyle(RowButtonStyle()).help(L(ips ? "usage.viewByApp" : "usage.viewByIP"))
                        .accessibilityLabel((blocked ? L("address.blocked") + ", " : "") + sentence(name, bytes))
                        .accessibilityHint(L(ips ? "usage.viewByApp" : "usage.viewByIP"))
                        .contextMenu { Button(L(ips ? "address.copy" : "address.copyFilename")) { feed.copy(name) } }
                }
            }
        }
        if rows.count > 200 && !feed.showAll {
            Button(L("usage.showAll", ["count": .count(rows.count)])) { feed.showAll = true }.buttonStyle(.bordered)
        }
        note(L("usage.observed", ["date": .text(first.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened), in: .current)), "count": .count(summary.days)])
             + "\n" + L(ips ? "usage.note.ips" : "usage.note.apps"))
    }

    @ViewBuilder private func detail(_ selection: String, total: Traffic) -> some View {
        let breakdown = ips
            ? feed.usage?.breakdown(selection, period: feed.period, now: feed.usageTime)
            : feed.usage?.addresses(for: selection, period: feed.period, now: feed.usageTime)
        let rows = sorted(breakdown ?? [:])
        let known = rows.reduce(into: Traffic()) { $0.add($1.value) }
        let blocked = ips && feed.blocked.contains(selection)
        VStack(alignment: .leading, spacing: Gap.small) {
            HStack(spacing: 6) {
                if blocked { Image(systemName: "nosign").foregroundStyle(Level.caution.ink).accessibilityLabel(L("address.blocked")) }
                Text(selection).font(.headline).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                CopyControl(feed: feed, value: selection, label: L(ips ? "address.copy" : "address.copyFilename"))
                Spacer(minLength: 0)
                if ips { AddressControl(feed: feed, ip: selection, place: "detail") }
            }
            AddressQuestion(feed: feed, place: "detail")
            figures(total, label: L("usage.total"))
            if ips { AddressInfo(directory: feed.directory, address: selection).textSelection(.enabled) }
            note(ips ? L(blocked ? "usage.blocked" : "usage.blockNote") : L("usage.remoteCount", ["count": .count(rows.count)]))
        }.padding(10).background(blocked ? Level.caution.ink.opacity(0.14) : Ink.surface, in: RoundedRectangle(cornerRadius: Corner.card))
        VStack(alignment: .leading, spacing: 0) {
            header(L(ips ? "usage.column.app" : "usage.column.remote"))
            LazyVStack(spacing: 0) {
                ForEach(rows, id: \.key) { name, bytes in
                    if ips { line(name, bytes, symbol: nil).frame(minHeight: 28).accessibilityElement(children: .ignore).accessibilityLabel(sentence(name, bytes)).accessibilityAddTraits(.isStaticText) }
                    else { address(name, bytes) }
                    if name != rows.last?.key { Divider() }
                }
            }
            if known.total < total.total {
                let missing = total.delta(known), name = L("usage.unattributed")
                line(name, missing, symbol: nil).frame(minHeight: 28).accessibilityElement(children: .ignore).accessibilityLabel(sentence(name, missing)).accessibilityAddTraits(.isStaticText)
                note(L(ips ? "usage.unattributed.ips" : "usage.unattributed.apps"))
            } else if rows.isEmpty { Text(L("usage.noSelection")).foregroundStyle(Ink.quiet).padding(.vertical, Gap.small) }
        }
    }

    // One address an app has used. The row opens the apps that share it.
    private func address(_ ip: String, _ bytes: Traffic) -> some View {
        let blocked = feed.blocked.contains(ip), place = "row " + ip
        return VStack(alignment: .leading, spacing: 2) {
            Button {
                feed.section = 2
                feed.selectedUsage = ip
            } label: {
                line(ip, bytes, symbol: blocked ? "nosign" : "chevron.right", tint: blocked ? Level.caution.ink : Ink.quiet).frame(minHeight: 24)
            }.buttonStyle(RowButtonStyle()).help(L("usage.viewByApp"))
                .accessibilityLabel((blocked ? L("address.blocked") + ", " : "") + sentence(ip, bytes)).accessibilityHint(L("usage.viewByApp"))
            HStack(spacing: 6) {
                AddressInfo(directory: feed.directory, address: ip).padding(.leading, 18).accessibilityHidden(true)
                Spacer(minLength: 0)
                CopyControl(feed: feed, value: ip, label: L("address.copy"))
                AddressControl(feed: feed, ip: ip, place: place)
            }
            AddressQuestion(feed: feed, place: place)
        }.padding(.vertical, 5).background(blocked ? Level.caution.ink.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: Corner.row).inset(by: -4))
    }

    private func figures(_ total: Traffic, label: String) -> some View {
        HStack {
            ForEach(TrafficColumn.allCases, id: \.self) { column in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        if column != .total { Circle().fill(column.color).frame(width: 7, height: 7) }
                        Text(column == .total ? label : column.title).font(.subheadline).foregroundStyle(Ink.quiet)
                    }
                    Text(Traffic.bytes(column.value(total))).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
            }
        }
    }

    private func header(_ name: String) -> some View {
        HStack(spacing: 6) {
            Text(name).frame(maxWidth: .infinity, alignment: .leading)
            ForEach(TrafficColumn.allCases, id: \.self) { column in
                let active = feed.sort == column
                Button { feed.sort = column } label: {
                    HStack(spacing: 2) {
                        if active { Image(systemName: "chevron.down").imageScale(.small) }
                        Text(column.title).lineLimit(1).minimumScaleFactor(0.8)
                    }.frame(width: 72, height: 24, alignment: .trailing).contentShape(Rectangle())
                }.buttonStyle(RowButtonStyle(outset: 0)).foregroundStyle(active ? Color.primary : Ink.quiet)
                    .help(L("usage.sort", ["column": .text(column.title)])).accessibilityLabel(L("usage.sort", ["column": .text(column.title)]))
                    .accessibilityAddTraits(active ? .isSelected : [])
            }
        }.font(.subheadline.weight(.semibold)).foregroundStyle(Ink.quiet)
    }

    private func line(_ name: String, _ bytes: Traffic, symbol: String?, tint: Color = Ink.quiet) -> some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.caption).foregroundStyle(tint).frame(width: 12) }
            Text(name).lineLimit(1).truncationMode(.middle).help(name).frame(maxWidth: .infinity, alignment: .leading)
            ForEach(TrafficColumn.allCases, id: \.self) { column in
                Text(Traffic.bytes(column.value(bytes))).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75).frame(width: 72, alignment: .trailing)
            }
        }.font(.callout).contentShape(Rectangle())
    }

    private func sentence(_ name: String, _ bytes: Traffic) -> String {
        let place = AddressRule(name) == nil ? "" : ", " + AddressInfo.summary(name, feed.directory)
        return L("usage.row", ["name": .text(name + place), "received": .text(Traffic.bytes(bytes.received)),
                               "sent": .text(Traffic.bytes(bytes.sent)), "total": .text(Traffic.bytes(bytes.total))])
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(Ink.quiet).fixedSize(horizontal: false, vertical: true)
    }
}
