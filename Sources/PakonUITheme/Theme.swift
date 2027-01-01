import SwiftUI
import AppKit
import PakonCoreBase

/// Lightweight `DynamicProperty` wrapper over `SwiftUI.State` that works without `SwiftUIMacros`
/// under standalone macOS 27 CommandLineTools while preserving full SwiftUI state storage & bindings.
@propertyWrapper
public struct ViewState<Value>: DynamicProperty {
    private var storage: SwiftUI.State<Value>
    public init(wrappedValue: Value) { self.storage = SwiftUI.State(wrappedValue: wrappedValue) }
    public var wrappedValue: Value {
        get { storage.wrappedValue }
        nonmutating set { storage.wrappedValue = newValue }
    }
    public var projectedValue: Binding<Value> { storage.projectedValue }
}

/// Lazy `DynamicProperty` wrapper for reference-type view state (`@Observable` stores, AppKit holders, etc.).
/// Evaluates its `@autoclosure` factory once per view identity via `StateObject` while declaring zero
/// `@Published` properties so `@Observable` preserves fine-grained property tracking with zero throwaway
/// heap allocations on parent re-renders.
@MainActor
@propertyWrapper
public struct LazyViewState<Value: AnyObject>: DynamicProperty {
    private final class Box: ObservableObject {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    @StateObject private var box: Box

    public init(wrappedValue thunk: @autoclosure @escaping () -> Value) {
        self._box = StateObject(wrappedValue: Box(thunk()))
    }

    public var wrappedValue: Value {
        box.value
    }
}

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
    public let dangerText: Color
    public let tab: Color
    public let border: Color
    public let shadow: Color
    public let stageHighlight: Color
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
        dangerText: Color? = nil,
        tab: Color,
        border: Color,
        shadow: Color,
        stageHighlight: Color? = nil,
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
        self.dangerText = dangerText ?? danger
        self.tab = tab
        self.border = border
        self.shadow = shadow
        self.stageHighlight = stageHighlight ?? accent
        self.isDark = isDark
    }
}

public struct ThemePaletteKey: EnvironmentKey {
    public static let defaultValue: ThemePalette = BrutalTheme.palette(for: .kodak)
}

