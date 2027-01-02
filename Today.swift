import SwiftUI

extension Timeline {
    // Time under heavy load. A reading counts until the next one, for five minutes at most, so sleep and gaps add nothing.
    // The name is given only when one process was the busiest for at least half of that time.
    func busy(until end: Date, above limit: Double = 75) -> (minutes: Int, name: String?) {
        var total = 0.0, names = [String: Double]()
        for (index, sample) in samples.enumerated() where sample.cpu >= limit {
            let next = index + 1 < samples.count ? samples[index + 1].date : end
            let seconds = min(300, max(0, next.timeIntervalSince(sample.date)))
            total += seconds
            if let name = processReadings(sample.top).first?.name { names[name, default: 0] += seconds }
        }
        let main = names.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }
        return (Int((total / 60).rounded()), main.flatMap { $0.value > 0 && $0.value * 2 >= total ? $0.key : nil })
    }

    // Readings further away than this say nothing about the moment.
    func reading(near date: Date) -> Sample? {
        samples.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
            .flatMap { abs($0.date.timeIntervalSince(date)) <= 720 ? $0 : nil }
    }

    // The day in one or two short sentences.
    func story(until now: Date) -> [Phrase] {
        guard !samples.isEmpty else { return [Phrase("today.waiting")] }
        let load = busy(until: now)
        var result = [Phrase]()
        switch load.minutes {
        case 0:
            // One app can be busy for long without loading the whole Mac. The event below tells that story.
            if !incidents.contains(where: { $0.kind == .cpu }) { result.append(Phrase("today.quiet")) }
        case ..<90: result.append(Phrase("today.busy.minutes", ["count": .count(load.minutes)]))
        default:
            let hours = (Double(load.minutes) / 30).rounded() / 2
            result.append(Phrase("today.busy.hours", ["hours": .number(hours, hours == hours.rounded() ? 0 : 1)]))
        }
        if load.minutes > 0, let name = load.name { result.append(Phrase("today.busy.mostly", ["name": .text(friendly(name))])) }
        if stalls > 0 { result.append(Phrase("today.freezes", ["count": .count(stalls)])) }
        return result
    }
}

struct TodayView: View {
    @ObservedObject var data: DashboardData
    private var timeline: Timeline { data.timeline }
    private var day: DateInterval { Calendar.current.dateInterval(of: .day, for: data.now)! }

