import SwiftUI
import PakonCoreBase

public struct ThemePalette: Equatable, Sendable {
    public let paper: Color
    public let surface: Color
    public let surface2: Color
    public let ink: Color
    public let muted: Color
    public let accent: Color
    public let accentInk: Color
    public let ok: Color
    public let warn: Color
    public let danger: Color
    public let dangerInk: Color
    public let tab: Color
    public let border: Color
    public let shadow: Color
    public let isDark: Bool

    public init(
        paper: Color,
        surface: Color,
        surface2: Color,
        ink: Color,
        muted: Color,
        accent: Color,
        accentInk: Color,
        ok: Color,
        warn: Color,
        danger: Color,
        dangerInk: Color,
        tab: Color,
        border: Color,
        shadow: Color,
        isDark: Bool
    ) {
        self.paper = paper
        self.surface = surface
        self.surface2 = surface2
        self.ink = ink
        self.muted = muted
        self.accent = accent
        self.accentInk = accentInk
        self.ok = ok
        self.warn = warn
        self.danger = danger
        self.dangerInk = dangerInk
        self.tab = tab
        self.border = border
        self.shadow = shadow
        self.isDark = isDark
    }
}

public struct ThemePaletteKey: EnvironmentKey {
    public static let defaultValue: ThemePalette = BrutalTheme.palette(for: .kodak)
}

public extension EnvironmentValues {
    var brutalPalette: ThemePalette {
        get { self[ThemePaletteKey.self] }
        set { self[ThemePaletteKey.self] = newValue }
    }
}

