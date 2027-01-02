import SwiftUI

extension EventKind {
    var symbol: String {
        switch self {
        case .freeze: return "clock.badge.xmark.fill"
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .heat: return "thermometer.high"
        case .disk: return "internaldrive"
        case .report: return "doc.text"
        case .monitor: return "stethoscope"
        case .fixed: return "checkmark"
        case .other: return "exclamationmark"
        }
    }
}

// Something to mark on a chart.
struct Moment: Identifiable {
    let id: Int  // the incident, or the negative process ID for memory growth
    let date: Date
    let kind: EventKind
    let title: Phrase
}

extension Timeline {
    var moments: [Moment] {
        incidents.compactMap { item in item.date.map { Moment(id: item.id, date: $0, kind: item.kind, title: item.title) } }
            + growth.values.map { Moment(id: -Int($0.pid), date: $0.date, kind: .memory, title: Phrase("cause.growth.one", ["name": .text($0.displayName)])) }
    }
}

// The same round mark stands for an event on the charts and in the event list.
struct EventMark: View {
    let kind: EventKind
    var count = 1
    var body: some View {
        Group {
            if count > 1 { Text("\(count)").font(.subheadline.bold()).monospacedDigit() }
            else { Image(systemName: kind.symbol).font(.system(size: 11, weight: .bold)) }
        }
        .foregroundStyle(Color(nsColor: .windowBackgroundColor)).frame(width: 20, height: 20).background(.primary.opacity(0.78), in: Circle())
    }
}

private let missing: TimeInterval = 720  // without a reading for this long, the charts show a gap

extension DateInterval {
    func share(_ date: Date) -> Double { date.timeIntervalSince(start) / max(1, duration) }

    // Stretches without readings, as shares of the width.
    func gaps(_ samples: [Sample]) -> [ClosedRange<Double>] {
        let dates = [start] + samples.map(\.date) + [end]
        return zip(dates, dates.dropFirst()).compactMap { $1.timeIntervalSince($0) > missing ? share($0)...share($1) : nil }
    }

    // Stretches where the readings match, each lasting until the next reading.
    func spans(_ samples: [Sample], _ matches: (Sample) -> Bool) -> [ClosedRange<Double>] {
        samples.indices.reduce(into: []) { spans, i in
            guard matches(samples[i]) else { return }
            let from = samples[i].date, next = i + 1 < samples.count ? samples[i + 1].date : from
            let to = share(next.timeIntervalSince(from) <= missing ? next : from)
            if let last = spans.last, last.upperBound == share(from) { spans[spans.count - 1] = last.lowerBound...to } else { spans.append(share(from)...to) }
        }
    }

    // Where the mark of an event is drawn: fully inside the chart.
    func position(_ moment: Moment, _ width: Double) -> Double { min(width - 12, max(12, width * share(moment.date))) }

    // Marks that would overlap become one mark with a count.
    func groups(_ moments: [Moment], _ width: Double) -> [[Moment]] {
        moments.filter { contains($0.date) }.sorted { $0.date < $1.date }.reduce(into: []) { groups, moment in
            if let first = groups.last?.first, position(moment, width) - position(first, width) < 26 { groups[groups.count - 1].append(moment) }
            else { groups.append([moment]) }
        }
    }

    // Round clock times, and never more than five steps.
    var ticks: [Date] {
        let step = [300.0, 900, 1800, 3600, 7200, 14400].first { duration / $0 <= 5 } ?? 21600
        let day = Calendar.current.startOfDay(for: start)
        let first = (start.timeIntervalSince(day) / step).rounded(.up) * step
        return stride(from: first, through: end.timeIntervalSince(day), by: step).map { day.addingTimeInterval($0) }
    }
}

private func nearest(_ samples: [Sample], _ date: Date) -> Sample? {
    samples.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
}

private struct Stripes: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for x in stride(from: rect.minX - rect.height, to: rect.maxX, by: 6) {
            path.move(to: CGPoint(x: x, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
        }
        return path
    }
}

// Says "No readings" on one line, on two, or upwards in a narrow gap. Below 14 points only the tooltip has room.
private struct GapBand: View {
    var body: some View {
        let text = Text(L("chart.gap")), label = text.lineLimit(1).fixedSize()
        Stripes().stroke(.primary.opacity(0.13), lineWidth: 1).clipped()
            .overlay {
                ViewThatFits {
                    label.padding(.horizontal, 5).background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 4)).padding(.horizontal, 4)
                    text.multilineTextAlignment(.center).frame(width: 56).fixedSize().background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 4))
                    label.padding(.horizontal, 3).background(Color(nsColor: .windowBackgroundColor)).rotationEffect(.degrees(-90)).frame(width: 14, height: 100)
                    Color.clear
                }
            }
            .help(L("chart.gap"))
    }
}