public extension EnvironmentValues {
    // Note: SwiftUI's `@Entry` macro requires the Xcode `SwiftUIMacros` plugin, which is absent
    // in standalone CommandLineTools builds; explicit `EnvironmentKey` keeps `swift build` green.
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
                ok: Color(hex: 0x047857),
                warn: Color(hex: 0xB44306),
                danger: Color(hex: 0xC81E2E),
                dangerInk: Color(hex: 0xFFFFFF),
                dangerText: Color(hex: 0xC81E2E),
                tab: Color(hex: 0x78746D),
                border: Color(hex: 0x1A1918),
                shadow: Color(hex: 0x1A1918),
                stageHighlight: Color(hex: 0xFFB500),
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
                ok: Color(hex: 0x04724E),
                warn: Color(hex: 0xA65200),
                danger: Color(hex: 0xC22020),
                dangerInk: Color(hex: 0xFFFFFF),
                dangerText: Color(hex: 0xC22020),
                tab: Color(hex: 0x6B7D73),
                border: Color(hex: 0x16261E),
                shadow: Color(hex: 0x16261E),
                stageHighlight: Color(hex: 0x00A862),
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
                dangerText: Color(hex: 0xF87171),
                tab: Color(hex: 0x6F7E94),
                border: Color(hex: 0x6A7A90),
                shadow: Color(hex: 0x080A0D),
                stageHighlight: Color(hex: 0x22B8CF),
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
                ok: Color(hex: 0x1B7423),
                warn: Color(hex: 0x9E5100),
                danger: Color(hex: 0xC22222),
                dangerInk: Color(hex: 0xFFFFFF),
                dangerText: Color(hex: 0xC22222),
                tab: Color(hex: 0x6E788A),
                border: Color(hex: 0x003C74),
                shadow: Color(hex: 0x003C74),
                stageHighlight: Color(hex: 0x3B82F6),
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
                dangerText: Color(hex: 0xF87171),
                tab: Color(hex: 0x74747E),
                border: Color(hex: 0x70707A),
                shadow: Color(hex: 0x060607),
                stageHighlight: Color(hex: 0xE4E4E7),
                isDark: true
            )
        case .cinestill:
            return ThemePalette(
                paper: Color(hex: 0x10131A),
                surface: Color(hex: 0x181D28),
                surface2: Color(hex: 0x212836),
                ink: Color(hex: 0xEDF1F7),
                muted: Color(hex: 0x94A0B8),
                accent: Color(hex: 0xFF5A5F),
                accentInk: Color(hex: 0x10131A),
                ok: Color(hex: 0x34D399),
                warn: Color(hex: 0xF59E0B),
                danger: Color(hex: 0xB91C1C),
                dangerInk: Color(hex: 0xFFFFFF),
                dangerText: Color(hex: 0xF87171),
                tab: Color(hex: 0x6A7894),
                border: Color(hex: 0x64728E),
                shadow: Color(hex: 0x06080C),
                stageHighlight: Color(hex: 0xFF5A5F),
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

public struct BrutalDivider: View {
    @Environment(\.brutalPalette) private var palette
    public let axis: Axis
    public let thickness: CGFloat
    public let subtle: Bool

    public init(axis: Axis = .horizontal, thickness: CGFloat = 1.5, subtle: Bool = false) {
        self.axis = axis
        self.thickness = thickness
        self.subtle = subtle
    }

    public var body: some View {
        let color = subtle ? palette.tab : palette.border
        if axis == .horizontal {
            Rectangle()
                .fill(color)
                .frame(height: thickness)
                .frame(maxWidth: .infinity)
        } else {
            Rectangle()
                .fill(color)
                .frame(width: thickness)
        }
    }
}

public struct BrutalCard<Trailing: View, Content: View>: View {
    @Environment(\.brutalPalette) private var palette
    public let title: String?
    public let padding: CGFloat
    public let spacing: CGFloat
    public let shadowOffset: CGFloat
    @ViewBuilder public let trailing: () -> Trailing
    @ViewBuilder public let content: () -> Content

    public init(
        _ title: String? = nil,
        padding: CGFloat = 14,
        spacing: CGFloat = 10,
        shadowOffset: CGFloat = 3,
        @ViewBuilder trailing: @escaping () -> Trailing,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.padding = padding
        self.spacing = spacing
        self.shadowOffset = shadowOffset
        self.trailing = trailing
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            if let title {
                if Trailing.self == EmptyView.self {
                    Text(title.uppercased())
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .tracking(0.8)
                        .foregroundColor(palette.muted)
                } else {
                    HStack(spacing: 6) {
                        Text(title.uppercased())
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .tracking(0.8)
                            .foregroundColor(palette.muted)
                            .lineLimit(1)
                            .fixedSize()
                        Spacer(minLength: 4)
                        trailing()
                    }
                }
            }
            content()
        }
        .foregroundColor(palette.ink)
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .brutalChrome(shadowOffset: shadowOffset)
    }
}

public extension BrutalCard where Trailing == EmptyView {
    init(
        _ title: String? = nil,
        padding: CGFloat = 14,
        spacing: CGFloat = 10,
        shadowOffset: CGFloat = 3,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            title,
            padding: padding,
            spacing: spacing,
            shadowOffset: shadowOffset,
            trailing: { EmptyView() },
            content: content
        )
    }
}

public enum BrutalButtonStyleKind {
    case normal
    case primary
    case danger
    case ghost
}

@MainActor
private final class BrutalButtonClickNSView: NSView {
    var isEnabled: Bool = true
    var onPressedChange: ((Bool) -> Void)?
    var onTrigger: (() -> Void)?
    private(set) var isTracking: Bool = false
    private var trackingGen: UInt64 = 0
    nonisolated(unsafe) private var windowResignObserver: NSObjectProtocol?
    nonisolated(unsafe) private var appResignObserver: NSObjectProtocol?

    private static let releaseSlop: CGFloat = 8

