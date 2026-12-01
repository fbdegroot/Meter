import AppKit
import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }

    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                           green: CGFloat((value >> 8) & 0xFF) / 255,
                           blue: CGFloat(value & 0xFF) / 255,
                           alpha: 1)
        })
    }
}

enum Palette {
    static let window = Color.adaptive(0xFBFBFC, 0x1C1C1E)
    static let card = Color.adaptive(0xFFFFFF, 0x252527)
    static let cardBorder = Color.adaptive(0xE6E6EA, 0x363639)
    static let divider = Color.adaptive(0xF0F0F3, 0x313134)
    static let track = Color.adaptive(0xF0F1F4, 0x363639)

    static let blue = Color.adaptive(0x1F5BD6, 0x4C82F0)
    static let blueMid = Color.adaptive(0x6E95EC, 0x86A7F0)
    static let navy = Color.adaptive(0x2B3448, 0xB3BDD3)
    static let blueLight = Color.adaptive(0xC9D6F6, 0x3B4E7D)
    static let free = Color.adaptive(0xECEEF3, 0x3A3A3E)
    static let gray = Color.adaptive(0xC5CAD4, 0x5A5F6B)

    static let orange = Color.adaptive(0xD9731F, 0xF08C3A)
    static let orangeText = Color.adaptive(0x9A4A0B, 0xF5A462)
    static let orangeSoft = Color.adaptive(0xFCEFE3, 0x3B2A1B)
    static let green = Color.adaptive(0x2E9E5B, 0x3DBB6E)
    static let greenText = Color.adaptive(0x22774A, 0x6CD497)
    static let greenSoft = Color.adaptive(0xE9F5EE, 0x1C3426)
    static let red = Color.adaptive(0xC8372D, 0xF06A5F)
    static let redText = Color.adaptive(0xA12A22, 0xF58C83)
    static let redSoft = Color.adaptive(0xFBE9E7, 0x3D201D)
}

enum Level {
    case good, attention, alarm

    var color: Color {
        switch self {
        case .good: Palette.green
        case .attention: Palette.orange
        case .alarm: Palette.red
        }
    }

    var text: Color {
        switch self {
        case .good: Palette.greenText
        case .attention: Palette.orangeText
        case .alarm: Palette.redText
        }
    }

    var soft: Color {
        switch self {
        case .good: Palette.greenSoft
        case .attention: Palette.orangeSoft
        case .alarm: Palette.redSoft
        }
    }
}

enum Fmt {
    static let locale = Locale(identifier: "nl_NL")

    static func number(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(digits)).locale(locale))
    }

    /// Geheugen telt in machten van 1024, zoals macOS het toont.
    static func memory(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824
        // Vanaf 1000 MB al in GB, anders staat er "1.004 MB".
        if gb >= 1000.0 / 1024 { return number(gb, digits: gb >= 100 ? 0 : 1) + " GB" }
        return number(Double(bytes) / 1_048_576, digits: 0) + " MB"
    }

    /// Schijfruimte telt in machten van 1000, zoals Finder het toont.
    static func disk(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1e9
        if gb >= 10 { return number(gb, digits: 0) + " GB" }
        if gb >= 1 { return number(gb, digits: 1) + " GB" }
        return number(Double(bytes) / 1e6, digits: 0) + " MB"
    }

    static func percent(_ fraction: Double, digits: Int = 0) -> String {
        number(fraction * 100, digits: digits) + "%"
    }

    static func cores(_ cores: Double) -> String {
        number(cores, digits: 1)
    }

    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour().minute().locale(locale))
    }
}

// MARK: Bouwstenen

struct CardBackground: ViewModifier {
    var padding: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(Palette.card, in: .rect(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.cardBorder)
            }
    }
}

extension View {
    func card(padding: CGFloat = 20) -> some View {
        modifier(CardBackground(padding: padding))
    }
}

extension EnvironmentValues {
    /// Zonder ScrollView, want ImageRenderer tekent de inhoud van een ScrollView niet.
    @Entry var rendersWithoutScrolling = false
}

struct Page<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.rendersWithoutScrolling) private var withoutScrolling

    var body: some View {
        if withoutScrolling {
            stack.fixedSize(horizontal: false, vertical: true).background(Palette.window)
        } else {
            ScrollView { stack }.background(Palette.window)
        }
    }

    private var stack: some View {
        VStack(alignment: .leading, spacing: 20) {
            content
        }
        .padding(.horizontal, 28)
        .padding(.top, 22)
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PageHeader<Trailing: View>: View {
    let title: String
    let subtitle: AttributedString
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .bottom, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: 26, weight: .bold))
                    .tracking(-0.4)
                Text(subtitle)
                    .font(.system(size: 15))
                    .foregroundStyle(.primary.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            trailing
        }
    }
}

struct HeaderStat: View {
    let label: String
    let value: String
    var detail: String?
    var tint: Color = .primary

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(tint)
                if let detail {
                    Text(detail)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
        }
    }
}

struct StatusPill: View {
    let level: Level
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(level.color).frame(width: 6, height: 6)
            Text(text)
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(level.text)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(level.soft, in: Capsule())
    }
}

struct Segment: Identifiable {
    let id: String
    let value: Double
    let color: Color
}

struct StackedBar: View {
    let segments: [Segment]
    var height: CGFloat = 10
    var spacing: CGFloat = 2
    var radius: CGFloat?

    var body: some View {
        GeometryReader { geometry in
            let visible = segments.filter { $0.value > 0 }
            let total = visible.reduce(0) { $0 + $1.value }
            let width = geometry.size.width - spacing * CGFloat(max(visible.count - 1, 0))
            HStack(spacing: spacing) {
                ForEach(visible) { segment in
                    Rectangle()
                        .fill(segment.color)
                        .frame(width: total > 0 ? max(1, width * segment.value / total) : 0)
                }
            }
        }
        .frame(height: height)
        .clipShape(.rect(cornerRadius: radius ?? height / 2))
    }
}

struct MeterBar: View {
    let fraction: Double
    let color: Color
    var height: CGFloat = 6

    var body: some View {
        Capsule()
            .fill(Palette.track)
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    Capsule()
                        .fill(color)
                        .frame(width: geometry.size.width * min(max(fraction, 0), 1))
                }
            }
            .frame(height: height)
    }
}

struct LegendRow: View {
    let color: Color
    let name: String
    let value: String

    var body: some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(.primary.opacity(0.08)) }
                .frame(width: 8, height: 8)
            Text(name)
            Spacer(minLength: 4)
            Text(value)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 12))
    }
}

struct Footnote: View {
    let text: AttributedString

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Rectangle().fill(Palette.divider).frame(height: 1)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct CardTitle: View {
    let title: String
    var detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 15, weight: .semibold))
            Spacer(minLength: 12)
            if let detail {
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }
}

@MainActor
final class IconCache {
    static let shared = IconCache()
    private var icons: [String: NSImage] = [:]

    func icon(for path: String) -> NSImage {
        if let icon = icons[path] { return icon }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icons[path] = icon
        return icon
    }
}

struct AppIcon: View {
    let path: String
    var size: CGFloat = 20

    var body: some View {
        Image(nsImage: IconCache.shared.icon(for: path))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}

extension AttributedString {
    /// Tekst met **vet** erin.
    init(bold text: String) {
        self = (try? AttributedString(markdown: text)) ?? AttributedString(text)
    }
}
