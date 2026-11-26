import SwiftUI

/// Root screen: connection, radio (frequency, mode, S-meter, volume) on top,
/// Quick Tune below. Scrolls on small screens.
struct ListenView: View {
    @Environment(RadioController.self) private var radio
    @State private var receiverList = ReceiverListService()
    @State private var showsFinder = false
    @State private var showsDSP = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    ConnectionSection()
                        .card()
                    VStack(spacing: 16) {
                        FrequencyDisplay()
                        ModePicker()
                        SMeterView()
                        RecordControl()
                        VolumeSlider()
                    }
                    .card()
                    QuickTuneGrid()
                        .card()
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(.systemGroupedBackground))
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
                    NavigationLink {
                        RecordingsView(activeRecording: radio.recordingURL)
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
            .sheet(isPresented: $showsFinder) {
                FinderView(service: receiverList)
            }
            .sheet(isPresented: $showsDSP) {
                DSPView()
                    .presentationDetents([.medium, .large])
            }
        }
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

#Preview {
    ListenView()
        .environment(RadioController())
}
