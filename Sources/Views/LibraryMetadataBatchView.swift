import SwiftUI

struct LibraryMetadataBatchView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.openWindow) private var openWindow
    @Environment(StudioHelpNavigation.self) private var helpNavigation
    @ObservedObject var store: WorkspaceStore
    @State private var hideCurrent = false
    @State private var comparing: LibraryMetadataBatch.Item?

    var body: some View {
        if let batch = store.metadataBatch {
            VStack(alignment: .leading, spacing: 14) {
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
                } else if batch.items.contains(where: { $0.state == .current }) &&
                            batch.items.contains(where: { $0.state != .current }) {
                    Toggle(language.text("Einträge ohne Änderungen ausblenden"), isOn: $hideCurrent)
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
                    } else {
                        Text(language.text("„Alle reparieren“ ergänzt fehlende Angaben, korrigiert Feldzuordnungen und übernimmt Original-Icons direkt in den reparierbaren NUPs. Die Spieldaten bleiben unverändert."))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack {
                    if store.busy {
                        Button(language.text("Abbrechen"), action: store.cancel).keyboardShortcut(.cancelAction)
                    } else {
                        Button(language.text("Schließen")) { store.metadataBatch = nil }.keyboardShortcut(.cancelAction)
                        Spacer()
                        if batch.readyCount > 0 {
                            Button(language.text("Alle reparieren (\(String(batch.readyCount)))"), action: store.repairLibraryMetadata)
                                .studioPrimaryAction().disabled(store.hasPendingEdits)
                        }
                    }
                }
                .studioDialogActions()
            }
            .padding(24).frame(width: 674, height: 510, alignment: .topLeading)
            .interactiveDismissDisabled(store.busy)
            .sheet(item: $comparing) { item in
                BatchMetadataComparison(item: item)
            }
        }
    }

    private func row(_ item: LibraryMetadataBatch.Item) -> some View {
        let label: (String, String, Color) = switch item.state {
        case .current: (language.text("Keine Änderung"), "checkmark.circle.fill", .green)
        case .unavailable: (language.text("Nicht prüfbar"), "questionmark.circle.fill", .orange)
        case .ready: (language.text("Reparierbar"), "wrench.and.screwdriver.fill", .orange)
        case .repaired: (language.text("Repariert"), "checkmark.seal.fill", .green)
        case .failed: (language.text("Fehler"), "exclamationmark.triangle.fill", .red)
        }
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: label.1).foregroundStyle(label.2).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(store.libraryFolders.count > 1 ? item.id.path : item.entry.relativePath).fontWeight(.medium).lineLimit(2).truncationMode(.middle)
                    .help(item.id.path).textSelection(.enabled)
                if !item.detail.isEmpty {
                    Text(item.detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if item.state == .ready {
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
