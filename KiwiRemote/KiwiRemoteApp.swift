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
                    // audio); only resume after an interruption on return.
                    if phase == .active {
                        radio.sceneDidBecomeActive()
                    }
                }
        }
    }
}