    deinit {
        if let obs = windowResignObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = appResignObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func isAccessibilityElement() -> Bool {
        false
    }

    override func accessibilityChildren() -> [Any]? {
        nil
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        trackingGen &+= 1
        isTracking = true
        onPressedChange?(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isTracking else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let inside = bounds.insetBy(dx: -Self.releaseSlop, dy: -Self.releaseSlop).contains(pt)
        onPressedChange?(inside)
    }

    override func mouseUp(with event: NSEvent) {
        guard isTracking else { return }
        trackingGen &+= 1
        isTracking = false
        let pt = convert(event.locationInWindow, from: nil)
        let inside = bounds.insetBy(dx: -Self.releaseSlop, dy: -Self.releaseSlop).contains(pt)
        onPressedChange?(false)
        if inside && isEnabled {
            onTrigger?()
        }
    }

    func cancelTrackingAsync() {
        guard isTracking else { return }
        trackingGen &+= 1
        let gen = trackingGen
        isTracking = false
        DispatchQueue.main.async { [weak self] in
            guard let self, self.trackingGen == gen else { return }
            self.onPressedChange?(false)
        }
    }

    private func removeResignObservers() {
        if let obs = windowResignObserver {
            NotificationCenter.default.removeObserver(obs)
            windowResignObserver = nil
        }
        if let obs = appResignObserver {
            NotificationCenter.default.removeObserver(obs)
            appResignObserver = nil
        }
    }

    private func installResignObservers(for window: NSWindow?) {
        removeResignObservers()
        guard let window else { return }
        let nc = NotificationCenter.default
        windowResignObserver = nc.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.cancelTrackingAsync()
            }
        }
        appResignObserver = nc.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.cancelTrackingAsync()
            }
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            removeResignObservers()
            cancelTrackingAsync()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        installResignObservers(for: window)
    }
}

private struct BrutalButtonClickSurface: NSViewRepresentable {
    let isEnabled: Bool
    let identifier: String?
    let onPressedChange: (Bool) -> Void
    let onTrigger: () -> Void

    func makeNSView(context: Context) -> BrutalButtonClickNSView {
        let view = BrutalButtonClickNSView()
        view.isEnabled = isEnabled
        view.identifier = identifier.map { NSUserInterfaceItemIdentifier(rawValue: $0) }
        view.onPressedChange = onPressedChange
        view.onTrigger = onTrigger
        return view
    }

    func updateNSView(_ nsView: BrutalButtonClickNSView, context: Context) {
        nsView.isEnabled = isEnabled
        nsView.identifier = identifier.map { NSUserInterfaceItemIdentifier(rawValue: $0) }
        nsView.onPressedChange = onPressedChange
        nsView.onTrigger = onTrigger
        if !isEnabled {
            nsView.cancelTrackingAsync()
        }
    }
}

private struct BrutalButtonStyleBody: View {
    @Environment(\.brutalPalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @ViewState private var isPressed: Bool = false
    let configuration: PrimitiveButtonStyleConfiguration
    let kind: BrutalButtonStyleKind
    let disabled: Bool
    let identifier: String?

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
        let effectiveDisabled = disabled || !isEnabled
        let pressed = isPressed && !effectiveDisabled
        let shift: CGFloat = pressed ? 1.5 : 0
        let shadowOffset: CGFloat = effectiveDisabled ? 0 : (pressed ? 0.5 : 2)

        ZStack {
            configuration.label
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(effectiveDisabled ? palette.muted : fgColor)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background((effectiveDisabled ? palette.surface2 : bgColor).allowsHitTesting(false))
                .overlay(
                    RoundedRectangle(cornerRadius: BrutalTheme.radius)
                        .stroke(effectiveDisabled ? palette.tab : palette.border, lineWidth: BrutalTheme.borderWidth)
                        .allowsHitTesting(false)
                )
                .background(
                    RoundedRectangle(cornerRadius: BrutalTheme.radius)
                        .fill(effectiveDisabled ? Color.clear : palette.shadow)
                        .offset(x: shadowOffset, y: shadowOffset)
                        .allowsHitTesting(false)
                )
                .offset(x: shift, y: shift)
        }
        .contentShape(Rectangle())
        .overlay {
            BrutalButtonClickSurface(
                isEnabled: !effectiveDisabled,
                identifier: identifier,
                onPressedChange: { next in
                    if isPressed != next {
                        isPressed = next
                    }
                },
                onTrigger: {
                    configuration.trigger()
                }
            )
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            if !effectiveDisabled {
                configuration.trigger()
            }
        }
        .transaction { $0.animation = nil }
    }
}

