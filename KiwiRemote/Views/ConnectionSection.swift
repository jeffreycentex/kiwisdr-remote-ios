import SwiftUI

/// Address, passwords, compression, Connect/Disconnect and the status line.
///
/// With `showsStatus == false` (the iPhone Duo split layout, where the radio
/// pane shows `RadioStatusHeader` with the Connect button) the receiver name,
/// status line, Connect button and messages are left out and only the
/// address, favorites, passwords and compression remain.
struct ConnectionSection: View {
    var showsStatus = true

    @Environment(RadioController.self) private var radio
    @State private var showsPasswords = false

    var body: some View {
        @Bindable var bindable = radio
        let locked = radio.hasSession || radio.isBusy

        VStack(alignment: .leading, spacing: 12) {
            if showsStatus, let name = radio.receiverName {
                ReceiverNameText(name: name)
            }
            HStack(spacing: 8) {
                TextField("Receiver address (host:port)", text: $bindable.address)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit { Task { await radio.connect() } }
                    .textFieldStyle(.roundedBorder)
                    .disabled(locked)
                FavoritesMenu()
            }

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

            if showsStatus {
                HStack(spacing: 12) {
                    StatusSummary()
                    Spacer(minLength: 8)
                    ConnectButton()
                }
                ConnectionMessages()
            }
        }
    }
}

/// Receiver name, status line, limit countdown and messages: the top of the
/// radio pane in the iPhone Duo split layout.
struct RadioStatusHeader: View {
    /// The split layout puts Connect / Disconnect here.
    var showsConnectButton = false
    /// When set, a gear button opens the connection settings (address,
    /// favorites, passwords, compression).
    var onSettings: (() -> Void)? = nil

    @Environment(RadioController.self) private var radio

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let name = radio.receiverName {
                ReceiverNameText(name: name)
            }
            HStack(spacing: 12) {
                StatusSummary()
                Spacer(minLength: 8)
                if let onSettings {
                    Button(action: onSettings) {
                        Image(systemName: "gearshape")
                            .imageScale(.large)
                            .frame(minWidth: 32, minHeight: 32)
                    }
                    .accessibilityLabel("Connection settings")
                }
                if showsConnectButton {
                    ConnectButton()
                }
            }
            ConnectionMessages()
        }
    }
}

/// The split layout's connection settings: address, favorites, passwords
/// and compression, in a sheet opened from the radio pane's gear.
struct ConnectionSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                ConnectionSection(showsStatus: false)
                    .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct ReceiverNameText: View {
    let name: String

    var body: some View {
        Text(name)
            .font(.subheadline.weight(.semibold))
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Connect / Disconnect.
struct ConnectButton: View {
    @Environment(RadioController.self) private var radio

    var body: some View {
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
}

/// Status dot and text, plus the session-limit countdown.
private struct StatusSummary: View {
    @Environment(RadioController.self) private var radio

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            StatusLine(status: radio.status, text: radio.statusText, remoteAddress: radio.remoteAddress)
            if let countdown = radio.limitCountdownText {
                Label(countdown, systemImage: "timer")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// The transient notice and the last error.
private struct ConnectionMessages: View {
    @Environment(RadioController.self) private var radio

    var body: some View {
        if let notice = radio.notice {
            Label(notice, systemImage: "info.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let error = radio.lastError {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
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

/// Favorites menu next to the address field: pick one to connect, add the
/// current address, or remove the current one.
private struct FavoritesMenu: View {
    @Environment(RadioController.self) private var radio

    var body: some View {
        let currentID = radio.currentAddressFavoriteID
        let trimmedAddress = radio.address.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentIsFavorite = radio.favorites.contains { favorite in
            favorite.id == currentID || favorite.address == trimmedAddress
        }

        Menu {
            if radio.favorites.isEmpty {
                Text("No favorites yet")
            } else {
                Section("Favorites") {
                    ForEach(radio.favorites) { favorite in
                        Button {
                            Task { await radio.connect(favorite: favorite) }
                        } label: {
                            Text(favorite.name)
                            Text(favorite.address)
                        }
                    }
                }
            }
            Section {
                if currentIsFavorite {
                    Button(role: .destructive) {
                        for favorite in radio.favorites
                        where favorite.id == currentID || favorite.address == trimmedAddress {
                            radio.removeFavorite(id: favorite.id)
                        }
                    } label: {
                        Label("Remove current address", systemImage: "star.slash")
                    }
                } else {
                    Button {
                        radio.addCurrentAddressToFavorites()
                    } label: {
                        Label("Add current address to favorites", systemImage: "star")
                    }
                    .disabled(trimmedAddress.isEmpty)
                }
            }
        } label: {
            Image(systemName: currentIsFavorite ? "star.fill" : "star")
                .imageScale(.large)
                .frame(minWidth: 32, minHeight: 32)
        }
        .disabled(radio.isBusy)
        .accessibilityLabel("Favorites")
    }
}
