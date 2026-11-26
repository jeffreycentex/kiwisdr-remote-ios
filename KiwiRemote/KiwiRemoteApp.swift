import SwiftUI

@main
struct KiwiRemoteApp: App {
    @State private var radio = RadioController()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ListenView()
                .environment(radio)
                .onChange(of: scenePhase) { _, phase in
                    // Audio keeps playing in the background (UIBackgroundModes
                    // audio). On return: resume after an interruption. Also
                    // sets the Live Activity's S-meter update rate.
                    radio.sceneActivityChanged(isActive: phase == .active)
                }
        }
    }
}
