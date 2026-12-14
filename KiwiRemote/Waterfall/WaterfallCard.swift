import KiwiKit
import KiwiRemoteCore
import SwiftUI

/// The waterfall: on the iPhone Duo's inner display (on by default) and at
/// the bottom of the single-column layout (off by default). Each placement
/// has its own on/off switch; when off, the card shrinks to its header bar
/// with a Show button.
///
/// - Tap: tune there (snapped to the tuning step).
/// - − / + buttons: one zoom level out / in, around the tuned frequency.
/// - Drag sideways: pan.
/// - Menu: on/off, cellular, speed, colour levels, back to band view.
///
/// The picture is stretched to the card's width and always drawn with the
/// axis of the frames it came from, so markers and taps line up even while
/// a zoom or pan is still on its way to the server.
struct WaterfallCard: View {
    @Environment(RadioController.self) private var radio
    /// true: Duo inner display; false: single-column layout.
    let onInnerDisplay: Bool
    var height: CGFloat = 150

    /// Live pan preview, applied as an offset until the server's new frames
    /// arrive.
    @State private var dragOffset: CGFloat = 0
    @State private var showsLevels = false
    /// Bumped on tap-to-tune, for the haptic tick.
    @State private var tapCount = 0

    private var waterfall: WaterfallController { radio.waterfall }

    private var isShown: Bool {
        radio.waterfallSettings.isShown(onInnerDisplay: onInnerDisplay)
    }

