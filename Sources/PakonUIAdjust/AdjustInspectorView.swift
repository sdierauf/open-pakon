import SwiftUI
import AppKit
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
                                height: 58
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
                            onFocusCanvas: { canvasFocused = true },
                            onSaveFlavor: { flavor in
                                app.settings.autoGradeFlavor = flavor.rawValue
                                app.saveSettings()
                            }
                        )
                    }

                    compactInspectorCard("Adjustments") {
                        VStack(alignment: .leading, spacing: 2) {
                            let zoneFields = local.colorZone.fields
                            let isZoneScoped = local.colorZone != .global
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 4) {
                                    Text("COLOR BALANCE")
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .tracking(0.7)
                                        .foregroundColor(palette.muted)
                                    Spacer(minLength: 4)
                                    if isZoneScoped {
                                        Text(local.colorZone.displayName.uppercased())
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
                                }

                                HStack(spacing: 3) {
                                    ForEach(ColorBalanceZone.allCases) { zone in
                                        let isSelected = local.colorZone == zone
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
                                        .highPriorityGesture(TapGesture(count: 2).onEnded {
                                            roll.resetSelectedColorZone(zone)
                                            canvasFocused = true
                                        })
                                        .transaction { $0.animation = nil }
                                        .help("\(zone.displayName) color balance (double-click to reset)")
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
                            bipolarFieldSlider(
                                title: "LIGHTS",
                                shortcut: "l/o",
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
                                shortcut: ";/p",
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
                                shortcut: "-/=",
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
                                shortcut: ",/.",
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
                            bipolarFieldSlider(
                                title: "SATURATION",
                                shortcut: "h/y",
                                field: .saturation,
                                range: -5...5,
                                step: 1,
                                scaleToInternal: 1,
                                nudgeInternalDelta: 1,
                                isBipolar: true,
                                tint: Color(red: 0.90, green: 0.45, blue: 0.14),
                                negativeTint: palette.muted
                            )
                            bipolarFieldSlider(
                                title: "SHARPNESS",
                                shortcut: nil,
                                field: .sharpness,
                                range: 0...100,
                                step: 1,
                                scaleToInternal: 2,
                                nudgeInternalDelta: 10,
                                isBipolar: false,
                                tint: palette.ink
                            )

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
                                    let next = !primaryEdit.orient.flipH
                                    roll.applyEditToSelection { $0.orient.flipH = next }
                                }
                                orientButton("Flip V", shortcut: "v", active: primaryEdit.orient.flipV, disabled: noSelection) {
                                    let next = !primaryEdit.orient.flipV
                                    roll.applyEditToSelection { $0.orient.flipV = next }
                                }
                            }

                            Rectangle()
                                .fill(palette.ink.opacity(0.15))
                                .frame(height: 1)

                            BrutalCheckbox("Skip frame on export (X)", isOn: Binding(
                                get: { primaryEdit.skip },
                                set: { v in
                                    roll.setSkipForSelection(v)
                                    canvasFocused = true
                                }
                            ))
                            .disabled(noSelection)
                            .opacity(noSelection ? 0.55 : 1.0)

                            Button {
                                roll.resetSelectedEdits()
                                canvasFocused = true
                            } label: {
                                Text("Reset Selected Frame(s)")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(noSelection ? palette.muted : palette.dangerInk)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(noSelection ? palette.surface2 : palette.danger)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: BrutalTheme.radius)
                                            .stroke(noSelection ? palette.tab : palette.border, lineWidth: BrutalTheme.borderWidth)
                                    )
                                    .background(
                                        RoundedRectangle(cornerRadius: BrutalTheme.radius)
                                            .fill(noSelection ? Color.clear : palette.shadow)
                                            .offset(x: noSelection ? 0 : 1.5, y: noSelection ? 0 : 1.5)
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(noSelection)
                        }
                    }

                    rollSettingsCard
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }

            Divider().background(palette.border)
            HStack {
                BrutalButton("← Frames") { app.space = .frames }
                Spacer()
                BrutalButton("Export →", kind: .primary) { app.space = .export }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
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

            VStack(alignment: .leading, spacing: 5) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("COLOUR ENGINE")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.muted)

                    HStack(spacing: 4) {
                        ForEach(ColorEngineKind.allCases, id: \.self) { kind in
                            let selected = roll.engine == kind
                            Button {
                                defer { canvasFocused = true }
                                guard roll.engine != kind else { return }
                                roll.engine = kind
                                app.settings.lastEngine = kind.rawValue
                                app.saveSettings()
                                roll.ensurePreviewerReady()
                            } label: {
                                Text(kind.displayName)
                                    .font(.system(size: 10, weight: selected ? .bold : .semibold, design: .monospaced))
                                    .foregroundColor(selected ? palette.accentInk : palette.ink)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .frame(maxWidth: .infinity)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 5)
                                    .background(selected ? palette.accent : palette.surface)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 3)
                                            .stroke(selected ? palette.border : palette.tab, lineWidth: selected ? 1.5 : 1)
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .transaction { $0.animation = nil }
                        }
                    }
                }

                BrutalCheckbox("Roll Colour Lock", isOn: Binding(
                    get: { roll.colourLock },
                    set: { v in
                        app.settings.colourLock = v
                        app.saveSettings()
                        roll.setColourLock(v)
                        canvasFocused = true
                    }
                ))

                BrutalCheckbox("Anchor black point", isOn: Binding(
                    get: { roll.blackPoint },
                    set: { v in
                        roll.blackPoint = v
                        roll.ensurePreviewerReady()
                        canvasFocused = true
                    }
                ))
            }
            .padding(8)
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
                    .foregroundColor(active && !disabled ? palette.accentInk.opacity(0.75) : palette.muted)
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
                            .foregroundColor(palette.muted.opacity(0.75))
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    roll.resetSelectedField(field)
                    canvasFocused = true
                }

                Spacer()

                Button("−") {
                    roll.nudgeSelectedFrames(field: field, delta: -nudgeInternalDelta)
                    canvasFocused = true
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(palette.ink)
                .frame(width: 16, height: 14)
                .contentShape(Rectangle())

                Text(readout)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(isMixed ? palette.warn : palette.ink)
                    .frame(width: 46, alignment: .center)

                Button("+") {
                    roll.nudgeSelectedFrames(field: field, delta: nudgeInternalDelta)
                    canvasFocused = true
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(palette.ink)
                .frame(width: 16, height: 14)
                .contentShape(Rectangle())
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
                onEditingChanged: { editing in
                    local.isScrubbing = editing
                    if editing {
                        roll.beginContinuousEdit()
                    } else {
                        roll.commitContinuousEdit()
                    }
                    roll.preferBigSinglePreview = true
                    if !editing {
                        canvasFocused = true
                        if roll.adjustViewMode == .one {
                            roll.refreshSelectedPreviews(preferBig: true)
                            if local.isLoupeMode {
                                refreshLoupeImage()
                            }
                        }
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
        roll.applyEditToSelection { edit in
            switch field {
            case .cyan: edit.adjust.red = min(max(value, -500), 500)
            case .magenta: edit.adjust.green = min(max(value, -500), 500)
            case .yellow: edit.adjust.blue = min(max(value, -500), 500)
            case .highlightCyan: edit.adjust.highlightRed = min(max(value, -500), 500)
            case .highlightMagenta: edit.adjust.highlightGreen = min(max(value, -500), 500)
            case .highlightYellow: edit.adjust.highlightBlue = min(max(value, -500), 500)
            case .shadowCyan: edit.adjust.shadowRed = min(max(value, -500), 500)
            case .shadowMagenta: edit.adjust.shadowGreen = min(max(value, -500), 500)
            case .shadowYellow: edit.adjust.shadowBlue = min(max(value, -500), 500)
            case .density: edit.adjust.brightness = min(max(value, -500), 500)
            case .lights: edit.adjust.lights = min(max(value, -500), 500)
            case .darks: edit.adjust.darks = min(max(value, -500), 500)
            case .whites: edit.adjust.whites = min(max(value, -500), 500)
            case .blacks: edit.adjust.blacks = min(max(value, -500), 500)
            case .contrast: edit.adjust.contrast = min(max(value, -500), 500)
            case .saturation: edit.adjust.saturation = min(max(value, -5), 5)
            case .sharpness: edit.adjust.sharpness = min(max(value, 0), 200)
            }
        }
    }


}
