import SwiftUI

struct ArchiveView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    let archive: NUPArchive
    @State private var search = ""
    @State private var nodes: [BrowserNode] = []
    @State private var loadedQuery: Query?
    @State private var selection = Set<Int>()
    @State private var confirmRemoval = false
    @State private var pendingRemoval = Set<Int>()
    @State private var pendingNewRemoval = Set<Int>()

    private struct Query: Equatable {
        let archive: UUID
        let package: Int
        let text: String
        let files: UUID?
        let selection: UUID?
    }

    private var package: NUPPackage { archive.packages[min(store.packageIndex, archive.packages.count - 1)] }
    private var currentQuery: Query {
        Query(archive: archive.snapshotID, package: package.id, text: search,
              files: store.editDraft?.fileRevision, selection: store.fileSelection?.id)
    }
    private var resultsReady: Bool { loadedQuery == currentQuery }
    private var icon: Data? {
        if let draft = store.editDraft?.packages[package.id] { return draft.icon }
        return package.metadata[3]
    }
    private var destination: ArchiveFileLocation {
        if selection.count == 1, let id = selection.first,
           let pending = store.editDraft?.additions.first(where: { $0.nodeID == id }),
           let location = archive.fileLocation(node: pending.directory, package: package.id) { return location }
        if selection.count == 1, let id = selection.first,
           let location = archive.fileLocation(node: id, package: package.id) { return location }
        let id = package.romfs ?? package.exefs ?? package.root
        return archive.fileLocation(node: id, package: package.id) ?? ArchiveFileLocation(directory: package.root, path: "/")
    }
    private var selectedFiles: Set<Int> {
        Set(selection.filter { $0 >= archive.directories.count }.map { $0 - archive.directories.count })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .studioWindowHeader()
                .background(LinearGradient(colors: [Color.studioAccent.opacity(0.07), .clear],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
            Divider()
            HStack(spacing: 12) {
                Picker(language.text("Ansicht"), selection: $store.showingArchiveMetadata) {
                    Text(language.text("Inhalte")).tag(false)
                    Text(language.text("Metadaten")).tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(minWidth: 192, idealWidth: 224, maxWidth: 260).accessibilityLabel(language.text("Ansicht"))
                Spacer(minLength: 0)
                if !store.showingArchiveMetadata {
                    fileActions
                    WorkspaceSearchField(placeholder: language.text("Dateien suchen"), text: $search)
                        .disabled(store.fileSelection != nil)
                } else {
                    Text(archive.permitsEditing
                         ? language.text("Änderungen werden vorgemerkt und erst mit Übernehmen gespeichert.")
                         : language.text("Metadaten sind in diesem Nur-Lesen-Modus schreibgeschützt."))
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                }
            }.padding(.horizontal, 22).padding(.vertical, 11)
            if !store.showingArchiveMetadata { fileBrowser }
            else {
                MetadataView(store: store, package: package)
                    .id("\(archive.url.path):\(package.id):\(store.profile.rawValue)")
            }
        }
        .task(id: currentQuery) {
            let request = currentQuery, snapshot = archive, draft = store.editDraft
            let index = request.package, query = request.text
            if let focus = store.fileSelection, focus.snapshot == archive.snapshotID, focus.package == index {
                store.showingArchiveMetadata = false; selection = focus.nodes; loadedQuery = request
                nodes = focus.nodes.sorted().map { node in
                    let file = snapshot.files[node - snapshot.directories.count]
                    let parent = snapshot.fileLocation(node: node, package: index)!.path
                    return BrowserNode(id: node, name: (parent == "/" ? "" : parent) + "/" + file.name,
                        size: file.size, storedSize: file.storedSize, codec: file.codec)
                }
                return
            }
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(140)) }
            guard !Task.isCancelled else { return }
            let filtered = await Task.detached(priority: .userInitiated) {
                draft?.nodes(package: index, query: query) ?? BrowserTreeSearch.matching(snapshot.browserNodes(package: index), query: query)
            }.value
            guard !Task.isCancelled, request == currentQuery else { return }
            nodes = filtered; loadedQuery = request
        }
        .onChange(of: search) { _, _ in selection.removeAll() }
        .onChange(of: store.packageIndex) { _, _ in
            if let focus = store.fileSelection, focus.package == store.packageIndex, focus.snapshot == archive.snapshotID {
                selection = focus.nodes
            } else { selection.removeAll(); store.fileSelection = nil }
        }
        .onChange(of: archive.snapshotID) { _, _ in selection.removeAll() }
        .confirmationDialog(language.text("\(String(describing: pendingRemoval.count + pendingNewRemoval.count)) Datei(en) zum Entfernen vormerken?"), isPresented: $confirmRemoval) {
            Button(language.text("Entfernen vormerken"), role: .destructive) {
                if !pendingRemoval.isEmpty { store.editFiles(directory: package.root, removing: pendingRemoval) }
                store.removeStagedFiles(pendingNewRemoval)
            }
        } message: {
            Text(language.text("Erst Übernehmen entfernt vorhandene Dateien aus dem Paket. Vorgemerkte neue Dateien werden nur aus dem Entwurf genommen. Bisherige Datenblöcke können in der NUP verbleiben; die NUP wird nicht verkleinert."))
        }
    }
    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            if archive.openedReadOnly {
                Label(language.text("Nur lesen · Zum Bearbeiten den Öffnungsmodus ändern und erneut öffnen."), systemImage: "lock.fill")
                    .font(.callout).foregroundStyle(.secondary)
            } else if !archive.hasCanonicalLayout {
                HStack(spacing: 12) {
                    Label(language.text("Nur Lesen · Abweichender Containeraufbau. Prüfen und Entpacken sind verfügbar."), systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                    Spacer()
                    Button(language.text("Containeraufbau reparieren …")) { store.diagnose(archive.url) }.disabled(store.busy)
                }
            } else if !archive.orderRepairs.isEmpty {
                HStack(spacing: 12) {
                    Label(language.text("Nur Lesen · Ordner stehen vor Dateien. Die Sortierung muss korrigiert werden."), systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                    Spacer()
                    Button(language.text("Sortierung reparieren …")) { store.diagnose(archive.url) }.disabled(store.busy)
                }
            } else if !archive.hasCanonicalUUID {
                HStack(spacing: 12) {
                    Label(language.text("Nur Lesen · Die Paket-UUID weicht ab. Prüfen und Entpacken sind verfügbar."), systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                    Spacer()
                    Button(language.text("UUID reparieren …")) { store.diagnose(archive.url, uuidOnly: true) }
                        .disabled(store.busy)
                }
            }
            if archive.revision.hasNoWriteBits {
                Label(language.text("Dateirechte stehen auf „Nur Lesen“. Zum Ändern im Finder die Schreibrechte prüfen und die NUP erneut öffnen."), systemImage: "lock")
                    .font(.callout).foregroundStyle(.orange).textSelection(.enabled)
            }
            HStack(spacing: 15) {
                Group {
                    if let data = icon, let image = NSImage(data: data) {
                        Image(nsImage: image).resizable().scaledToFit()
                    } else {
                        NUPDocumentIcon(size: 62)
                    }
                }
                .frame(width: 72, height: 72)
                .background(.tint.opacity(0.09))
                .clipShape(RoundedRectangle(cornerRadius: 15))
                .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.primary.opacity(0.09)))
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    let name = store.editDraft?.packages[package.id].name ?? package.text(5, profile: store.profile)
                    let title = name.isEmpty ? archive.url.deletingPathExtension().lastPathComponent : name
                    Text(title).font(.title2.bold()).accessibilityHeading(.h1).lineLimit(2).textSelection(.enabled).help(title)
                        .accessibilityAddTraits(.isHeader)
                    Text(archive.url.lastPathComponent).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(archive.url.path)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { statistics; compressionInfo }
                        VStack(alignment: .leading, spacing: 5) { statistics; compressionInfo }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if store.library != nil {
                    Button { store.section = .library } label: {
                        Label(language.text("Zur Bibliothek"), systemImage: "books.vertical")
                    }.labelStyle(.iconOnly).buttonStyle(.borderless).help(language.text("Zur Bibliothek"))
                }
                Menu {
                    if store.editDraft != nil {
                        Button(language.text("Speichern unter …"), action: store.saveDraftAs)
                            .disabled(store.editDraft?.validationError != nil)
                        Divider()
                    }
                    Button(language.text("Struktur prüfen")) { store.verify(deep: false) }
                    Button(language.text("Vollständig mit SHA-256 prüfen")) { store.verify(deep: true) }
                    if archive.compression.count(.zstandard) > 0 {
                        Button(language.text("Zstandard-Stufe ermitteln"), action: store.estimateZstandardLevel)
                    }
                    if let report = store.lastInspection, report.url == archive.url {
                        Button(language.text("Letztes Prüfergebnis anzeigen")) { store.repairReport = report }
                    }
                    Divider()
                    Button(language.text("Kompression konvertieren …"), action: store.showConversion)
                    extractSelectionButton(selection).disabled(store.showingArchiveMetadata)
                    Button(language.text("Gesamte NUP entpacken …") + " · " + archive.compression.unpackedSize,
                           action: store.extractAll)
                    Button(language.text("Nur ausgewähltes Paket entpacken …") + " · " + archive.compression(package: package.id).unpackedSize) {
                        store.extract()
                    }
                    Button(language.text("Nur ExeFS entpacken …")) { store.extract(subtree: "exefs") }.disabled(package.exefs == nil)
                    Button(language.text("Nur RomFS entpacken …")) { store.extract(subtree: "romfs") }.disabled(package.romfs == nil)
                } label: {
                    Label(language.text("Weitere Aktionen"), systemImage: "ellipsis.circle")
                }.labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .frame(width: 32, height: 30).disabled(store.busy).help(language.text("Weitere Aktionen"))
            }
            HStack(spacing: 14) {
                Picker(language.text("Paket"), selection: $store.packageIndex) {
                    ForEach(archive.packages) { package in
                        Text("\(package.id + 1) · \(package.kindName(in: language)) · \(package.versionString) · \(archive.compression(package: package.id).unpackedSize)").tag(package.id)
                    }
                }.frame(minWidth: 220, idealWidth: 270, maxWidth: 325).disabled(store.busy)
                    .help(language.text("Entpackte Größe: \(archive.compression(package: package.id).unpackedSize)"))
                HStack(spacing: 6) {
                    Text(language.text("Titel-ID")).font(.callout)
                    Text(package.titleIDString).font(.callout.monospaced()).textSelection(.enabled)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(package.titleIDString, forType: .string)
                    } label: {
                        Label(language.text("Titel-ID kopieren"), systemImage: "doc.on.doc")
                            .labelStyle(.iconOnly).frame(width: 24, height: 28)
                    }.buttonStyle(.borderless).help(language.text("Titel-ID kopieren"))
                }.fixedSize()
                if package.flags & 1 != 0 {
                    Label(language.text("Standalone-Update"), systemImage: "square.stack.3d.up")
                        .labelStyle(.iconOnly).foregroundStyle(.secondary).help(language.text("Standalone-Update"))
                }
                Spacer(minLength: 0)
                if archive.packages.count > 1 {
                    let compression = archive.compression(package: package.id)
                    let title = compression.title(in: language)
                    let description = title == archive.compression.title(in: language) && !compression.details.isEmpty
                        ? compression.details : title
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            Text(language.text("Paket-Kompression")).foregroundStyle(.secondary)
                            Text(description)
                        }
                        Label(description, systemImage: "shippingbox")
                    }.font(.callout).help(language.text("Paket-Kompression") + "\n" + title + "\n" + compression.details)
                }
            }
        }
    }

    private var compressionInfo: some View {
        HStack(spacing: 8) {
            CompressionLabel(summary: archive.compression)
            if archive.compression.count(.zstandard) > 0 {
                let estimate = store.levelEstimate
                Button(action: store.estimateZstandardLevel) {
                    Label(estimate?.label.text(in: language) ?? language.text("Stufe ermitteln"),
                          systemImage: "magnifyingglass")
                }
                .controlSize(.small).disabled(store.busy)
                .help(estimate?.details.text(in: language) ?? language.text("Vergleicht Zstandard-Stufen 1 bis 19 anhand kleiner Stichproben. Die NUP bleibt unverändert."))
            }
        }
    }

    private var statistics: some View {
        Text(language.text("\(String(describing: archive.packages.count)) Pakete · \(String(describing: archive.files.count)) Dateien · \(String(describing: ByteCountFormatter.string(fromByteCount: Int64(clamping: archive.fileSize), countStyle: .file)))"))
            .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
    }

    private func extractSelectionButton(_ nodes: Set<Int>) -> some View {
        Button { store.extractSelection(nodes) } label: {
            Label(language.text("Auswahl entpacken …"), systemImage: "square.and.arrow.down")
        }
        .disabled(!resultsReady || store.busy || nodes.isEmpty || nodes.contains(where: { $0 < 0 }))
        .help(language.text("Auswahl entpacken …"))
    }

    private var fileActions: some View {
        HStack(spacing: 6) {
            extractSelectionButton(selection)
            Button { store.addFiles(directory: destination.directory) } label: {
                Label(language.text("Dateien hinzufügen …"), systemImage: "plus")
            }.disabled(!archive.permitsEditing).help(language.text("Dateien hinzufügen …"))
            Button {
                pendingRemoval = selectedFiles.subtracting(store.editDraft?.removals ?? [])
                pendingNewRemoval = Set(selection.filter { $0 < 0 })
                confirmRemoval = true
            } label: {
                Label(language.text("Dateien entfernen …"), systemImage: "trash")
            }.disabled(!archive.permitsEditing || (selectedFiles.subtracting(store.editDraft?.removals ?? []).isEmpty && !selection.contains(where: { $0 < 0 })))
                .help(language.text("Dateien entfernen …"))
            if !selectedFiles.intersection(store.editDraft?.removals ?? []).isEmpty {
                Button { store.restoreStagedFiles(selectedFiles) } label: {
                    Label(language.text("Entfernen zurücknehmen"), systemImage: "arrow.uturn.backward")
                }.help(language.text("Entfernen zurücknehmen"))
            }
        }.labelStyle(.iconOnly).controlSize(.large).disabled(store.busy || !resultsReady)
    }

    private var fileBrowser: some View {
        VStack(spacing: 0) {
            if store.fileSelection != nil {
                HStack(spacing: 12) {
                    Label(language.text("Prüfbefunde ausgewählt"), systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                    Spacer()
                    if let report = store.lastInspection { Button(language.text("Prüfergebnis")) { store.repairReport = report } }
                    Button(language.text("Alle Dateien zeigen")) { store.fileSelection = nil; selection.removeAll(); search = "" }
                }.padding(.horizontal, 22).padding(.bottom, 10).disabled(store.busy)
            }
            Table(loadedQuery?.package == package.id ? nodes : [], children: \.children, selection: $selection) {
                TableColumn(language.text("Name")) { node in
                    HStack(spacing: 8) {
                        Image(systemName: node.isDirectory ? "folder.fill" : "doc")
                            .foregroundStyle(selection.contains(node.id) ? Color.white : (node.isDirectory ? Color.studioAccent : .secondary))
                            .frame(width: 18)
                            .accessibilityLabel(node.isDirectory ? language.text("Ordner") : language.text("Datei"))
                        Text(node.name).lineLimit(1).truncationMode(.middle).help(node.name)
                            .strikethrough(node.id >= archive.directories.count && store.editDraft?.removals.contains(node.id - archive.directories.count) == true)
                        if node.id < 0 { Image(systemName: "plus.circle.fill").foregroundStyle(selection.contains(node.id) ? Color.white : .green).accessibilityLabel(language.text("Hinzufügen vorgemerkt")).help(language.text("Hinzufügen vorgemerkt")) }
                        else if node.id >= archive.directories.count && store.editDraft?.removals.contains(node.id - archive.directories.count) == true {
                            Image(systemName: "minus.circle.fill").foregroundStyle(selection.contains(node.id) ? Color.white : .orange).accessibilityLabel(language.text("Entfernen vorgemerkt")).help(language.text("Entfernen vorgemerkt"))
                        }
                    }.padding(.vertical, 5)
                        .accessibilityElement(children: .combine)
                        .foregroundStyle(selection.contains(node.id) ? Color.white : .primary)
                        .background(WorkspaceRowHighlight(selected: selection.contains(node.id)))
                }.width(min: 170, ideal: 260)
                TableColumn(language.text("Größe")) { node in
                    Text(size(node.size)).foregroundStyle(selection.contains(node.id) ? Color.white : .primary).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                }.width(90)
                TableColumn(language.text("Gespeichert")) { node in
                    Text(size(node.storedSize)).foregroundStyle(selection.contains(node.id) ? Color.white : .primary).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                }.width(language == .ro ? 128 : 100)
                TableColumn(language.text("Codec")) { node in
                    Text(node.id < 0 ? language.text("Neu") : (node.codec.flatMap(NUPCompressionCodec.init(rawValue:))?.shortName ?? "—"))
                        .font(.callout.monospaced()).foregroundStyle(selection.contains(node.id) ? Color.white : .primary)
                        .help(node.codec.flatMap(NUPCompressionCodec.init(rawValue:))?.name(in: language) ?? "")
                }.width(80)
            }
            .padding(.horizontal, 14)
            .contextMenu(forSelectionType: Int.self) { nodes in
                extractSelectionButton(nodes)
            }
            .accessibilityLabel(language.text("Inhalte"))
            .disabled(store.busy || !resultsReady)
            .overlay {
                if loadedQuery?.package != package.id { ProgressView().controlSize(.small) }
                else if nodes.isEmpty {
                    ContentUnavailableView(search.isEmpty ? language.text("Dieses Paket ist leer.") : language.text("Keine passenden Dateien."),
                                           systemImage: search.isEmpty ? "folder" : "magnifyingglass")
                        .allowsHitTesting(false)
                }
            }
            if archive.permitsEditing {
                HStack {
                    Label(language.text("Ziel: \(String(describing: destination.path))"), systemImage: "folder")
                        .lineLimit(1).truncationMode(.middle)
                        .help(destination.path + "\n" + language.text("Ordner in der Liste auswählen, um das Ziel für neue Dateien festzulegen."))
                    Spacer()
                    Image(systemName: "info.circle")
                        .accessibilityLabel(language.text("Änderungen werden vorgemerkt und erst mit Übernehmen gespeichert."))
                        .help(language.text("Dateiänderungen werden vorgemerkt. Erst Übernehmen speichert sie gemeinsam mit den Metadaten; vorhandene Dateien werden nicht neu komprimiert."))
                }.font(.callout).foregroundStyle(.secondary).padding(.horizontal, 22).padding(.vertical, 8)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func size(_ size: UInt64?) -> String {
        size.map { ByteCountFormatter.string(fromByteCount: Int64(clamping: $0), countStyle: .file) } ?? "—"
    }
}
