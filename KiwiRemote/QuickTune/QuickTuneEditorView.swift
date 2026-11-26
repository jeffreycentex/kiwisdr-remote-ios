import KiwiRemoteCore
import SwiftUI
import UniformTypeIdentifiers

/// Edits the Quick Tune presets: rename, change frequency, reorder, delete,
/// add (max 15), add the current frequency, reset to defaults, and import /
/// export the desktop `quicktune.txt` format. Changes are saved on Done.
struct QuickTuneEditorView: View {
    @Environment(RadioController.self) private var radio
    @Environment(\.dismiss) private var dismiss

    @State private var drafts: [PresetDraft] = []
    @State private var didLoad = false
    @State private var showsResetConfirmation = false
    @State private var showsImporter = false
    @State private var showsExporter = false
    @State private var exportDocument = QuickTuneDocument(text: "")
    @State private var alert: EditorAlert?

    private var canAdd: Bool { drafts.count < QuickTuneFile.maxPresets }
    /// Presets may hold any frequency the current receiver can tune, plus the
    /// standard range.
    private var validRange: FrequencyRange {
        let current = radio.frequencyRange
        let standard = FrequencyRange.standard
        return FrequencyRange(lowKHz: min(current.lowKHz, standard.lowKHz),
                              highKHz: max(current.highKHz, standard.highKHz))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach($drafts) { $draft in
                        PresetRow(draft: $draft, range: validRange)
                    }
                    .onDelete { drafts.remove(atOffsets: $0) }
                    .onMove { drafts.move(fromOffsets: $0, toOffset: $1) }
                } header: {
                    Text("\(drafts.count) of \(QuickTuneFile.maxPresets)")
                } footer: {
                    Text("Labels up to \(QuickTuneFile.maxLabelLength) characters. Frequencies in kHz, or with MHz / Hz.")
                }

                Section {
                    Button {
                        drafts.append(PresetDraft(name: "", frequencyText: ""))
                    } label: {
                        Label("Add preset", systemImage: "plus")
                    }
                    .disabled(!canAdd)
                    Button {
                        addCurrentFrequency()
                    } label: {
                        Label("Add current frequency", systemImage: "plus.circle")
                    }
                    .disabled(!canAdd)
                }

