import SwiftUI
import PakonCore
import PakonUITheme

public struct KeyboardShortcutsSheetView: View {
    @Environment(\.brutalPalette) private var palette
    @Binding private var isPresented: Bool

    public init(isPresented: Binding<Bool>) {
        self._isPresented = isPresented
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            BrutalDivider(thickness: 1.5)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    gradingPadCard

                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(minimum: 320), spacing: 14, alignment: .top),
                            GridItem(.flexible(minimum: 320), spacing: 14, alignment: .top)
                        ],
                        spacing: 14
                    ) {
                        ForEach(AppShortcuts.sections) { section in
                            sectionCard(section)
                        }
                    }
                }
                .padding(16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.paper)

            BrutalDivider(thickness: 1.5)
            footerBar
        }
        .frame(minWidth: 760, idealWidth: 880, minHeight: 540, idealHeight: 680)
        .background(palette.paper)
        .foregroundColor(palette.ink)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("KEYBOARD SHORTCUTS")
                        .font(.system(size: 13, weight: .black, design: .monospaced))
                        .tracking(0.8)
                        .foregroundColor(palette.ink)
                    keycapBadge("\(AppShortcuts.shortcutsSheet) / \(AppShortcuts.shortcutsSheetQuick)", accented: true)
                }
                Text("Left-hand lab grading pad in Adjust, clean ⌘ roll commands, and zero OS diacritic collisions.")
                    .font(.system(size: 11))
                    .foregroundColor(palette.muted)
            }

            Spacer()

            BrutalButton("Close", kind: .ghost) {
                isPresented = false
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(palette.surface2)
    }

    private var gradingPadCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("ADJUST — LEFT-HAND LAB GRADING PAD")
                    .font(.system(size: 11, weight: .black, design: .monospaced))
                    .tracking(0.8)
                    .foregroundColor(palette.ink)
                Spacer()
                Text("UPPER = +  ·  LOWER = −")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundColor(palette.muted)
            }

            HStack(spacing: 8) {
                // Zone keycap column
                VStack(spacing: 5) {
                    Text("ZONE")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.muted)
                    keycapBox("Tab", subtitle: "Next", accented: true)
                    keycapBox("⇧Tab", subtitle: "Prev", accented: false)
                }
                .frame(width: 72)

                BrutalDivider(axis: .vertical, thickness: 1, subtle: true)
                    .frame(height: 82)

                ForEach(AppShortcuts.gradingPadColumns) { col in
                    VStack(spacing: 5) {
                        Text(col.title.uppercased())
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.muted)
                            .lineLimit(1)
                        keycapBox(col.upperKey, subtitle: col.upperLabel, accented: false)
                        keycapBox(col.lowerKey, subtitle: col.lowerLabel, accented: false)
                    }
                    .frame(maxWidth: .infinity)
                }
            }

            HStack(spacing: 10) {
                modifierPill("Bare", "Normal (±2.5 / ±1)")
                modifierPill("⇧ Shift", "Coarse (±5.0 / ±2)")
                modifierPill("⌥ Option", "Fine (±0.5 / ±1)")
                Spacer(minLength: 0)
                Text("Q/A, W/S, E/D edit active Color Balance zone")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundColor(palette.muted)
            }
        }
        .padding(12)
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

    private func keycapBox(_ key: String, subtitle: String, accented: Bool) -> some View {
        VStack(spacing: 2) {
            Text(key)
                .font(.system(size: 12, weight: .black, design: .monospaced))
                .foregroundColor(accented ? palette.accentInk : palette.ink)
            Text(subtitle)
                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                .foregroundColor(accented ? palette.accentInk.opacity(0.9) : palette.muted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .padding(.horizontal, 4)
        .background(accented ? palette.accent : palette.surface2)
        .overlay(
            RoundedRectangle(cornerRadius: 3)
                .stroke(palette.border, lineWidth: 1.5)
        )
    }

    private func modifierPill(_ mod: String, _ desc: String) -> some View {
        HStack(spacing: 5) {
            keycapBadge(mod, accented: false)
            Text(desc)
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundColor(palette.ink)
        }
    }

    private func sectionCard(_ section: AppShortcuts.Section) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(section.title.uppercased())
                .font(.system(size: 10.5, weight: .black, design: .monospaced))
                .tracking(0.8)
                .foregroundColor(palette.muted)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(section.entries) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        keycapBadge(entry.keys, accented: false)
                            .frame(minWidth: 96, alignment: .leading)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.label)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(palette.ink)
                            if let detail = entry.detail, !detail.isEmpty {
                                Text(detail)
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundColor(palette.muted)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface)
        .overlay(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .stroke(palette.border, lineWidth: BrutalTheme.borderWidth)
        )
        .background(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .fill(palette.shadow)
                .offset(x: 2.5, y: 2.5)
        )
    }

    private func keycapBadge(_ text: String, accented: Bool) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
            .foregroundColor(accented ? palette.accentInk : palette.ink)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(accented ? palette.accent : palette.surface2)
            .overlay(
                RoundedRectangle(cornerRadius: 2.5)
                    .stroke(palette.border, lineWidth: 1)
            )
    }

    private var footerBar: some View {
        HStack {
            Text("Text fields always keep native typing, ⌘C/⌘V/⌘A, arrows, and Undo/Redo.")
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(palette.muted)
            Spacer()
            Text("Press Esc or \(AppShortcuts.shortcutsSheet) to close")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(palette.muted)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(palette.surface2)
    }
}
