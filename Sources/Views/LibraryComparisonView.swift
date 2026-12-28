import SwiftUI

struct LibraryComparisonView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    let library: LibrarySnapshot
    @ObservedObject var metadata: LibraryMetadataStore
    @ObservedObject var store: WorkspaceStore
    @State private var source: URL
    @State private var destination: URL
    @State private var selection = Set<URL>()
    @State private var differencesOnly = true
    @State private var comparison: LibraryComparison?
    @State private var ready: Request?
    @State private var confirming = false
    @State private var failure: String?

    private struct Request: Equatable {
        let source: URL
        let target: URL
        let snapshot: UUID
        let metadata: Int
    }

    init(library: LibrarySnapshot, metadata: LibraryMetadataStore, store: WorkspaceStore) {
        self.library = library
        self.metadata = metadata
        self.store = store
        _source = State(initialValue: library.folder)
        _destination = State(initialValue: library.additionalFolders.first ?? library.folder)
    }

    private var request: Request {
        Request(source: source, target: destination, snapshot: library.id, metadata: metadata.revision)
    }

    private var plan: LibraryCopy? {
        guard !store.busy, ready == request, let comparison else { return nil }
        return LibraryCopy(comparison, selection: selection)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkspaceHeading(title: language.text("Bibliotheken abgleichen"), symbol: "arrow.left.arrow.right",
                             subtitle: language.text("Vergleich nach Titel-ID, Version und DLCs"))
            folders.disabled(store.busy)
            if store.busy {
                Spacer()
                WorkspaceProgress(store: store, compact: true)
                Spacer()
            } else {
                if let report = store.copyReport {
                    Label(report.message.text(in: language), systemImage: report.outcome == .success ? "checkmark.circle" : "exclamationmark.triangle")
                    if !report.failures.isEmpty {
                        ScrollView {
                            Text(verbatim: report.failures.joined(separator: "\n")).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 74)
                    }
                } else if let failure {
                    Text(verbatim: failure).foregroundStyle(.orange).textSelection(.enabled)
                }
                if let comparison, ready == request {
                    results(comparison)
                } else {
                    ProgressView(language.text("Bibliotheken vergleichen …"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider()
            footer
        }
        .padding(24).frame(width: 850, height: 610)
        .interactiveDismissDisabled(store.busy)
        .onChange(of: source) { clearReport() }
        .onChange(of: destination) { clearReport() }
        .task(id: request) {
            let key = request
            confirming = false
            if ready?.source != key.source || ready?.target != key.target || ready?.snapshot != key.snapshot {
                selection.removeAll()
            }
            let snapshot = library, items = metadata.items
            let worker = Task.detached(priority: .utility) {
                LibraryComparison(snapshot: snapshot, metadata: items, source: key.source, destination: key.target)
            }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, request == key else { return }
            selection.formIntersection(result.rows.compactMap { $0.copy?.entry.url })
            comparison = result
            ready = key
        }
    }

    private func clearReport() {
        failure = nil
        store.copyReport = nil
    }

    private var folders: some View {
        HStack(spacing: 12) {
            Picker(language.text("Quelle"), selection: $source) {
                ForEach(library.folders, id: \.self) { root in Text(verbatim: root.path).tag(root) }
            }.truncationMode(.middle).help(source.path)
            Button {
                let old = source
                source = destination
                destination = old
            } label: {
                Label(language.text("Richtung wechseln"), systemImage: "arrow.left.arrow.right").labelStyle(.iconOnly)
            }.help(language.text("Richtung wechseln"))
            Picker(language.text("Ziel"), selection: $destination) {
                ForEach(library.folders, id: \.self) { root in Text(verbatim: root.path).tag(root) }
            }.truncationMode(.middle).help(destination.path)
        }
    }

    @ViewBuilder private func results(_ comparison: LibraryComparison) -> some View {
        if comparison.overlapping {
            ContentUnavailableView(language.text("Bitte zwei getrennte Ordner wählen."), systemImage: "folder")
        } else {
            let rows = differencesOnly ? comparison.rows.filter { $0.difference != .matching } : comparison.rows
            let candidates = Set(comparison.rows.compactMap { $0.copy?.entry.url })
            if comparison.unavailable {
                Label(language.text("Offline-Vergleich mit gespeicherten Daten. Kopieren ist gesperrt."), systemImage: "externaldrive.badge.exclamationmark")
            } else if comparison.incomplete {
                Label(language.text("Kopieren erfordert vollständig eingelesene Ordner und eindeutige Titel-IDs im Ziel."), systemImage: "info.circle")
            }
            HStack {
                Toggle(language.text("Nur Unterschiede"), isOn: $differencesOnly)
                Spacer()
                Text(language.text("\(String(rows.count)) von \(String(comparison.rows.count)) Einträgen"))
                    .monospacedDigit().foregroundStyle(.secondary)
                Button(selection == candidates && !selection.isEmpty ? language.text("Auswahl aufheben") : language.text("Alle fehlenden auswählen")) {
                    selection = selection == candidates ? [] : candidates
                }.disabled(candidates.isEmpty)
            }
            if rows.isEmpty {
                ContentUnavailableView(comparison.rows.isEmpty ? language.text("Keine NUP-Dateien gefunden.") :
                    language.text("Paketstände gleich"), systemImage: comparison.rows.isEmpty ? "folder" : "checkmark.circle")
            } else {
                List(rows) { row in
                    LibraryComparisonRow(row: row, selection: $selection)
                }.listStyle(.inset)
            }
            Text(language.text("Nur fehlende Titel mit freiem Dateinamen lassen sich direkt in den Zielordner kopieren. Gleiche Paketstände belegen keine identischen Dateiinhalte."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        HStack {
            if store.busy {
                Button(language.text("Abbrechen"), action: store.cancel).keyboardShortcut(.cancelAction)
            } else {
                Button(language.text("Schließen")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                let copy = plan
                if let copy {
                    Text(description(copy)).monospacedDigit().foregroundStyle(.secondary)
                }
                Button(language.text("Auswahl kopieren …")) { confirming = true }
                    .disabled(copy == nil).buttonStyle(.borderedProminent)
                    .alert(language.text("Auswahl kopieren?"), isPresented: $confirming, presenting: copy) { confirmed in
                        Button(language.text("Abbrechen"), role: .cancel) {}
                        Button(language.text("Kopieren")) { start(confirmed) }
                    } message: { confirmed in
                        Text(verbatim: description(confirmed) + "\n" + confirmed.destination.path + "\n\n" +
                             language.text("Jede Kopie wird vollständig geprüft. Bestehende Dateien bleiben erhalten."))
                    }
            }
        }
    }

    private func description(_ copy: LibraryCopy) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(copy.required), countStyle: .file)
        return language.text("\(String(copy.items.count)) NUP-Dateien") + " · " + size
    }

    private func start(_ copy: LibraryCopy) {
        guard !store.busy, ready == request, store.library?.id == copy.snapshotID,
              copy.source == source, copy.destination == destination else { return }
        clearReport()
        selection.removeAll()
        store.perform(.localized("Bibliotheken abgleichen"), transfer: true, reportFailure: { failure = $0 }) { context in
            let report = try copy.run(context: context)
            return JobResult(message: report.message, libraryCopy: report)
        }
    }
}

private struct LibraryComparisonRow: View {
    @Environment(\.appLanguage) private var language
    let row: LibraryComparison.Row
    @Binding var selection: Set<URL>

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Toggle(row.title, isOn: Binding(get: { selection.contains(row.id) }, set: {
                if $0 { selection.insert(row.id) } else { selection.remove(row.id) }
            })).labelsHidden().toggleStyle(.checkbox).disabled(row.copy == nil)
                .accessibilityLabel(row.title)
            DisclosureGroup {
                details(language.text("Quelle"), row.source)
                details(language.text("Ziel"), row.destination)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: row.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        if let id = row.titleID {
                            Text(verbatim: String(format: "%016llX", id)).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    value(row.source)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    value(row.destination)
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(row.difference.label(language)).fontWeight(.medium)
                        if row.nameConflict { Text(language.text("Namenskonflikt")).font(.caption) }
                        if row.dlcDiffers { Text(language.text("DLCs abweichend")).font(.caption) }
                        if let copy = row.copy {
                            Text(ByteCountFormatter.string(fromByteCount: copy.revision.size, countStyle: .file)).font(.caption)
                        }
                    }.frame(width: 146, alignment: .trailing)
                        .foregroundStyle(row.copy == nil ? Color.primary : Color.accentColor)
                }
            }
        }.padding(.vertical, 4)
    }

    private func value(_ files: [LibraryComparison.File]) -> some View {
        VStack(spacing: 3) {
            if files.count > 1 { Text(language.text("\(String(files.count)) NUP-Dateien")) }
            else if let item = files.first?.item, item.notice == nil {
                Text(verbatim: item.displayVersion ?? item.internalVersion.map(String.init) ?? "—")
                Text(verbatim: "\(item.dlcCount) DLC").font(.caption).foregroundStyle(.secondary)
            } else { Text(verbatim: "—") }
        }.lineLimit(1).frame(width: 108)
    }

    private func details(_ heading: String, _ files: [LibraryComparison.File]) -> some View {
        ForEach(files) { file in
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: heading + " · " + file.entry.relativePath).textSelection(.enabled)
                if let notice = file.item?.notice { Text(verbatim: notice).foregroundStyle(.orange) }
                if let packages = file.item?.packages {
                    Text(verbatim: packages.map { String(format: "%016llX · v%u", $0.titleID, $0.version) }
                        .joined(separator: "   ")).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
        }
    }
}