// Event marks, each with a 24 point target and a stem down to the moment it belongs to.
private struct EventRail: View {
    let groups: [[Moment]]
    let range: DateInterval
    let width: Double
    let foot: (Moment) -> Double
    let open: (Int) -> Void
    var body: some View {
        ForEach(groups, id: \.first!.id) { group in
            let x = width * range.share(group[0].date), y = foot(group[0])
            let text = group.map { clock($0.date) + "  " + $0.title.text }.joined(separator: "\n")
            Path { $0.move(to: CGPoint(x: x, y: 22)); $0.addLine(to: CGPoint(x: x, y: y)) }.stroke(.primary.opacity(0.6), lineWidth: 1).allowsHitTesting(false)
            Circle().fill(.primary).frame(width: 5, height: 5).position(x: x, y: y).allowsHitTesting(false)
            Button { open((group.last { $0.id >= 0 } ?? group[0]).id) } label: {
                EventMark(kind: group[0].kind, count: group.count).frame(width: 24, height: 24).contentShape(Rectangle())
            }.buttonStyle(.plain).help(text).accessibilityLabel(text).accessibilityRemoveTraits(.isSelected)  // the checkmark symbol brings that trait along
                .position(x: range.position(group[0], width), y: 12)
        }
    }
}

private struct Spans: Shape {
    let spans: [ClosedRange<Double>]
    func path(in rect: CGRect) -> Path {
        Path { path in
            for span in spans {
                path.addRect(CGRect(x: rect.minX + rect.width * span.lowerBound, y: rect.minY, width: max(3, rect.width * (span.upperBound - span.lowerBound)), height: rect.height))
            }
        }
    }
}

// The key of a chart, on one line when it fits.
private struct Keys<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Gap.medium) { content }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), alignment: .leading)], alignment: .leading, spacing: 4) { content }
        }.accessibilityHidden(true)
    }
}

private struct Key<Swatch: View>: View {
    let label: String
    @ViewBuilder let swatch: Swatch
    var body: some View { HStack(spacing: 5) { swatch; Text(label).fixedSize() }.frame(height: 16) }
}

private struct StoryLines: View, Equatable {
    let samples: [Sample]
    let range: DateInterval
    static func == (a: Self, b: Self) -> Bool { a.range == b.range && a.samples.count == b.samples.count && a.samples.last?.date == b.samples.last?.date }

    private func runs(_ value: (Sample) -> Double?) -> [[CGPoint]] {
        Plot.split(samples.compactMap { sample in value(sample).map { CGPoint(x: range.share(sample.date), y: $0 / 100) } }, gap: missing / max(1, range.duration))
    }

    var body: some View {
        let memory = runs { $0.memoryPercent }, cpu = runs { $0.cpu }
        let pressed = range.spans(samples) { $0.pressure >= 2 }
        ZStack {
            Spans(spans: pressed).fill(Level.caution.ink.opacity(0.18))
            Spans(spans: pressed).fill(Level.caution.ink).frame(height: 3).frame(maxHeight: .infinity, alignment: .top)
            Plot(runs: [0, 0.5, 1].map { [CGPoint(x: 0, y: $0), CGPoint(x: 1, y: $0)] }, kind: .line).stroke(.primary.opacity(0.12), lineWidth: 1)
            Plot(runs: [[CGPoint(x: 0, y: 0.75), CGPoint(x: 1, y: 0.75)]], kind: .line).stroke(Level.caution.ink, style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
            // Memory is a filled level and CPU is a line, so they differ without colour.
            Plot(runs: memory, kind: .area).fill(Ink.memory.opacity(0.30))
            Plot(runs: memory, kind: .line).stroke(Ink.memory, lineWidth: 1)
            // The line changes colour where the app starts to call the Mac busy, which the dotted line marks as well.
            Plot(runs: cpu, kind: .line).stroke(
                LinearGradient(stops: [.init(color: Level.high.ink, location: 0.1), .init(color: Level.caution.ink, location: 0.1), .init(color: Level.caution.ink, location: 0.25), .init(color: Ink.cpu, location: 0.25)], startPoint: .top, endPoint: .bottom),
                style: StrokeStyle(lineWidth: 2.25, lineCap: .round, lineJoin: .round))
            Plot(runs: cpu.filter { $0.count == 1 }, kind: .dots(4)).fill(Ink.cpu)
        }
    }
}

// CPU and memory with the day's events on the line. Only this view follows the pointer.
struct StoryChart: View {
    let samples: [Sample]  // within the range
    let moments: [Moment]
    let start: Date
    let end: Date
    @ObservedObject var scrub: Scrub
    let open: (Int) -> Void
    private static let plot = 106.0

