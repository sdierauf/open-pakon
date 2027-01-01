import SwiftUI
import PakonCore
import PakonProto
import PakonImage
import PakonUITheme


extension AdjustView {
    func compactInspectorCard<Trailing: View, Content: View>(
        _ title: String,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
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
            content()
        }
        .foregroundColor(palette.ink)
        .padding(8)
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

    func compactInspectorCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        compactInspectorCard(title, trailing: { EmptyView() }, content: content)
    }

    var inspectorSidebar: some View {
        let noSelection = roll.selectedFrameIndices.isEmpty
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    compactInspectorCard("Histogram") {
                        VStack(alignment: .leading, spacing: 3) {
                            BrutalHistogramView(
                                r: local.histogram.r,
                                g: local.histogram.g,
                                b: local.histogram.b,
                                luma: local.histogram.luma,
                                clippedLowPct: local.histogram.clippedLowPct,
                                clippedHighPct: local.histogram.clippedHighPct,
                                height: 46
                            )

                            HStack {
                                Text(String(format: "LO %.1f%%", local.histogram.clippedLowPct))
                                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                    .foregroundColor(local.histogram.clippedLowPct > 0.5 ? palette.ink : palette.muted)
                                Spacer()
                                if let idx = activeFrameIndex {
                                    Text("FRAME #\(idx + 1)")
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .foregroundColor(palette.muted)
                                }
                                Spacer()
                                Text(String(format: "HI %.1f%%", local.histogram.clippedHighPct))
                                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                    .foregroundColor(local.histogram.clippedHighPct > 0.5 ? palette.ink : palette.muted)
                            }
                        }
                    }

                    compactInspectorCard("Auto Grade") {
                        AutoGradeControlsView(
                            roll: roll,
                            activeFrameIndex: activeFrameIndex,
                            onFocusCanvas: { canvasFocused = true }
                        )
                    }

                    compactInspectorCard("Adjustments") {
                        VStack(alignment: .leading, spacing: 2) {
                            let isFrontier = (roll.engine == .frontier)
                            let activeZone = local.colorZone
                            let zoneFields = activeZone.fields
                            let isZoneScoped = activeZone != .global
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 4) {
                                    Text("COLOR BALANCE")
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .tracking(0.7)
                                        .foregroundColor(palette.muted)
                                    Text("(\(AppShortcuts.cycleColorZone))")
                                        .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                                        .foregroundColor(palette.muted)
                                        .help("Cycle Color Balance zone (\(AppShortcuts.cycleColorZone) / ⇧\(AppShortcuts.cycleColorZone))")
                                    Spacer(minLength: 4)
                                    if isZoneScoped {
                                        Text(activeZone.displayName.uppercased())
                                            .font(.system(size: 8, weight: .black, design: .monospaced))
                                            .foregroundColor(palette.accentInk)
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(palette.accent)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 2)
                                                    .stroke(palette.border, lineWidth: 1)
                                            )
                                    }
                                    if roll.selectionHasActiveColor(in: activeZone) {
                                        Button("Reset") {
                                            roll.resetSelectedColorZone(activeZone)
                                            canvasFocused = true
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                                        .foregroundColor(palette.ink)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(palette.surface)
                                        .overlay(RoundedRectangle(cornerRadius: 2).stroke(palette.border, lineWidth: 1))
                                        .help("Reset \(activeZone.displayName) color balance to zero")
                                    }
                                }

                                HStack(spacing: 3) {
                                    ForEach(ColorBalanceZone.allCases) { zone in
                                        let isSelected = activeZone == zone
                                        let hasActive = roll.selectionHasActiveColor(in: zone)
                                        Button {
                                            local.colorZone = zone
                                            canvasFocused = true
                                        } label: {
                                            HStack(spacing: 3) {
                                                Text(zone.displayName)
                                                    .font(.system(size: 8.5, weight: isSelected ? .bold : .semibold, design: .monospaced))
                                                    .foregroundColor(isSelected ? palette.accentInk : palette.ink)
                                                    .lineLimit(1)
                                                if hasActive {
                                                    Circle()
                                                        .fill(isSelected ? palette.accentInk : palette.accent)
                                                        .frame(width: 5, height: 5)
                                                }
                                            }
                                            .frame(maxWidth: .infinity)
                                            .padding(.horizontal, 2)
                                            .padding(.vertical, 2.5)
                                            .background(isSelected ? palette.accent : palette.surface)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 2.5)
                                                    .stroke(isSelected ? palette.border : palette.tab, lineWidth: isSelected ? 1.5 : 1)
                                            )
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                                        .transaction { $0.animation = nil }
                                        .help("Edit \(zone.displayName) color balance")
                                    }
                                }
                                .padding(.bottom, 1)

                                bipolarFieldSlider(
                                    title: "CYAN – RED",
                                    shortcut: "a/q",
                                    field: zoneFields.cyan,
                                    range: -50...50,
                                    step: 0.5,
                                    scaleToInternal: 10,
                                    nudgeInternalDelta: 10,
                                    isBipolar: true,
                                    tint: Color(red: 0.86, green: 0.22, blue: 0.18),
                                    negativeTint: Color(red: 0.00, green: 0.66, blue: 0.78)
                                )
                                bipolarFieldSlider(
                                    title: "MAGENTA – GREEN",
                                    shortcut: "s/w",
                                    field: zoneFields.magenta,
                                    range: -50...50,
                                    step: 0.5,
                                    scaleToInternal: 10,
                                    nudgeInternalDelta: 10,
                                    isBipolar: true,
                                    tint: Color(red: 0.16, green: 0.68, blue: 0.32),
                                    negativeTint: Color(red: 0.80, green: 0.18, blue: 0.64)
                                )
                                bipolarFieldSlider(
                                    title: "YELLOW – BLUE",
                                    shortcut: "d/e",
                                    field: zoneFields.yellow,
                                    range: -50...50,
                                    step: 0.5,
                                    scaleToInternal: 10,
                                    nudgeInternalDelta: 10,
                                    isBipolar: true,
                                    tint: Color(red: 0.20, green: 0.44, blue: 0.88),
                                    negativeTint: Color(red: 0.88, green: 0.68, blue: 0.06)
                                )
                            }
                            .padding(6)
                            .background(palette.surface2)
                            .overlay(
                                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                                    .stroke(isZoneScoped ? palette.border : palette.tab, lineWidth: isZoneScoped ? 1.5 : 1)
                            )

                            if isFrontier {
                                HStack(spacing: 6) {
                                    Text("FRONTIER HYPER-TONE")
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .tracking(0.7)
                                        .foregroundColor(palette.muted)
                                    Rectangle()
                                        .fill(palette.tab.opacity(0.65))
                                        .frame(height: 1)
                                }
                                .padding(.top, 5)
                                .padding(.bottom, 1)

                                bipolarFieldSlider(
                                    title: "HIGHLIGHTS",
                                    shortcut: nil,
                                    field: .frontierHighlights,
                                    range: -25...25,
                                    step: 0.5,
                                    scaleToInternal: 2,
                                    nudgeInternalDelta: 2,
                                    isBipolar: true,
                                    tint: palette.ink,
                                    negativeTint: palette.muted
                                )
                                bipolarFieldSlider(
                                    title: "SHADOWS",
                                    shortcut: nil,
                                    field: .frontierShadows,
                                    range: -25...25,
                                    step: 0.5,
                                    scaleToInternal: 2,
                                    nudgeInternalDelta: 2,
                                    isBipolar: true,
                                    tint: palette.ink,
                                    negativeTint: palette.muted
                                )

                                HStack(spacing: 6) {
                                    Text("PRO-DI GRADATION")
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .tracking(0.7)
                                        .foregroundColor(palette.muted)
                                    Rectangle()
                                        .fill(palette.tab.opacity(0.65))
                                        .frame(height: 1)
                                }
                                .padding(.top, 5)
                                .padding(.bottom, 1)

                                bipolarFieldSlider(
                                    title: "HIGHLIGHT SLOPE",
                                    shortcut: nil,
                                    field: .frontierHighlightSlope,
                                    range: -10...10,
                                    step: 0.5,
                                    scaleToInternal: 10,
                                    nudgeInternalDelta: 5,
                                    isBipolar: true,
                                    tint: palette.ink,
                                    negativeTint: palette.muted
                                )
                                bipolarFieldSlider(
                                    title: "MIDTONE SLOPE",
                                    shortcut: nil,
                                    field: .frontierMidtoneSlope,
                                    range: -10...10,
                                    step: 0.5,
                                    scaleToInternal: 10,
                                    nudgeInternalDelta: 5,
                                    isBipolar: true,
                                    tint: palette.ink,
                                    negativeTint: palette.muted
                                )
                                bipolarFieldSlider(
                                    title: "SHADOW SLOPE",
                                    shortcut: nil,
                                    field: .frontierShadowSlope,
                                    range: -10...10,
                                    step: 0.5,
                                    scaleToInternal: 10,
                                    nudgeInternalDelta: 5,
                                    isBipolar: true,
                                    tint: palette.ink,
                                    negativeTint: palette.muted
                                )
                            }

                            HStack(spacing: 6) {
                                Text("TONE & DETAIL")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .tracking(0.7)
                                    .foregroundColor(palette.muted)
                                Rectangle()
                                    .fill(palette.tab.opacity(0.65))
                                    .frame(height: 1)
                            }
                            .padding(.top, 5)
                            .padding(.bottom, 1)

                            bipolarFieldSlider(
                                title: "DENSITY",
                                shortcut: "f/r",
                                field: .density,
                                range: -50...50,
                                step: 0.5,
                                scaleToInternal: 10,
                                nudgeInternalDelta: 10,
                                isBipolar: true,
                                tint: palette.isDark
                                    ? Color(red: 0.90, green: 0.88, blue: 0.80)
                                    : Color(red: 0.84, green: 0.66, blue: 0.18),
                                negativeTint: palette.isDark
                                    ? Color(red: 0.36, green: 0.40, blue: 0.48)
                                    : Color(red: 0.18, green: 0.20, blue: 0.24)
                            )
                            if !isFrontier {
                                bipolarFieldSlider(
                                    title: "LIGHTS",
                                    shortcut: nil,
                                    field: .lights,
                                    range: -50...50,
                                    step: 0.5,
                                    scaleToInternal: 10,
                                    nudgeInternalDelta: 10,
                                    isBipolar: true,
                                    tint: palette.isDark
                                        ? Color(red: 0.94, green: 0.92, blue: 0.84)
                                        : Color(red: 0.86, green: 0.70, blue: 0.22),
                                    negativeTint: palette.muted
                                )
                                bipolarFieldSlider(
                                    title: "DARKS",
                                    shortcut: nil,
                                    field: .darks,
                                    range: -50...50,
                                    step: 0.5,
                                    scaleToInternal: 10,
                                    nudgeInternalDelta: 10,
                                    isBipolar: true,
                                    tint: palette.isDark
                                        ? Color(red: 0.78, green: 0.80, blue: 0.86)
                                        : Color(red: 0.32, green: 0.34, blue: 0.40),
                                    negativeTint: palette.isDark
                                        ? Color(red: 0.28, green: 0.30, blue: 0.36)
                                        : Color(red: 0.12, green: 0.14, blue: 0.18)
                                )
                                bipolarFieldSlider(
                                    title: "WHITES",
                                    shortcut: nil,
                                    field: .whites,
                                    range: -50...50,
                                    step: 0.5,
                                    scaleToInternal: 10,
                                    nudgeInternalDelta: 10,
                                    isBipolar: true,
                                    tint: palette.isDark
                                        ? Color(red: 0.96, green: 0.96, blue: 0.92)
                                        : Color(red: 0.78, green: 0.64, blue: 0.24),
                                    negativeTint: palette.muted
                                )
                                bipolarFieldSlider(
                                    title: "BLACKS",
                                    shortcut: nil,
                                    field: .blacks,
                                    range: -50...50,
                                    step: 0.5,
                                    scaleToInternal: 10,
                                    nudgeInternalDelta: 10,
                                    isBipolar: true,
                                    tint: palette.isDark
                                        ? Color(red: 0.68, green: 0.70, blue: 0.76)
                                        : Color(red: 0.26, green: 0.28, blue: 0.34),
                                    negativeTint: palette.isDark
                                        ? Color(red: 0.20, green: 0.22, blue: 0.28)
                                        : Color(red: 0.08, green: 0.10, blue: 0.14)
                                )
                            }
                            bipolarFieldSlider(
                                title: "CONTRAST",
                                shortcut: "g/t",
                                field: .contrast,
                                range: -50...50,
                                step: 0.5,
                                scaleToInternal: 10,
                                nudgeInternalDelta: 10,
                                isBipolar: true,
                                tint: palette.ink,
                                negativeTint: palette.muted
                            )
                            if !isFrontier {
                                bipolarFieldSlider(
                                    title: "LOCAL CONTRAST",
                                    shortcut: nil,
                                    field: .clahe,
                                    range: 0...100,
                                    step: 1,
                                    scaleToInternal: 1,
                                    nudgeInternalDelta: 5,
                                    isBipolar: false,
                                    tint: palette.ink
                                )
                            }
                            bipolarFieldSlider(
                                title: "SATURATION",
                                shortcut: "h/y",
                                field: .saturation,
                                range: -10...10,
                                step: 1,
                                scaleToInternal: 1,
                                nudgeInternalDelta: 1,
                                isBipolar: true,
                                tint: Color(red: 0.90, green: 0.45, blue: 0.14),
                                negativeTint: palette.muted
                            )
                            if isFrontier {
                                frontierHyperSharpnessControl
                            } else {
                                bipolarFieldSlider(
                                    title: "SHARPNESS",
                                    shortcut: nil,
                                    field: .sharpness,
                                    range: 0...100,
                                    step: 0.5,
                                    scaleToInternal: 2,
                                    nudgeInternalDelta: 10,
                                    isBipolar: false,
                                    tint: palette.ink
                                )
                            }

                            if roll.film.isGrey {
                                Text("B&W TONE")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(palette.muted)
                                    .padding(.top, 4)
                                BrutalSegmentedControl(
                                    options: [(Tone.none, "None"), (Tone.warm, "Warm"), (Tone.cold, "Cold"), (Tone.sepia, "Sepia")],
                                    selection: Binding(
                                        get: { primaryEdit.adjust.tone },
                                        set: { v in
                                            roll.applyEditToSelection { $0.adjust.tone = v }
                                            canvasFocused = true
                                        }
                                    ),
                                    compact: true
                                )
                            }
                        }
                        .disabled(noSelection)
                        .opacity(noSelection ? 0.55 : 1.0)
                    }

                    compactInspectorCard("Orientation & Frame Options") {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                orientButton("↺ −90°", shortcut: "[", disabled: noSelection) {
                                    roll.applyEditToSelection { $0.orient.rotate = ($0.orient.rotate + 270) % 360 }
                                }
                                orientButton("↻ +90°", shortcut: "]", disabled: noSelection) {
                                    roll.applyEditToSelection { $0.orient.rotate = ($0.orient.rotate + 90) % 360 }
                                }
                            }
                            HStack(spacing: 6) {
                                orientButton("Flip H", shortcut: "m", active: primaryEdit.orient.flipH, disabled: noSelection) {
                                    roll.applyEditToSelection { $0.orient.flipH.toggle() }
                                }
                                orientButton("Flip V", shortcut: "v", active: primaryEdit.orient.flipV, disabled: noSelection) {
                                    roll.applyEditToSelection { $0.orient.flipV.toggle() }
                                }
                            }

                            BrutalDivider(thickness: 1, subtle: true)

                            let resetDisabled = noSelection || !selectionHasEdits
                            Button {
                                guard confirmResetIfNeeded() else { return }
                                roll.resetSelectedEdits()
                                canvasFocused = true
                            } label: {
                                Text(resetButtonTitle)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(resetDisabled ? palette.muted : palette.dangerInk)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(resetDisabled ? palette.surface2 : palette.danger)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: BrutalTheme.radius)
                                            .stroke(resetDisabled ? palette.tab : palette.border, lineWidth: BrutalTheme.borderWidth)
                                    )
                                    .background(
                                        RoundedRectangle(cornerRadius: BrutalTheme.radius)
                                            .fill(resetDisabled ? Color.clear : palette.shadow)
                                            .offset(x: resetDisabled ? 0 : 1.5, y: resetDisabled ? 0 : 1.5)
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(resetDisabled)
                            .help("Reset selected frame(s) to defaults (\(AppShortcuts.resetSelection))")
                        }
                    }

                    rollSettingsCard
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .scrollIndicators(.visible)

            BrutalDivider(thickness: 1.5)
            HStack {
                BrutalButton("← Frames") { app.space = .frames }
                Spacer()
                BrutalButton("Export →", kind: .primary) { app.space = .export }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private var selectionHasEdits: Bool {
        let def = FrameEdit()
        return roll.selectedFrameIndices.contains { idx in
            idx < roll.frameEdits.count && roll.frameEdits[idx] != def
        }
    }

    private var resetButtonTitle: String {
        let count = roll.selectedFrameIndices.count
        if count == 1, let idx = roll.selectedFrameIndices.first {
            return "Reset Frame #\(idx + 1)"
        }
        return count > 1 ? "Reset \(count) Frames" : "Reset Frame"
    }

    private func isEngineAvailable(_ kind: ColorEngineKind) -> Bool {
        if let info = roll.meta?.engines.first(where: { $0.id == kind.rawValue }) {
            return info.available
        }
        if kind == .frontier {
            return roll.film == .c41 && RollEngine.isFrontierAvailable(repoRoot: app.paths.resourceRoot)
        }
        return true
    }

    private func engineAvailabilityHelp(for kind: ColorEngineKind) -> String {
        if let info = roll.meta?.engines.first(where: { $0.id == kind.rawValue }) {
            if !info.available, let reason = info.reason, !reason.isEmpty {
                return "\(kind.displayName): \(reason)"
            }
            if !info.about.isEmpty {
                return "\(kind.displayName) — \(info.about)"
            }
        }
        return "Use \(kind.displayName) color engine for this roll"
    }

    private func confirmResetIfNeeded() -> Bool {
        let editedCount = roll.selectedFrameIndices.filter { idx in
            idx < roll.frameEdits.count && roll.frameEdits[idx] != FrameEdit()
        }.count
        guard editedCount > 1 else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Reset \(editedCount) Edited Frames?"
        alert.informativeText = "Resets color, tone, orientation, and skip flags to defaults. You can undo with ⌘Z."
        alert.addButton(withTitle: "Reset Frames")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private var printLutUnavailableReason: String? {
        if !roll.engine.supportsPrintLut(for: roll.film) {
            return "Print LUT applies to PSI 3 and PSI 3 Premium color engines (and PSI 2.4 B&W). PSI 2.4 C-41 uses its own 65³ color matrix."
        }
        if roll.meta?.oem == false && roll.engine != .psi24 {
            return "Print LUT requires OEM EEPROM calibration data on this roll."
        }
        return nil
    }

    private func rollDropdownTrigger(_ title: String, disabled: Bool = false) -> some View {
        HStack(spacing: 6) {
            Text(title)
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

    var rollSettingsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("ROLL SETTINGS")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundColor(palette.ink)
                Spacer()
                Text("ENTIRE ROLL")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(palette.ink)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(palette.surface)
                    .overlay(Rectangle().stroke(palette.border, lineWidth: 1))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(palette.accent.opacity(0.35))

            Rectangle()
                .fill(palette.border)
                .frame(height: 1.5)

            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("COLOR ENGINE")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.muted)

                    Menu {
                        ForEach(ColorEngineKind.allCases, id: \.self) { kind in
                            let available = isEngineAvailable(kind)
                            Button {
                                defer { canvasFocused = true }
                                guard available, roll.engine != kind else { return }
                                app.settings.lastEngine = kind.rawValue
                                app.saveSettings()
                                roll.switchColorEngine(to: kind)
                            } label: {
                                HStack {
                                    Text(kind.displayName)
                                    if roll.engine == kind {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                            .disabled(!available)
                            .help(engineAvailabilityHelp(for: kind))
                        }
                    } label: {
                        rollDropdownTrigger(roll.engine.displayName)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .accessibilityLabel("Color Engine")
                    .accessibilityValue(roll.engine.displayName)
                    .help(engineAvailabilityHelp(for: roll.engine))
                }

                if roll.engine == .frontier && roll.film == .c41 {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("FRONTIER LOOK")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.muted)

                        Menu {
                            ForEach(FrontierLook.allCases, id: \.self) { look in
                                Button {
                                    defer { canvasFocused = true }
                                    guard roll.frontierSettings.look != look else { return }
                                    var next = roll.frontierSettings
                                    next.look = look
                                    roll.setFrontierSettings(next)
                                } label: {
                                    HStack {
                                        Text(look.displayName)
                                        if roll.frontierSettings.look == look {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            rollDropdownTrigger(roll.frontierSettings.look.displayName, disabled: false)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .accessibilityLabel("Frontier Look")
                        .accessibilityValue(roll.frontierSettings.look.displayName)
                        .help("\(roll.frontierSettings.look.displayName) — \(roll.frontierSettings.look.about)")
                    }

                    HStack(spacing: 6) {
                        Text("FACE DETECTOR")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.muted)
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { roll.frontierSettings.faceDetector },
                            set: { newVal in
                                var next = roll.frontierSettings
                                next.faceDetector = newVal
                                roll.setFrontierSettings(next)
                                canvasFocused = true
                            }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                        .accessibilityLabel("Face Detector")
                    }
                    .padding(.top, 2)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("UNDER / OVER")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.muted)

                        BrutalSegmentedControl(
                            options: FrontierUnderOverLevel.allCases.map { ($0, $0.displayName) },
                            selection: Binding(
                                get: { roll.frontierSettings.underOver },
                                set: { newLevel in
                                    var next = roll.frontierSettings
                                    next.underOver = newLevel
                                    roll.setFrontierSettings(next)
                                    canvasFocused = true
                                }
                            ),
                            compact: true
                        )
                    }
                }

                if roll.film != .slide && roll.engine != .frontier {
                    let lutDisabledReason = printLutUnavailableReason
                    let lutDisabled = lutDisabledReason != nil
                    VStack(alignment: .leading, spacing: 3) {
                        Text("PRINT LUT")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.muted)

                        Menu {
                            ForEach(PrintLutKind.allCases, id: \.self) { lut in
                                Button {
                                    defer { canvasFocused = true }
                                    guard roll.printLut != lut else { return }
                                    app.settings.lastPrintLut = lut.rawValue
                                    app.saveSettings()
                                    roll.setPrintLut(lut)
                                } label: {
                                    HStack {
                                        Text(lut.displayName)
                                        if roll.printLut == lut {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            rollDropdownTrigger(roll.printLut.displayName, disabled: lutDisabled)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .disabled(lutDisabled)
                        .opacity(lutDisabled ? 0.55 : 1.0)
                        .accessibilityLabel("Print LUT")
                        .accessibilityValue(roll.printLut.displayName)
                        .help(lutDisabledReason ?? "\(roll.printLut.displayName) — \(roll.printLut.about)")
                    }
                }
            }
            .padding(8)
            .disabled(roll.isBusy)
            .opacity(roll.isBusy ? 0.65 : 1.0)
        }
        .foregroundColor(palette.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface)
        .overlay(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .stroke(palette.border, lineWidth: 2.5)
        )
        .background(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .fill(palette.shadow)
                .offset(x: 3, y: 3)
        )
    }

    func orientButton(
        _ label: String,
        shortcut: String,
        active: Bool = false,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let bgColor = disabled ? palette.surface2 : (active ? palette.accent : palette.surface2)
        return Button(action: {
            action()
            canvasFocused = true
        }) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(disabled ? palette.muted : (active ? palette.accentInk : palette.ink))
                Text("(\(shortcut))")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundColor(active && !disabled ? palette.accentInk : palette.muted)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(bgColor)
            .overlay(
                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                    .stroke(disabled ? palette.tab : palette.border, lineWidth: BrutalTheme.borderWidth)
            )
            .background(
                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                    .fill(disabled ? Color.clear : palette.shadow)
                    .offset(x: disabled ? 0 : 1.5, y: disabled ? 0 : 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .transaction { $0.animation = nil }
    }

    private var frontierHyperSharpnessControl: some View {
        let state = roll.selectionFieldState(for: .sharpness)
        let isMixed: Bool
        let activeBucket: Int?
        switch state {
        case .uniform(let v):
            isMixed = false
            activeBucket = min(max((max(0, v) + 33) / 67, 0), 3)
        case .mixed:
            isMixed = true
            activeBucket = nil
        }
        let buckets: [(idx: Int, label: String, value: Int32)] = [
            (0, "Off", 0),
            (1, "Low", 67),
            (2, "Med", 133),
            (3, "High", 200),
        ]
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text("HYPER-SHARPNESS")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(palette.muted)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        roll.resetSelectedField(.sharpness)
                        canvasFocused = true
                    }
                    .help("Double-click to reset hyper-sharpness")
                Spacer()
                if isMixed {
                    Text("Mixed")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.warn)
                }
            }
            HStack(spacing: 3) {
                ForEach(buckets, id: \.idx) { b in
                    let isSelected = activeBucket == b.idx
                    Button {
                        Self.applyFieldValue(b.value, for: .sharpness, on: roll)
                        canvasFocused = true
                    } label: {
                        Text(b.label)
                            .font(.system(size: 9.5, weight: isSelected ? .bold : .semibold, design: .monospaced))
                            .foregroundColor(isSelected ? palette.accentInk : palette.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 3.5)
                            .background(isSelected ? palette.accent : palette.surface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 2.5)
                                    .stroke(isSelected ? palette.border : palette.tab, lineWidth: isSelected ? 1.5 : 1)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Hyper-Sharpness \(b.label)")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .transaction { $0.animation = nil }
                }
            }
        }
        .padding(.top, 2)
    }

    func bipolarFieldSlider(
        title: String,
        shortcut: String?,
        field: AdjustField,
        range: ClosedRange<Double>,
        step: Double,
        scaleToInternal: Double,
        nudgeInternalDelta: Int,
        isBipolar: Bool,
        tint: Color,
        negativeTint: Color? = nil
    ) -> some View {
        let state = roll.selectionFieldState(for: field)
        let isMixed: Bool
        let primaryInternal: Int
        switch state {
        case .uniform(let v):
            isMixed = false
            primaryInternal = v
        case .mixed(let p):
            isMixed = true
            primaryInternal = p
        }

        let readout: String = {
            if isMixed { return "Mixed" }
            let scaled = Double(primaryInternal) / scaleToInternal
            if !isBipolar {
                if Int(scaleToInternal) == 2 && primaryInternal % 2 != 0 {
                    return String(format: "%.1f", scaled)
                }
                return "\(Int(scaled.rounded()))"
            }
            if primaryInternal == 0 { return "0" }
            if Int(scaleToInternal) == 10 && primaryInternal % 10 != 0 {
                return String(format: "%+.1f", scaled)
            }
            if Int(scaleToInternal) == 2 && primaryInternal % 2 != 0 {
                return String(format: "%+.1f", scaled)
            }
            let rounded = Int(scaled.rounded())
            return rounded > 0 ? "+\(rounded)" : "\(rounded)"
        }()

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.muted)
                    if let shortcut {
                        Text("(\(shortcut))")
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundColor(palette.muted)
                    }
                }
                .contentShape(Rectangle())
                .help(shortcut != nil
                    ? "Double-click to reset \(title.lowercased()) · Hold ⇧ for coarse step, ⌥ for fine step"
                    : "Double-click to reset \(title.lowercased())")
                .onTapGesture(count: 2) {
                    roll.resetSelectedField(field)
                    canvasFocused = true
                }

                Spacer()

                Button {
                    let fine = NSEvent.modifierFlags.contains(.option)
                    let delta = fine ? max(1, nudgeInternalDelta / 2) : nudgeInternalDelta
                    roll.nudgeSelectedFrames(field: field, delta: -delta)
                    canvasFocused = true
                } label: {
                    Text("−")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.ink)
                        .frame(width: 20, height: 17)
                        .background(palette.surface)
                        .overlay(RoundedRectangle(cornerRadius: 2).stroke(palette.tab, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Decrease \(title)")
                .help("Decrease \(title) (⌥-click for fine step)")

                Text(readout)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(isMixed ? palette.warn : palette.ink)
                    .frame(width: 46, alignment: .center)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        roll.resetSelectedField(field)
                        canvasFocused = true
                    }
                    .help("Double-click to reset \(title.lowercased())")

                Button {
                    let fine = NSEvent.modifierFlags.contains(.option)
                    let delta = fine ? max(1, nudgeInternalDelta / 2) : nudgeInternalDelta
                    roll.nudgeSelectedFrames(field: field, delta: delta)
                    canvasFocused = true
                } label: {
                    Text("+")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.ink)
                        .frame(width: 20, height: 17)
                        .background(palette.surface)
                        .overlay(RoundedRectangle(cornerRadius: 2).stroke(palette.tab, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Increase \(title)")
                .help("Increase \(title) (⌥-click for fine step)")
            }

            BrutalBipolarSlider(
                value: Binding(
                    get: { Double(primaryInternal) / scaleToInternal },
                    set: { newDisplay in
                        let newInternal = Int32((newDisplay * scaleToInternal).rounded())
                        Self.applyFieldValue(newInternal, for: field, on: roll)
                    }
                ),
                range: range,
                step: step,
                isBipolar: isBipolar,
                isMixed: isMixed,
                accentColor: tint,
                negativeColor: negativeTint,
                accessibilityLabel: title,
                onEditingChanged: { editing in
                    local.isScrubbing = editing
                    if editing {
                        roll.beginContinuousEdit()
                    } else {
                        roll.commitContinuousEdit()
                        canvasFocused = true
                        if roll.adjustViewMode == .one && local.isLoupeMode {
                            refreshLoupeImage()
                        }
                        syncActiveFrameVisuals()
                    }
                },
                onReset: {
                    roll.resetSelectedField(field)
                    canvasFocused = true
                }
            )
        }
    }

    private static func applyFieldValue(_ value: Int32, for field: AdjustField, on roll: RollManager) {
        let activeEngine = roll.engine
        roll.applyEditToSelection { edit in
            AdjustFieldOps.setValue(value, for: field, in: &edit, engine: activeEngine)
        }
    }


}