public struct BrutalButtonStyle: PrimitiveButtonStyle {
    public let kind: BrutalButtonStyleKind
    public let disabled: Bool
    public let identifier: String?

    public init(kind: BrutalButtonStyleKind, disabled: Bool, identifier: String? = nil) {
        self.kind = kind
        self.disabled = disabled
        self.identifier = identifier
    }

    public func makeBody(configuration: Configuration) -> some View {
        BrutalButtonStyleBody(configuration: configuration, kind: kind, disabled: disabled, identifier: identifier)
    }
}

private struct OptionalAccessibilityIdentifierModifier: ViewModifier {
    let identifier: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let identifier, !identifier.isEmpty {
            content.accessibilityIdentifier(identifier)
        } else {
            content
        }
    }
}

public struct BrutalButton: View {
    public let title: String
    public let kind: BrutalButtonStyleKind
    public let disabled: Bool
    public let shortcut: KeyboardShortcut?
    public let identifier: String?
    public let action: () -> Void

    public init(
        _ title: String,
        kind: BrutalButtonStyleKind = .normal,
        disabled: Bool = false,
        shortcut: KeyboardShortcut? = nil,
        identifier: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.kind = kind
        self.disabled = disabled
        self.shortcut = shortcut
        self.identifier = identifier
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
        }
        .buttonStyle(BrutalButtonStyle(kind: kind, disabled: disabled, identifier: identifier))
        .disabled(disabled)
        .keyboardShortcut(shortcut)
        .modifier(OptionalAccessibilityIdentifierModifier(identifier: identifier))
    }
}

private struct BrutalNoDimButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

