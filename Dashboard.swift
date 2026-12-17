import SwiftUI

struct Sample {
    let date: Date
    let cpu: Double
    let memory: Double
    let pressure: Int
    let top: String
    var memoryPercent: Double {
        min(100, memory * 100 * 1_073_741_824 / Double(ProcessInfo.processInfo.physicalMemory))
    }
}

struct Incident {
    let time: String
    let title: String
    let detail: String
}

struct Timeline {
    var samples = [Sample]()
    var incidents = [Incident]()
    var disk: String?
    var peaks = [String: Double]()
    var stalls = 0
    var verified = 0
    var unconfirmed = 0
    var growth = 0

    init(log: String, now: Date) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let today = formatter.string(from: now).prefix(10)
        for line in log.split(separator: "\n") where line.hasPrefix(today) && line.count > 20 {
            let body = String(line.dropFirst(20))
            let fields = body.components(separatedBy: " | ")
            let first = fields[0]
            let time = String(line.dropFirst(11).prefix(8))
            func field(_ key: String) -> String? {
                fields.first { $0.hasPrefix(key) }.map { String($0.dropFirst(key.count)) }
            }
            func incident(_ title: String, _ detail: String) {
                incidents.append(Incident(time: time, title: title, detail: detail))
            }
            switch first.split(separator: " ").first {
            case "load", "EXTRA":
                guard let date = formatter.date(from: String(line.prefix(19))), date <= now,
                      let idleText = field("cpu ") ?? field("EXTRA idle "),
                      let idle = Double(idleText.prefix { $0 != "%" }), (0...100).contains(idle),
                      let memory = (field("mem ") ?? field("used "))?.split(separator: " ").first,
                      let unit = memory.last, let scale = [Character("G"): 1.0, "M": 1.0/1024, "K": 1.0/1048576][unit],
                      let amount = Double(memory.dropLast()), amount.isFinite, amount >= 0,
                      let pressure = Int(field("pressure ") ?? "") else { continue }
                if let free = field("disk ") { disk = free }
                for item in (field("top: ") ?? "").components(separatedBy: ", ") {
                    guard let space = item.lastIndex(of: " "), item.hasSuffix("%"),
                          let value = Double(item[item.index(after: space)...].dropLast()), value.isFinite, value > 0 else { continue }
                    let name = String(item[..<space])
                    if !name.isEmpty && name != "top" { peaks[name] = max(peaks[name] ?? 0, value) }
                }
                samples.append(Sample(date: date, cpu: 100-idle, memory: amount * scale,
                                      pressure: pressure, top: field("top: ") ?? ""))
            case "STALL", "UI_STALL":
                stalls += 1
                let duration = first.split(separator: " ").dropFirst().first ?? ""
                incident((first.hasPrefix("UI") ? "Screen freeze" : "System stall") + " · " + duration,
                         "Busiest afterwards: " + (field("top: ") ?? "unknown"))
            case "ALERT":
                let text = String(first.dropFirst(6))
                if ["The screen froze", "The Mac froze", "Sustained memory growth", "Stopped ", "Requested ", "Could not confirm"].contains(where: text.hasPrefix) { continue }
                incident(text.contains("% CPU") ? "Sustained CPU use" : "System alert", text)
            case "GROWTH":
                growth += 1
                incident("Memory growth", String(first.dropFirst(7)))
            case "ERROR": incident("Monitor error", String(first.dropFirst(6)))
            case "VERIFY":
                if ["unknown","still-running","restart-unconfirmed"].contains(where: first.contains) {
                    unconfirmed += 1
                    incident("Recovery unconfirmed", body)
                } else { verified += 1 }
            default: break
            }
        }
        samples.sort { $0.date < $1.date }
        incidents.reverse()
    }
}

final class DashboardData: ObservableObject {
    @Published var tab = 0
    @Published var hours = 1
    @Published var cursor: CGFloat?
    @Published var timeline = Timeline(log: "", now: Date())
    @Published var checks = [String]()
    @Published var problems = [String]()
    @Published var thermal = "Checking"
    @Published var refreshing = false
    @Published var error: String?
    @Published var now = Date()
    var refresh: () -> Void = {}
    var open: (String) -> Void = { _ in }
}

private let cpuColor = Color(red: 0.12, green: 0.48, blue: 0.98)
private let memoryColor = Color(red: 0.04, green: 0.66, blue: 0.54)