public enum BrutalTheme {
    public static func palette(for theme: AppTheme) -> ThemePalette {
        switch theme {
        case .kodak:
            return ThemePalette(
                paper: Color(hex: 0xF4F1EA),
                surface: Color(hex: 0xFFFFFF),
                surface2: Color(hex: 0xF9F6F0),
                ink: Color(hex: 0x1A1918),
                muted: Color(hex: 0x57554F),
                accent: Color(hex: 0xFFB500),
                accentInk: Color(hex: 0x1A1918),
                ok: Color(hex: 0x059669),
                warn: Color(hex: 0xEA580C),
                danger: Color(hex: 0xE32636),
                dangerInk: Color(hex: 0xFFFFFF),
                tab: Color(hex: 0x9A968E),
                border: Color(hex: 0x1A1918),
                shadow: Color(hex: 0x1A1918),
                isDark: false
            )
        case .fuji:
            return ThemePalette(
                paper: Color(hex: 0xE7ECE9),
                surface: Color(hex: 0xF7FAF8),
                surface2: Color(hex: 0xEDF3EF),
                ink: Color(hex: 0x121B16),
                muted: Color(hex: 0x485A50),
                accent: Color(hex: 0x00854D),
                accentInk: Color(hex: 0xFFFFFF),
                ok: Color(hex: 0x059669),
                warn: Color(hex: 0xD97706),
                danger: Color(hex: 0xD62828),
                dangerInk: Color(hex: 0xFFFFFF),
                tab: Color(hex: 0x8A9C92),
                border: Color(hex: 0x16261E),
                shadow: Color(hex: 0x16261E),
                isDark: false
            )
        case .noritsu:
            return ThemePalette(
                paper: Color(hex: 0x161A20),
                surface: Color(hex: 0x1F252E),
                surface2: Color(hex: 0x28303B),
                ink: Color(hex: 0xE8EEF5),
                muted: Color(hex: 0x94A3B8),
                accent: Color(hex: 0x22B8CF),
                accentInk: Color(hex: 0x0A1418),
                ok: Color(hex: 0x34D399),
                warn: Color(hex: 0xF59E0B),
                danger: Color(hex: 0xDC2626),
                dangerInk: Color(hex: 0xFFFFFF),
                tab: Color(hex: 0x556275),
                border: Color(hex: 0x3E4A59),
                shadow: Color(hex: 0x080A0D),
                isDark: true
            )
        case .windowsXP:
            return ThemePalette(
                paper: Color(hex: 0xECE9D8),
                surface: Color(hex: 0xFFFFFF),
                surface2: Color(hex: 0xF5F3EA),
                ink: Color(hex: 0x111827),
                muted: Color(hex: 0x4B5563),
                accent: Color(hex: 0x0054E3),
                accentInk: Color(hex: 0xFFFFFF),
                ok: Color(hex: 0x2E9E36),
                warn: Color(hex: 0xE07A00),
                danger: Color(hex: 0xD12C2C),
                dangerInk: Color(hex: 0xFFFFFF),
                tab: Color(hex: 0x8A94A6),
                border: Color(hex: 0x003C74),
                shadow: Color(hex: 0x003C74),
                isDark: false
            )
        case .ilford:
            return ThemePalette(
                paper: Color(hex: 0x131314),
                surface: Color(hex: 0x1D1D20),
                surface2: Color(hex: 0x27272B),
                ink: Color(hex: 0xF2F2F3),
                muted: Color(hex: 0x9B9BA3),
                accent: Color(hex: 0xE4E4E7),
                accentInk: Color(hex: 0x131314),
                ok: Color(hex: 0x4ADE80),
                warn: Color(hex: 0xF59E0B),
                danger: Color(hex: 0xD92B2B),
                dangerInk: Color(hex: 0xFFFFFF),
                tab: Color(hex: 0x5A5A62),
                border: Color(hex: 0x45454C),
                shadow: Color(hex: 0x060607),
                isDark: true
            )
        case .cinestill:
            return ThemePalette(
                paper: Color(hex: 0x10131A),
                surface: Color(hex: 0x181D28),
                surface2: Color(hex: 0x212836),
                ink: Color(hex: 0xEDF1F7),
                muted: Color(hex: 0x94A0B8),
                accent: Color(hex: 0xD43139),
                accentInk: Color(hex: 0xFFFFFF),
                ok: Color(hex: 0x34D399),
                warn: Color(hex: 0xF59E0B),
                danger: Color(hex: 0xD62828),
                dangerInk: Color(hex: 0xFFFFFF),
                tab: Color(hex: 0x535E75),
                border: Color(hex: 0x3B455C),
                shadow: Color(hex: 0x06080C),
                isDark: true
            )
        }
    }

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
    @Environment(\.brutalPalette) private var palette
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
                    .foregroundColor(palette.muted)
            }
            content()
        }
        .foregroundColor(palette.ink)
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface)
        .overlay(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .stroke(palette.border, lineWidth: BrutalTheme.borderWidth)
        )
        .background(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .fill(palette.shadow)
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

private struct BrutalButtonStyleBody: View {
    @Environment(\.brutalPalette) private var palette
    let configuration: ButtonStyleConfiguration
    let kind: BrutalButtonStyleKind
    let disabled: Bool

    private var bgColor: Color {
        switch kind {
        case .normal: return palette.surface
        case .primary: return palette.accent
        case .danger: return palette.danger
        case .ghost: return palette.surface2
        }
    }

    private var fgColor: Color {
        switch kind {
        case .primary: return palette.accentInk
        case .danger: return palette.dangerInk
        default: return palette.ink
        }
    }

    var body: some View {
        let pressed = configuration.isPressed && !disabled
        let shift: CGFloat = pressed ? 1.5 : 0
        let shadowOffset: CGFloat = disabled ? 0 : (pressed ? 0.5 : 2)

        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(disabled ? palette.muted : fgColor)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(disabled ? palette.surface2 : bgColor)
            .overlay(
                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                    .stroke(disabled ? palette.tab : palette.border, lineWidth: BrutalTheme.borderWidth)
            )
            .background(
                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                    .fill(disabled ? Color.clear : palette.shadow)
                    .offset(x: shadowOffset, y: shadowOffset)
            )
            .offset(x: shift, y: shift)
            .contentShape(Rectangle())
            .transaction { $0.animation = nil }
    }
}

public struct BrutalButtonStyle: ButtonStyle {
    public let kind: BrutalButtonStyleKind
    public let disabled: Bool

    public init(kind: BrutalButtonStyleKind, disabled: Bool) {
        self.kind = kind
        self.disabled = disabled
    }

    public func makeBody(configuration: Configuration) -> some View {
        BrutalButtonStyleBody(configuration: configuration, kind: kind, disabled: disabled)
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
    @Environment(\.brutalPalette) private var palette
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
                        .foregroundColor(isSelected ? palette.accentInk : palette.ink)
                        .lineLimit(1)
                        .padding(.horizontal, compact ? 8 : 11)
                        .padding(.vertical, compact ? 5 : 6)
                        .frame(maxWidth: .infinity)
                        .background(isSelected ? palette.accent : palette.surface)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .transaction { $0.animation = nil }

                if idx + 1 < options.count {
                    Rectangle()
                        .fill(palette.border)
                        .frame(width: 1.5)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .clipShape(RoundedRectangle(cornerRadius: BrutalTheme.radius))
        .overlay(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .stroke(palette.border, lineWidth: BrutalTheme.borderWidth)
        )
        .background(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .fill(palette.shadow)
                .offset(x: 2, y: 2)
        )
    }
}

public struct BrutalCheckbox: View {
    @Environment(\.brutalPalette) private var palette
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
                        .fill(isOn ? palette.accent : palette.surface)
                        .frame(width: 16, height: 16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(palette.border, lineWidth: 2)
                        )
                    if isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .black))
                            .foregroundColor(palette.accentInk)
                    }
                }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(palette.ink)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(palette.muted)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .transaction { $0.animation = nil }
    }
}

