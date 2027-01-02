import SwiftUI

// Charts are plain shapes. Redrawing the network graph in a Canvas held about 260 MB of graphics memory while it was open.
struct Plot: Shape {
    enum Kind { case line, area, dots(CGFloat) }
    let runs: [[CGPoint]]  // 0...1 on both axes, measured from the bottom left
    let kind: Kind

    func path(in rect: CGRect) -> Path {
        func place(_ p: CGPoint) -> CGPoint { CGPoint(x: rect.minX + p.x * rect.width, y: rect.maxY - p.y * rect.height) }
        var path = Path()
        for run in runs {
            guard let first = run.first, let last = run.last else { continue }
            switch kind {
            case .line: path.addLines(run.map(place))
            case .area where run.count > 1:
                path.addLines(([CGPoint(x: first.x, y: 0)] + run + [CGPoint(x: last.x, y: 0)]).map(place))
                path.closeSubpath()
            case .area: break
            case .dots(let size):
                let p = place(first)
                path.addEllipse(in: CGRect(x: p.x - size/2, y: p.y - size/2, width: size, height: size))
            }
        }
        return path
    }

    // Missing observations stay blank instead of being joined by a line.
    static func split(_ points: [CGPoint], gap: CGFloat) -> [[CGPoint]] {
        points.reduce(into: []) { runs, point in
            if let last = runs.last?.last, point.x - last.x <= gap { runs[runs.count - 1].append(point) }
            else { runs.append([point]) }
        }
    }
}

struct Series: View {
    let runs: [[CGPoint]]
    let color: Color
    var dash: [CGFloat] = []  // tells two lines apart without colour
    var body: some View {
        ZStack {
            Plot(runs: runs, kind: .area).fill(LinearGradient(colors: [color.opacity(0.22), color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
            Plot(runs: runs, kind: .line).stroke(color, style: StrokeStyle(lineWidth: 2, lineJoin: .round, dash: dash))
            Plot(runs: runs, kind: .dots(3)).fill(color)
        }
    }
}

struct GridLines: View {
    var body: some View {
        Plot(runs: (0...4).map { [CGPoint(x: 0, y: Double($0) / 4), CGPoint(x: 1, y: Double($0) / 4)] }, kind: .line)
            .stroke(.secondary.opacity(0.18), lineWidth: 0.8)
    }
}

// Coloured text on a light background is hard to read, so only the symbol has a colour.
struct Notice: View {
    let text: String
    var body: some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Level.caution.ink)
        }.font(.callout)
    }
}

// Everything that can be clicked reacts to the pointer in the same way.
struct RowButtonStyle: ButtonStyle {
    var corner = Corner.row
    var outset = 4.0
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration, corner: corner, outset: outset) }

    private final class Hover: ObservableObject { @Published var active = false }
    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        let corner: Double
        let outset: Double
        @StateObject private var hover = Hover()
        var body: some View {
            configuration.label.contentShape(Rectangle())
                .background(.primary.opacity(configuration.isPressed ? 0.12 : hover.active ? 0.06 : 0), in: RoundedRectangle(cornerRadius: corner).inset(by: -outset))
                .onHover { hover.active = $0 }
                .animation(.easeOut(duration: 0.12), value: hover.active)
        }
    }
}

// Words that lead somewhere, with the system's link colour and a target that is easy to hit.
struct LinkButton: View {
    let text: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) { Text(text); Image(systemName: "chevron.right").font(.caption.weight(.semibold)).accessibilityHidden(true) }.frame(minHeight: 24)
        }.buttonStyle(RowButtonStyle(outset: 0)).foregroundStyle(Color(nsColor: .linkColor))
    }
}

// When a button with the focus disappears, macOS moves the focus to the next control. Ours comes after that.
func soon(_ action: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: action) }

// The safe answer to a question. It takes the keyboard focus, which would otherwise jump past the question.
struct CancelButton: View {
    let action: () -> Void
    @FocusState private var focused: Bool
    var body: some View {
        Button(L("action.cancel"), action: action).keyboardShortcut(.cancelAction).focused($focused).background(Reveal()).onAppear { soon { focused = true } }
    }
}

// Scrolls to where it appears, so a question that opens below the fold is seen.
struct Reveal: NSViewRepresentable {
    final class Mark: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in  // after the layout
                guard let self else { return }
                self.scrollToVisible(self.bounds.insetBy(dx: 0, dy: -Gap.edge))
            }
        }
    }
    func makeNSView(context: Context) -> Mark { Mark() }
    func updateNSView(_ view: Mark, context: Context) {}
}

// The keyboard focus can move to a control below the fold, and the scroll view does not follow by itself.
struct FocusFollower: NSViewRepresentable {
    final class Watcher: NSView {
        private var watch: NSKeyValueObservation?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watch = window?.observe(\.firstResponder) { window, _ in
                DispatchQueue.main.async {
                    guard let view = window.firstResponder as? NSView, view !== window.contentView else { return }
                    view.scrollToVisible(view.bounds.insetBy(dx: 0, dy: -Gap.medium))
                }
            }
        }
    }
    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) {}
}