private struct UsageChart: View {
    let samples: [Sample]
    let start: Date
    let end: Date
    @ObservedObject var data: DashboardData
    private var span: Double { max(1, end.timeIntervalSince(start)) }
    private var selected: Sample? {
        guard let cursor = data.cursor else { return samples.last }
        let date = start.addingTimeInterval(cursor * span)
        return samples.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 16) {
                metric("CPU", selected.map { String(format: "%.0f%%", $0.cpu) } ?? "—", cpuColor)
                metric("Memory", selected.map { String(format: "%.1f GB", $0.memory) } ?? "—", memoryColor)
                Spacer()
                if let selected {
                    Text(selected.date, format: .dateTime.hour().minute().second())
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 5) {
                VStack { Text("100%"); Spacer(); Text("50%"); Spacer(); Text("0%") }
                    .font(.caption2).foregroundStyle(.secondary)
                GeometryReader { geometry in
                    Canvas { context, size in
                        func x(_ s: Sample) -> CGFloat { size.width * s.date.timeIntervalSince(start) / span }
                        func point(_ s: Sample, _ key: KeyPath<Sample, Double>) -> CGPoint {
                            CGPoint(x: x(s), y: size.height * (1 - s[keyPath: key] / 100))
                        }
                        for i in 0...4 {
                            let y = size.height * CGFloat(i) / 4
                            var grid = Path()
                            grid.move(to: CGPoint(x: 0, y: y))
                            grid.addLine(to: CGPoint(x: size.width, y: y))
                            context.stroke(grid, with: .color(.secondary.opacity(0.18)), lineWidth: 0.8)
                        }
                        if let selected {
                            var marker = Path()
                            marker.move(to: CGPoint(x: x(selected), y: 0))
                            marker.addLine(to: CGPoint(x: x(selected), y: size.height))
                            context.stroke(marker, with: .color(.secondary.opacity(0.5)), style: StrokeStyle(dash: [3,3]))
                        }
                        func plot(_ key: KeyPath<Sample, Double>, _ color: Color) {
                            var path = Path()
                            var last: Sample?
                            for s in samples {
                                let p = point(s, key)
                                if let last, s.date.timeIntervalSince(last.date) <= 720 {
                                    path.addLine(to: p)
                                    var area = Path()
                                    area.move(to: point(last, key))
                                    area.addLine(to: p)
                                    area.addLine(to: CGPoint(x: p.x, y: size.height))
                                    area.addLine(to: CGPoint(x: x(last), y: size.height))
                                    area.closeSubpath()
                                    context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.19), color.opacity(0.01)]),
                                        startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                                } else {
                                    path.move(to: p)
                                    context.fill(Path(ellipseIn: CGRect(x: p.x-1.5, y: p.y-1.5, width: 3, height: 3)), with: .color(color))
                                }
                                last = s
                            }
                            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                            if let selected {
                                let p = point(selected, key)
                                context.fill(Path(ellipseIn: CGRect(x: p.x-3.5, y: p.y-3.5, width: 7, height: 7)), with: .color(color))
                            }
                        }
                        plot(\.memoryPercent, memoryColor)
                        plot(\.cpu, cpuColor)
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let p): data.cursor = p.x / max(1, geometry.size.width)
                        case .ended: data.cursor = nil
                        }
                    }
                }
            }.frame(height: 126)
            HStack {
                ForEach(0..<4) { i in
                    if i > 0 { Spacer() }
                    Text(start.addingTimeInterval(span * Double(i) / 3), format: .dateTime.hour().minute())
                }
            }.font(.caption).foregroundStyle(.secondary).padding(.leading, 29)
            if let selected {
                HStack {
                    Text("BUSIEST").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    Text(selected.top).font(.caption).lineLimit(1).help(selected.top)
                    Spacer(minLength: 0)
                }
            } else { Text("No samples in this period").foregroundStyle(.secondary) }
        }
        .help("CPU used and physical memory used, as percentages. Hover to inspect a sample.")
    }

    private func metric(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            Text(value).font(.system(size: 23, weight: .semibold, design: .rounded)).monospacedDigit()
        }
    }
}

