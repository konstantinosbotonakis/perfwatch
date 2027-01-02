import SwiftUI

// Every colour has a light and a dark value, checked on the panel, on cards and on the tinted bands:
// small text keeps at least 4.5:1 and marks at least 3:1.
enum Ink {
    static let quiet = pair(0x4E4E54, 0xBDBDC4)   // small text; the system secondary colour is only about 4:1
    static let calm = pair(0x6E6E74, 0x9C9CA3)    // marks with nothing to report
    static let cpu = pair(0x1463D8, 0x62A8FF)
    static let memory = pair(0x64748A, 0x93A4BC)
    static let surface = Color.primary.opacity(0.055)
    static let track = Color.primary.opacity(0.10)

    static func pair(_ light: Int, _ dark: Int) -> Color {
        func color(_ hex: Int) -> NSColor {
            NSColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color(dark) : color(light) })
    }
}

enum Gap { static let hair = 4.0, small = 8.0, medium = 12.0, edge = 16.0 }
enum Corner { static let row = 7.0, card = 10.0 }

// Level colours are for marks and fills. Text on a tint stays in the primary or quiet colour.
extension Level {
    var ink: Color {
        switch self {
        case .waiting: return Ink.pair(0x6A6A70, 0x9A9AA1)
        case .good: return Ink.pair(0x12803F, 0x45CE80)
        case .caution: return Ink.pair(0x9A5A00, 0xFFC247)
        case .high: return Ink.pair(0xBE3D0B, 0xFF9C66)
        case .critical: return Ink.pair(0xC42820, 0xFF857B)
        }
    }

    // The same five heights as the menu bar icon, as a share of its height.
    var bars: [CGFloat] {
        switch self {
        case .waiting: return [0.29, 0.29, 0.29, 0.29, 0.29]
        case .good: return [0.41, 0.71, 0.94, 0.71, 0.41]
        case .caution: return [0.35, 0.47, 0.65, 0.82, 1]
        case .high: return [0.94, 0.94, 0.94, 0.94, 0.94]
        case .critical: return [1, 0.47, 1, 0.47, 1]
        }
    }
}

struct Bars: Shape {
    let heights: [CGFloat]
    func path(in rect: CGRect) -> Path {
        let step = rect.width / CGFloat(heights.count), width = step * 0.72
        var path = Path()
        for (i, height) in heights.enumerated() {
            let bar = CGRect(x: rect.minX + step * (CGFloat(i) + 0.14), y: rect.midY - rect.height * height / 2, width: width, height: rect.height * height)
            path.addRoundedRect(in: bar, cornerSize: CGSize(width: width / 2, height: width / 2))
        }
        return path
    }
}

// The menu bar icon, used wherever a severity is shown. Always place it next to words that say the same.
struct LevelMark: View {
    let level: Level
    var width = 19.0
    var body: some View { Bars(heights: level.bars).fill(level.ink).frame(width: width, height: width * 16 / 19).accessibilityHidden(true) }
}
