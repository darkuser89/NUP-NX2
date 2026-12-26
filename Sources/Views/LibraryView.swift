import SwiftUI

struct LibraryView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    @ObservedObject private var metadata: LibraryMetadataStore
    @AppStorage("libraryShowsCovers") private var showsCovers = false
    @State private var discardQueue = false
    @State private var search = ""
    @State private var filter = LibraryFilter()
    @State private var appliedFilter = LibraryFilter()
    @State private var filterText = ""
    @State private var appliedText = ""
    @State private var appliedSnapshot: UUID?
    @State private var selection = Set<URL>()
    @State private var anchor: URL?
    @State private var visible: [LibraryEntry] = []
    @State private var viewport = LibraryViewport()

    private struct Query: Equatable {
        var snapshot: UUID?
        var text: String
        var filter: LibraryFilter
        var metadataRevision: Int
    }

    private var currentResults: Bool {
        appliedFilter == filter && appliedText == search && appliedSnapshot == store.library?.id
    }

    init(store: WorkspaceStore) {
        self.store = store
        self.metadata = store.libraryMetadata
        _visible = State(initialValue: store.library?.entries ?? [])
        _appliedSnapshot = State(initialValue: store.library?.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let batch = store.pendingBatch {
                HStack {
                    Label(language.text("\(String(batch.items.count)) ausstehend") + " · " + batch.options.codec.shortName,
                          systemImage: "list.bullet.rectangle")
                    Spacer()
                    Button(language.text("Warteschlange fortsetzen …"), action: store.resumeBatch)
                    Button(language.text("Verwerfen")) { discardQueue = true }
                }
                .padding(.horizontal, 22).padding(.vertical, 10)
                .confirmationDialog(language.text("Gespeicherte Warteschlange verwerfen?"), isPresented: $discardQueue, titleVisibility: .visible) {
                    Button(language.text("Verwerfen"), role: .destructive, action: store.discardBatch)
                    Button(language.text("Abbrechen"), role: .cancel) {}
                }
                Divider()
            }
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
                    Text(selection.isEmpty
                         ? language.text("\(String(describing: visible.count)) von \(String(describing: library.entries.count)) NUP-Dateien")
                         : language.text("\(String(selection.count)) ausgewählt"))
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                    if !visible.isEmpty {
                        let all = selection.count == visible.count
                        let title = all ? language.text("Auswahl aufheben") : language.text("Alle auswählen")
                        Button {
                            selection = all ? [] : Set(visible.map(\.url))
                            anchor = nil
                        } label: {
                            Label(title, systemImage: all ? "minus.square" : "checkmark.square").labelStyle(.iconOnly)
                                .frame(width: 28, height: 30)
                        }
                        .buttonStyle(.borderless).help(title).disabled(!currentResults)
                    }
                    if metadata.loading {
                        ProgressView(value: Double(metadata.completed), total: Double(max(1, library.entries.count))).progressViewStyle(.circular).controlSize(.small)
                            .accessibilityLabel(language.text("Metadaten"))
                            .help(language.text("Metadaten \(String(describing: metadata.completed))/\(String(describing: library.entries.count))"))
                    }
                    Spacer(minLength: 0)
                    filterMenu
                    WorkspaceSearchField(placeholder: language.text("Spielname oder Pfad suchen"), text: $search)
                }.padding(.horizontal, 22).padding(.vertical, 12)
                if visible.isEmpty {
                    ContentUnavailableView(search.isEmpty && filter == LibraryFilter() ? language.text("Keine NUP-Dateien gefunden.") : language.text("Keine passenden NUP-Dateien."),
                                           systemImage: search.isEmpty ? "folder" : "magnifyingglass")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if showsCovers { coverGrid.disabled(!currentResults) }
                else { gameTable.disabled(!currentResults) }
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
        // Capture before AppKit can adjust the hidden table or lazy grid.
        .onReceive(store.$section) { viewport.showLibrary($0 == .library) }
        .onChange(of: showsCovers) { anchor = nil }
        // Only typing restarts the delay. Continuous metadata updates must
        // not postpone the search until the entire library finishes loading.
        .task(id: search) {
            let query = search
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(140)) }
            guard !Task.isCancelled else { return }
            filterText = query
        }
        .task(id: Query(snapshot: store.library?.id, text: filterText, filter: filter, metadataRevision: filterText.isEmpty && filter == LibraryFilter() ? 0 : metadata.revision)) {
            let snapshot = store.library
            let query = filterText, items = metadata.items, criteria = filter
            guard !Task.isCancelled else { return }
            let rows: [LibraryEntry]
            if query.isEmpty && criteria == LibraryFilter() { rows = snapshot?.entries ?? [] }
            else {
                rows = await Task.detached(priority: .userInitiated) { snapshot.map { criteria.apply(to: $0, search: query, metadata: items) } ?? [] }.value
            }
            guard !Task.isCancelled else { return }
            visible = rows
            appliedFilter = criteria
            appliedText = query
            appliedSnapshot = snapshot?.id
            if !selection.isEmpty { selection.formIntersection(rows.lazy.map(\.url)) }
            if let anchor, !selection.contains(anchor) { self.anchor = nil }
        }
    }

    private var filterMenu: some View {
        let active = filter != LibraryFilter()
        let name = filter.codec?.shortName ?? language.text("Filter")
        return Menu {
            Picker(language.text("Kompression"), selection: $filter.codec) {
                Text(language.text("Alle")).tag(NUPCompressionCodec?.none)
                ForEach(NUPCompressionCodec.allCases, id: \.self) { codec in
                    Text(codec.name(in: language)).tag(Optional(codec))
                }
            }.pickerStyle(.inline)
            Divider()
            Toggle(language.text("Nur doppelte Titel-IDs"), isOn: $filter.duplicatesOnly)
            Button(language.text("Filter zurücksetzen")) { filter = LibraryFilter() }.disabled(!active)
        } label: {
            Label(name, systemImage: filter.duplicatesOnly ? "square.on.square.fill" :
                    (active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"))
        }.fixedSize().help(language.text("Kompression und doppelte Titel-IDs filtern"))
    }

    private func viewButton(_ title: String, symbol: String, covers: Bool) -> some View {
        let selected = showsCovers == covers
        return Button { showsCovers = covers } label: {
            Label(title, systemImage: symbol).labelStyle(.iconOnly)
                .foregroundStyle(selected ? Color.white : .primary)
                .frame(width: 42, height: 30)
                .background(selected ? Color.studioAccent : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(title).accessibilityLabel(title)
    }

    private func header(_ library: LibrarySnapshot) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                libraryTitle(library).frame(minWidth: 245)
                Divider().frame(height: 24)
                selectionActions
            }
            VStack(alignment: .leading, spacing: 10) {
                libraryTitle(library)
                selectionActions
            }
        }.padding(.horizontal, 22).padding(.vertical, 14)
    }

    private func libraryTitle(_ library: LibrarySnapshot) -> some View {
        HStack(spacing: 8) {
            WorkspaceHeading(title: language.text("NUP-Bibliothek"), symbol: "books.vertical.fill", subtitle: library.folder.path)
                .help(language.text("Spielnamen und Cover werden lokal aus den Metadaten nachgeladen. Die Spieldaten werden nicht entpackt."))
            Button(action: store.chooseLibrary) { Label(language.text("Ordner auswählen …"), systemImage: "folder") }
                .help(language.text("Ordner auswählen …") + " (⇧⌘O)")
            Button(action: store.refreshLibrary) { Label(language.text("Neu einlesen"), systemImage: "arrow.clockwise") }
                .help(language.text("Neu einlesen") + " (⌘R)")
        }.labelStyle(.iconOnly)
    }

    private var selectionActions: some View {
        HStack(spacing: 9) {
            Button { checkMetadata(selection) } label: {
                Label(language.text("Metadaten prüfen"), systemImage: "checkmark.shield")
            }
            .help(language.text("Ausgewählte NUPs prüfen und mögliche Korrekturen anzeigen."))
            Button { store.prepareNames(selectedEntries(selection)) } label: {
                Label(language.text("Umbenennen …"), systemImage: "pencil.line")
            }
            .help(language.text("Vorschau der Dateinamen"))
            if selection.count > 1 {
                if selection.count < visible.count {
                    Button(language.text("Auswahl aufheben")) { selection.removeAll(); anchor = nil }
                }
                Button { convert(selection) } label: {
                    Label(language.text("Konvertieren …"), systemImage: "arrow.triangle.2.circlepath")
                }.buttonStyle(.borderedProminent)
            } else {
                Button(language.text("Cover …")) { editCover(selection) }
                Button(language.text("Konvertieren …")) { convert(selection) }
                Button(language.text("Öffnen")) { open(selection) }.buttonStyle(.borderedProminent)
            }
        }
        .disabled(!currentResults || selection.isEmpty)
    }

    private var gameTable: some View {
        Table(visible, selection: $selection) {
            TableColumn(language.text("Spiel")) { entry in
                let selected = selection.contains(entry.url)
                LibraryGameRow(entry: entry, metadata: metadata, selected: selected, showID: filter.duplicatesOnly) { store.requestLibraryCover(entry.url) }
                    .foregroundStyle(selected ? Color.white : .primary)
                    .tint(selected ? Color.white : .studioAccent)
                    .background(WorkspaceRowHighlight(selected: selected))
                    .background(LibraryScrollProbe(viewport: viewport))
            }.width(min: 210, ideal: 320)
            TableColumn(language.text("Kompression")) { entry in
                LibraryCompressionCell(url: entry.url, metadata: metadata)
                    .foregroundStyle(selection.contains(entry.url) ? Color.white : .primary)
                    .tint(selection.contains(entry.url) ? Color.white : .studioAccent)
            }.width(204)
            TableColumn(language.text("Größe")) { entry in
                Text(size(entry)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                    .foregroundStyle(selection.contains(entry.url) ? Color.white : .primary)
            }.width(90)
        }.padding(.horizontal, 14)
            .accessibilityLabel(language.text("NUP-Bibliothek"))
            .contextMenu(forSelectionType: URL.self) { selected in
                actions(selected)
            } primaryAction: { selected in open(selected) }
    }

    private func coverCard(_ entry: LibraryEntry, item: LibraryItemMetadata?, selected: Bool) -> some View {
        VStack(spacing: 7) {
            LibraryArtwork(entry: entry, metadata: metadata, size: 112)
                .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.studioAccent)
                            .font(.title2).padding(4).accessibilityHidden(true)
                    }
                }
            Text(item?.title ?? entry.url.deletingPathExtension().lastPathComponent)
                .font(.callout.weight(.semibold)).lineLimit(2, reservesSpace: true).multilineTextAlignment(.center)
            if filter.duplicatesOnly, let id = item?.titleID {
                Text(String(format: "%016llX", id)).font(.caption.monospaced())
            }
            Text(size(entry)).font(.callout.monospacedDigit()).foregroundStyle(selected ? Color.white : .secondary)
            LibraryCompressionCell(url: entry.url, metadata: metadata, compact: true).frame(height: 28)
        }
        .padding(9).frame(maxWidth: .infinity)
        .foregroundStyle(selected ? Color.white : .primary)
        .tint(selected ? Color.white : .studioAccent)
        .background(selected ? Color.studioAccent : .clear, in: RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
    }

    private func coverControl(_ entry: LibraryEntry, item: LibraryItemMetadata?, selected: Bool) -> some View {
        let values: [String?] = [size(entry), item?.compression?.title(in: language), item?.notice, entry.relativePath]
        let details = values.compactMap { $0 }.joined(separator: ", ")
        return Button { selectCover(entry.url, modifiers: NSEvent.modifierFlags) } label: {
            coverCard(entry, item: item, selected: selected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(Text(verbatim: item?.title ?? entry.name))
        .accessibilityValue(Text(verbatim: details))
    }

    private func coverButton(_ entry: LibraryEntry) -> some View {
        let selected = selection.contains(entry.url)
        let item = metadata.items[entry.url]
        let targets: Set<URL> = selected ? selection : [entry.url]
        let button = coverControl(entry, item: item, selected: selected)
            .accessibilityAction(named: Text(language.text("Cover …"))) { editCover([entry.url]) }
            .accessibilityAction(named: Text(language.text("Metadaten prüfen"))) { checkMetadata(targets) }
            .accessibilityAction(named: Text(language.text("Umbenennen …"))) { store.prepareNames(selectedEntries(targets)) }
            .accessibilityAction(named: Text(language.text("Konvertieren …"))) { convert(targets) }
            .accessibilityAction(named: Text(language.text("Öffnen"))) { open([entry.url]) }
        let doubleClick = TapGesture(count: 2).onEnded {
            guard NSEvent.modifierFlags.intersection([.command, .shift, .control]).isEmpty else { return }
            open([entry.url])
        }
        let hint = item?.notice.map { entry.relativePath + "\n" + $0 } ?? entry.relativePath
        return button.simultaneousGesture(doubleClick)
            .contextMenu { actions(targets) }
            .help(hint)
    }

    private var coverGrid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 152, maximum: 210), spacing: 12)], spacing: 0) {
                ForEach(visible) { entry in
                    coverButton(entry).padding(.bottom, 14)
                }
            }.padding(.horizontal, 16).padding(.bottom, 2)
                .background(LibraryScrollProbe(viewport: viewport))
        }.onCommand(#selector(NSResponder.selectAll(_:))) {
            selection = Set(visible.map(\.url))
        }.onKeyPress(.return) {
            guard selection.count == 1, !store.busy else { return .ignored }
            open(selection)
            return .handled
        }
    }

    @ViewBuilder private func actions(_ selected: Set<URL>) -> some View {
        Button(language.text("Öffnen")) { open(selected) }.disabled(selected.count != 1 || store.busy)
        Button(language.text("Metadaten prüfen")) { checkMetadata(selected) }.disabled(selected.isEmpty || store.busy || !currentResults)
        Button(language.text("Umbenennen …")) { store.prepareNames(selectedEntries(selected)) }.disabled(selected.isEmpty || store.busy || !currentResults)
        Button(language.text("Konvertieren …")) { convert(selected) }.disabled(selected.isEmpty || store.busy)
        Button(language.text("Cover hinzufügen / ändern …")) { editCover(selected) }.disabled(selected.count != 1 || store.busy)
        Button(language.text("Diagnostizieren / reparieren …")) {
            if let url = selected.first { store.diagnose(url) }
        }.disabled(selected.count != 1 || store.busy)
    }

    private func selectedEntries(_ selected: Set<URL>) -> [LibraryEntry] {
        guard currentResults else { return [] }
        let entries = visible.filter { selected.contains($0.url) }
        return entries.count == selected.count ? entries : []
    }

    private func checkMetadata(_ selected: Set<URL>) {
        store.checkLibraryMetadata(selectedEntries(selected))
    }

    private func convert(_ selected: Set<URL>) {
        store.showBatchConversion(selectedEntries(selected))
    }

    private func selectCover(_ url: URL, modifiers: NSEvent.ModifierFlags) {
        let additive = modifiers.contains(.command)
        if modifiers.contains(.shift), let start = anchor ?? visible.first(where: { selection.contains($0.url) })?.url,
           let a = visible.firstIndex(where: { $0.url == start }), let b = visible.firstIndex(where: { $0.url == url }) {
            let range = visible[min(a, b)...max(a, b)].map(\.url)
            selection = additive ? selection.union(range) : Set(range)
            anchor = start
        } else {
            if additive { selection.formSymmetricDifference([url]) }
            else { selection = [url] }
            anchor = selection.contains(url) ? url : nil
        }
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

// The scroll view survives navigation, but macOS can shift its clip origin
// during a metadata refresh. Restore only the same view on the next layout.
@MainActor
private final class LibraryViewport {
    weak var scroll: NSScrollView?
    private weak var savedScroll: NSScrollView?
    private var origin: NSPoint?
    private var visible = false

    func showLibrary(_ showing: Bool) {
        guard visible != showing else { return }
        visible = showing
        if !showing {
            savedScroll = scroll
            origin = scroll?.contentView.bounds.origin
            return
        }
        guard let origin, let savedScroll, savedScroll === scroll else { return }
        self.origin = nil
        DispatchQueue.main.async { [weak self, weak savedScroll] in
            guard let self, self.visible, let savedScroll, self.scroll === savedScroll else { return }
            savedScroll.window?.contentView?.layoutSubtreeIfNeeded()
            let clip = savedScroll.contentView
            var bounds = clip.bounds
            guard bounds.origin != origin else { return }
            bounds.origin = origin
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            savedScroll.reflectScrolledClipView(clip)
        }
    }
}

private struct LibraryScrollProbe: NSViewRepresentable {
    let viewport: LibraryViewport

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {
        view.viewport = viewport
        if let scroll = view.enclosingScrollView { viewport.scroll = scroll }
    }

    final class Probe: NSView {
        weak var viewport: LibraryViewport?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let scroll = enclosingScrollView, window != nil { viewport?.scroll = scroll }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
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
