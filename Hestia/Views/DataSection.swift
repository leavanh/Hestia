import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Einstellungen > Daten (Phase 18.6): alles als Datei exportieren und eine solche Datei wieder importieren. Der Import
/// ersetzt den ganzen Bestand und fragt vorher nach.
struct DataSection: View {
    @Environment(\.modelContext) private var context

    @State private var document: BackupDocument?
    @State private var isExporting = false
    @State private var isImporting = false
    @State private var prepared: BackupStore.Prepared?
    @State private var isConfirmingImport = false
    @State private var message: String?

    var body: some View {
        PaperSection(title: "Daten") {
            // Export und Import hängen an getrennten Zeilen: An derselben Ansicht verdrängen sich die Dateidialoge.
            SettingsRow("Daten exportieren", symbol: "square.and.arrow.up", identifier: "settings-export", action: export)
                .fileExporter(
                    isPresented: $isExporting,
                    document: document,
                    contentType: .json,
                    defaultFilename: "Hestia \(BackupDates(timeZone: .current).dayText(AppClock.now))"
                ) { result in
                    document = nil
                    switch result {
                    case .success: message = localized("Daten exportiert.")
                    case .failure: message = localized("Der Export hat nicht geklappt.")
                    }
                }
            SettingsRow("Daten importieren", symbol: "square.and.arrow.down", identifier: "settings-import") {
                message = nil
                isImporting = true
            }
            .fileImporter(isPresented: $isImporting, allowedContentTypes: [.json], onCompletion: read)
            Text(verbatim: message ?? localized("Alle Habits, Erledigungen, Pausen und Einstellungen in einer Datei."))
                .metaText()
                .foregroundStyle(Theme.inkSecondary)
                .accessibilityIdentifier("settings-data-message")
        }
        .alert("Daten ersetzen?", isPresented: $isConfirmingImport, presenting: prepared) { prepared in
            Button("Abbrechen", role: .cancel) {}
            Button("Ersetzen", role: .destructive) { replace(with: prepared) }
        } message: { prepared in
            Text(verbatim: localized("In der Datei: \(HabitCountText.text(prepared.habitCount)). Alle vorhandenen Habits, Erledigungen, Pausen und Einstellungen werden unwiderruflich ersetzt."))
        }
    }

    private func export() {
        message = nil
        do {
            document = BackupDocument(data: try BackupStore.export(from: context).encoded())
            isExporting = true
        } catch {
            message = localized("Der Export hat nicht geklappt.")
        }
    }

    private func read(_ result: Result<URL, any Error>) {
        do {
            let url = try result.get()
            // Dateien außerhalb der App sind nur zwischen diesen beiden Aufrufen lesbar.
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            prepared = try BackupStore.prepare(Data(contentsOf: url))
            isConfirmingImport = true
        } catch BackupError.newerVersion {
            message = localized("Die Datei stammt aus einer neueren Version von Hestia.")
        } catch BackupError.invalid {
            message = localized("Die Datei ist kein gültiger Export von Hestia.")
        } catch {
            message = localized("Die Datei lässt sich nicht lesen.")
        }
    }

    private func replace(with prepared: BackupStore.Prepared) {
        do {
            try BackupStore.replaceAll(with: prepared, in: context)
            message = localized("Daten importiert.")
        } catch {
            message = localized("Der Import hat nicht geklappt. Die bisherigen Daten sind unverändert.")
        }
        self.prepared = nil
    }
}

/// Die fertige Exportdatei für den Dateidialog des Systems.
nonisolated struct BackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