public struct BrutalTextField: View {
    @Environment(\.brutalPalette) private var palette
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
            .foregroundColor(palette.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(palette.surface)
            .overlay(
                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                    .stroke(palette.border, lineWidth: BrutalTheme.borderWidth)
            )
            .preferredColorScheme(palette.isDark ? .dark : .light)
    }
}

public struct StatusDot: View {
    @Environment(\.brutalPalette) private var palette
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
            .overlay(Circle().stroke(palette.border, lineWidth: 1.5))
            .overlay(
                Circle()
                    .stroke(pulsing ? color.opacity(0.55) : Color.clear, lineWidth: 3)
                    .frame(width: 13, height: 13)
            )
    }
}

public struct BrutalProgressBar: View {
    @Environment(\.brutalPalette) private var palette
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
                    .foregroundColor(palette.ink)
                Spacer()
                Text("\(Int((fraction * 100).rounded()))%")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(palette.ink)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(palette.surface2)
                    Rectangle()
                        .fill(palette.accent)
                        .frame(width: max(0, geo.size.width * fraction))
                }
            }
            .frame(height: 12)
            .overlay(Rectangle().stroke(palette.border, lineWidth: 2))
        }
    }
}

public struct KeyHintChip: View {
    @Environment(\.brutalPalette) private var palette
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
                .foregroundColor(palette.ink)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(palette.surface2)
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(palette.border, lineWidth: 1))
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(palette.muted)
                .lineLimit(1)
                .fixedSize()
        }
    }
}

private final class BipolarSliderDragState: ObservableObject {
    @Published var isDragging = false
}

/// Dark-mode-immune brutalist slider supporting both centered bipolar tracks and unipolar ranges.
public struct BrutalBipolarSlider: View {
    @Environment(\.brutalPalette) private var palette
    @Binding public var value: Double
    public let range: ClosedRange<Double>
    public let step: Double?
    public let isBipolar: Bool
    public let isMixed: Bool
    public let accentColor: Color?
    public let negativeColor: Color?
    public let onEditingChanged: ((Bool) -> Void)?
    public let onReset: (() -> Void)?

    @StateObject private var dragState = BipolarSliderDragState()

    private let trackHeight: CGFloat = 8
    private let thumbWidth: CGFloat = 10
    private let thumbHeight: CGFloat = 16

    public init(
        value: Binding<Double>,
        range: ClosedRange<Double> = -50...50,
        step: Double? = nil,
        isBipolar: Bool = true,
        isMixed: Bool = false,
        accentColor: Color? = nil,
        negativeColor: Color? = nil,
        onEditingChanged: ((Bool) -> Void)? = nil,
        onReset: (() -> Void)? = nil
    ) {
        self._value = value
        self.range = range
        self.step = step
        self.isBipolar = isBipolar
        self.isMixed = isMixed
        self.accentColor = accentColor
        self.negativeColor = negativeColor
        self.onEditingChanged = onEditingChanged
        self.onReset = onReset
    }