public struct BrutalSegmentedControl<Option: Hashable>: View {
    @Environment(\.brutalPalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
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
                let bg: Color = isEnabled
                    ? (isSelected ? palette.accent : palette.surface)
                    : (isSelected ? palette.accent.opacity(0.32) : palette.paper)
                let fg: Color = isEnabled
                    ? (isSelected ? palette.accentInk : palette.ink)
                    : (isSelected ? palette.ink : palette.muted.opacity(0.65))
                Button {
                    selection = item.0
                } label: {
                    Text(item.1)
                        .font(.system(size: compact ? 11 : 12, weight: isSelected ? .bold : .semibold))
                        .foregroundColor(fg)
                        .lineLimit(1)
                        .padding(.horizontal, compact ? 8 : 11)
                        .padding(.vertical, compact ? 5 : 6)
                        .frame(maxWidth: .infinity)
                        .background(bg)
                        .contentShape(Rectangle())
                }
                .buttonStyle(BrutalNoDimButtonStyle())
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .transaction { $0.animation = nil }

                if idx + 1 < options.count {
                    Rectangle()
                        .fill(isEnabled ? palette.border : palette.tab)
                        .frame(width: 1.5)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .clipShape(RoundedRectangle(cornerRadius: BrutalTheme.radius))
        .overlay(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .stroke(isEnabled ? palette.border : palette.tab, lineWidth: BrutalTheme.borderWidth)
        )
        .background(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .fill(isEnabled ? palette.shadow : Color.clear)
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
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "Checked" : "Unchecked")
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public let color: Color
    public let pulsing: Bool

    public init(color: Color, pulsing: Bool = false) {
        self.color = color
        self.pulsing = pulsing
    }

    public var body: some View {
        ZStack {
            if pulsing {
                Circle()
                    .stroke(color.opacity(reduceMotion ? 0.70 : 0.45), lineWidth: 2)
                    .frame(width: 13, height: 13)
            }
            Circle()
                .fill(color)
                .frame(width: 8.5, height: 8.5)
                .overlay(Circle().stroke(palette.border, lineWidth: 1.5))
        }
        .frame(width: 13, height: 13)
        .accessibilityHidden(true)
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
        let pct = Int((fraction * 100).rounded())
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(palette.ink)
                Spacer()
                Text("\(pct)%")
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(pct) percent")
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
    public let accessibilityLabel: String?
    public let onEditingChanged: ((Bool) -> Void)?
    public let onReset: (() -> Void)?

    @ViewState private var isDragging = false

    private let trackHeight: CGFloat = 7
    private let thumbWidth: CGFloat = 10
    private let thumbHeight: CGFloat = 15

    public init(
        value: Binding<Double>,
        range: ClosedRange<Double> = -50...50,
        step: Double? = nil,
        isBipolar: Bool = true,
        isMixed: Bool = false,
        accentColor: Color? = nil,
        negativeColor: Color? = nil,
        accessibilityLabel: String? = nil,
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
        self.accessibilityLabel = accessibilityLabel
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
        accessibilityLabel: String? = nil,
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
        self.accessibilityLabel = accessibilityLabel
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

                // High-contrast thumb (surface fill + thick ink frame so it never melts into dark/ink bars)
                RoundedRectangle(cornerRadius: 2)
                    .fill(thumbFillColor(activeColor: activeFillColor))
                    .frame(width: thumbWidth, height: thumbHeight)
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .stroke(palette.ink, lineWidth: 2)
                    )
                    .overlay(
                        Rectangle()
                            .fill(isDragging ? palette.surface : palette.ink)
                            .frame(width: 2, height: 7)
                    )
                    .position(x: thumbCenterX, y: height / 2)
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { gesture in
                        if !isDragging {
                            isDragging = true
                            onEditingChanged?(true)
                        }
                        updateValue(at: gesture.location.x, width: width)
                    }
                    .onEnded { _ in
                        if isDragging {
                            isDragging = false
                            onEditingChanged?(false)
                        }
                    }
            )
            .simultaneousGesture(
                TapGesture(count: 2)
                    .onEnded {
                        isDragging = false
                        onReset?()
                    }
                    .exclusively(before:
                        SpatialTapGesture(count: 1)
                            .onEnded { event in
                                onEditingChanged?(true)
                                updateValue(at: event.location.x, width: width)
                                onEditingChanged?(false)
                            }
                    )
            )
            .transaction { $0.animation = nil }
        }
        .frame(height: 18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel ?? "Slider")
        .accessibilityValue(isMixed ? "Mixed" : String(format: "%.1f", value))
        .accessibilityAdjustableAction { direction in
            let delta = max(step ?? 1.0, 0.5)
            onEditingChanged?(true)
            let next: Double
            switch direction {
            case .increment: next = min(range.upperBound, value + delta)
            case .decrement: next = max(range.lowerBound, value - delta)
            @unknown default: next = value
            }
            if next != value { value = next }
            onEditingChanged?(false)
        }
    }

