import SwiftUI
import UniformTypeIdentifiers

struct LibraryIntegrityView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    private let initialReport: LibraryIntegrity
    private var report: LibraryIntegrity { store.integrityReport ?? initialReport }
    @State private var issuesOnly = false
    @State private var exporting = false
    @State private var exportError: String?
    @State private var saved: URL?

    init(store: WorkspaceStore, report: LibraryIntegrity) {
        self.store = store
        self.initialReport = report
    }

    var body: some View {
        Group {
            if store.busy {
                VStack(alignment: .leading, spacing: 18) {
                    WorkspaceHeading(title: language.text("Integritätsprüfung"), symbol: "checkmark.shield", subtitle: "")
                    WorkspaceProgress(store: store)
                    Button(language.text("Abbrechen"), action: store.cancel).keyboardShortcut(.cancelAction)
                }
            } else { results }
        }
        .padding(24).frame(width: 720, height: 540, alignment: .topLeading)
        .interactiveDismissDisabled(exporting || store.busy)
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkspaceHeading(title: language.text("Integritätsprüfung"), symbol: "checkmark.shield",
                             subtitle: report.summary.text(in: language))
            if report.cancelled {
                Label(language.text("Abgebrochen · Der Bericht enthält die abgeschlossenen Prüfungen."), systemImage: "pause.circle")
                    .foregroundStyle(.orange)
            }
            Toggle(language.text("Nur Fehler und Hinweise"), isOn: $issuesOnly)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(report.items) { item in
                        if !issuesOnly || item.hasIssue {
                            row(item)
                            Divider()
                        }
                    }
                    if issuesOnly && !report.items.contains(where: \.hasIssue) {
                        Text(language.text("Keine Auffälligkeiten")).foregroundStyle(.secondary)
                    }
                }
            }
            Text(language.text("Übersprungene NUPs haben dasselbe Änderungsdatum, dieselbe Dateikennung und denselben Header wie bei der letzten erfolgreichen Prüfung. Eine vollständige Wiederholung liest auch diese Dateien erneut."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let exportError {
                Label(exportError, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            } else if let saved {
                Button(saved.lastPathComponent) { NSWorkspace.shared.activateFileViewerSelecting([saved]) }
                    .buttonStyle(.link).help(saved.path)
            }
            HStack {
                Button(language.text("Schließen")) { store.integrityReport = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                if exporting { ProgressView().controlSize(.small) }
                Menu(language.text("Bericht exportieren …")) {
                    Button("CSV") { export(.csv) }
                    Button("HTML") { export(.html) }
                }.fixedSize().disabled(report.items.isEmpty)
                Button(language.text("Alle erneut vollständig prüfen")) {
                    issuesOnly = false
                    exportError = nil
                    saved = nil
                    store.repeatLibraryIntegrity()
                }
            }.disabled(exporting || store.busy)
        }
    }

    private func row(_ item: LibraryIntegrity.Item) -> some View {
        let appearance: (String, Color) = switch item.state {
        case .passed: ("checkmark.circle.fill", .green)
        case .skipped: ("forward.end.circle", .secondary)
        case .review: ("wrench.and.screwdriver", .orange)
        case .failed: ("exclamationmark.triangle.fill", .red)
        }
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: appearance.0).foregroundStyle(appearance.1).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(store.libraryFolders.count > 1 ? item.id.path : item.entry.relativePath)
                    .fontWeight(.medium).lineLimit(2).truncationMode(.middle)
                    .help(item.id.path).textSelection(.enabled)
                if item.state != .skipped {
                    Text(language.text("\(String(item.checked)) Dateien geprüft · \(String(item.failed)) Dateifehler"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let success = item.lastSuccess {
                    Text(language.text("Letzte erfolgreiche Prüfung") + " · " + success.formatted(date: .abbreviated, time: .shortened))
                        .font(.callout).foregroundStyle(.secondary)
                }
                if !item.details.isEmpty {
                    Text(item.details.joined(separator: "\n")).font(.callout).textSelection(.enabled)
                }
                if item.failed > 0 {
                    Button(language.text("Erneut prüfen und mit zweiter NUP reparieren …")) {
                        store.nextIntegrityInspection = item.id
                        store.integrityReport = nil
                    }.disabled(exporting || store.busy || store.hasPendingEdits)
                }
                if !item.failures.isEmpty {
                    DisclosureGroup(language.text("Beschädigte Dateien (\(String(item.failures.count)))")) {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(item.failures) { failure in
                                Text(language.text("Paket \(String(failure.package + 1))") + " · " + failure.path + "\n" + failure.message)
                                    .font(.callout).textSelection(.enabled)
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 8)
            Text(item.state.title(in: language)).font(.callout.weight(.semibold)).fixedSize()
        }
        .padding(.vertical, 10)
    }

    private func export(_ format: LibraryIntegrity.Format) {
        guard !exporting else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format == .csv ? .commaSeparatedText : .html]
        panel.title = language.text("Bericht exportieren …")
        panel.message = language.text("Bitte einen neuen Dateinamen wählen. Vorhandene Dateien werden nicht ersetzt.")
        panel.nameFieldStringValue = "NUP-" + Date().ISO8601Format().replacingOccurrences(of: ":", with: "-") + "." + format.rawValue
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exporting = true
        exportError = nil
        saved = nil
        let language = language
        let report = report
        Task {
            defer { exporting = false }
            do {
                try await Task.detached(priority: .utility) { try report.export(format, to: url, language: language) }.value
                saved = url
            } catch { exportError = error.localizedDescription }
        }
    }
}