    public init<I: BinaryInteger>(
        value: Binding<I>,
        range: ClosedRange<I> = -50...50,
        step: I = 1,
        isBipolar: Bool = true,
        isMixed: Bool = false,
        accentColor: Color? = nil,
        negativeColor: Color? = nil,
        onEditingChanged: ((Bool) -> Void)? = nil,
        onReset: (() -> Void)? = nil
    ) {
        let lower = Double(range.lowerBound)
        let upper = Double(range.upperBound)
        let stepDouble = Double(max(1, Int(step)))
        self._value = Binding(
            get: { Double(value.wrappedValue) },
            set: { newVal in
                let snapped = (newVal / stepDouble).rounded() * stepDouble
                let clamped = min(max(I(snapped.rounded()), range.lowerBound), range.upperBound)
                if clamped != value.wrappedValue {
                    value.wrappedValue = clamped
                }
            }
        )
        self.range = lower...upper
        self.step = stepDouble
        self.isBipolar = isBipolar
        self.isMixed = isMixed
        self.accentColor = accentColor
        self.negativeColor = negativeColor
        self.onEditingChanged = onEditingChanged
        self.onReset = onReset
    }

    public var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let span = range.upperBound - range.lowerBound
            let clamped = min(max(value, range.lowerBound), range.upperBound)
            let fraction: CGFloat = span > 0 ? CGFloat((clamped - range.lowerBound) / span) : 0
            let thumbHalf = thumbWidth / 2
            let usableWidth = max(1, width - thumbWidth)
            let thumbCenterX = thumbHalf + fraction * usableWidth
            let zeroFraction: CGFloat = span > 0 ? min(max(CGFloat((0 - range.lowerBound) / span), 0), 1) : 0.5
            let originX: CGFloat = isBipolar ? (thumbHalf + zeroFraction * usableWidth) : 0
            let fillMinX = min(originX, thumbCenterX)
            let fillMaxX = max(originX, thumbCenterX)
            let fillWidth = max(0, fillMaxX - fillMinX)

            let resolvedPositive = accentColor ?? palette.accent
            let resolvedNegative = negativeColor ?? resolvedPositive
            let activeFillColor = (isBipolar && clamped < 0) ? resolvedNegative : resolvedPositive

            ZStack(alignment: .leading) {
                // Track + fill / mixed indicator
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(palette.surface2)

                    if !isMixed {
                        Rectangle()
                            .fill(activeFillColor)
                            .frame(width: fillWidth, height: trackHeight)
                            .offset(x: fillMinX)
                    } else {
                        Path { path in
                            let y = trackHeight / 2
                            path.move(to: CGPoint(x: 4, y: y))
                            path.addLine(to: CGPoint(x: max(4, width - 4), y: y))
                        }
                        .stroke(palette.muted, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                    }
                }
                .frame(width: width, height: trackHeight)
                .clipShape(RoundedRectangle(cornerRadius: 2))
                .overlay(
                    RoundedRectangle(cornerRadius: 2)
                        .stroke(palette.border, lineWidth: 1.5)
                )

                // Center zero-tick mark for bipolar sliders
                if isBipolar {
                    Rectangle()
                        .fill(palette.ink)
                        .frame(width: 1, height: trackHeight + 6)
                        .position(x: originX, y: height / 2)
                }

                // Thumb
                RoundedRectangle(cornerRadius: 2)
                    .fill(thumbFillColor(activeColor: activeFillColor))
                    .frame(width: thumbWidth, height: thumbHeight)
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .stroke(palette.border, lineWidth: 1.5)
                    )
                    .position(x: thumbCenterX, y: height / 2)
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if !dragState.isDragging {
                            dragState.isDragging = true
                            onEditingChanged?(true)
                        }
                        updateValue(at: gesture.location.x, width: width)
                    }
                    .onEnded { _ in
                        dragState.isDragging = false
                        onEditingChanged?(false)
                    }
            )
            .simultaneousGesture(
                TapGesture(count: 2)
                    .onEnded {
                        dragState.isDragging = false
                        onReset?()
                    }
            )
            .transaction { $0.animation = nil }
        }
        .frame(height: 22)
    }

    private func thumbFillColor(activeColor: Color) -> Color {
        if dragState.isDragging {
            return activeColor
        }
        return isMixed ? palette.surface : palette.ink
    }

    private func updateValue(at x: CGFloat, width: CGFloat) {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return }
        let thumbHalf = thumbWidth / 2
        let usableWidth = max(1, width - thumbWidth)
        let fraction = min(max((x - thumbHalf) / usableWidth, 0), 1)
        var next = range.lowerBound + Double(fraction) * span
        if let step, step > 0 {
            next = (next / step).rounded() * step
        }
        let clamped = min(max(next, range.lowerBound), range.upperBound)
        if clamped != value {
            value = clamped
        }
    }
}