    private func thumbFillColor(activeColor: Color) -> Color {
        if isDragging {
            return activeColor
        }
        return palette.surface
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

    private static let redColor = Color(red: 0.86, green: 0.22, blue: 0.18)
    private static let greenColor = Color(red: 0.18, green: 0.68, blue: 0.34)
    private static let blueLightColor = Color(red: 0.18, green: 0.38, blue: 0.82)
    private static let blueDarkColor = Color(red: 0.36, green: 0.58, blue: 1.0)

    public init(
        r: [Float],
        g: [Float],
        b: [Float],
        luma: [Float],
        clippedLowPct: Double = 0,
        clippedHighPct: Double = 0,
        height: CGFloat = 52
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
                context.stroke(grid, with: .color(palette.ink.opacity(palette.isDark ? 0.20 : 0.12)), lineWidth: 1)
            }

            let scale = normalizationScale()
            let blueColor = palette.isDark ? Self.blueDarkColor : Self.blueLightColor
            let channels: [([Float], Color)] = [
                (r, Self.redColor),
                (g, Self.greenColor),
                (b, blueColor)
            ]

            let channelOpacity = palette.isDark ? 0.44 : 0.30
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
            clippingDotsOverlay
        }
        .overlay(
            Rectangle()
                .stroke(palette.border, lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Histogram")
        .accessibilityValue(String(format: "Shadows clipped %.1f percent, highlights clipped %.1f percent", clippedLowPct, clippedHighPct))
    }

    private var clippingDotsOverlay: some View {
        let lowClipped = clippedLowPct > 0.5
        let highClipped = clippedHighPct > 0.5
        let blueColor = palette.isDark ? Self.blueDarkColor : Self.blueLightColor

        return HStack {
            if lowClipped {
                Circle()
                    .fill(blueColor)
                    .frame(width: 7, height: 7)
                    .overlay(Circle().stroke(palette.border, lineWidth: 1))
            }
            Spacer()
            if highClipped {
                Circle()
                    .fill(palette.dangerText)
                    .frame(width: 7, height: 7)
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
            .accessibilityLabel(title)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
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
        .brutalChrome()
    }
}

public struct BrutalChromeModifier: ViewModifier {
    @Environment(\.brutalPalette) private var palette
    public let fill: Color?
    public let border: Color?
    public let borderWidth: CGFloat
    public let cornerRadius: CGFloat
    public let shadowOffset: CGFloat

    public init(
        fill: Color? = nil,
        border: Color? = nil,
        borderWidth: CGFloat = BrutalTheme.borderWidth,
        cornerRadius: CGFloat = BrutalTheme.radius,
        shadowOffset: CGFloat = 3
    ) {
        self.fill = fill
        self.border = border
        self.borderWidth = borderWidth
        self.cornerRadius = cornerRadius
        self.shadowOffset = shadowOffset
    }

    public func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(fill ?? palette.surface)
                    .allowsHitTesting(false)
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(border ?? palette.border, lineWidth: borderWidth)
                    .allowsHitTesting(false)
            )
            .background(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(shadowOffset > 0 ? palette.shadow : Color.clear)
                    .offset(x: shadowOffset, y: shadowOffset)
                    .allowsHitTesting(false)
            )
    }
}

@MainActor
private final class HoverCursorState {
    private static weak var activeOwner: HoverCursorState?
    var isHovered = false

    func apply(_ cursor: NSCursor?) {
        if let cursor {
            cursor.set()
            Self.activeOwner = self
        } else {
            resetIfOwned()
        }
    }

    func resetIfOwned() {
        guard Self.activeOwner === self else { return }
        Self.activeOwner = nil
        NSCursor.arrow.set()
    }
}

public struct HoverCursorModifier: ViewModifier {
    public let cursor: NSCursor?
    @LazyViewState private var state = HoverCursorState()

    public init(cursor: NSCursor?) {
        self.cursor = cursor
    }

    public func body(content: Content) -> some View {
        content
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    state.isHovered = true
                    state.apply(cursor)
                case .ended:
                    state.isHovered = false
                    state.resetIfOwned()
                }
            }
            .onChange(of: cursor.map(ObjectIdentifier.init)) { _, _ in
                guard state.isHovered else { return }
                state.apply(cursor)
            }
            .onDisappear {
                state.isHovered = false
                state.resetIfOwned()
            }
    }
}

@MainActor
private final class LocalKeyMonitorHolder {
    nonisolated(unsafe) private var monitor: Any?
    private var activeMask: NSEvent.EventTypeMask?
    var handler: (NSEvent) -> NSEvent? = { $0 }

    var isActive: Bool { monitor != nil }

    func start(matching mask: NSEvent.EventTypeMask) {
        if monitor != nil && activeMask == mask { return }
        removeMonitorOnly()
        activeMask = mask
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self else { return event }
            return self.handler(event)
        }
    }

    func restartIfActive(matching mask: NSEvent.EventTypeMask) {
        guard monitor != nil else { return }
        start(matching: mask)
    }

    func stop() {
        removeMonitorOnly()
        handler = { $0 }
    }

    private func removeMonitorOnly() {
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
        activeMask = nil
    }

    deinit {
        if let m = monitor {
            NSEvent.removeMonitor(m)
        }
    }
}

public struct LocalKeyMonitorModifier: ViewModifier {
    @LazyViewState private var holder = LocalKeyMonitorHolder()
    public let matching: NSEvent.EventTypeMask
    public let handler: (NSEvent) -> NSEvent?