    private func setShown(_ shown: Bool) {
        if onInnerDisplay {
            radio.waterfallSettings.enabled = shown
        } else {
            radio.waterfallSettings.showOnOuterScreen = shown
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if isShown {
                GeometryReader { proxy in
                    canvas(width: proxy.size.width)
                }
                .frame(height: height)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                scale
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isShown)
        .sensoryFeedback(.selection, trigger: tapCount)
        .popover(isPresented: $showsLevels) {
            WaterfallLevelsView()
                .presentationCompactAdaptation(.popover)
        }
        .onAppear { waterfall.setVisible(true, onInnerDisplay: onInnerDisplay) }
        .onDisappear { waterfall.setVisible(false, onInnerDisplay: onInnerDisplay) }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Text("Waterfall")
                .font(.subheadline.weight(.semibold))
            if !isShown {
                Spacer(minLength: 4)
                Button("Show") { setShown(true) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else {
                shownHeaderItems
            }
        }
    }

    @ViewBuilder
    private var shownHeaderItems: some View {
        if let axis = waterfall.axis {
            Text("\(Self.spanText(axis.spanKHz)) · z\(waterfall.viewport.zoom)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        Spacer(minLength: 4)
        zoomButtons
        if waterfall.isOnCellular {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel("On cellular")
        }
        settingsMenu
    }

    private var zoomButtons: some View {
        HStack(spacing: 4) {
            Button {
                waterfall.zoom(by: -1)
            } label: {
                Image(systemName: "minus")
                    .frame(width: 28, height: 24)
            }
            .disabled(!waterfall.isActive || !waterfall.canZoomOut)
            .accessibilityLabel("Zoom out")
            Button {
                waterfall.zoom(by: 1)
            } label: {
                Image(systemName: "plus")
                    .frame(width: 28, height: 24)
            }
            .disabled(!waterfall.isActive || !waterfall.canZoomIn)
            .accessibilityLabel("Zoom in")
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
    }

    private var settingsMenu: some View {
        @Bindable var radio = radio
        return Menu {
            Button {
                setShown(false)
            } label: {
                Label("Hide waterfall", systemImage: "eye.slash")
            }
            Toggle("Use on cellular", isOn: $radio.waterfallSettings.allowCellular)
            Picker("Speed", selection: $radio.waterfallSettings.speed) {
                Text("Slow (1/s)").tag(1)
                Text("Normal").tag(2)
                Text("Fast").tag(3)
                Text("Fastest").tag(4)
            }
            Toggle("Automatic levels", isOn: $radio.waterfallSettings.autoLevels)
            if !radio.waterfallSettings.autoLevels {
                Button {
                    showsLevels = true
                } label: {
                    Label("Levels…", systemImage: "slider.horizontal.3")
                }
            }
            Divider()
            Button {
                waterfall.resetView()
            } label: {
                Label("Show whole band", systemImage: "arrow.left.and.right")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .imageScale(.large)
                .accessibilityLabel("Waterfall options")
        }
    }

    // MARK: Picture

    @ViewBuilder
    private func canvas(width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Color.black
            if let image = waterfall.image {
                Image(decorative: image.cgImage, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .frame(width: width, height: height)
                    .offset(x: dragOffset)
            }
            if let axis = waterfall.axis {
                passbandMarker(axis: axis, width: width)
            }
            if let text = waterfall.status.text ?? (waterfall.image == nil ? placeholderText : nil) {
                Text(text)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .gesture(tapGesture(width: width))
        .simultaneousGesture(panGesture(width: width))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Waterfall")
        .accessibilityValue(waterfall.axis.map { "\(Self.kHzText($0.startKHz)) to \(Self.kHzText($0.endKHz))" } ?? "No data")
    }

    private var placeholderText: String {
        radio.status == .streaming ? "Waiting for waterfall…" : "Connect to see the waterfall"
    }

    /// Tuned frequency line plus a translucent passband.
    private func passbandMarker(axis: WaterfallAxis, width: CGFloat) -> some View {
        let passband = radio.mode.defaultPassband
        let tuned = radio.frequencyKHz
        let low = tuned + Double(passband.lowHz) / 1000
        let high = tuned + Double(passband.highHz) / 1000
        let x0 = CGFloat(axis.fraction(ofKHz: low)) * width
        let x1 = CGFloat(axis.fraction(ofKHz: high)) * width
        let xc = CGFloat(axis.fraction(ofKHz: tuned)) * width
        let bandWidth = max(x1 - x0, 2)
        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(Color.yellow.opacity(0.18))
                .frame(width: bandWidth, height: height)
                .offset(x: x0)
            Rectangle()
                .fill(Color.yellow.opacity(0.9))
                .frame(width: 1.5, height: height)
                .offset(x: xc - 0.75)
        }
        .allowsHitTesting(false)
        .opacity(xc >= -bandWidth && xc <= width + bandWidth ? 1 : 0)
    }

    // MARK: Scale

    private var scale: some View {
        HStack {
            if let axis = waterfall.axis {
                Text(Self.kHzText(axis.startKHz))
                Spacer()
                Text(Self.kHzText(axis.kHz(atFraction: 0.5)))
                Spacer()
                Text(Self.kHzText(axis.endKHz))
            } else {
                Text(" ")
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
    }

    // MARK: Gestures

    private func tapGesture(width: CGFloat) -> some Gesture {
        SpatialTapGesture()
            .onEnded { value in
                guard let axis = waterfall.axis, width > 0 else { return }
                let step = Double(radio.tuningStep.hz) / 1000
                let target = axis.tuneTarget(atFraction: Double(value.location.x / width), stepKHz: step)
                radio.tune(kHz: target)
                tapCount += 1
            }
    }

    private func panGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                // Horizontal drags only.
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                dragOffset = value.translation.width
            }
            .onEnded { value in
                defer { withAnimation(.easeOut(duration: 0.2)) { dragOffset = 0 } }
                guard width > 0,
                      abs(value.translation.width) > abs(value.translation.height) else { return }
                // Dragging right shows lower frequencies.
                let fraction = -Double(value.translation.width / width)
                let next = waterfall.viewport.panned(
                    byFraction: fraction,
                    fullSpanKHz: waterfall.fullSpanKHz,
                    offsetKHz: waterfall.offsetKHz,
                    maxZoom: waterfall.maxZoom
                )
                waterfall.setViewport(next, byUser: true)
            }
    }

    // MARK: Formatting

    static func kHzText(_ kHz: Double) -> String {
        if kHz >= 1000 {
            return String(format: "%.3f MHz", kHz / 1000)
        }
        return String(format: "%.1f kHz", kHz)
    }

    static func spanText(_ kHz: Double) -> String {
        kHz >= 1000 ? String(format: "%.1f MHz", kHz / 1000)
            : kHz >= 10 ? String(format: "%.0f kHz", kHz)
            : String(format: "%.1f kHz", kHz)
    }
}

/// Manual colour levels: floor and ceiling sliders with their values.
private struct WaterfallLevelsView: View {
    @Environment(RadioController.self) private var radio

    var body: some View {
        @Bindable var radio = radio
        VStack(alignment: .leading, spacing: 14) {
            Text("Waterfall levels")
                .font(.headline)
            levelRow(
                title: "Floor (black)",
                value: $radio.waterfallSettings.floorDBm,
                range: -150 ... -60
            )
            levelRow(
                title: "Ceiling (white)",
                value: $radio.waterfallSettings.ceilingDBm,
                range: -110 ... -10
            )
            Text("Signals below the floor are black; above the ceiling, white.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(minWidth: 280)
        .onChange(of: radio.waterfallSettings.floorDBm) { keepGap(movedFloor: true) }
        .onChange(of: radio.waterfallSettings.ceilingDBm) { keepGap(movedFloor: false) }
    }

    private func levelRow(title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(value.wrappedValue)) dBm")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
            Slider(value: value, in: range, step: 1)
        }
    }

    /// Keep the ceiling at least 20 dB above the floor.
    private func keepGap(movedFloor: Bool) {
        let floor = radio.waterfallSettings.floorDBm
        let ceiling = radio.waterfallSettings.ceilingDBm
        guard ceiling - floor < 20 else { return }
        if movedFloor {
            radio.waterfallSettings.ceilingDBm = floor + 20
        } else {
            radio.waterfallSettings.floorDBm = ceiling - 20
        }
    }
}