/// RGB + Luma histogram view rendered in SwiftUI Canvas with explicit Brutalist framing and clip indicators.
public struct BrutalHistogramView: View {
    @Environment(\.brutalPalette) private var palette
    public let r: [Float]
    public let g: [Float]
    public let b: [Float]
    public let luma: [Float]
    public let clippedLowPct: Double
    public let clippedHighPct: Double
    public let height: CGFloat

    private static let redColor = Color(red: 0.82, green: 0.18, blue: 0.15)
    private static let greenColor = Color(red: 0.16, green: 0.62, blue: 0.28)
    private static let blueColor = Color(red: 0.18, green: 0.38, blue: 0.82)

    public init(
        r: [Float],
        g: [Float],
        b: [Float],
        luma: [Float],
        clippedLowPct: Double = 0,
        clippedHighPct: Double = 0,
        height: CGFloat = 78
    ) {
        self.r = r
        self.g = g
        self.b = b
        self.luma = luma
        self.clippedLowPct = clippedLowPct
        self.clippedHighPct = clippedHighPct
        self.height = height
    }

    public var body: some View {
        Canvas { context, size in
            guard size.width > 1, size.height > 1 else { return }

            // Subtle quarter vertical guides
            for q in 1...3 {
                let x = size.width * CGFloat(q) / 4.0
                var grid = Path()
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(grid, with: .color(palette.ink.opacity(palette.isDark ? 0.14 : 0.08)), lineWidth: 1)
            }

            let scale = normalizationScale()
            let channels: [([Float], Color)] = [
                (r, Self.redColor),
                (g, Self.greenColor),
                (b, Self.blueColor)
            ]

            let channelOpacity = palette.isDark ? 0.40 : 0.28
            for (bins, color) in channels {
                if let path = fillPath(for: bins, in: size, scale: scale) {
                    context.fill(path, with: .color(color.opacity(channelOpacity)))
                }
            }

            if let lumaPath = strokePath(for: luma, in: size, scale: scale) {
                context.stroke(
                    lumaPath,
                    with: .color(palette.ink),
                    style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round)
                )
            }
        }
        .frame(height: height)
        .background(palette.paper)
        .overlay(alignment: .top) {
            clippingOverlay
        }
        .overlay(
            Rectangle()
                .stroke(palette.border, lineWidth: 1)
        )
    }

    private var clippingOverlay: some View {
        let lowClipped = clippedLowPct > 0.5
        let highClipped = clippedHighPct > 0.5

        return HStack {
            HStack(spacing: 3) {
                Circle()
                    .fill(lowClipped ? Self.blueColor : palette.surface2)
                    .frame(width: 6, height: 6)
                    .overlay(Circle().stroke(palette.border, lineWidth: 1))
                Text("LO")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundColor(lowClipped ? palette.ink : palette.muted)
            }
            Spacer()
            HStack(spacing: 3) {
                Text("HI")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundColor(highClipped ? palette.ink : palette.muted)
                Circle()
                    .fill(highClipped ? palette.accent : palette.surface2)
                    .frame(width: 6, height: 6)
                    .overlay(Circle().stroke(palette.border, lineWidth: 1))
            }
        }
        .padding(.horizontal, 5)
        .padding(.top, 4)
        .allowsHitTesting(false)
    }

    private func normalizationScale() -> Float {
        var peak: Float = 0
        for series in [r, g, b, luma] {
            for val in series where val.isFinite && val > peak {
                peak = val
            }
        }
        return peak > 1.0 ? (1.0 / peak) : 1.0
    }

    private func strokePath(for bins: [Float], in size: CGSize, scale: Float) -> Path? {
        guard bins.count >= 2 else { return nil }
        let usableHeight = max(1, size.height - 4)
        let denom = CGFloat(bins.count - 1)
        var path = Path()
        for idx in bins.indices {
            let raw = bins[idx]
            let norm = raw.isFinite ? min(max(raw * scale, 0), 1) : 0
            let x = CGFloat(idx) / denom * size.width
            let y = size.height - CGFloat(norm) * usableHeight
            let pt = CGPoint(x: x, y: y)
            if idx == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        return path
    }

    private func fillPath(for bins: [Float], in size: CGSize, scale: Float) -> Path? {
        guard var path = strokePath(for: bins, in: size, scale: scale) else { return nil }
        path.addLine(to: CGPoint(x: size.width, y: size.height))
        path.addLine(to: CGPoint(x: 0, y: size.height))
        path.closeSubpath()
        return path
    }
}

