import KiwiKit
import SwiftUI

/// Segmented mode picker: USB LSB AM AMN AMW FMN.
struct ModePicker: View {
    @Environment(RadioController.self) private var radio

    var body: some View {
        Picker("Mode", selection: modeBinding) {
            ForEach(KiwiMode.pickerOrder, id: \.self) { mode in
                Text(mode.uiLabel).tag(mode)
            }
        }
        .pickerStyle(.segmented)
    }

    private var modeBinding: Binding<KiwiMode> {
        Binding(
            get: { radio.mode },
            set: { radio.setMode($0) }
        )
    }
}
