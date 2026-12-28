import SwiftUI

struct LibraryMetadataBatchView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.openWindow) private var openWindow
    @Environment(StudioHelpNavigation.self) private var helpNavigation
    @ObservedObject var store: WorkspaceStore
    @State private var hideCurrent = false
    @State private var comparing: LibraryMetadataBatch.Item?
    @State private var completeRepair = false
    @State private var fields = Set(LibraryMetadataBatch.Field.allCases)
    @State private var excluded = Set<URL>()
    @State private var confirmFullRepair = false

    private var policy: LibraryMetadataBatch.Policy {
        completeRepair ? .full : .missing(fields)
    }

    var body: some View {
        if let batch = store.metadataBatch {
            let eligible = Set(batch.items.filter { $0.eligible(for: policy) }.map(\.id))
            let selected = eligible.subtracting(excluded)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    WorkspaceHeading(title: language.text("Metadaten der Auswahl"), symbol: "checkmark.shield",
                                     subtitle: batch.summary.text(in: language))
                    Spacer()
                    Button {
                        helpNavigation.showMetadataResults()
                        openWindow(id: StudioHelpView.windowID)
                    } label: {
                        Label(language.text("Prüfergebnisse erklären"), systemImage: "questionmark.circle")
                            .font(.title2).frame(width: 32, height: 32)
                    }
                    .buttonStyle(.borderless).labelStyle(.iconOnly)
                    .help(language.text("Prüfergebnisse erklären"))
                }
                if batch.cancelled {
                    Label(language.text("Abgebrochen"), systemImage: "pause.circle").foregroundStyle(.orange)
                }
                if store.busy {
                    WorkspaceProgress(store: store)
                } else {
                    settings(batch, eligible: eligible, selected: selected)
                }
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(batch.items) { item in
                            if !hideCurrent || item.state != .current {
                                row(item)
                                Divider()
                            }
                        }
                    }
                }
                if batch.readyCount > 0 {
                    if store.hasPendingEdits {
                        Label(language.text("Bitte den Entwurf zuerst übernehmen oder verwerfen und danach erneut prüfen."),
                              systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    } else if completeRepair {
                        Label(language.text("Die vollständige Reparatur korrigiert auch Feldzuordnungen und kann eigene Cover durch Original-Icons ersetzen."),
                              systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(language.text("Ergänzt fehlende Angaben direkt in den ausgewählten NUPs. Vorhandene Cover und Texte bleiben erhalten. Titel und Cover umfassen auch Sprachvarianten."))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                actions(batch, selected: selected)
            }
            .padding(22).frame(width: 740, height: 530, alignment: .topLeading)
            .interactiveDismissDisabled(store.busy)
            .sheet(item: $comparing) { item in
                BatchMetadataComparison(item: item, policy: policy)
            }
        }
    }

    @ViewBuilder
    private func settings(_ batch: LibraryMetadataBatch, eligible: Set<URL>, selected: Set<URL>) -> some View {
        if batch.readyCount > 0 {
            Picker(language.text("Reparaturmodus"), selection: $completeRepair) {
                Text(language.text("Nur Fehlendes ergänzen")).tag(false)
                Text(language.text("Vollständig reparieren")).tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            if !completeRepair {
                HStack(spacing: 14) {
                    ForEach(LibraryMetadataBatch.Field.allCases, id: \.self) { field in
                        Toggle(field.label(language), isOn: Binding(
                            get: { fields.contains(field) },
                            set: { if $0 { fields.insert(field) } else { fields.remove(field) } }
                        ))
                    }
                }
                .toggleStyle(.checkbox)
            }
        }
        HStack {
            if batch.readyCount > 0 {
                Button(language.text("Alle auswählen")) { excluded.subtract(eligible) }
                    .disabled(selected == eligible)
                Button(language.text("Keine auswählen")) { excluded = Set(batch.items.map(\.id)) }
                    .disabled(selected.isEmpty)
                Spacer()
            }
            if batch.items.contains(where: { $0.state == .current }) &&
               batch.items.contains(where: { $0.state != .current }) {
                Toggle(language.text("Einträge ohne Änderungen ausblenden"), isOn: $hideCurrent)
                    .toggleStyle(.checkbox)
            }
        }
    }

    private func actions(_ batch: LibraryMetadataBatch, selected: Set<URL>) -> some View {
        HStack {
            if store.busy {
                Button(language.text("Abbrechen"), action: store.cancel).keyboardShortcut(.cancelAction)
            } else {
                Button(language.text("Schließen")) { store.metadataBatch = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                if batch.readyCount > 0 {
                    Button(completeRepair ? language.text("Reparieren (\(String(selected.count)))") :
                        language.text("Ergänzen (\(String(selected.count)))")) {
                        if completeRepair { confirmFullRepair = true }
                        else { store.repairLibraryMetadata(selected: selected, policy: policy) }
                    }
                    .buttonStyle(.borderedProminent).disabled(store.hasPendingEdits || selected.isEmpty)
                    .confirmationDialog(language.text("Ausgewählte NUPs vollständig reparieren?"),
                                        isPresented: $confirmFullRepair, titleVisibility: .visible) {
                        Button(language.text("Vollständig reparieren"), role: .destructive) {
                            store.repairLibraryMetadata(selected: selected, policy: .full)
                        }
                        Button(language.text("Abbrechen"), role: .cancel) {}
                    } message: {
                        Text(language.text("Die vollständige Reparatur korrigiert auch Feldzuordnungen und kann eigene Cover durch Original-Icons ersetzen."))
                    }
                }
            }
        }
    }

    private func row(_ item: LibraryMetadataBatch.Item) -> some View {
        let eligible = item.eligible(for: policy)
        let detail = item.detail(for: policy, language: language)
        let label: (String, String, Color) = switch item.state {
        case .current: (language.text("Keine Änderung"), "checkmark.circle.fill", .green)
        case .unavailable: (language.text("Nicht prüfbar"), "questionmark.circle.fill", .orange)
        case .ready where !eligible: (language.text("Keine Änderung"), "minus.circle", .secondary)
        case .ready: (language.text("Reparierbar"), "wrench.and.screwdriver.fill", .orange)
        case .repaired: (language.text("Repariert"), "checkmark.seal.fill", .green)
        case .failed: (language.text("Fehler"), "exclamationmark.triangle.fill", .red)
        }
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Toggle(item.entry.relativePath, isOn: Binding(
                get: { eligible && !excluded.contains(item.id) },
                set: { if $0 { excluded.remove(item.id) } else { excluded.insert(item.id) } }
            ))
            .toggleStyle(.checkbox).labelsHidden().disabled(!eligible || store.busy)
            Image(systemName: label.1).foregroundStyle(label.2).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(store.libraryFolders.count > 1 ? item.id.path : item.entry.relativePath).fontWeight(.medium).lineLimit(2).truncationMode(.middle)
                    .help(item.id.path).textSelection(.enabled)
                if !detail.isEmpty {
                    Text(detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if eligible {
                    Button(language.text("Vorher und nachher")) { comparing = item }
                        .buttonStyle(.link).disabled(store.busy)
                }
            }
            Spacer(minLength: 8)
            Text(label.0).font(.callout.weight(.semibold)).fixedSize()
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }
}
