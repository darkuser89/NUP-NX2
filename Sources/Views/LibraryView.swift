import SwiftUI

struct LibraryView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    @ObservedObject private var metadata: LibraryMetadataStore
    @AppStorage("libraryShowsCovers") private var showsCovers = false
    @State private var search = ""
    @State private var selection = Set<URL>()
    @State private var visible: [LibraryEntry] = []

    private struct Query: Equatable {
        var snapshot: UUID?
        var text: String
        var metadataRevision: Int
    }

    init(store: WorkspaceStore) {
        self.store = store
        self.metadata = store.libraryMetadata
        _visible = State(initialValue: store.library?.entries ?? [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let library = store.library {
                header(library)
                Divider()
                HStack(spacing: 12) {
                    HStack(spacing: 0) {
                        viewButton(language.text("Liste"), symbol: "list.bullet", covers: false)
                        viewButton(language.text("Coveransicht"), symbol: "square.grid.2x2", covers: true)
                    }
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(language.text("Ansicht"))
                    Text(language.text("\(String(describing: visible.count)) von \(String(describing: library.entries.count)) NUP-Dateien"))
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                    if metadata.loading {
                        ProgressView().controlSize(.small)
                            .help(language.text("Metadaten \(String(describing: metadata.completed))/\(String(describing: library.entries.count))"))
                    }
                    Spacer(minLength: 0)
                    WorkspaceSearchField(placeholder: language.text("Spielname oder Pfad suchen"), text: $search)
                }.padding(.horizontal, 22).padding(.vertical, 12)
                if visible.isEmpty {
                    ContentUnavailableView(search.isEmpty ? language.text("Keine NUP-Dateien gefunden.") : language.text("Keine passenden NUP-Dateien."),
                                           systemImage: search.isEmpty ? "folder" : "magnifyingglass")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if showsCovers { coverGrid }
                else { gameTable }
                if !library.warnings.isEmpty {
                    DisclosureGroup(language.text("\(String(describing: library.warnings.count)) Hinweise zur Ordnersuche")) {
                        ScrollView { Text(library.warnings.joined(separator: "\n")).font(.caption).textSelection(.enabled) }
                            .frame(maxHeight: 90)
                    }.padding(.horizontal, 24).padding(.vertical, 10)
                }
            } else {
                VStack(spacing: 15) {
                    if store.busy { ProgressView() }
                    else {
                        Image(systemName: store.rememberedLibraryFolder == nil ? "books.vertical.fill" : "externaldrive.badge.exclamationmark")
                            .font(.system(size: 42, weight: .medium)).foregroundStyle(.tint)
                            .frame(width: 86, height: 86)
                            .background(.tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 22))
                    }
                    Text(language.text("Deine NUP-Sammlung")).font(.title.bold())
                    if let folder = store.rememberedLibraryFolder {
                        Text(folder.path).font(.callout.monospaced()).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    }
                    Text(store.libraryUnavailableMessage?.text(in: language) ??
                         (store.busy ? language.text("Der gespeicherte Ordner wird eingelesen …") :
                            language.text("Ordner auswählen und alle NUP-Dateien einschließlich Unterordnern anzeigen.")))
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(3).frame(maxWidth: 410)
                    if !store.busy {
                        HStack(spacing: 10) {
                            if store.rememberedLibraryFolder != nil {
                                Button(language.text("Erneut versuchen"), action: store.refreshLibrary).buttonStyle(.borderedProminent)
                                Button(language.text("Ordner auswählen …"), action: store.chooseLibrary)
                            } else {
                                Button(language.text("Ordner auswählen …"), action: store.chooseLibrary).buttonStyle(.borderedProminent)
                            }
                        }.controlSize(.large).padding(.top, 5)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
            }
        }
        .disabled(store.busy)
        .task(id: Query(snapshot: store.library?.id, text: search, metadataRevision: search.isEmpty ? 0 : metadata.revision)) {
            let snapshot = store.library
            let query = search, items = metadata.items
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(140)) }
            guard !Task.isCancelled else { return }
            let rows: [LibraryEntry]
            if query.isEmpty { rows = snapshot?.entries ?? [] }
            else {
                rows = await Task.detached(priority: .userInitiated) { snapshot?.matching(query, metadata: items) ?? [] }.value
            }
            guard !Task.isCancelled else { return }
            visible = rows
            if !selection.isEmpty { selection.formIntersection(rows.lazy.map(\.url)) }
        }
    }

    private func viewButton(_ title: String, symbol: String, covers: Bool) -> some View {
        let selected = showsCovers == covers
        return Button { showsCovers = covers } label: {
            Label(title, systemImage: symbol).labelStyle(.iconOnly)
                .foregroundStyle(selected ? Color.white : .primary)
                .frame(width: 39, height: 24)
                .background(selected ? Color.studioAccent : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(title)
    }

    private func header(_ library: LibrarySnapshot) -> some View {
        HStack(spacing: 12) {
            WorkspaceHeading(title: language.text("NUP-Bibliothek"), symbol: "books.vertical.fill", subtitle: library.folder.path)
                .help(language.text("Spielnamen und Cover werden lokal aus den Metadaten nachgeladen. Die Spieldaten werden nicht entpackt."))
            HStack(spacing: 8) {
                Button(action: store.chooseLibrary) { Label(language.text("Ordner auswählen …"), systemImage: "folder") }
                    .help(language.text("Ordner auswählen …"))
                Button(action: store.refreshLibrary) { Label(language.text("Neu einlesen"), systemImage: "arrow.clockwise") }
                    .help(language.text("Neu einlesen"))
            }.labelStyle(.iconOnly)
            Divider().frame(height: 18)
            Button(language.text("Cover …")) { editCover(selection) }.disabled(selection.count != 1)
            Button(language.text("Öffnen")) { open(selection) }
                .buttonStyle(.borderedProminent).disabled(selection.count != 1)
        }.padding(.horizontal, 22).padding(.vertical, 16)
    }

    private var gameTable: some View {
        Table(visible, selection: $selection) {
            TableColumn(language.text("Spiel")) { entry in
                LibraryGameRow(entry: entry, metadata: metadata) { store.requestLibraryCover(entry.url) }
            }.width(min: 210, ideal: 320)
            TableColumn(language.text("Kompression")) { entry in
                LibraryCompressionCell(url: entry.url, metadata: metadata)
            }.width(184)
            TableColumn(language.text("Größe")) { entry in
                Text(size(entry)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
            }.width(90)
        }.padding(.horizontal, 14)
            .contextMenu(forSelectionType: URL.self) { selected in
                actions(selected)
            } primaryAction: { selected in open(selected) }
    }

    private var coverGrid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 152, maximum: 210), spacing: 12)], spacing: 14) {
                ForEach(visible) { entry in
                    let selected = selection.contains(entry.url)
                    let item = metadata.items[entry.url]
                    Button { selection = [entry.url] } label: {
                        VStack(spacing: 7) {
                            LibraryArtwork(entry: entry, metadata: metadata, size: 112)
                                .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                            Text(item?.title ?? entry.url.deletingPathExtension().lastPathComponent)
                                .font(.callout.weight(.semibold)).lineLimit(2, reservesSpace: true).multilineTextAlignment(.center)
                            Text(size(entry)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            LibraryCompressionCell(url: entry.url, metadata: metadata, compact: true).frame(height: 28)
                        }
                        .padding(9).frame(maxWidth: .infinity)
                        .background(Color.studioAccent.opacity(selected ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? Color.studioAccent : .clear, lineWidth: 2))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityAction(named: Text(language.text("Öffnen"))) { open([entry.url]) }
                    .simultaneousGesture(TapGesture(count: 2).onEnded { open([entry.url]) })
                    .contextMenu { actions([entry.url]) }
                    .help(item?.notice.map { entry.relativePath + "\n" + $0 } ?? entry.relativePath)
                }
            }.padding(.horizontal, 16).padding(.bottom, 16)
        }.onKeyPress(.return) {
            guard selection.count == 1, !store.busy else { return .ignored }
            open(selection)
            return .handled
        }
    }

    @ViewBuilder private func actions(_ selected: Set<URL>) -> some View {
        Button(language.text("Öffnen")) { open(selected) }.disabled(selected.count != 1 || store.busy)
        Button(language.text("Cover hinzufügen / ändern …")) { editCover(selected) }.disabled(selected.count != 1 || store.busy)
        Button(language.text("Diagnostizieren / reparieren …")) {
            if let url = selected.first { store.diagnose(url) }
        }.disabled(selected.count != 1 || store.busy)
    }

    private func size(_ entry: LibraryEntry) -> String {
        entry.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—"
    }

    private func open(_ selected: Set<URL>) {
        if selected.count == 1, let url = selected.first { store.open(url) }
    }

    private func editCover(_ selected: Set<URL>) {
        if selected.count == 1, let url = selected.first { store.requestLibraryCover(url) }
    }
}

private struct LibraryCompressionCell: View {
    @Environment(\.appLanguage) private var language
    let url: URL
    @ObservedObject var metadata: LibraryMetadataStore
    var compact = false

    var body: some View {
        let item = metadata.items[url]
        if let summary = item?.compression {
            CompressionLabel(summary: summary, compact: compact)
        } else {
            Text(item?.notice == nil ? "—" : language.text("Unbekannt"))
                .font(.caption).foregroundStyle(.secondary).help(item?.notice ?? "")
        }
    }
}