    var body: some View {
        ScrollViewReader { page in
            VStack(alignment: .leading, spacing: Gap.edge) {
                VStack(alignment: .leading, spacing: Gap.hair) {
                    Text(data.now.formatted(Date.FormatStyle().weekday(.wide).day().month(.wide), in: .current)).font(.headline).accessibilityAddTraits(.isHeader)
                    Text(timeline.story(until: data.now).map(\.text).joined(separator: " ")).fixedSize(horizontal: false, vertical: true)
                }
                if !timeline.samples.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        DayStrip(samples: timeline.samples, moments: timeline.moments, day: day, now: data.now, scrub: data.scrub) { data.focusedEvent = $0 }
                        ScrubLine(samples: timeline.samples, scrub: data.scrub)
                    }
                    figures
                }
                events
                if !timeline.growth.isEmpty { growth }
                if !timeline.peaks.isEmpty { peaks }
                if timeline.verified + timeline.unconfirmed > 0 { fixes }
                checks
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.snappy(duration: 0.2), value: data.focusedEvent)
            .onAppear { if let id = data.focusedEvent { page.scrollTo(id, anchor: .center) } }
            .onChange(of: data.focusedEvent) { _, id in if let id { withAnimation(.snappy(duration: 0.25)) { page.scrollTo(id) } } }
        }
    }

    private func heading(_ key: String) -> some View { Text(L(key)).font(.headline).accessibilityAddTraits(.isHeader) }

    private var again: some View {
        Button(L(data.refreshing ? "growth.checking" : "growth.check"), action: data.refresh).disabled(data.refreshing)
    }

    private var growth: some View {
        let rows = timeline.growth.values.sorted {
            let a = $0.identity.map(data.monitoring.contains) == true, b = $1.identity.map(data.monitoring.contains) == true
            if a != b { return a }
            return $0.date == $1.date ? $0.increase > $1.increase : $0.date > $1.date
        }
        return VStack(alignment: .leading, spacing: Gap.small) {
            HStack { heading("today.growth"); Spacer(); again }
            Text(L("today.growth.note")).font(.subheadline).foregroundStyle(Ink.quiet).fixedSize(horizontal: false, vertical: true)
            ForEach(rows, id: \.pid) { item in
                GrowthCard(item: item, data: data, panel: data.panel(item))
                    .overlay { if data.focusedEvent == -Int(item.pid) { RoundedRectangle(cornerRadius: Corner.card).strokeBorder(.primary.opacity(0.35)) } }
                    .id(-Int(item.pid))  // the same number as its mark on the day strip
            }
        }
    }

    private var events: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading("today.events")
            if timeline.incidents.isEmpty { Text(L("today.events.none")).foregroundStyle(Ink.quiet) }
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(timeline.incidents) { incident in
                    let open = data.focusedEvent == incident.id
                    VStack(alignment: .leading, spacing: 0) {
                        Button { data.focusedEvent = open ? nil : incident.id } label: {
                            EventRow(incident: incident, selected: open, last: open || incident.id == timeline.incidents.last?.id).contentShape(Rectangle())
                        }.buttonStyle(RowButtonStyle()).accessibilityValue(L(open ? "network.expanded" : "network.collapsed"))
                        if open { context(incident).padding(.leading, 30).padding(.vertical, 6) }
                    }.id(incident.id)
                }
            }
        }
    }

    // What the Mac was doing around an event. It describes the moment and does not claim a cause.
    private func context(_ incident: Incident) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let sample = incident.date.flatMap(timeline.reading) {
                Text(L("today.nearest", ["time": .text(clock(sample.date)), "cpu": .text(sample.cpu.percent()), "memory": .text(sample.memory.map(size) ?? "—")]))
                let top = processReadings(sample.top).prefix(3).map { friendly($0.name) + " " + portion($0.cpu) }.joined(separator: ", ")
                if !top.isEmpty { Text(L("today.nearest.top", ["top": .text(top)])) }
                if sample.pressure >= 2 { Text(L("today.pressure")) }
            } else { Text(L("today.nearest.none")) }
        }.font(.callout).foregroundStyle(Ink.quiet).fixedSize(horizontal: false, vertical: true)
    }

    private func size(_ gigabytes: Double) -> String { amount(gigabytes * 1_073_741_824) }
    private func portion(_ logged: Double) -> String { share(logged).percent(share(logged) < 10 ? 1 : 0) }

    private var figures: some View {
        HStack(alignment: .top) {
            figure("today.peakCPU", timeline.samples.map(\.cpu).max().map { $0.percent() })
            figure("today.peakMemory", timeline.samples.compactMap(\.memory).max().map(size))
        }
    }

    private var peaks: some View {
        let top = timeline.peaks.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(5)
        return VStack(alignment: .leading, spacing: Gap.small) {
            heading("today.peakApps")
            ForEach(top, id: \.key) { item in
                HStack(spacing: Gap.medium) {
                    Text(friendly(item.key)).lineLimit(1).truncationMode(.middle).frame(width: 170, alignment: .leading).help(explanation(item.key) ?? friendly(item.key))
                    Meter(scale: .share(share(item.value) / 100), color: Ink.cpu).accessibilityHidden(true)
                    Text(portion(item.value)).monospacedDigit().frame(width: 56, alignment: .trailing)
                }.accessibilityElement(children: .combine)
            }
            Text(L("today.shareNote")).font(.subheadline).foregroundStyle(Ink.quiet).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func figure(_ key: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L(key)).font(.subheadline).foregroundStyle(Ink.quiet)
            Text(value ?? "—").font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private var fixes: some View {
        let done = timeline.verified, open = timeline.unconfirmed
        let parts = [done > 0 ? L("today.fixes.confirmed", ["count": .count(done)]) : nil, open > 0 ? L("today.fixes.unconfirmed", ["count": .count(open)]) : nil].compactMap { $0 }
        return HStack(alignment: .firstTextBaseline) {
            heading("today.fixes")
            Spacer()
            Text(parts.joined(separator: " · "))
        }
    }

    // The header and Overview say what to do about a failure. This only records which checks failed.
    @ViewBuilder private var checks: some View {
        let failed = data.checks.filter(\.failed)
        if !failed.isEmpty {
            VStack(alignment: .leading, spacing: 6) { ForEach(failed, id: \.name) { Notice(text: $0.phrase.text) } }
        }
    }
}