    public init(matching: NSEvent.EventTypeMask = .keyDown, handler: @escaping (NSEvent) -> NSEvent?) {
        self.matching = matching
        self.handler = handler
    }

    public func body(content: Content) -> some View {
        if holder.isActive {
            holder.handler = handler
        }
        return content
            .onAppear {
                holder.handler = handler
                holder.start(matching: matching)
            }
            .onChange(of: matching.rawValue) { _, _ in
                holder.restartIfActive(matching: matching)
            }
            .onDisappear {
                holder.stop()
            }
    }
}

public extension View {
    func brutalChrome(
        fill: Color? = nil,
        border: Color? = nil,
        borderWidth: CGFloat = BrutalTheme.borderWidth,
        cornerRadius: CGFloat = BrutalTheme.radius,
        shadowOffset: CGFloat = 3
    ) -> some View {
        modifier(BrutalChromeModifier(
            fill: fill,
            border: border,
            borderWidth: borderWidth,
            cornerRadius: cornerRadius,
            shadowOffset: shadowOffset
        ))
    }

    func hoverCursor(_ cursor: NSCursor?) -> some View {
        modifier(HoverCursorModifier(cursor: cursor))
    }

    func localKeyDownMonitor(
        matching mask: NSEvent.EventTypeMask = .keyDown,
        _ handler: @escaping (NSEvent) -> NSEvent?
    ) -> some View {
        modifier(LocalKeyMonitorModifier(matching: mask, handler: handler))
    }
}

private struct OptionalHelpModifier: ViewModifier {
    let text: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let text, !text.isEmpty {
            content.help(text)
        } else {
            content
        }
    }
}

public struct BrutalDropdownMenu<Option: Hashable>: View {
    @Environment(\.brutalPalette) private var palette
    public let options: [Option]
    public let selection: Option
    public let label: (Option) -> String
    public let isOptionEnabled: (Option) -> Bool
    public let optionHelp: ((Option) -> String)?
    public let disabled: Bool
    public let accessibilityLabel: String
    public let helpText: String?
    public let onSelect: (Option) -> Void

    public init(
        options: [Option],
        selection: Option,
        label: @escaping (Option) -> String,
        isOptionEnabled: @escaping (Option) -> Bool = { _ in true },
        optionHelp: ((Option) -> String)? = nil,
        disabled: Bool = false,
        accessibilityLabel: String,
        helpText: String? = nil,
        onSelect: @escaping (Option) -> Void
    ) {
        self.options = options
        self.selection = selection
        self.label = label
        self.isOptionEnabled = isOptionEnabled
        self.optionHelp = optionHelp
        self.disabled = disabled
        self.accessibilityLabel = accessibilityLabel
        self.helpText = helpText
        self.onSelect = onSelect
    }

