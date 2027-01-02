import SwiftUI

// No tint while there is nothing to do, a stronger one with trouble, and a solid colour only when critical.
private struct Band: ViewModifier {
    let level: Level
    @Environment(\.colorScheme) private var scheme

    private var fill: Color {
        switch level {
        case .waiting, .good: return .clear
        case .caution: return level.ink.opacity(0.17)
        case .high: return level.ink.opacity(0.22)
        case .critical: return Ink.pair(0xB3261E, 0x9C2019)
        }
    }

    func body(content: Content) -> some View {
        content.environment(\.colorScheme, level == .critical ? .dark : scheme).background(fill)
    }
}

extension View {
    func band(_ level: Level) -> some View { modifier(Band(level: level)) }
}

// Fixed frame, moving path: a change of height redraws one shape and never lays out the panel again.
private struct Bar: Shape {
    var share: Double
    var animatableData: Double { get { share } set { share = newValue } }
    func path(in rect: CGRect) -> Path {
        let height = rect.height * share
        return Path(roundedRect: CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height), cornerRadius: rect.width / 2)
    }
}

// The state of the Mac in words, beside the menu bar icon drawn large. Place it on a band of the same level.
struct Hero: View {
    let level: Level
    let headline: String
    let evidence: String
    let advice: String?

    var body: some View {
        HStack(alignment: .center, spacing: Gap.edge) {
            VStack(alignment: .leading, spacing: 2) {
                Text(headline).font(.system(size: 24, weight: .bold, design: .rounded)).accessibilityAddTraits(.isHeader)
                Text(evidence).font(.body.weight(.medium))
                if let advice { Text(advice).font(.callout).padding(.top, 2) }
            }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 5) {
                ForEach(level.bars.indices, id: \.self) { Bar(share: level.bars[$0]).frame(width: 11) }
            }
            .foregroundStyle(level == .critical ? .white : level.ink).frame(height: 48)
            .animation(.easeOut(duration: 0.25), value: level)
            .help(L("level.\(level)")).accessibilityElement().accessibilityLabel(L("level.\(level)")).accessibilityAddTraits(.isImage)
        }
    }
}

// The same state in one line, for the top of every other tab. Place it on a band of the same level.
struct StatusStrip: View {
    let level: Level
    let headline: String
    var body: some View {
        HStack(spacing: Gap.small) {
            Bars(heights: level.bars).fill(level == .critical ? .white : level.ink).frame(width: 19, height: 16)
                .help(L("level.\(level)")).accessibilityElement().accessibilityLabel(L("level.\(level)")).accessibilityAddTraits(.isImage)
            Text(headline).font(.headline).lineLimit(1).truncationMode(.tail).help(headline).accessibilityAddTraits(.isHeader)
        }.frame(minHeight: 24)
    }
}

extension Tab {
    var symbol: String {
        switch self {
        case .overview: return "waveform"
        case .apps: return "square.grid.2x2"
        case .today: return "calendar"
        case .network: return "network"
        case .mac: return "laptopcomputer"
        }
    }
}

// Symbol above label leaves room for long names, which a segmented control does not. The badge counts what needs a look today.
struct TabBar: View {
    @Binding var tab: Tab
    let badge: Int
    var body: some View {
        HStack(spacing: 2) {
            ForEach(Tab.allCases, id: \.self) { item in
                let count = item == .today ? badge : 0
                Button { tab = item } label: {
                    VStack(spacing: 2) {
                        Image(systemName: item.symbol).font(.system(size: 14, weight: .medium)).frame(height: 17)
                            .overlay(alignment: .topLeading) {
                                if count > 0 {
                                    Text("\(count)").font(.system(size: 11, weight: .bold)).foregroundStyle(Color(nsColor: .windowBackgroundColor)).padding(.horizontal, 4)
                                        .background(Level.caution.ink, in: Capsule()).fixedSize().offset(x: 14, y: -4)
                                }
                            }
                        Text(item.title).font(.subheadline.weight(tab == item ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.9)
                    }
                    .foregroundStyle(tab == item ? Color.primary : Ink.quiet)
                    .padding(.vertical, 5).frame(maxWidth: .infinity)
                    .background(tab == item ? Ink.track : .clear, in: RoundedRectangle(cornerRadius: Corner.row)).contentShape(Rectangle())
                }
                .buttonStyle(RowButtonStyle(outset: 0)).accessibilityLabel(item.title).accessibilityAddTraits(tab == item ? .isSelected : [])
                .accessibilityValue(count > 0 ? L("tab.badge", ["count": .count(count)]) : "")
            }
        }
    }
}