                Section {
                    Button {
                        showsImporter = true
                    } label: {
                        Label("Import quicktune.txt", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        prepareExport()
                    } label: {
                        Label("Export quicktune.txt", systemImage: "square.and.arrow.up")
                    }
                    Button(role: .destructive) {
                        showsResetConfirmation = true
                    } label: {
                        Label("Reset to defaults", systemImage: "arrow.counterclockwise")
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Quick Tune")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: save)
                }
            }
            .confirmationDialog("Replace all presets with the defaults?",
                                isPresented: $showsResetConfirmation,
                                titleVisibility: .visible) {
                Button("Reset to defaults", role: .destructive) {
                    drafts = QuickTuneFile.defaults.map(PresetDraft.init(preset:))
                }
            }
            .fileImporter(isPresented: $showsImporter,
                          allowedContentTypes: [.plainText, .text],
                          allowsMultipleSelection: false) { result in
                handleImport(result)
            }
            .fileExporter(isPresented: $showsExporter,
                          document: exportDocument,
                          contentType: .plainText,
                          defaultFilename: "quicktune") { result in
                if case .failure(let error) = result {
                    alert = EditorAlert(title: "Export failed", message: error.localizedDescription)
                }
            }
            .alert(item: $alert) { item in
                Alert(title: Text(item.title), message: Text(item.message), dismissButton: .default(Text("OK")))
            }
        }
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            drafts = radio.presets.map(PresetDraft.init(preset:))
        }
    }

    // MARK: Actions

    private func addCurrentFrequency() {
        guard canAdd else { return }
        let kHz = radio.frequencyKHz
        let label = String(FrequencyText.shortKHz(kHz).prefix(QuickTuneFile.maxLabelLength))
        drafts.append(PresetDraft(name: label, frequencyText: FrequencyText.shortKHz(kHz)))
    }

    /// Validates every row; returns the presets or an error message.
    private func validatedPresets() -> Result<[QuickTunePreset], EditorError> {
        var presets: [QuickTunePreset] = []
        for (index, draft) in drafts.enumerated() {
            let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                return .failure(EditorError(message: "Preset \(index + 1) needs a label."))
            }
            guard name.count <= QuickTuneFile.maxLabelLength else {
                return .failure(EditorError(message: "“\(name)” is longer than \(QuickTuneFile.maxLabelLength) characters."))
            }
            let text = FrequencyText.normalizedDecimal(draft.frequencyText)
            guard let kHz = FrequencyMath.parse(text, range: validRange) else {
                return .failure(EditorError(message: "“\(name)”: “\(draft.frequencyText)” is not a frequency in \(FrequencyText.range(validRange))."))
            }
            presets.append(QuickTunePreset(id: draft.id, name: name, frequencyKHz: kHz))
        }
        if presets.count > QuickTuneFile.maxPresets {
            return .failure(EditorError(message: "At most \(QuickTuneFile.maxPresets) presets."))
        }
        return .success(presets)
    }

    private func save() {
        switch validatedPresets() {
        case .success(let presets):
            radio.setPresets(presets)
            dismiss()
        case .failure(let error):
            alert = EditorAlert(title: "Can't save", message: error.message)
        }
    }

    private func prepareExport() {
        switch validatedPresets() {
        case .success(let presets):
            exportDocument = QuickTuneDocument(text: QuickTuneFile.format(presets))
            showsExporter = true
        case .failure(let error):
            alert = EditorAlert(title: "Can't export", message: error.message)
        }
    }

    private func handleImport(_ result: Result<[URL], any Error>) {
        switch result {
        case .failure(let error):
            alert = EditorAlert(title: "Import failed", message: error.localizedDescription)
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer {
                if accessing { url.stopAccessingSecurityScopedResource() }
            }
            let text: String
            do {
                let data = try Data(contentsOf: url)
                text = String(decoding: data, as: UTF8.self)
            } catch {
                alert = EditorAlert(title: "Import failed", message: error.localizedDescription)
                return
            }
            let parsed = QuickTuneFile.parse(text)
            guard !parsed.presets.isEmpty else {
                let details = parsed.warnings.isEmpty ? "" : "\n\n" + parsed.warnings.joined(separator: "\n")
                alert = EditorAlert(title: "No presets found", message: "The file has no valid “name, kHz” lines." + details)
                return
            }
            drafts = parsed.presets.map(PresetDraft.init(preset:))
            let summary = "Imported \(parsed.presets.count) presets. Tap Done to keep them."
            if parsed.warnings.isEmpty {
                alert = EditorAlert(title: "Imported", message: summary)
            } else {
                alert = EditorAlert(title: "Imported with warnings",
                                    message: summary + "\n\n" + parsed.warnings.joined(separator: "\n"))
            }
        }
    }
}

// MARK: - Row

private struct PresetRow: View {
    @Binding var draft: PresetDraft
    let range: FrequencyRange

    private var frequencyIsValid: Bool {
        draft.frequencyText.isEmpty
            || FrequencyMath.parse(FrequencyText.normalizedDecimal(draft.frequencyText), range: range) != nil
    }

    var body: some View {
        HStack(spacing: 8) {
            TextField("Label", text: $draft.name)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onChange(of: draft.name) { _, newValue in
                    if newValue.count > QuickTuneFile.maxLabelLength {
                        draft.name = String(newValue.prefix(QuickTuneFile.maxLabelLength))
                    }
                }
            TextField("kHz", text: $draft.frequencyText)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .font(.body.monospacedDigit())
                .foregroundStyle(frequencyIsValid ? Color.primary : Color.red)
                .frame(maxWidth: 120)
            Text("kHz")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Models

struct PresetDraft: Identifiable, Equatable {
    var id: UUID
    var name: String
    var frequencyText: String

    init(id: UUID = UUID(), name: String, frequencyText: String) {
        self.id = id
        self.name = name
        self.frequencyText = frequencyText
    }

    init(preset: QuickTunePreset) {
        self.init(id: preset.id, name: preset.name, frequencyText: FrequencyText.shortKHz(preset.frequencyKHz))
    }
}

private struct EditorError: Error {
    let message: String
}

private struct EditorAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

/// Plain-text document for `.fileExporter` (desktop `quicktune.txt` format).
struct QuickTuneDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]

    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        text = String(decoding: data, as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
