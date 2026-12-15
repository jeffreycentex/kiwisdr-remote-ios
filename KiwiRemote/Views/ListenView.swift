import SwiftUI

/// Root screen.
///
/// - Compact size classes (every iPhone, and the closed iPhone Duo's cover
///   screen): one scrolling column: connection, radio (frequency, mode,
///   S-meter, recording, volume), Quick Tune, and the waterfall at the
///   bottom (off by default: a header bar with a Show button).
/// - Regular width and height (the iPhone Duo's inner display): an
///   `ArrangementView` split. Primary "radio" pane: big frequency,
///   S-meter, mode, recording, volume, with the waterfall (WaterfallCard)
///   on top; it runs only while that pane is on screen. Secondary
///   "controls" pane: connection, Quick Tune, DSP toggles. Each pane
///   scrolls on its own. The split adapts
///   to portrait / landscape and to half-folded postures by itself (Apple
///   recommends not using hinge updates for layout).
struct ListenView: View {
    @Environment(RadioController.self) private var radio
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var receiverList = ReceiverListService()
    @State private var showsFinder = false
    @State private var showsDSP = false
    @State private var showsRecordings = false
    /// Owned here, not by QuickTuneGrid, so folding / unfolding (which swaps
    /// layouts and rebuilds the grid) doesn't dismiss the editor.
    @State private var showsQuickTuneEditor = false
    /// Split layout: address, favorites and passwords live behind the gear
    /// in the radio pane's connection box.
    @State private var showsConnectionSettings = false

    private var usesSplitLayout: Bool {
        horizontalSizeClass == .regular && verticalSizeClass == .regular
    }

    var body: some View {
        NavigationStack {
            layout
                .navigationTitle("KiwiSDR")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            showsFinder = true
                        } label: {
                            Label("Find a receiver", systemImage: "magnifyingglass")
                        }
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button {
                            showsRecordings = true
                        } label: {
                            Label("Recordings", systemImage: "list.bullet.rectangle")
                        }
                        Button {
                            showsDSP = true
                        } label: {
                            Label("DSP and filters", systemImage: "slider.horizontal.3")
                        }
                    }
                }
                .navigationDestination(isPresented: $showsRecordings) {
                    RecordingsView(activeRecording: radio.recordingURL)
                }
                .sheet(isPresented: $showsFinder) {
                    FinderView(service: receiverList)
                }
                .sheet(isPresented: $showsDSP) {
                    DSPView()
                        .presentationDetents([.medium, .large])
                }
                .sheet(isPresented: $showsQuickTuneEditor) {
                    QuickTuneEditorView()
                }
                .sheet(isPresented: $showsConnectionSettings) {
                    ConnectionSettingsSheet()
                        .presentationDetents([.medium, .large])
                }
        }
        #if DEBUG
        .task { await openScreenshotScreen() }
        #endif
    }

    #if DEBUG
    /// Screenshot mode: open the requested screen once the radio has had a
    /// moment to connect (see ScreenshotMode).
    private func openScreenshotScreen() async {
        guard ScreenshotMode.isEnabled else { return }
        try? await Task.sleep(for: .seconds(2))
        switch ScreenshotMode.screen {
        case "finder": showsFinder = true
        case "dsp": showsDSP = true
        case "quicktune": showsQuickTuneEditor = true
        case "recordings": showsRecordings = true
        case "connection": showsConnectionSettings = usesSplitLayout
        default: break
        }
    }
    #endif

    /// No wrapping container: the ArrangementView must be the stack's root
    /// content, so the branch is chosen with a plain view-builder `if`.
    @ViewBuilder
    private var layout: some View {
        if usesSplitLayout {
            splitLayout
        } else {
            compactLayout
        }
    }

    // MARK: Compact (single column)

    private var compactLayout: some View {
        PaneScroll {
            ConnectionSection()
                .card()
            RadioCard(digitSize: 44, minimumScaleFactor: 0.5)
                .card()
            QuickTuneGrid(onEdit: { showsQuickTuneEditor = true })
                .card()
            // Off by default here: just a header bar with a Show button.
            WaterfallCard(onInnerDisplay: false, height: 120)
                .card()
        }
    }

    // MARK: Regular (iPhone Duo inner display)

    /// The ArrangementView is the NavigationStack's root content (not inside
    /// a ScrollView or other container); each pane has its own ScrollView.
    private var splitLayout: some View {
        ArrangementView {
            // Radio pane: waterfall, frequency, mode, S-meter, recording,
            // volume. Sized to fit the inner display without scrolling; the
            // ScrollView stays only as a fallback for large Dynamic Type.
            PaneScroll(spacing: 10, topPadding: 4) {
                // On by default here; the single-column layout has its own
                // switch (off by default).
                WaterfallCard(onInnerDisplay: true, height: 140)
                    .card()
                RadioCard(digitSize: 38, minimumScaleFactor: 0.5, spacing: 8)
                    .card()
            }
            .splitArrangementLayoutRatio(0.55)
        } secondary: {
            // Controls pane: connection (status, Connect, gear for address
            // and passwords) at the top, then Quick Tune and DSP toggles.
            PaneScroll(spacing: 10, topPadding: 4) {
                RadioStatusHeader(
                    showsConnectButton: true,
                    onSettings: { showsConnectionSettings = true }
                )
                .card()
                QuickTuneGrid(
                    minimumButtonWidth: 84,
                    isCompact: true,
                    onEdit: { showsQuickTuneEditor = true }
                )
                .card()
                DSPQuickToggles(onShowAll: { showsDSP = true })
                    .card()
            }
        }
        .arrangementViewStyle(.split)
    }
}

/// Frequency, mode, S-meter, recording and volume: shared by both layouts.
///
/// Note: FrequencyDisplay keeps its typing state in `@State`, so a fold or
/// unfold while typing a frequency (layout swap) closes the editor; the
/// stored frequency is unaffected.
private struct RadioCard: View {
    let digitSize: CGFloat
    let minimumScaleFactor: CGFloat
    var spacing: CGFloat = 16

    var body: some View {
        VStack(spacing: spacing) {
            FrequencyDisplay(digitSize: digitSize, minimumScaleFactor: minimumScaleFactor)
            ModePicker()
            SMeterView()
            RecordControl()
            VolumeSlider()
        }
    }
}

/// One scrolling column of cards: the single-column layout and each split
/// pane.
private struct PaneScroll<Content: View>: View {
    var spacing: CGFloat = 16
    /// Gap between the navigation bar and the first card.
    var topPadding: CGFloat = 16
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(spacing: spacing) {
                content
            }
            .padding(.horizontal)
            .padding(.bottom)
            .padding(.top, topPadding)
        }
        .scrollDismissesKeyboard(.interactively)
        // Only scroll (and show a scroll bar) when the content is taller
        // than the pane, e.g. with large Dynamic Type.
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(.systemGroupedBackground))
    }
}

private struct CardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

extension View {
    /// Grouped-style rounded card.
    func card() -> some View {
        modifier(CardModifier())
    }
}

#Preview("Compact (iPhone, Duo cover screen)") {
    ListenView()
        .environment(RadioController())
        .environment(\.horizontalSizeClass, .compact)
        .environment(\.verticalSizeClass, .regular)
}

#Preview("Regular (Duo inner display)") {
    ListenView()
        .environment(RadioController())
        .environment(\.horizontalSizeClass, .regular)
        .environment(\.verticalSizeClass, .regular)
}
