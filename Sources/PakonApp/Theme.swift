import SwiftUI
import AppKit

public enum BrutalTheme {
    public static let paper = Color(hex: 0xF4F1EA)
    public static let surface = Color.white
    public static let surface2 = Color(hex: 0xF9F6F0)
    public static let ink = Color(hex: 0x1A1918)
    public static let muted = Color(hex: 0x666666)
    public static let accent = Color(hex: 0xFFB500)
    public static let ok = Color(hex: 0x059669)
    public static let warn = Color(hex: 0xEA580C)
    public static let danger = Color(hex: 0xE32636)
    public static let tab = Color(hex: 0x9A968E)

    public static let borderWidth: CGFloat = 2
    public static let radius: CGFloat = 4
}

public extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

public struct BrutalCard<Content: View>: View {
    public let title: String?
    public let padding: CGFloat
    @ViewBuilder public let content: () -> Content

    public init(_ title: String? = nil, padding: CGFloat = 14, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.padding = padding
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title.uppercased())
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundColor(BrutalTheme.muted)
            }
            content()
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BrutalTheme.surface)
        .overlay(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .stroke(BrutalTheme.ink, lineWidth: BrutalTheme.borderWidth)
        )
        .background(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .fill(BrutalTheme.ink)
                .offset(x: 3, y: 3)
        )
    }
}

public enum BrutalButtonStyleKind {
    case normal
    case primary
    case danger
    case ghost
}

public struct BrutalButton: View {
    public let title: String
    public let kind: BrutalButtonStyleKind
    public let disabled: Bool
    public let action: () -> Void

    public init(_ title: String, kind: BrutalButtonStyleKind = .normal, disabled: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.kind = kind
        self.disabled = disabled
        self.action = action
    }

    private var bgColor: Color {
        switch kind {
        case .normal: return BrutalTheme.surface
        case .primary: return BrutalTheme.accent
        case .danger: return BrutalTheme.danger
        case .ghost: return BrutalTheme.surface2
        }
    }

    private var fgColor: Color {
        switch kind {
        case .danger: return .white
        default: return BrutalTheme.ink
        }
    }

    public var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(disabled ? BrutalTheme.muted : fgColor)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(disabled ? BrutalTheme.surface2 : bgColor)
                .overlay(
                    RoundedRectangle(cornerRadius: BrutalTheme.radius)
                        .stroke(BrutalTheme.ink, lineWidth: BrutalTheme.borderWidth)
                )
                .background(
                    RoundedRectangle(cornerRadius: BrutalTheme.radius)
                        .fill(disabled ? Color.clear : BrutalTheme.ink)
                        .offset(x: 2, y: 2)
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

@MainActor
private final class PulsePhase: ObservableObject {
    @Published var phase = false
}

public struct StatusDot: View {
    public let color: Color
    public let pulsing: Bool
    @StateObject private var anim = PulsePhase()

    public init(color: Color, pulsing: Bool = false) {
        self.color = color
        self.pulsing = pulsing
    }

    public var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .overlay(Circle().stroke(BrutalTheme.ink, lineWidth: 1))
            .opacity(pulsing ? (anim.phase ? 0.35 : 1.0) : 1.0)
            .onAppear {
                if pulsing {
                    withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
                        anim.phase = true
                    }
                }
            }
    }
}

public struct BrutalProgressBar: View {
    public let fraction: Double
    public let label: String

    public init(fraction: Double, label: String) {
        self.fraction = min(max(fraction, 0.0), 1.0)
        self.label = label
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
                Spacer()
                Text("\(Int((fraction * 100).rounded()))%")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(BrutalTheme.surface2)
                    Rectangle()
                        .fill(BrutalTheme.accent)
                        .frame(width: max(0, geo.size.width * fraction))
                }
            }
            .frame(height: 12)
            .overlay(Rectangle().stroke(BrutalTheme.ink, lineWidth: 2))
        }
    }
}

public struct KeyHintChip: View {
    public let key: String
    public let label: String

    public init(_ key: String, _ label: String) {
        self.key = key
        self.label = label
    }

    public var body: some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(BrutalTheme.surface2)
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(BrutalTheme.ink, lineWidth: 1))
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(BrutalTheme.muted)
        }
    }
}