struct Meter: View {
    enum Scale { case steps(Int, of: Int), share(Double?) }  // no value draws no fill
    let scale: Scale
    let color: Color
    var body: some View {
        switch scale {
        case .steps(let on, let total):
            HStack(spacing: 3) { ForEach(0..<total, id: \.self) { Capsule().fill($0 < on ? color : Ink.track) } }.frame(height: 6)
        case .share(let value):
            GeometryReader { box in
                // Clipped to the track, so a small share looks small.
                Ink.track.overlay(alignment: .leading) { if let value { color.frame(width: max(1, box.size.width * min(1, max(0, value)))) } }.clipShape(Capsule())
            }.frame(height: 6)
        }
    }
}

// Label, value, scale and one short line that says what the value means.
struct Tile: View {
    let symbol: String
    let label: String
    let value: String
    let meaning: String
    let level: Level
    let scale: Meter.Scale
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                // In trouble the shape of the level takes the place of the symbol, so a long label keeps its room.
                if level == .good { Image(systemName: symbol).frame(width: 14) } else { LevelMark(level: level, width: 14) }
                Text(label).lineLimit(1).minimumScaleFactor(0.85)
            }.font(.subheadline).foregroundStyle(Ink.quiet).frame(height: 16)
            Text(value).font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Meter(scale: scale, color: level == .good ? Ink.calm : level.ink).accessibilityHidden(true)
            Text(meaning).font(.subheadline).foregroundStyle(Ink.quiet).fixedSize(horizontal: false, vertical: true)
        }
        .padding(Gap.small).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Ink.surface, in: RoundedRectangle(cornerRadius: Corner.card))
        .accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityValue([value, meaning, L("level.\(level)")].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

// One app with its share of the whole Mac as a short bar. The bars share one scale, so rows compare at a glance.
struct AppRow<Trailing: View>: View {
    let icon: NSImage?
    let name: String
    let count: Int
    let note: String?
    let share: Double
    let color: Color
    @ViewBuilder let trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Gap.small) {
                Group {
                    if let icon { Image(nsImage: icon).resizable() } else { Image(systemName: "gearshape").foregroundStyle(Ink.quiet) }
                }.frame(width: 22, height: 22).accessibilityHidden(true)
                Text(name).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(name + " · " + L("apps.processes", ["count": .count(count)]))
                Spacer(minLength: 0)
                Meter(scale: .share(share), color: color).frame(width: 44).accessibilityHidden(true)
                trailing
            }.frame(minHeight: 24)
            if let note { Text(note).font(.subheadline).foregroundStyle(Ink.quiet).fixedSize(horizontal: false, vertical: true).padding(.leading, 30) }
        }.monospacedDigit().padding(.vertical, 4)
    }
}

struct Card<Actions: View>: View {
    let level: Level
    let title: String
    let meta: String
    let detail: String
    @ViewBuilder let actions: Actions
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                LevelMark(level: level)
                Text(L("level.\(level)")).fontWeight(.semibold)
                Spacer(minLength: Gap.small)
                Text(meta).monospacedDigit()
            }.font(.subheadline).foregroundStyle(Ink.quiet)
            Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text(detail).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Gap.small) { actions }
        }
        .padding(Gap.medium).frame(maxWidth: .infinity, alignment: .leading)
        .background(level == .good || level == .waiting ? Ink.surface : level.ink.opacity(0.12), in: RoundedRectangle(cornerRadius: Corner.card))
        .overlay { if level == .high || level == .critical { RoundedRectangle(cornerRadius: Corner.card).strokeBorder(level.ink, lineWidth: level == .critical ? 2 : 1) } }
        .accessibilityElement(children: .contain)
    }
}

// One event in a list. Detail is absent when the title says everything.
struct EventRow: View {
    let incident: Incident
    let selected: Bool  // the event whose mark was clicked on a chart
    let last: Bool
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            EventMark(kind: incident.kind)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(alignment: .top) { if !last { Rectangle().fill(.primary.opacity(0.2)).frame(width: 1).padding(.top, 20).padding(.bottom, -12) } }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(incident.title.text).fontWeight(.semibold)
                    Spacer(minLength: Gap.small)
                    Text(incident.date.map(clock) ?? incident.time).font(.subheadline).foregroundStyle(Ink.quiet).monospacedDigit()
                    Image(systemName: selected ? "chevron.down" : "chevron.right").font(.caption).foregroundStyle(Ink.quiet).frame(width: 10)
                }
                if let detail = incident.detail { Text(detail.text).font(.callout).foregroundStyle(Ink.quiet).textSelection(.enabled) }
            }.padding(.top, 2)
        }
        .fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
        .background(selected ? Ink.track : .clear, in: RoundedRectangle(cornerRadius: Corner.row).inset(by: -4))
        .accessibilityElement(children: .combine).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
