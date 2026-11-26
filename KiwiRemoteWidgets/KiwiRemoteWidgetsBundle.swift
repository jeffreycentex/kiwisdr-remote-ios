import SwiftUI
import WidgetKit

/// The KiwiRemoteWidgets extension: currently only the Live Activity.
@main
struct KiwiRemoteWidgetsBundle: WidgetBundle {
    var body: some Widget {
        KiwiLiveActivity()
    }
}