    private var range: DateInterval { DateInterval(start: start, end: max(start, end)) }
    private var selected: Sample? { scrub.date.flatMap { date in samples.first { $0.date == date } } }
    private var rail: Double { moments.contains { range.contains($0.date) } ? 26 : 8 }
    private func height(_ value: Double) -> Double { rail + Self.plot * (1 - value / 100) }

    private func step(_ offset: Int) {
        guard let index = samples.firstIndex(where: { $0.date == (selected ?? samples.last)?.date }) else { return }
        scrub.date = samples[min(samples.count - 1, max(0, index + offset))].date
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            chart.frame(height: rail + Self.plot + 20)
            Keys {
                Key(label: L("tile.cpu")) { RoundedRectangle(cornerRadius: 1.5).fill(Ink.cpu).frame(width: 12, height: 3) }
                // Lines from before version 1.0.5 have no comparable memory figure.
                if samples.contains(where: { $0.memory != nil }) { Key(label: L("tile.memory")) { RoundedRectangle(cornerRadius: 1.5).fill(Ink.memory).frame(width: 12, height: 9) } }
                Key(label: L("chart.busy")) {
                    Plot(runs: [[CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5)]], kind: .line).stroke(Level.caution.ink, style: StrokeStyle(lineWidth: 1.5, dash: [2, 3])).frame(width: 14, height: 9)
                }
                if samples.contains(where: { $0.pressure >= 2 }) {
                    Key(label: L("chart.pressure")) {
                        Rectangle().fill(Level.caution.ink.opacity(0.18)).overlay(alignment: .top) { Rectangle().fill(Level.caution.ink).frame(height: 3) }.frame(width: 12, height: 11)
                    }
                }
            }
            Text(line).foregroundStyle(selected == nil ? Ink.quiet : .primary).lineLimit(1).truncationMode(.tail).help(line)
        }.font(.subheadline).monospacedDigit().foregroundStyle(Ink.quiet)
    }

    // The reading under the pointer, or else the highest one. The whole Mac's figure is never given to one app.
    private var line: String {
        func share(_ item: (name: String, cpu: Double, raw: String)) -> String { friendly(item.name) + " " + (item.cpu * 100 / processCPUCapacity).percent() }
        if let selected {
            return L("chart.reading", ["time": .text(clock(selected.date)), "cpu": .text(selected.cpu.percent()),
                                       "top": .text(processReadings(selected.top).prefix(3).map(share).joined(separator: ", "))])
        }
        guard let top = samples.max(by: { $0.cpu < $1.cpu }), let name = processReadings(top.top).first?.name else { return L("chart.hint") }
        return L("chart.peak", ["cpu": .text(top.cpu.percent()), "time": .text(clock(top.date)), "name": .text(friendly(name))])
    }

    private var chart: some View {
        HStack(spacing: 6) {
            ZStack(alignment: .trailing) {
                Text(100.0.percent()).hidden()  // the widest label sets the width
                GeometryReader { box in
                    ForEach([0.0, 50, 75, 100], id: \.self) { Text($0.percent()).fixedSize().frame(width: box.size.width, alignment: .trailing).position(x: box.size.width / 2, y: height($0)) }
                }
            }.fixedSize(horizontal: true, vertical: false).accessibilityHidden(true)
            GeometryReader { box in
                let width = box.size.width
                ZStack(alignment: .topLeading) {
                    plot(width)
                    EventRail(groups: range.groups(moments, width), range: range, width: width, foot: { moment in
                        nearest(samples, moment.date).map { height(moment.kind == .memory ? $0.memoryPercent ?? $0.cpu : $0.cpu) } ?? height(0)
                    }, open: open)
                }
            }
        }
    }

    private func plot(_ width: Double) -> some View {
        ZStack(alignment: .topLeading) {
            StoryLines(samples: samples, range: range).equatable().frame(height: Self.plot).offset(y: rail)
            ForEach(range.gaps(samples), id: \.self) { gap in
                let size = width * (gap.upperBound - gap.lowerBound)
                GapBand().frame(width: size, height: Self.plot).position(x: width * gap.lowerBound + size / 2, y: rail + Self.plot / 2)
            }
            if let selected { cursor(selected, width) }
            ForEach(range.ticks, id: \.self) { date in
                let x = width * range.share(date)
                Path { $0.move(to: CGPoint(x: x, y: height(0))); $0.addLine(to: CGPoint(x: x, y: height(0) + 4)) }.stroke(Ink.calm, lineWidth: 1)
                if x > 18 && x < width - 18 { Text(clock(date)).fixedSize().position(x: x, y: height(0) + 12) }
            }
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            var date: Date?
            if case .active(let point) = phase { date = nearest(samples, range.start.addingTimeInterval(point.x / max(1, width) * range.duration))?.date }
            if scrub.date != date { scrub.date = date }
        }
        .accessibilityElement().accessibilityLabel(L("chart.label")).accessibilityAddTraits(.isImage)
        .accessibilityValue((selected ?? samples.last).map { L("chart.value", ["cpu": .text($0.cpu.percent()), "memory": .text($0.memoryPercent?.percent() ?? "—"), "time": .text(clock($0.date))]) } ?? L("chart.empty"))
        .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
    }

    private func cursor(_ sample: Sample, _ width: Double) -> some View {
        let x = width * range.share(sample.date)
        return ZStack {
            Path { $0.move(to: CGPoint(x: x, y: rail)); $0.addLine(to: CGPoint(x: x, y: rail + Self.plot)) }.stroke(.primary.opacity(0.6), lineWidth: 1)
            if let memory = sample.memoryPercent { Circle().fill(Ink.memory).frame(width: 7, height: 7).position(x: x, y: height(memory)) }
            Circle().fill(Ink.cpu).frame(width: 8, height: 8).position(x: x, y: height(sample.cpu))
        }
    }
}