struct Dashboard: View {
    @ObservedObject var data: DashboardData
    private var timeline: Timeline { data.timeline }
    private var start: Date {
        let midnight = Calendar.current.startOfDay(for: data.now)
        return data.hours == 0 ? midnight : max(midnight, data.now.addingTimeInterval(-Double(data.hours * 3600)))
    }
    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "waveform.path.ecg").font(.title2).foregroundStyle(cpuColor)
                Text("Perfwatch").font(.title3.bold())
                Spacer()
                let ok = data.problems.isEmpty
                HStack(spacing: 5) {
                    Circle().fill(ok ? memoryColor : .orange).frame(width: 7, height: 7)
                    Text(data.checks.isEmpty ? "Checking" : ok ? "Monitor healthy" : "Check monitor")
                }.font(.caption.weight(.medium))
                Button(action: data.refresh) {
                    Image(systemName: "arrow.clockwise").frame(width: 22, height: 22)
                }.buttonStyle(.borderless).disabled(data.refreshing).help("Refresh readings and checks").accessibilityLabel("Refresh")
            }
            Picker("View", selection: $data.tab) {
                Text("Overview").tag(0)
                Text("Issues (\(data.problems.count + timeline.incidents.count))").tag(1)
                Text("Today").tag(2)
            }.labelsHidden().pickerStyle(.segmented)
            Group {
                switch data.tab {
                case 1: issues
                case 2: report
                default: overview
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let error = data.error { Text(error).foregroundStyle(.orange).font(.caption) }
            Divider()
            HStack {
                Button("Activity Monitor") { data.open("activity") }
                Spacer()
                Button("Report") { data.open("daily.txt") }
                Button("Log") { data.open("log") }
                Menu {
                    Button("Open history") { data.open("history") }
                    Button("Open settings file") { data.open("config.plist") }
                    Button("Open health checks") { data.open("health.txt") }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().help("More actions").accessibilityLabel("More actions")
            }.controlSize(.regular)
        }
        .padding(18).frame(width: 424, height: 538)
    }

    private var overview: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Resource usage").font(.headline)
                Spacer()
                Picker("Time range", selection: $data.hours) {
                    Text("1h").tag(1); Text("6h").tag(6); Text("Today").tag(0)
                }.pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(width: 152)
            }
            UsageChart(samples: timeline.samples.filter { $0.date >= start }, start: start, end: data.now, data: data)
            Divider()
            HStack {
                stat("Pressure", [1: "Normal", 2: "High", 4: "Critical"][timeline.samples.last?.pressure ?? 0] ?? "—")
                Spacer()
                stat("Thermal", data.thermal)
                Spacer()
                stat("Storage", timeline.disk ?? "—")
            }
            Spacer(minLength: 0)
            Button { data.tab = 1 } label: {
                HStack {
                    Image(systemName: "list.bullet.rectangle")
                    Text(data.problems.first ?? timeline.incidents.first?.title ?? "No issues recorded today").lineLimit(1)
                    Spacer()
                    if data.problems.isEmpty, let event = timeline.incidents.first {
                        Text(event.time).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Image(systemName: "chevron.right").font(.caption)
                }.padding(10).background(.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
            }.buttonStyle(.plain)
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.body.weight(.medium))
        }
    }

    private var issues: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Current checks").font(.headline)
                if data.problems.isEmpty {
                    Label(data.checks.isEmpty ? "Checking monitor…" : "All monitor checks passed", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
                ForEach(data.problems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                Divider()
                Text("Today’s events").font(.headline)
                if timeline.incidents.isEmpty { Text("No events recorded.").foregroundStyle(.secondary) }
                ForEach(timeline.incidents.indices, id: \.self) { i in
                    let incident = timeline.incidents[i]
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(incident.title).fontWeight(.medium)
                            Spacer()
                            Text(incident.time).monospacedDigit().font(.caption).foregroundStyle(.secondary)
                        }
                        Text(incident.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    Divider()
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 6)
        }
    }

    private var report: some View {
        let peaks = timeline.peaks.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(5)
        let maximum = peaks.first?.value ?? 1
        return daily(peaks: Array(peaks), maximum: maximum)
    }

    private func daily(peaks: [(key: String, value: Double)], maximum: Double) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(data.now, format: .dateTime.weekday(.wide).day().month(.wide)).font(.headline)
                HStack {
                    stat("Samples", "\(timeline.samples.count)")
                    Spacer()
                    stat("Peak CPU", timeline.samples.map(\.cpu).max().map { String(format: "%.0f%%", $0) } ?? "—")
                    Spacer()
                    stat("Peak memory", timeline.samples.map(\.memory).max().map { String(format: "%.1f GB", $0) } ?? "—")
                }
                Divider()
                Text("Highest process CPU").font(.headline)
                if peaks.isEmpty { Text("Waiting for samples").foregroundStyle(.secondary) }
                ForEach(peaks.indices, id: \.self) { index in
                    let item = peaks[index]
                    HStack {
                        Text(item.key).lineLimit(1).truncationMode(.middle).frame(width: 139, alignment: .leading).help(item.key)
                        ProgressView(value: item.value, total: maximum).tint(cpuColor)
                        Text(String(format: "%.1f%%", item.value)).monospacedDigit().frame(width: 66, alignment: .trailing)
                    }.font(.callout)
                }
                Text("100% represents one CPU core. Peak CPU above covers all cores.").font(.caption).foregroundStyle(.secondary)
                Divider()
                HStack {
                    stat("Stalls & freezes", "\(timeline.stalls)")
                    Spacer()
                    stat("Growth events", "\(timeline.growth)")
                    Spacer()
                    stat("Recoveries", "\(timeline.verified) verified")
                }
                if timeline.unconfirmed > 0 {
                    Button("\(timeline.unconfirmed) unconfirmed · View issues") { data.tab = 1 }
                }
                Divider()
                Text("Monitor checks").font(.headline)
                ForEach(data.checks, id: \.self) { Text($0).font(.callout) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 6)
        }
    }
}
