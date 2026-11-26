import SwiftUI

/// Address, passwords, compression, Connect/Disconnect and the status line.
struct ConnectionSection: View {
    @Environment(RadioController.self) private var radio
    @State private var showsPasswords = false

    var body: some View {
        @Bindable var bindable = radio
        let locked = radio.hasSession || radio.isBusy

        VStack(alignment: .leading, spacing: 12) {
            TextField("Receiver address (host:port)", text: $bindable.address)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit { Task { await radio.connect() } }
                .textFieldStyle(.roundedBorder)
                .disabled(locked)

            DisclosureGroup("Passwords", isExpanded: $showsPasswords) {
                VStack(spacing: 8) {
                    SecureField("Receiver password", text: $bindable.password)
                        .textContentType(.password)
                    SecureField("Time-limit exemption password", text: $bindable.exemptionPassword)
                        .textContentType(.password)
                }
                .textFieldStyle(.roundedBorder)
                .padding(.top, 8)
            }
            .disabled(locked)

            Toggle("Compression (saves data)", isOn: $bindable.compression)
                .disabled(locked)

            HStack(spacing: 12) {
                StatusLine(status: radio.status, text: radio.statusText, remoteAddress: radio.remoteAddress)
                Spacer(minLength: 8)
                Button {
                    Task { await radio.toggleConnection() }
                } label: {
                    if radio.hasSession {
                        Label("Disconnect", systemImage: "stop.fill")
                    } else {
                        Label("Connect", systemImage: "play.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(radio.hasSession ? Color.red : Color.accentColor)
                .disabled(radio.isBusy)
            }

            if let error = radio.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct StatusLine: View {
    let status: RadioStatus
    let text: String
    let remoteAddress: String?

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 10, height: 10)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(text)
                    .font(.subheadline)
                if status == .streaming, let remoteAddress {
                    Text(remoteAddress)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch status {
        case .idle: return .gray
        case .connecting, .reconnecting: return .orange
        case .streaming: return .green
        case .failed: return .red
        }
    }
}