private extension Sample {
    var level: Level {
        if pressure >= 4 { return .critical }
        if cpu >= 90 { return .high }
        return cpu >= 75 || pressure >= 2 ? .caution : .good
    }
}

private extension Level {
    // Trouble also reaches below the baseline, so it shows without colour and when CPU is low.
    var root: Double {
        switch self {
        case .waiting, .good: return 0
        case .caution: return 3
        case .high: return 6
        case .critical: return 9
        }
    }
}

private let roots = 9.0  // room below the baseline for the deepest one

// Every five-minute column of one level, as a single shape.
private struct Columns: Shape {
    let heights: [Int: Double]  // column to share of the plot
    let count: Int
    let root: Double
    func path(in rect: CGRect) -> Path {
        let step = rect.width / Double(max(1, count)), plot = rect.height - roots
        var path = Path()
        for (column, share) in heights {
            let top = max(2, plot * share)
            // Whole pixels on a Retina display, so thin columns keep their full colour.
            let left = (2 * step * Double(column)).rounded() / 2, width = max(0.5, (2 * step * 0.72).rounded() / 2)
            path.addRect(CGRect(x: rect.minX + left, y: rect.minY + plot - top, width: width, height: top + root))
        }
        return path
    }
}

private struct DayColumns: View, Equatable {
    let samples: [Sample]
    let day: DateInterval
    static func == (a: Self, b: Self) -> Bool { a.day == b.day && a.samples.count == b.samples.count && a.samples.last?.date == b.samples.last?.date }

    // A reading holds until the next one, unless the next one is missing. The busiest reading in a column wins.
    private func columns(_ count: Int) -> [Level: [Int: Double]] {
        var found = [Int: Sample]()
        func column(_ date: Date) -> Int { min(count - 1, max(0, Int(date.timeIntervalSince(day.start) / 300))) }
        for (i, sample) in samples.enumerated() {
            let first = column(sample.date), next = i + 1 < samples.count ? samples[i + 1].date : sample.date
            let last = next.timeIntervalSince(sample.date) <= missing ? max(first, column(next) - 1) : first
            for c in first...last where found[c].map({ ($0.level.root, $0.cpu) < (sample.level.root, sample.cpu) }) ?? true { found[c] = sample }
        }
        return found.reduce(into: [:]) { $0[$1.value.level, default: [:]][$1.key] = $1.value.cpu / 100 }
    }

