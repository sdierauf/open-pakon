import SwiftUI
import AppKit

public enum BrutalTheme {
    public static let paper = Color(hex: 0xF4F1EA)
    public static let surface = Color.white
    public static let surface2 = Color(hex: 0xF9F6F0)
    public static let ink = Color(hex: 0x1A1918)
    public static let muted = Color(hex: 0x57554F)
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
        .foregroundColor(BrutalTheme.ink)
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

public struct BrutalButtonStyle: ButtonStyle {
    public let kind: BrutalButtonStyleKind
    public let disabled: Bool

    public init(kind: BrutalButtonStyleKind, disabled: Bool) {
        self.kind = kind
        self.disabled = disabled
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

    public func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && !disabled
        let shift: CGFloat = pressed ? 1.5 : 0
        let shadowOffset: CGFloat = disabled ? 0 : (pressed ? 0.5 : 2)

        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(disabled ? BrutalTheme.muted : fgColor)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(disabled ? BrutalTheme.surface2 : bgColor)
            .overlay(
                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                    .stroke(disabled ? BrutalTheme.tab : BrutalTheme.ink, lineWidth: BrutalTheme.borderWidth)
            )
            .background(
                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                    .fill(disabled ? Color.clear : BrutalTheme.ink)
                    .offset(x: shadowOffset, y: shadowOffset)
            )
            .offset(x: shift, y: shift)
            .contentShape(Rectangle())
            .transaction { $0.animation = nil }
    }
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

    public var body: some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
        }
        .buttonStyle(BrutalButtonStyle(kind: kind, disabled: disabled))
        .disabled(disabled)
    }
}

public struct BrutalSegmentedControl<Option: Hashable>: View {
    public let options: [(Option, String)]
    @Binding public var selection: Option
    public let compact: Bool

    public init(options: [(Option, String)], selection: Binding<Option>, compact: Bool = false) {
        self.options = options
        self._selection = selection
        self.compact = compact
    }

    public var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { idx, item in
                let isSelected = selection == item.0
                Button {
                    selection = item.0
                } label: {
                    Text(item.1)
                        .font(.system(size: compact ? 11 : 12, weight: .semibold))
                        .foregroundColor(BrutalTheme.ink)
                        .lineLimit(1)
                        .padding(.horizontal, compact ? 8 : 11)
                        .padding(.vertical, compact ? 5 : 6)
                        .frame(maxWidth: .infinity)
                        .background(isSelected ? BrutalTheme.accent : BrutalTheme.surface)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .transaction { $0.animation = nil }

                if idx + 1 < options.count {
                    Rectangle()
                        .fill(BrutalTheme.ink)
                        .frame(width: 1.5)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .clipShape(RoundedRectangle(cornerRadius: BrutalTheme.radius))
        .overlay(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .stroke(BrutalTheme.ink, lineWidth: BrutalTheme.borderWidth)
        )
        .background(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .fill(BrutalTheme.ink)
                .offset(x: 2, y: 2)
        )
    }
}

public struct BrutalCheckbox: View {
    public let title: String
    public let subtitle: String?
    @Binding public var isOn: Bool

    public init(_ title: String, subtitle: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
    }

    public var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(isOn ? BrutalTheme.accent : BrutalTheme.surface)
                        .frame(width: 16, height: 16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(BrutalTheme.ink, lineWidth: 2)
                        )
                    if isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .black))
                            .foregroundColor(BrutalTheme.ink)
                    }
                }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(BrutalTheme.ink)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(BrutalTheme.muted)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .transaction { $0.animation = nil }
    }
}

public struct BrutalTextField: View {
    public let placeholder: String
    @Binding public var text: String

    public init(_ placeholder: String, text: Binding<String>) {
        self.placeholder = placeholder
        self._text = text
    }

    public var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 12, design: .monospaced))
            .foregroundColor(BrutalTheme.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(BrutalTheme.surface)
            .overlay(
                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                    .stroke(BrutalTheme.ink, lineWidth: BrutalTheme.borderWidth)
            )
            .preferredColorScheme(.light)
    }
}

public struct StatusDot: View {
    public let color: Color
    public let pulsing: Bool

    public init(color: Color, pulsing: Bool = false) {
        self.color = color
        self.pulsing = pulsing
    }

    public var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .overlay(Circle().stroke(BrutalTheme.ink, lineWidth: 1.5))
            .overlay(
                Circle()
                    .stroke(pulsing ? color.opacity(0.55) : Color.clear, lineWidth: 3)
                    .frame(width: 13, height: 13)
            )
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
                .foregroundColor(BrutalTheme.ink)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(BrutalTheme.surface2)
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(BrutalTheme.ink, lineWidth: 1))
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(BrutalTheme.muted)
        }
    }
}