/// Collapsible brutalist card with a clickable header, optional summary badge, and 1 pt hairline divider.
public struct BrutalDisclosureCard<Content: View>: View {
    @Environment(\.brutalPalette) private var palette
    public let title: String
    public let badge: String?
    public let padding: CGFloat
    @Binding public var isExpanded: Bool
    @ViewBuilder public let content: () -> Content

    public init(
        title: String,
        badge: String? = nil,
        padding: CGFloat = 10,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.badge = badge
        self.padding = padding
        self._isExpanded = isExpanded
        self.content = content
    }

    public init(
        _ title: String,
        badge: String? = nil,
        padding: CGFloat = 10,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            title: title,
            badge: badge,
            padding: padding,
            isExpanded: isExpanded,
            content: content
        )
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.ink)
                        .frame(width: 12, alignment: .center)
                    Text(title.uppercased())
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .tracking(0.8)
                        .foregroundColor(palette.muted)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let badge, !badge.isEmpty {
                        Text(badge)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.ink)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(palette.surface2)
                            .overlay(
                                RoundedRectangle(cornerRadius: 2)
                                    .stroke(palette.border, lineWidth: 1)
                            )
                    }
                }
                .padding(.horizontal, padding)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .transaction { $0.animation = nil }

            if isExpanded {
                Rectangle()
                    .fill(palette.border)
                    .frame(height: 1)

                content()
                    .padding(padding)
            }
        }
        .foregroundColor(palette.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface)
        .overlay(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .stroke(palette.border, lineWidth: BrutalTheme.borderWidth)
        )
        .background(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .fill(palette.shadow)
                .offset(x: 3, y: 3)
        )
    }
}

public struct BrutalPill: View {
    @Environment(\.brutalPalette) private var palette
    public let text: String
    public let accent: Bool

    public init(_ text: String, accent: Bool = false) {
        self.text = text
        self.accent = accent
    }

    public var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
            .foregroundColor(accent ? palette.accentInk : palette.ink)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(accent ? palette.accent : palette.surface2)
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(palette.border, lineWidth: 1))
    }
}

public struct BrutalCompactButton: View {
    @Environment(\.brutalPalette) private var palette
    public let title: String
    public let active: Bool
    public let disabled: Bool
    public let action: () -> Void

    public init(_ title: String, active: Bool = false, disabled: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.active = active
        self.disabled = disabled
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundColor(disabled ? palette.muted : (active ? palette.accentInk : palette.ink))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(disabled ? palette.surface2 : (active ? palette.accent : palette.surface))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(disabled ? palette.tab : palette.border, lineWidth: 1.5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .transaction { $0.animation = nil }
    }
}

public struct BrutalSectionCard<Content: View>: View {
    @Environment(\.brutalPalette) private var palette
    public let title: String
    @ViewBuilder public let content: () -> Content

    public init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .tracking(0.8)
                .foregroundColor(palette.muted)
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface)
        .overlay(RoundedRectangle(cornerRadius: BrutalTheme.radius).stroke(palette.border, lineWidth: 1.5))
    }
}