    var body: some View {
        let count = Int(day.duration / 300), levels = columns(count)
        ZStack {
            ForEach([Level.good, .caution, .high, .critical], id: \.self) { level in
                if let heights = levels[level] { Columns(heights: heights, count: count, root: level.root).fill(level.ink) }
            }
        }
    }
}

// The whole day from midnight to midnight. Height is the CPU share and fill is the level.
struct DayStrip: View {
    let samples: [Sample]  // of this day
    let moments: [Moment]
    let day: DateInterval
    let now: Date
    @ObservedObject var scrub: Scrub
    let open: (Int) -> Void
    private static let plot = 60.0, inset = 18.0  // the inset leaves room to centre the first and last hour

    private var selected: Sample? { scrub.date.flatMap { date in samples.first { $0.date == date } } }
    private var past: DateInterval { DateInterval(start: day.start, end: min(day.end, max(day.start, now))) }
    private var rail: Double { moments.isEmpty ? 8 : 30 }
    private var base: Double { rail + Self.plot }

    private func step(_ offset: Int) {
        guard let index = samples.firstIndex(where: { $0.date == (selected ?? samples.last)?.date }) else { return }
        scrub.date = samples[min(samples.count - 1, max(0, index + offset))].date
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { box in
                let width = box.size.width
                ZStack(alignment: .topLeading) {
                    strip(width)
                    EventRail(groups: day.groups(moments, width), range: day, width: width, foot: { moment in
                        base - Self.plot * (nearest(samples, moment.date).map { abs($0.date.timeIntervalSince(moment.date)) <= missing ? $0.cpu / 100 : 0 } ?? 0)
                    }, open: open)
                }
            }.padding(.horizontal, Self.inset).frame(height: base + roots + 18)
            legend
        }.font(.subheadline).monospacedDigit().foregroundStyle(Ink.quiet)
    }

    private func strip(_ width: Double) -> some View {
        let today = width * day.share(past.end)
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 3).fill(Ink.surface).frame(width: max(0, width - today), height: Self.plot).offset(x: today, y: rail)
            DayColumns(samples: samples, day: day).equatable().frame(height: Self.plot + roots).offset(y: rail)
            ForEach(past.gaps(samples), id: \.self) { gap in
                let size = today * (gap.upperBound - gap.lowerBound)
                GapBand().frame(width: size, height: Self.plot).position(x: today * gap.lowerBound + size / 2, y: rail + Self.plot / 2)
            }
            Path { $0.move(to: CGPoint(x: 0, y: base)); $0.addLine(to: CGPoint(x: width, y: base)) }.stroke(Ink.calm, lineWidth: 1)
            ForEach(0..<5) { i in
                let x = width * Double(i) / 4
                Path { $0.move(to: CGPoint(x: x, y: base)); $0.addLine(to: CGPoint(x: x, y: base + 11)) }.stroke(Ink.calm, lineWidth: 1)
                Text(clock(day.start.addingTimeInterval(day.duration * Double(i) / 4))).fixedSize().position(x: x, y: base + 19)
            }
            if let selected {
                let x = width * day.share(selected.date)
                Path { $0.move(to: CGPoint(x: x, y: rail - 4)); $0.addLine(to: CGPoint(x: x, y: base + roots)) }.stroke(.primary, lineWidth: 1.5)
            }
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            var found: Date?
            if case .active(let point) = phase {
                let date = day.start.addingTimeInterval(point.x / max(1, width) * day.duration)
                found = nearest(samples, date).flatMap { abs($0.date.timeIntervalSince(date)) <= missing ? $0.date : nil }
            }
            if scrub.date != found { scrub.date = found }
        }
        .accessibilityElement().accessibilityLabel(L("today.strip.label")).accessibilityAddTraits(.isImage)
        .accessibilityValue((selected ?? samples.last).map { L("day.value", ["level": .text(L("level.\($0.level)")), "cpu": .text($0.cpu.percent()), "time": .text(clock($0.date))]) } ?? L("chart.empty"))
        .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
    }

    private var legend: some View {
        let levels = Set(samples.map(\.level))
        return Keys {
            ForEach([Level.good, .caution, .high, .critical].filter(levels.contains), id: \.self) { level in
                Key(label: L("level.\(level)")) { Rectangle().fill(level.ink).frame(width: 5, height: 6 + level.root) }
            }
            if !past.gaps(samples).isEmpty { Key(label: L("chart.gap")) { Stripes().stroke(Ink.calm, lineWidth: 1).clipped().frame(width: 12, height: 10) } }
        }
    }
}
