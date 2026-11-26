import SwiftUI

/// Root screen: connection, radio (frequency, mode, S-meter, volume) on top,
/// Quick Tune below. Scrolls on small screens.
struct ListenView: View {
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