    public var body: some View {
        let selectedLabel = label(selection)
        Menu {
            ForEach(options, id: \.self) { option in
                let enabled = isOptionEnabled(option)
                Button {
                    onSelect(option)
                } label: {
                    HStack {
                        Text(label(option))
                        if selection == option {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                .disabled(!enabled)
                .modifier(OptionalHelpModifier(text: optionHelp?(option)))
            }
        } label: {
            HStack(spacing: 6) {
                Text(selectedLabel)
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundColor(disabled ? palette.muted : palette.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(palette.muted)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(disabled ? palette.surface2 : palette.surface)
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(disabled ? palette.tab : palette.border, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1.0)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(selectedLabel)
        .modifier(OptionalHelpModifier(text: helpText))
    }
}

public struct BrutalPill: View {
    @Environment(\.brutalPalette) private var palette
    public let text: String
    public let accent: Bool
    public let fill: Color?
    public let foreground: Color?

    public init(_ text: String, accent: Bool = false, fill: Color? = nil, foreground: Color? = nil) {
        self.text = text
        self.accent = accent
        self.fill = fill
        self.foreground = foreground
    }

    public var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundColor(foreground ?? (accent ? palette.accentInk : palette.ink))
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(fill ?? (accent ? palette.accent : palette.surface2))
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(palette.border, lineWidth: 1))
    }
}

/// Compact bordered `xmark` button for dismissing banners, errors, and overlays.
public struct BrutalDismissButton: View {
    @Environment(\.brutalPalette) private var palette
    public let size: CGFloat
    public let fill: Color?
    public let cornerRadius: CGFloat
    public let accessibilityLabel: String
    public let helpText: String?
    public let action: () -> Void

    public init(
        size: CGFloat = 20,
        fill: Color? = nil,
        cornerRadius: CGFloat = 0,
        accessibilityLabel: String = "Dismiss",
        helpText: String? = "Dismiss",
        action: @escaping () -> Void
    ) {
        self.size = size
        self.fill = fill
        self.cornerRadius = cornerRadius
        self.accessibilityLabel = accessibilityLabel
        self.helpText = helpText
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: size <= 18 ? 9 : 10, weight: .black))
                .foregroundColor(palette.ink)
                .frame(width: size, height: size)
                .background(fill ?? palette.surface2)
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .stroke(palette.border, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .modifier(OptionalHelpModifier(text: helpText))
    }
}

/// Semantic tone for `BrutalBanner`.
public enum BrutalBannerTone: Sendable {
    case info
    case success
    case warning
    case error

    public func borderColor(in palette: ThemePalette) -> Color {
        switch self {
        case .info: return palette.border
        case .success: return palette.ok
        case .warning: return palette.warn
        case .error: return palette.danger
        }
    }

    public func accentColor(in palette: ThemePalette) -> Color {
        switch self {
        case .info: return palette.ink
        case .success: return palette.ok
        case .warning: return palette.warn
        case .error: return palette.dangerText
        }
    }
}

/// Layout chrome style for `BrutalBanner`.
public enum BrutalBannerStyle: Sendable {
    case boxed(shadowOffset: CGFloat = 0)
    case edgeBar
}

/// Reusable brutalist notice/error/toast banner supporting boxed cards and full-width edge bars.
public struct BrutalBanner<Leading: View, Content: View, Trailing: View>: View {
    @Environment(\.brutalPalette) private var palette
    public let tone: BrutalBannerTone
    public let style: BrutalBannerStyle
    public let fill: Color?
    public let horizontalPadding: CGFloat
    public let verticalPadding: CGFloat
    public let spacing: CGFloat
    @ViewBuilder public let leading: () -> Leading
    @ViewBuilder public let content: () -> Content
    @ViewBuilder public let trailing: () -> Trailing

    public init(
        tone: BrutalBannerTone,
        style: BrutalBannerStyle = .boxed(shadowOffset: 0),
        fill: Color? = nil,
        horizontalPadding: CGFloat = 12,
        verticalPadding: CGFloat = 9,
        spacing: CGFloat = 10,
        @ViewBuilder leading: @escaping () -> Leading,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.tone = tone
        self.style = style
        self.fill = fill
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.spacing = spacing
        self.leading = leading
        self.content = content
        self.trailing = trailing
    }

    public var body: some View {
        let resolvedFill = fill ?? palette.surface
        let border = tone.borderColor(in: palette)
        let row = HStack(spacing: spacing) {
            leading()
            content()
            Spacer(minLength: 6)
            trailing()
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)

        switch style {
        case .boxed(let shadowOffset):
            row.brutalChrome(fill: resolvedFill, border: border, shadowOffset: shadowOffset)
        case .edgeBar:
            row
                .background(resolvedFill)
                .overlay(
                    Rectangle()
                        .fill(border)
                        .frame(height: 1.5),
                    alignment: .bottom
                )
        }
    }
}

public extension BrutalBanner where Trailing == EmptyView {
    init(
        tone: BrutalBannerTone,
        style: BrutalBannerStyle = .boxed(shadowOffset: 0),
        fill: Color? = nil,
        horizontalPadding: CGFloat = 12,
        verticalPadding: CGFloat = 9,
        spacing: CGFloat = 10,
        @ViewBuilder leading: @escaping () -> Leading,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            tone: tone,
            style: style,
            fill: fill,
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding,
            spacing: spacing,
            leading: leading,
            content: content,
            trailing: { EmptyView() }
        )
    }
}
