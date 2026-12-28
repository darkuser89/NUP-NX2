import SwiftUI

struct LibraryView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    @ObservedObject private var metadata: LibraryMetadataStore
    @AppStorage("libraryShowsCovers") private var showsCovers = false
    @AppStorage("libraryShowsDetails") private var showsDetails = false
    @AppStorage("librarySmartRules.v1") private var savedRules = Data()
    @AppStorage("librarySort.v1") private var sort = LibrarySort.path
    @AppStorage("librarySortDescending.v1") private var descending = false
    @AppStorage("libraryColumns.v1") private var columns: TableColumnCustomization<LibraryEntry>
    @State private var editingRule: LibraryRule?
    @State private var compareFiles = false
    @State private var comparingFolders = false
    @State private var overview = false
    @State private var discardQueue = false
    @State private var search = ""
    @State private var addingCategory = false
    @State private var categoryName = ""
    @State private var categoryTargets = Set<URL>()
    @State private var removingCategory: String?
    @State private var categoryRevision = 0
    @State private var filter = LibraryFilter()
    @State private var filterText = ""
    @State private var appliedQuery: Query?
    @State private var checks: LibraryCheckIndex?
    @State private var addedDates = [URL: Date]()
    @State private var addedSnapshot: UUID?
    @AppStorage(LibraryDiskCache.disabledKey) private var cacheDisabled = false
    @State private var selection = Set<URL>()
    @State private var anchor: URL?
    @State private var visible: [LibraryEntry] = []
    @State private var available = Set<URL>()
    @State private var viewport = LibraryViewport()

    private struct Query: Equatable {
        var snapshot: UUID?
        var text: String
        var filter: LibraryFilter
        var metadataRevision: Int
        var categoryRevision: Int
        var sort: LibrarySort
        var descending: Bool
        var checksID: UUID?
        var addedID: UUID?
    }

    private var query: Query {
        let usesMetadata = !filterText.isEmpty || filter != LibraryFilter() || sort.needsMetadata
        return Query(snapshot: store.library?.id, text: filterText, filter: filter,
                     metadataRevision: usesMetadata ? metadata.revision : 0, categoryRevision: categoryRevision,
                     sort: sort, descending: descending, checksID: filter.condition?.needsHistory == true ? checks?.id : nil,
                     addedID: sort == .added ? addedSnapshot : nil)
    }

    private var currentResults: Bool { appliedQuery == query && filterText == search }

    private var dateRequest: UUID? {
        guard !cacheDisabled, sort == .added || (!showsCovers && columns[visibility: "added"] == .visible) else { return nil }
        return store.library?.id
    }

    private var historyRequest: UUID? {
        guard !store.busy, !comparingFolders,
              overview || store.showingInsights || filter.condition?.needsHistory == true else { return nil }
        return store.library?.id
    }

    init(store: WorkspaceStore) {
        self.store = store
        self.metadata = store.libraryMetadata
        _visible = State(initialValue: store.library?.entries ?? [])
    }

    var body: some View {
        libraryBody
            .sheet(isPresented: $store.showingInsights, onDismiss: {
                compareFiles = false
                comparingFolders = false
                store.copyReport = nil
                store.drainPendingOpenIfPossible()
            }) {
                if comparingFolders, let library = store.library {
                    LibraryComparisonView(library: library, metadata: metadata, store: store)
                } else if let library = store.library {
                    LibraryInsightsView(entries: library.entries, selection: selection, metadata: metadata,
                                        store: store, compareFiles: compareFiles, checks: checks) { condition in
                        showResults(LibraryFilter(condition: condition))
                    }
                }
            }
            .sheet(item: $editingRule) { rule in
                LibraryRuleEditor(draft: rule, rules: rules, save: saveRule) {
                    savedRules = (try? JSONEncoder().encode(rules.filter { $0.id != rule.id })) ?? savedRules
                    if filter.smart?.id == rule.id { filter.smart = nil }
                }
            }
            .alert(language.text("Neue Kategorie"), isPresented: $addingCategory) {
                TextField(language.text("Name"), text: $categoryName)
                Button(language.text("Abbrechen"), role: .cancel) {}
                Button(language.text("Hinzufügen")) {
                    store.collection.add(categoryName, selecting: categoryTargets)
                }.disabled(store.collection.validName(categoryName) == nil)
            } message: {
                Text(language.text("Wähle einen eindeutigen Namen mit bis zu 64 Zeichen. Die Auswahl wird dieser Kategorie zugeordnet."))
            }
            .confirmationDialog(language.text("Kategorie entfernen?"), isPresented: Binding(
                get: { removingCategory != nil }, set: { if !$0 { removingCategory = nil } }
            ), titleVisibility: .visible, presenting: removingCategory) { name in
                Button(language.text("Entfernen"), role: .destructive) {
                    if filter.category == name { filter.category = nil }
                    store.collection.remove(name)
                }
                Button(language.text("Abbrechen"), role: .cancel) {}
            } message: { name in
                Text(name + " · " + language.text("Die Dateien bleiben unverändert."))
            }
            .onChange(of: store.collection) { categoryRevision += 1 }
            .onChange(of: cacheDisabled, initial: true) {
                if cacheDisabled, sort == .added {
                    sort = .path
                    descending = false
                }
            }
            .onChange(of: filter.condition) {
                if filter.condition == .offline { filter.onlineOnly = false }
            }
            .onChange(of: filter.onlineOnly) {
                if filter.onlineOnly && filter.condition == .offline { filter.condition = nil }
            }
            .onChange(of: store.libraryFolders) { _, folders in
                if let folder = filter.folder, folders.count < 2 || !folders.contains(folder) {
                    filter.folder = nil
                }
            }
    }

    private var libraryBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let batch = store.pendingBatch {
                HStack {
                    Label(language.text("\(String(batch.items.count)) ausstehend") + " · " + batch.options.codec.shortName,
                          systemImage: "list.bullet.rectangle")
                    Spacer()
                    if let start = batch.scheduledAt {
                        Text(start.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                    }
                    Button(language.text("Aufträge und Verlauf")) { store.showJobs() }
                    if batch.items.allSatisfy({ $0.held != true }) {
                        Button(language.text("Warteschlange fortsetzen …"), action: store.resumeBatch)
                    }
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
                        viewButton(language.text("Bibliotheksübersicht"), symbol: "rectangle.3.group", covers: nil)
                        viewButton(language.text("Liste"), symbol: "list.bullet", covers: false)
                        viewButton(language.text("Coveransicht"), symbol: "square.grid.2x2", covers: true)
                    }
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(language.text("Ansicht"))
                    if overview {
                        Spacer()
                    } else {
                        resultControls(library)
                    }
                }
                .tint(Color.studioAccent)
                .padding(.horizontal, 22).padding(.vertical, 12)
                if overview {
                    LibraryOverview(store: store, metadata: metadata, library: library, checks: checks,
                                    show: showResults, compare: compareFolders)
                } else {
                    libraryResults(library)
                }
                if !library.warnings.isEmpty {
                    DisclosureGroup(language.text("\(String(describing: library.warnings.count)) Hinweise zur Ordnersuche")) {
                        ScrollView { Text(library.warnings.joined(separator: "\n")).font(.caption).textSelection(.enabled) }
                            .frame(maxHeight: 90)
                    }.padding(.horizontal, 24).padding(.vertical, 10)
                }
            } else {
                emptyLibrary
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
        .task(id: dateRequest) {
            guard let key = dateRequest, let library = store.library else {
                addedDates = [:]
                addedSnapshot = nil
                return
            }
            let dates = await metadata.firstSeen(in: library)
            guard !Task.isCancelled, key == dateRequest else { return }
            addedDates = dates
            addedSnapshot = key
        }
        .task(id: historyRequest) {
            guard let request = historyRequest, let entries = store.library?.entries else {
                if !store.busy { checks = nil }
                return
            }
            let worker = Task.detached(priority: .utility) { LibraryCheckIndex(entries: entries) }
            let index = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, request == historyRequest else { return }
            checks = index
        }
        .task(id: query) {
            let snapshot = store.library
            let request = query, items = metadata.items, groups = store.collection, index = checks, dates = addedDates
            guard !Task.isCancelled, request.filter.condition?.needsHistory != true || index != nil else { return }
            let rows: [LibraryEntry]
            let unfiltered = request.text.isEmpty && request.filter == LibraryFilter()
            if unfiltered && request.sort == .path && !request.descending {
                rows = snapshot?.entries ?? []
            } else {
                let worker = Task.detached(priority: .userInitiated) { () -> [LibraryEntry] in
                    guard let snapshot, !Task.isCancelled else { return [] }
                    let matches = unfiltered ? snapshot.entries : request.filter.apply(to: snapshot, search: request.text,
                        metadata: items, collection: groups, checks: index ?? .init())
                    guard !Task.isCancelled else { return [] }
                    return request.sort.ordered(matches, metadata: items, descending: request.descending, added: dates)
                }
                rows = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            }
            guard !Task.isCancelled, request == query else { return }
            visible = rows
            available = Set(rows.lazy.filter { !$0.isOffline }.map(\.url))
            appliedQuery = request
            if !selection.isEmpty { selection.formIntersection(rows.lazy.map(\.url)) }
            if let anchor, !selection.contains(anchor) { self.anchor = nil }
        }
    }

    @ViewBuilder private func resultControls(_ library: LibrarySnapshot) -> some View {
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
        LibrarySortMenu(sort: $sort, descending: $descending, columns: showsCovers ? nil : $columns)
        filterMenu
        if filter != LibraryFilter() {
            Button { filter = LibraryFilter() } label: {
                Label(language.text("Filter zurücksetzen"), systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
            }.buttonStyle(.borderless).help(language.text("Filter zurücksetzen"))
        }
        WorkspaceSearchField(placeholder: language.text("Titel, ID, Publisher, Pfad …"), text: $search)
        Button { showsDetails.toggle() } label: {
            Image(systemName: "sidebar.right").frame(width: 26, height: 26)
                .foregroundStyle(showsDetails ? Color.studioAccent : Color.secondary)
        }.buttonStyle(.borderless)
            .accessibilityLabel(language.text("Details"))
            .accessibilityAddTraits(showsDetails ? .isSelected : [])
            .help(language.text("Details"))
    }

    private var emptyLibrary: some View {
        VStack(spacing: 15) {
            if store.busy || store.isRefreshingLibrary { ProgressView() }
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
            Text(store.isRefreshingLibrary || store.busy ? language.text("Der gespeicherte Ordner wird eingelesen …") :
                 (store.libraryUnavailableMessage?.text(in: language) ??
                    language.text("Ordner auswählen und alle NUP-Dateien einschließlich Unterordnern anzeigen.")))
                .foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(3).frame(maxWidth: 410)
            if !store.busy && !store.loadingInventory {
                HStack(spacing: 10) {
                    if store.rememberedLibraryFolder != nil {
                        Button(language.text("Erneut versuchen"), action: store.refreshLibrary)
                            .buttonStyle(.borderedProminent).disabled(store.isRefreshingLibrary)
                        folderMenu
                    } else {
                        folderMenu.buttonStyle(.borderedProminent)
                    }
                }.controlSize(.large).padding(.top, 5)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
    }

    private func libraryResults(_ library: LibrarySnapshot) -> some View {
        VStack(spacing: 0) {
            if !library.offlineFolders.isEmpty || !store.libraryScans.isEmpty {
                HStack {
                    if !store.libraryScans.isEmpty {
                        ProgressView().controlSize(.small)
                        Text(language.text("Warte auf Ordner …"))
                    } else {
                        Label(language.text("Offline · Gespeicherter Stand"), systemImage: "externaldrive.badge.exclamationmark")
                    }
                    Text((store.libraryScans.isEmpty ? library.offlineFolders : Set(store.libraryScans.keys))
                        .map(\.path).sorted().joined(separator: " · "))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if !library.offlineFolders.isEmpty {
                        Toggle(language.text("Nur verfügbare Dateien"), isOn: $filter.onlineOnly)
                    }
                }.font(.callout).padding(.horizontal, 22).padding(.bottom, 8)
            }
            HStack(spacing: 0) {
                if checks == nil && filter.condition?.needsHistory == true {
                    ProgressView(language.text("Prüfverlauf wird geladen …"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if visible.isEmpty {
                    ContentUnavailableView(search.isEmpty && filter == LibraryFilter() ? language.text("Keine NUP-Dateien gefunden.") : language.text("Keine passenden NUP-Dateien."),
                                           systemImage: search.isEmpty ? "folder" : "magnifyingglass")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if showsCovers { coverGrid.disabled(!currentResults) }
                else { gameTable.disabled(!currentResults) }
                if showsDetails {
                    Divider()
                    LibraryInspector(selected: visible.filter { selection.contains($0.url) }, all: library.entries,
                                     metadata: metadata, collection: store.collection) { compare(selection) }
                        .disabled(!currentResults)
                }
            }
        }
    }

    private var rules: [LibraryRule] { LibraryRule.decode(savedRules) }

    private func saveRule(_ rule: LibraryRule) {
        let values = (rules.filter { $0.id != rule.id } + [rule])
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard let data = try? JSONEncoder().encode(values) else { return }
        savedRules = data
        filter.smart = rule
    }

    private var smartCollections: some View {
        Menu(language.text("Intelligente Sammlungen")) {
            Picker(language.text("Sammlung"), selection: Binding(
                get: { filter.smart?.id },
                set: { id in filter.smart = rules.first { $0.id == id } }
            )) {
                Text(language.text("Alle")).tag(UUID?.none)
                ForEach(rules) { rule in Text(verbatim: rule.name).tag(Optional(rule.id)) }
            }.pickerStyle(.inline)
            Divider()
            Button(language.text("Neue Sammlung …")) { editingRule = LibraryRule() }
            if let rule = filter.smart {
                Button(language.text("Sammlung bearbeiten …")) { editingRule = rule }
            }
        }
    }

    private var filterMenu: some View {
        let active = filter != LibraryFilter()
        let fallback = filter.favoritesOnly ? language.text("Favoriten") : language.text("Filter")
        let group = filter.smart?.name ?? filter.category ?? filter.folder?.lastPathComponent
        let name = group ?? filter.condition?.label(language) ?? filter.codec?.shortName ?? fallback
        return Menu {
            smartCollections
            Picker(language.text("Zustand"), selection: $filter.condition) {
                Text(language.text("Alle")).tag(LibraryCondition?.none)
                ForEach(LibraryCondition.allCases, id: \.self) { condition in
                    Text(condition.label(language)).tag(Optional(condition))
                }
            }
            Divider()
            Picker(language.text("Kompression"), selection: $filter.codec) {
                Text(language.text("Alle")).tag(NUPCompressionCodec?.none)
                ForEach(NUPCompressionCodec.allCases, id: \.self) { codec in
                    Text(codec.name(in: language)).tag(Optional(codec))
                }
            }.pickerStyle(.inline)
            Divider()
            if store.libraryFolders.count > 1 {
                Picker(language.text("Bibliothek"), selection: $filter.folder) {
                    Text(language.text("Alle")).tag(URL?.none)
                    ForEach(store.libraryFolders, id: \.self) { url in Text(verbatim: url.path).tag(Optional(url)) }
                }
            }
            if !store.collection.names.isEmpty {
                Picker(language.text("Kategorie"), selection: $filter.category) {
                    Text(language.text("Alle")).tag(String?.none)
                    ForEach(store.collection.names, id: \.self) { name in Text(verbatim: name).tag(Optional(name)) }
                }
            }
            Toggle(language.text("Nur Favoriten"), isOn: $filter.favoritesOnly)
            Toggle(language.text("Nur verfügbare Dateien"), isOn: $filter.onlineOnly)
            Toggle(language.text("Nur doppelte Titel-IDs"), isOn: $filter.duplicatesOnly)
            Button(language.text("Filter zurücksetzen")) { filter = LibraryFilter() }.disabled(!active)
        } label: {
            Label(name, systemImage: filter.duplicatesOnly ? "square.on.square.fill" :
                    (active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"))
        }.frame(maxWidth: 155).help(language.text("Filter"))
    }

    private func showResults(_ choice: LibraryFilter) {
        selection.removeAll()
        anchor = nil
        search = ""
        filterText = ""
        filter = choice
        overview = false
    }

    private func compareFolders() {
        guard !store.busy, store.libraryFolders.count >= 2 else { return }
        comparingFolders = true
        store.showingInsights = true
    }

    private func viewButton(_ title: String, symbol: String, covers: Bool?) -> some View {
        let selected = overview ? covers == nil : covers == showsCovers
        return Button {
            overview = covers == nil
            if let covers { showsCovers = covers }
            else { selection.removeAll(); anchor = nil }
        } label: {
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
        }.studioWindowHeader(vertical: 14)
    }

    private func libraryTitle(_ library: LibrarySnapshot) -> some View {
        HStack(spacing: 8) {
            WorkspaceHeading(title: language.text("NUP-Bibliothek"), symbol: "books.vertical.fill", subtitle: library.folders.map(\.path).joined(separator: " · "))
                .tint(.studioAccent)
                .help(language.text("Spielnamen und Cover werden lokal aus den Metadaten nachgeladen. Die Spieldaten werden nicht entpackt."))
            folderMenu
            Button(action: store.refreshLibrary) { Label(language.text("Neu einlesen"), systemImage: "arrow.clockwise") }
                .help(language.text("Neu einlesen"))
                .disabled(store.libraryScans.count == library.folders.count)
        }.labelStyle(.iconOnly)
    }

    @ViewBuilder private var selectionActions: some View {
        if overview {
            Button { store.showingInsights = true } label: {
                Label(language.text("Statistik und Vergleich"), systemImage: "chart.bar.xaxis")
            }
        } else {
            fileActions
        }
    }

    private var fileActions: some View {
        let disabled = !canRead(selection)
        return HStack(spacing: 9) {
            Button { store.showingInsights = true } label: {
                Label(language.text("Statistik und Vergleich"), systemImage: "chart.bar.xaxis").labelStyle(.iconOnly)
            }.help(language.text("Statistik und Vergleich"))
            actionsMenu.labelStyle(.iconOnly).help(language.text("Aktionen"))
            Button { checkMetadata(selection) } label: {
                Label(language.text("Metadaten prüfen"), systemImage: "checkmark.shield")
            }
            .help(language.text("Ausgewählte NUPs prüfen und mögliche Korrekturen anzeigen."))
            .disabled(disabled)
            if selection.count <= 1 {
                Button(language.text("Cover …")) { editCover(selection) }.disabled(disabled)
                Button(language.text("Konvertieren …")) { convert(selection) }.disabled(disabled)
                Button(language.text("Öffnen")) { open(selection) }
                    .buttonStyle(.borderedProminent).disabled(disabled)
            } else {
                if selection.count == 2 {
                    Button(language.text("Dateien vergleichen …")) { compare(selection) }.disabled(disabled)
                }
                Button(language.text("Konvertieren …")) { convert(selection) }
                    .buttonStyle(.borderedProminent).disabled(disabled)
            }
        }
    }

    private var folderMenu: some View {
        Menu {
            Button(language.text("Bibliotheksordner hinzufügen …"), action: store.chooseLibrary)
            if !store.libraryFolders.isEmpty {
                Divider()
                ForEach(store.libraryFolders, id: \.self) { url in
                    Menu {
                        if let date = store.lastLibraryScan[url.path] {
                            Text(language.text("Zuletzt aktualisiert") + " · " + date.formatted(date: .abbreviated, time: .shortened))
                        } else {
                            Text(language.text("Noch kein erfolgreicher Abgleich"))
                        }
                        if store.libraryScans[url] != nil {
                            Text(language.text("Warte auf Ordner …"))
                        }
                        Button(language.text("Jetzt aktualisieren")) { store.refreshLibraryFolder(url) }
                            .disabled(store.libraryScans[url] != nil)
                        Toggle(language.text("Nur manuell"), isOn: Binding(
                            get: { store.manualLibraryFolders.contains(url) },
                            set: { store.setLibraryManual($0, for: url) }
                        ))
                        if store.linkedLibraryFolders(url).count > 1 {
                            Text(language.text("Gilt auch für verschachtelte Bibliotheken."))
                        }
                    } label: {
                        Text(verbatim: url.path)
                    }
                }
                Divider()
                Menu(language.text("Aus der Bibliothek entfernen")) {
                    ForEach(store.libraryFolders, id: \.self) { url in
                        Button { store.forgetLibraryFolder(url) } label: { Text(verbatim: url.path) }
                    }
                }
            }
        } label: {
            Label(language.text("Bibliotheken verwalten"), systemImage: "folder.badge.plus")
        }.help(language.text("Bibliotheken verwalten"))
    }

    private func isFavorite(_ entry: LibraryEntry) -> Bool {
        store.collection.favorites.contains(entry.url.path)
    }

    private var actionsMenu: some View {
        Menu {
            let online = store.library?.entries.filter { !$0.isOffline } ?? []
            let someOffline = store.library?.offlineFolders.isEmpty == false
            if store.libraryFolders.count > 1 {
                Button(language.text("Bibliotheken abgleichen …"), action: compareFolders)
                Divider()
            }
            Button(someOffline ? language.text("Alle verfügbaren Dateien prüfen") : language.text("Gesamte Bibliothek vollständig prüfen")) {
                store.checkLibraryIntegrity(online)
            }.disabled(online.isEmpty)
            Button(language.text("Auswahl vollständig prüfen")) {
                store.checkLibraryIntegrity(selectedEntries(selection))
            }.disabled(!canRead(selection))
            Divider()
            organize(selection)
            if !store.renameHistory.batches.isEmpty {
                Menu(language.text("Umbenennung rückgängig machen")) {
                    ForEach(store.renameHistory.batches) { batch in
                        if let first = batch.records.first {
                            let url = first.folder ? first.after.deletingLastPathComponent() : first.after
                            Button {
                                store.prepareNames([], undo: batch)
                            } label: {
                                Text(verbatim: "\(batch.date.formatted()) · \(batch.records.count) · \(url.lastPathComponent)")
                            }.disabled(batch.records.contains { record in
                                store.library?.offlineFolders.contains { LibrarySnapshot.contains(record.after, in: $0) } == true
                            })
                        }
                    }
                }
            }
            if !store.collection.names.isEmpty {
                Menu(language.text("Kategorie entfernen")) {
                    ForEach(store.collection.names, id: \.self) { name in
                        Button { removingCategory = name } label: { Text(verbatim: name) }
                    }
                }
            }
        } label: {
            Label(language.text("Aktionen"), systemImage: "ellipsis.circle")
        }
    }

    @ViewBuilder private func organize(_ urls: Set<URL>) -> some View {
        let favorite = store.collection.containsAll(urls)
        Group {
            Button { store.collection.toggle(urls) } label: {
                Label(favorite ? language.text("Aus Favoriten entfernen") : language.text("Zu Favoriten hinzufügen"),
                      systemImage: favorite ? "star.slash" : "star")
            }
            Menu(language.text("Kategorien")) {
                Button(language.text("Neue Kategorie …")) {
                    categoryTargets = urls
                    categoryName = ""
                    addingCategory = true
                }
                ForEach(store.collection.names, id: \.self) { name in
                    Toggle(isOn: Binding(get: { store.collection.containsAll(urls, in: name) },
                                         set: { _ in store.collection.toggle(urls, in: name) })) {
                        Text(verbatim: name)
                    }
                }
            }
            Button(language.text("Umbenennen …")) { store.prepareNames(selectedEntries(urls)) }.disabled(!canRead(urls))
            Button(language.text("Spielordner umbenennen")) { store.prepareNames(selectedEntries(urls), folders: true) }
                .disabled(!canRead(urls))
        }
        .disabled(urls.isEmpty || store.busy || !currentResults)
    }

    private var gameTable: some View {
        Table(visible, selection: $selection, columnCustomization: $columns) {
            TableColumn(language.text("Spiel")) { entry in
                let selected = selection.contains(entry.url)
                LibraryGameRow(entry: entry, metadata: metadata, selected: selected, showID: filter.duplicatesOnly,
                               favorite: isFavorite(entry), fullPath: store.libraryFolders.count > 1,
                               correctMetadata: correctMetadata) { editCover([entry.url]) }
                    .foregroundStyle(selected ? Color.white : .primary)
                    .tint(selected ? Color.white : .studioAccent)
                    .background(WorkspaceRowHighlight(selected: selected))
                    .background(LibraryScrollProbe(viewport: viewport))
            }.width(min: showsDetails ? 165 : 210, ideal: 320).customizationID("game")
                .disabledCustomizationBehavior(.visibility)
            TableColumn(language.text("Kompression")) { entry in
                LibraryCompressionCell(url: entry.url, metadata: metadata, compact: showsDetails)
                    .foregroundStyle(selection.contains(entry.url) ? Color.white : .primary)
                    .tint(selection.contains(entry.url) ? Color.white : .studioAccent)
            }.width(showsDetails ? 130 : 204).customizationID("compression")
            TableColumn(language.text("Größe")) { entry in
                Text(size(entry)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                    .foregroundStyle(selection.contains(entry.url) ? Color.white : .primary)
            }.width(90).customizationID("size")
            TableColumn(language.text("Version")) { entry in
                Text(metadata.items[entry.url]?.displayVersion ?? "—").lineLimit(1)
            }.width(min: 70, ideal: 100).customizationID("version").defaultVisibility(.hidden)
            TableColumn(language.text("DLC-Anzahl")) { entry in
                let item = metadata.items[entry.url]
                Text(item?.notice == nil ? item.map { String($0.dlcCount) } ?? "—" : "—").monospacedDigit()
            }.width(84).customizationID("dlc").defaultVisibility(.hidden)
            TableColumn(language.text("Publisher")) { entry in
                Text(metadata.items[entry.url]?.publisher ?? "—").lineLimit(1)
            }.width(min: 90, ideal: 140).customizationID("publisher").defaultVisibility(.hidden)
            TableColumn(language.text("Titel-ID")) { entry in
                Text(metadata.items[entry.url]?.idKey?.uppercased() ?? "—").font(.caption.monospaced())
            }.width(144).customizationID("titleID").defaultVisibility(.hidden)
            TableColumn(language.text("Änderungsdatum")) { entry in
                Text(entry.modified?.formatted(date: .abbreviated, time: .shortened) ?? "—").lineLimit(1)
            }.width(min: 120, ideal: 155).customizationID("modified").defaultVisibility(.hidden)
            TableColumn(language.text("Hinzugefügt")) { entry in
                Text(addedDates[entry.url]?.formatted(date: .abbreviated, time: .shortened) ?? "—").lineLimit(1)
            }.width(min: 120, ideal: 155).customizationID("added").defaultVisibility(.hidden)
        }
            .padding(.horizontal, 14)
            .accessibilityLabel(language.text("NUP-Bibliothek"))
            .contextMenu(forSelectionType: URL.self) { selected in
                actions(selected)
            } primaryAction: { selected in open(selected) }
    }

    private static let artworkSize: CGFloat = 112
    private static let cardInset: CGFloat = 9

    private func coverCard(_ entry: LibraryEntry, item: LibraryItemMetadata?, selected: Bool) -> some View {
        VStack(spacing: 7) {
            LibraryArtwork(entry: entry, metadata: metadata, size: Self.artworkSize)
                .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                .overlay(alignment: .topLeading) { if isFavorite(entry) { LibraryFavoriteIcon() } }
                .overlay(alignment: .bottomLeading) { if entry.isOffline { LibraryOfflineIcon() } }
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
        .padding(Self.cardInset).frame(maxWidth: .infinity)
        .foregroundStyle(selected ? Color.white : .primary)
        .tint(selected ? Color.white : .studioAccent)
        .background(selected ? Color.studioAccent : .clear, in: RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
    }

    private func coverControl(_ entry: LibraryEntry, item: LibraryItemMetadata?, selected: Bool) -> some View {
        let values: [String?] = [size(entry), item?.compression?.title(in: language), item?.warning(in: language), isFavorite(entry) ? language.text("Favorit") : nil, entry.url.path]
        var details = values.compactMap { $0 }.joined(separator: ", ")
        if entry.isOffline { details += ", " + language.text("Offline · Gespeicherter Stand") }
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
        let hint = item?.warning(in: language).map { entry.url.path + "\n" + $0 } ?? entry.url.path
        return button.simultaneousGesture(doubleClick)
            .contextMenu { actions(targets) }
            .help(hint)
            // Keep the warning outside the card's selection and double-click gestures.
            .overlay(alignment: .top) {
                LibraryMetadataWarning(entry: entry, item: item, correctMetadata: correctMetadata)
                    .frame(width: Self.artworkSize, height: Self.artworkSize, alignment: .bottomTrailing)
                    .padding(.top, Self.cardInset)
            }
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
        let disabled = !canRead(selected)
        if selected.count == 1, let url = selected.first {
            Button(language.text("Änderungsverlauf")) { store.showJobs(for: url) }
        }
        Button(language.text("Öffnen")) { open(selected) }.disabled(selected.count != 1 || disabled)
        Button(language.text("Metadaten prüfen")) { checkMetadata(selected) }.disabled(disabled)
        organize(selected)
        Button(language.text("Auswahl vollständig prüfen")) { store.checkLibraryIntegrity(selectedEntries(selected)) }
            .disabled(disabled)
        if selected.count == 2 {
            Button(language.text("Dateien vergleichen …")) { compare(selected) }.disabled(disabled)
        }
        Button(language.text("Konvertieren …")) { convert(selected) }.disabled(disabled)
        Button(language.text("Cover hinzufügen / ändern …")) { editCover(selected) }.disabled(selected.count != 1 || disabled)
        Button(language.text("Diagnostizieren / reparieren …")) {
            if let url = selected.first { store.diagnose(url) }
        }.disabled(selected.count != 1 || disabled)
    }

    private func canRead(_ selected: Set<URL>) -> Bool {
        !store.busy && currentResults && !selected.isEmpty && selected.isSubset(of: available)
    }

    private func compare(_ selected: Set<URL>) {
        guard canRead(selected), selected.count == 2 else { return }
        selection = selected
        compareFiles = true
        store.showingInsights = true
    }

    private func selectedEntries(_ selected: Set<URL>) -> [LibraryEntry] {
        guard canRead(selected) else { return [] }
        let entries = visible.filter { selected.contains($0.url) }
        return entries.count == selected.count ? entries : []
    }

    private func checkMetadata(_ selected: Set<URL>) {
        store.checkLibraryMetadata(selectedEntries(selected))
    }

    private func correctMetadata(_ url: URL, action: LibraryMetadataAction) {
        guard canRead([url]), let item = metadata.items[url] else { return }
        if item.canCorrectMetadata { store.requestLibraryMetadata(url, action: action) }
        else { store.diagnose(url) }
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
        if canRead(selected), selected.count == 1, let url = selected.first { store.open(url) }
    }

    private func editCover(_ selected: Set<URL>) {
        if canRead(selected), selected.count == 1, let url = selected.first { store.requestLibraryCover(url) }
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
