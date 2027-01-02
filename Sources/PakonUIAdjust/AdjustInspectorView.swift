import SwiftUI
import PakonCore
import PakonProto
import PakonImage
import PakonUITheme


private struct AdjustHistogramCardView: View {
    @Environment(\.brutalPalette) private var palette
    let roll: RollManager
    let local: AdjustLocalState

    var body: some View {
        BrutalCard("Histogram", padding: 8, spacing: 5) {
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
                    if let idx = AdjustView.activeFrameIndex(for: roll) {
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
    }
}

struct AdjustInspectorSidebarView: View {
    @Environment(\.brutalPalette) private var palette
    @Environment(\.confirmationDialogs) private var confirmationDialogs
    let app: AppState
    let roll: RollManager
    let local: AdjustLocalState
    let onFocusCanvas: () -> Void
    let onRefreshLoupe: () -> Void
    let onSyncVisuals: () -> Void

    private var activeFrameIndex: Int? {
        AdjustView.activeFrameIndex(for: roll)
    }

    private var primaryEdit: FrameEdit {
        if let idx = roll.primarySelectedFrameIndex, idx < roll.frameEdits.count {
            return roll.frameEdits[idx]
        }
        return roll.frameEdits.first ?? FrameEdit()
    }

    var body: some View {
        let noSelection = roll.selectedFrameIndices.isEmpty
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    AdjustHistogramCardView(roll: roll, local: local)

                    BrutalCard("Auto Grade", padding: 8, spacing: 5) {
                        AutoGradeControlsView(
                            roll: roll,
                            activeFrameIndex: activeFrameIndex,
                            onFocusCanvas: onFocusCanvas
                        )
                    }

                    BrutalCard("Adjustments", padding: 8, spacing: 5) {
                        VStack(alignment: .leading, spacing: 2) {
                            let inspectorProfile = roll.engine.inspectorProfile
                            let activeZone = local.colorZone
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
                                            onFocusCanvas()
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
                                            onFocusCanvas()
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

                                ForEach(inspectorProfile.colorBalanceSpecs(for: activeZone)) { spec in
                                    bipolarFieldSlider(spec)
                                }
                            }
                            .padding(6)
                            .background(palette.surface2)
                            .overlay(
                                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                                    .stroke(isZoneScoped ? palette.border : palette.tab, lineWidth: isZoneScoped ? 1.5 : 1)
                            )

                            ForEach(inspectorProfile.adjustmentSections(for: roll.film)) { section in
                                inspectorSectionHeader(section.title)
                                ForEach(section.items) { item in
                                    switch item {
                                    case .slider(let spec):
                                        bipolarFieldSlider(spec)
                                    case .frontierHyperSharpness:
                                        frontierHyperSharpnessControl
                                    }
                                }
                            }

                            if roll.film.supportsBWToneControls {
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
                                            onFocusCanvas()
                                        }
                                    ),
                                    compact: true
                                )
                            }
                        }
                        .disabled(noSelection)
                        .opacity(noSelection ? 0.55 : 1.0)
                    }

                    BrutalCard("Orientation & Frame Options", padding: 8, spacing: 5) {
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

                            let resetDisabled = noSelection || !roll.hasSelectedEditsToReset
                            Button {
                                guard confirmResetIfNeeded() else { return }
                                roll.resetSelectedEdits()
                                onFocusCanvas()
                            } label: {
                                Text(resetButtonTitle)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(resetDisabled ? palette.muted : palette.dangerInk)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .brutalChrome(
                                        fill: resetDisabled ? palette.surface2 : palette.danger,
                                        border: resetDisabled ? palette.tab : palette.border,
                                        shadowOffset: resetDisabled ? 0 : 1.5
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

    private var resetButtonTitle: String {
        let count = roll.selectedFrameIndices.count
        if count == 1, let idx = roll.selectedFrameIndices.first {
            return "Reset Frame #\(idx + 1)"
        }
        return count > 1 ? "Reset \(count) Frames" : "Reset Frame"
    }

    private func inspectorSectionHeader(_ title: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .tracking(0.7)
                .foregroundColor(palette.muted)
            Rectangle()
                .fill(palette.tab.opacity(0.65))
                .frame(height: 1)
        }
        .padding(.top, 5)
        .padding(.bottom, 1)
    }

    private func isEngineAvailable(_ kind: ColorEngineKind) -> Bool {
        if let info = roll.meta?.engines.first(where: { $0.id == kind.rawValue }) {
            return info.available
        }
        let frontierAvailable = (kind == .frontier) ? RollEngine.isFrontierAvailable(repoRoot: app.paths.resourceRoot) : true
        return kind.profile.isAvailable(for: roll.film, frontierAssetsPresent: frontierAvailable)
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
        confirmationDialogs.confirmResetEditedFramesIfNeeded(editedCount: roll.editedSelectedFrameCount)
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

    var rollSettingsCard: some View {
        let inspectorProfile = roll.engine.inspectorProfile
        return VStack(alignment: .leading, spacing: 0) {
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

                    BrutalDropdownMenu(
                        options: ColorEngineKind.allCases,
                        selection: roll.engine,
                        label: \.displayName,
                        isOptionEnabled: isEngineAvailable,
                        optionHelp: engineAvailabilityHelp,
                        accessibilityLabel: "Color Engine",
                        helpText: engineAvailabilityHelp(for: roll.engine)
                    ) { kind in
                        defer { onFocusCanvas() }
                        guard isEngineAvailable(kind), roll.engine != kind else { return }
                        app.settings.lastEngine = kind.rawValue
                        app.saveSettings()
                        roll.switchColorEngine(to: kind)
                    }
                }

                if inspectorProfile.showsFrontierRollSettings && roll.film == .c41 {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("FILM CHANNEL")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.muted)

                        let selectedChannel = roll.frontierSettings.filmChannel
                        let resolvedForAuto = (selectedChannel == .auto) ? roll.resolvedFrontierChannel : nil
                        let channelHelp: String = if let resolved = resolvedForAuto {
                            "Auto (\(resolved.displayName)) — \(resolved.about)"
                        } else {
                            "\(selectedChannel.displayName) — \(selectedChannel.about)"
                        }
                        BrutalDropdownMenu(
                            options: FrontierFilmChannel.allCases,
                            selection: selectedChannel,
                            label: { channel in
                                if channel == .auto, let resolved = resolvedForAuto {
                                    return "Auto (\(resolved.shortName))"
                                }
                                return channel.displayName
                            },
                            accessibilityLabel: "Film Channel",
                            helpText: channelHelp
                        ) { channel in
                            defer { onFocusCanvas() }
                            guard roll.frontierSettings.filmChannel != channel else { return }
                            var next = roll.frontierSettings
                            next.filmChannel = channel
                            roll.setFrontierSettings(next)
                        }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("FRONTIER LOOK")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.muted)

                        BrutalDropdownMenu(
                            options: FrontierLook.allCases,
                            selection: roll.frontierSettings.look,
                            label: \.displayName,
                            accessibilityLabel: "Frontier Look",
                            helpText: "\(roll.frontierSettings.look.displayName) — \(roll.frontierSettings.look.about)"
                        ) { look in
                            defer { onFocusCanvas() }
                            guard roll.frontierSettings.look != look else { return }
                            var next = roll.frontierSettings
                            next.look = look
                            roll.setFrontierSettings(next)
                        }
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
                                onFocusCanvas()
                            }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                        .accessibilityLabel("Face Detector")
                    }
                    .padding(.top, 2)

                    frontierExposureControl(
                        title: "UNDEREXPOSURE",
                        keyPath: \.underExposure,
                        accessibilityLabel: "Underexposure Recovery",
                        helpText: "Fuji Frontier underexposure shadow/thin-negative recovery strength"
                    )

                    frontierExposureControl(
                        title: "OVEREXPOSURE",
                        keyPath: \.overExposure,
                        accessibilityLabel: "Overexposure Recovery",
                        helpText: "Fuji Frontier overexposure highlight/dense-negative recovery strength"
                    )
                }

                if roll.film != .slide && inspectorProfile.showsPrintLutControl {
                    let lutDisabledReason = printLutUnavailableReason
                    let lutDisabled = lutDisabledReason != nil
                    VStack(alignment: .leading, spacing: 3) {
                        Text("PRINT LUT")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.muted)

                        BrutalDropdownMenu(
                            options: PrintLutKind.allCases,
                            selection: roll.printLut,
                            label: \.displayName,
                            disabled: lutDisabled,
                            accessibilityLabel: "Print LUT",
                            helpText: lutDisabledReason ?? "\(roll.printLut.displayName) — \(roll.printLut.about)"
                        ) { lut in
                            defer { onFocusCanvas() }
                            guard roll.printLut != lut else { return }
                            app.settings.lastPrintLut = lut.rawValue
                            app.saveSettings()
                            roll.setPrintLut(lut)
                        }
                    }
                }
            }
            .padding(8)
            .disabled(roll.isBusy)
            .opacity(roll.isBusy ? 0.65 : 1.0)
        }
        .foregroundColor(palette.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .brutalChrome(borderWidth: 2.5)
    }

    private func frontierExposureControl(
        title: String,
        keyPath: WritableKeyPath<FrontierRollSettings, FrontierUnderOverLevel>,
        accessibilityLabel: String,
        helpText: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(palette.muted)

            BrutalSegmentedControl(
                options: FrontierUnderOverLevel.allCases.map { ($0, $0.displayName) },
                selection: Binding(
                    get: { roll.frontierSettings[keyPath: keyPath] },
                    set: { newLevel in
                        var next = roll.frontierSettings
                        next[keyPath: keyPath] = newLevel
                        roll.setFrontierSettings(next)
                        onFocusCanvas()
                    }
                ),
                compact: true
            )
            .accessibilityLabel(accessibilityLabel)
            .help(helpText)
        }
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
            onFocusCanvas()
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
            .brutalChrome(
                fill: bgColor,
                border: disabled ? palette.tab : palette.border,
                shadowOffset: disabled ? 0 : 1.5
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
                        onFocusCanvas()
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
                        onFocusCanvas()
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

    func bipolarFieldSlider(_ spec: AdjustFieldSpec) -> some View {
        let colors = spec.paletteColors(palette)
        return bipolarFieldSlider(
            title: spec.title,
            shortcut: spec.shortcut,
            field: spec.field,
            range: spec.range,
            step: spec.step,
            scaleToInternal: spec.scaleToInternal,
            nudgeInternalDelta: spec.nudgeInternalDelta,
            isBipolar: spec.isBipolar,
            tint: colors.positive,
            negativeTint: colors.negative
        )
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
                    onFocusCanvas()
                }

                Spacer()

                Button {
                    let fine = NSEvent.modifierFlags.contains(.option)
                    let delta = fine ? max(1, nudgeInternalDelta / 2) : nudgeInternalDelta
                    roll.nudgeSelectedFrames(field: field, delta: -delta)
                    onFocusCanvas()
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
                        onFocusCanvas()
                    }
                    .help("Double-click to reset \(title.lowercased())")

                Button {
                    let fine = NSEvent.modifierFlags.contains(.option)
                    let delta = fine ? max(1, nudgeInternalDelta / 2) : nudgeInternalDelta
                    roll.nudgeSelectedFrames(field: field, delta: delta)
                    onFocusCanvas()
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
                        onFocusCanvas()
                        if roll.adjustViewMode == .one && local.isLoupeMode {
                            onRefreshLoupe()
                        }
                        onSyncVisuals()
                    }
                },
                onReset: {
                    roll.resetSelectedField(field)
                    onFocusCanvas()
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
