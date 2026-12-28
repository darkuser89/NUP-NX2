import SwiftUI

struct LibrarySortMenu: View {
    @Environment(\.appLanguage) private var language
    @AppStorage(LibraryDiskCache.disabledKey) private var cacheDisabled = false
    @Binding var sort: LibrarySort
    @Binding var descending: Bool
    let columns: Binding<TableColumnCustomization<LibraryEntry>>?

    var body: some View {
        let direction = descending ? language.text("Absteigend") : language.text("Aufsteigend")
        let title = language.text("Sortieren") + " · " + sort.label(language) + " · " + direction
        Menu {
            Picker(language.text("Sortieren"), selection: Binding(
                get: { sort },
                set: { field in
                    if sort != field {
                        sort = field
                        descending = field.descendingByDefault
                    }
                })) {
                ForEach(LibrarySort.allCases, id: \.self) { field in
                    Text(field.label(language)).tag(field).disabled(cacheDisabled && field == .added)
                }
            }.pickerStyle(.inline)
            Divider()
            Picker(language.text("Reihenfolge"), selection: $descending) {
                Label(language.text("Aufsteigend"), systemImage: "arrow.up").tag(false)
                Label(language.text("Absteigend"), systemImage: "arrow.down").tag(true)
            }.pickerStyle(.inline)
            if let columns {
                Divider()
                Menu(language.text("Spalten")) {
                    column("compression", language.text("Kompression"), in: columns, visible: true)
                    column("size", language.text("Größe"), in: columns, visible: true)
                    column("version", language.text("Version"), in: columns)
                    column("dlc", language.text("DLC-Anzahl"), in: columns)
                    column("publisher", language.text("Publisher"), in: columns)
                    column("titleID", language.text("Titel-ID"), in: columns)
                    column("modified", language.text("Änderungsdatum"), in: columns)
                    column("added", language.text("Hinzugefügt"), in: columns)
                        .disabled(cacheDisabled)
                    Divider()
                    Button(language.text("Spalten zurücksetzen")) { columns.wrappedValue = .init() }
                }
            }
        } label: {
            Label(title, systemImage: "arrow.up.arrow.down").labelStyle(.iconOnly)
        }
        .fixedSize().help(title).accessibilityLabel(title)
    }

    private func column(_ id: String, _ title: String, in columns: Binding<TableColumnCustomization<LibraryEntry>>,
                        visible: Bool = false) -> some View {
        Toggle(title, isOn: Binding(get: {
            let current = columns.wrappedValue[visibility: id]
            return current == .automatic ? visible : current == .visible
        }, set: { enabled in
            columns.wrappedValue[visibility: id] = enabled ? .visible : .hidden
        }))
    }
}

struct LibraryRuleEditor: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    @State var draft: LibraryRule
    let rules: [LibraryRule]
    let save: (LibraryRule) -> Void
    let remove: () -> Void

    private func relation(_ choice: Binding<LibraryRule.Relation>) -> some View {
        Picker(language.text("Vergleich"), selection: choice) {
            ForEach(LibraryRule.Relation.allCases, id: \.self) { value in
                Text(verbatim: value.rawValue).tag(value)
            }
        }.labelsHidden().frame(width: 58)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(language.text("Intelligente Sammlung")).font(.title2.bold())
            Text(language.text("Gib einen eindeutigen Namen und mindestens eine Bedingung an. Alle Bedingungen müssen zutreffen."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                TextField(language.text("Name"), text: $draft.name)
                LabeledContent(language.text("Größe")) {
                    relation($draft.sizeRule)
                    TextField("GB", text: $draft.sizeGB).accessibilityLabel(language.text("Größe"))
                    Text("GB")
                }
                LabeledContent(language.text("Angezeigte Version")) {
                    relation($draft.versionRule)
                    TextField("1.0.0", text: $draft.version).accessibilityLabel(language.text("Angezeigte Version"))
                }
                Picker(language.text("Kompression"), selection: $draft.codec) {
                    Text(language.text("Alle")).tag(UInt8?.none)
                    ForEach(NUPCompressionCodec.allCases, id: \.self) { codec in
                        Text(codec.name(in: language)).tag(Optional(codec.rawValue))
                    }
                }
                Toggle(language.text("Fehlende Metadaten"), isOn: $draft.missing)
            }.textFieldStyle(.roundedBorder)
            Divider()
            HStack {
                if rules.contains(where: { $0.id == draft.id }) {
                    Button(language.text("Sammlung entfernen"), role: .destructive) { remove(); dismiss() }
                }
                Spacer()
                Button(language.text("Abbrechen")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(language.text("Speichern")) {
                    if let rule = draft.validated(among: rules) { save(rule); dismiss() }
                }.keyboardShortcut(.defaultAction).disabled(draft.validated(among: rules) == nil)
            }
        }.padding(20).frame(width: 450)
    }
}

struct LibraryInspector: View {
    @Environment(\.appLanguage) private var language
    let selected: [LibraryEntry]
    let all: [LibraryEntry]
    @ObservedObject var metadata: LibraryMetadataStore
    let collection: LibraryCollection
    let compare: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let entry = selected.first, selected.count == 1 {
                    detail(entry)
                } else if selected.isEmpty {
                    Label(language.text("Wähle ein Spiel aus."), systemImage: "cursorarrow.click")
                        .foregroundStyle(.secondary)
                } else {
                    Text(language.text("\(String(selected.count)) ausgewählt")).font(.headline)
                    let total = selected.reduce(Int64(0)) { $0 + min(.max - $0, max(0, $1.size ?? 0)) }
                    field(language.text("Gesamtgröße"), bytes(total))
                    if selected.count == 2 {
                        Button(language.text("Dateien vergleichen …"), action: compare)
                            .disabled(selected.contains(where: \.isOffline))
                    }
                    ForEach(selected.prefix(10)) { entry in
                        Text(metadata.items[entry.url]?.title ?? entry.name).lineLimit(2).help(entry.url.path)
                    }
                }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 264).background(.quaternary.opacity(0.35))
        .accessibilityElement(children: .contain).accessibilityLabel(language.text("Details"))
    }

    private func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    private func field(_ name: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: value ?? "—").textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }

    @ViewBuilder private func detail(_ entry: LibraryEntry) -> some View {
        let item = metadata.items[entry.url]
        LibraryArtwork(entry: entry, metadata: metadata, size: 108).frame(maxWidth: .infinity)
        HStack {
            if collection.favorites.contains(entry.url.path) { LibraryFavoriteIcon() }
            Text(item?.title ?? entry.name).font(.title3.bold()).textSelection(.enabled)
        }
        if entry.isOffline {
            Label(language.text("Offline · Gespeicherter Stand"), systemImage: "externaldrive.badge.exclamationmark")
                .foregroundStyle(.secondary)
        }
        if let warning = item?.warning(in: language) {
            Label(warning, systemImage: "exclamationmark.triangle").font(.callout)
        }
        if let item {
            field(language.text("Publisher"), item.publisher)
            field(language.text("Titel-ID"), item.titleID.map { String(format: "%016llX", $0) })
            field(language.text("Angezeigte Version"), item.displayVersion)
            field(language.text("Interne NCM-Version"), item.internalVersion.map(String.init))
            if let compression = item.compression {
                field(language.text("Kompression"), compression.title(in: language))
                Text(compression.details).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            packages(entry, item)
        } else if metadata.loading {
            ProgressView().controlSize(.small)
        }
        Divider()
        let categories = collection.names.filter { collection.categories[$0]?.contains(entry.url.path) == true }
        if !categories.isEmpty { field(language.text("Kategorien"), categories.joined(separator: ", ")) }
        field(language.text("Größe"), entry.size.map(bytes))
        field(language.text("Entpackt"), item?.compression?.unpackedSize)
        field(language.text("Geändert"), entry.modified?.formatted(date: .abbreviated, time: .shortened))
        field(language.text("Pfad"), entry.url.path)
        Button(language.text("Im Finder anzeigen")) {
            NSWorkspace.shared.activateFileViewerSelecting([entry.url])
        }.disabled(entry.isOffline)
    }

    @ViewBuilder private func packages(_ entry: LibraryEntry, _ item: LibraryItemMetadata) -> some View {
        if let summaries = item.packages {
            Divider()
            Text(language.text("Pakete") + " · \(summaries.count)").font(.headline)
            ForEach([UInt8(0), 1, 2, 3, 4], id: \.self) { kind in
                let group = summaries.filter { $0.kind == kind }.sorted { $0.version > $1.version }
                if !group.isEmpty {
                    DisclosureGroup(NUPPackage.kindName(kind, in: language) + " · \(group.count)") {
                        ForEach(group.indices, id: \.self) { index in
                            let package = group[index]
                            Text(verbatim: String(format: "%016llX", package.titleID) + " · \(package.version)")
                                .font(.caption.monospaced()).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            if let header = item.archiveHeader, let count = try? header.uint(72, 4), count > summaries.count {
                Text(language.text("Weitere Pakete im Container")).font(.caption)
            }
            if let id = item.titleID, id != 0 {
                let related = all.filter { $0.url != entry.url && metadata.items[$0.url]?.titleID == id }
                if !related.isEmpty {
                    DisclosureGroup(language.text("Gleiche Titel-ID") + " · \(related.count)") {
                        ForEach(related) { relative in
                            Text(relative.name).font(.callout).lineLimit(2).truncationMode(.middle)
                                .help(relative.url.path)
                        }
                    }
                }
            }
        }
    }
}

struct LibraryStoragePanel: View {
    @Environment(\.appLanguage) private var language
    let stats: LibraryInsights
    @ObservedObject var metadata: LibraryMetadataStore
    @ObservedObject var store: WorkspaceStore
    let estimate: LibraryStorageEstimate?
    let measure: ([LibraryEntry]) -> Void

    private var candidates: [LibraryEntry] {
        stats.largest.filter { !$0.isOffline && metadata.items[$0.url]?.compression?.isRawOnly == true }
    }

    private func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(language.text("Größte NUP-Dateien")).font(.headline)
                Spacer()
                if let estimate {
                    Label("≈ " + bytes(estimate.total), systemImage: "arrow.down.right.and.arrow.up.left")
                        .foregroundStyle(.green).help(language.text("Mögliche Ersparnis"))
                }
                Button(language.text("Ersparnis schätzen")) {
                    measure(candidates)
                }.disabled(store.busy || metadata.loading || candidates.isEmpty)
            }
            Text(language.text("Die Schätzung testet Zstandard auf Stufe 3 für verfügbare RAW-Dateien. Pro NUP werden bis zu 6 MiB Spieldaten als Stichprobe genutzt. Grün zeigt die mögliche Ersparnis."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if store.busy { WorkspaceProgress(store: store) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(stats.largest) { entry in bar(entry) }
                }.padding(.trailing, 8)
            }
        }
    }

    private func bar(_ entry: LibraryEntry) -> some View {
        let size = entry.size ?? 0
        let saved = estimate?.savings[entry.url]
        let peak = CGFloat(max(1, stats.largest.first?.size ?? 1))
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                if entry.isOffline { LibraryOfflineIcon() }
                Text(metadata.items[entry.url]?.title ?? entry.name).lineLimit(1)
                Spacer()
                if let saved, saved > 0 {
                    Text("≈ −" + bytes(saved)).foregroundStyle(.green)
                }
                Text(bytes(size))
            }.monospacedDigit()
            GeometryReader { frame in
                let available = frame.size.width
                let width = CGFloat(size) / peak * available
                let saving = CGFloat(min(saved ?? 0, size)) / peak * available
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    HStack(spacing: 0) {
                        Rectangle().fill(Color.studioAccent).frame(width: max(0, width - saving))
                        Rectangle().fill(.green).frame(width: saving)
                    }.clipShape(Capsule())
                }
            }.frame(height: 10).accessibilityHidden(true)
            if let failure = estimate?.failures[entry.url] {
                Label(failure, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
            }
            Text(entry.url.path).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
        }.help(entry.url.path).accessibilityElement(children: .combine)
    }
}

struct LibraryComparisonPanel: View {
    typealias Diff = LibraryFileComparison
    @Environment(\.appLanguage) private var language
    let entries: [LibraryEntry]
    @ObservedObject var store: WorkspaceStore
    let report: Diff.Report?
    let error: String?
    let compare: (Bool) -> Void
    @State private var deep = false
    @State private var showSame = false
    @State private var query = ""
    @State private var filtered: [Diff.Package: [Diff.Row]] = [:]
    private struct Query: Equatable {
        let report: UUID?
        let text: String
        let showSame: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(entries) { entry in
                HStack {
                    Text(verbatim: entry.url == entries.first?.url ? "A" : "B")
                        .font(.headline).foregroundStyle(.tint)
                    Text(entry.url.path).lineLimit(1).truncationMode(.middle).help(entry.url.path).textSelection(.enabled)
                }
            }
            HStack {
                Toggle(language.text("Spieldaten vollständig prüfen"), isOn: $deep).disabled(store.busy)
                Spacer()
                Button(language.text("Vergleichen")) { compare(deep) }
                    .disabled(entries.count != 2 || entries.contains(where: \.isOffline) || store.busy)
            }
            if store.busy {
                WorkspaceProgress(store: store)
            } else if let report {
                results(report)
            } else if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).textSelection(.enabled)
            } else {
                Text(language.text("Paketart, Titel-ID und Dateipfad bestimmen die Zuordnung. Bei mehreren Versionen beginnt der Vergleich mit der neuesten. Ohne Vollprüfung werden nur Größe und gespeicherte SHA-256-Werte verglichen."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: Query(report: report?.id, text: query, showSame: showSame)) {
            guard let report else { filtered = [:]; return }
            let text = query, same = showSame
            if !text.isEmpty {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
            let task = Task.detached(priority: .userInitiated) { report.matching(text, showSame: same) }
            let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            if !Task.isCancelled { filtered = result }
        }
    }

    private func results(_ report: Diff.Report) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(report.verified ? language.text("SHA-256 bestanden") : language.text("Vergleich anhand der Dateitabellen"))
                .font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 14) {
                ForEach(Diff.Change.allCases, id: \.self) { state in
                    Text(state.title(in: language) + " · \(report.counts[state, default: 0])")
                }
            }.font(.callout.monospacedDigit())
            HStack {
                Toggle(language.text("Identische anzeigen"), isOn: $showSame)
                Spacer()
                TextField(language.text("Pfad suchen"), text: $query).textFieldStyle(.roundedBorder).frame(width: 230)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(report.groups, id: \.self) { package in
                        if filtered[package] != nil || (query.isEmpty && report.versionsA[package] != report.versionsB[package]) {
                            packageHeader(package, in: report)
                            ForEach(filtered[package] ?? []) { row in fileRow(row) }
                        }
                    }
                }.padding(.trailing, 8)
            }
        }
    }

    private func packageHeader(_ package: Diff.Package, in report: Diff.Report) -> some View {
        let label = NUPPackage.kindName(package.kind, in: language)
        let versionA = report.versionsA[package].map(String.init) ?? "—"
        let versionB = report.versionsB[package].map(String.init) ?? "—"
        let titleID = String(format: "%016llX", package.titleID)
        return Text(verbatim: "\(label) · \(titleID) · NCM \(versionA) → \(versionB)")
            .font(.callout.bold().monospacedDigit()).padding(.top, 5)
    }

    private func fileRow(_ row: Diff.Row) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(row.path).lineLimit(2).truncationMode(.middle).textSelection(.enabled).help(row.path)
            Spacer()
            Text(file(row.before)).frame(width: 112, alignment: .trailing).help(row.before?.hash.hex ?? "")
            Image(systemName: "arrow.right")
            Text(file(row.after)).frame(width: 112, alignment: .trailing).help(row.after?.hash.hex ?? "")
            Text(row.change.title(in: language)).fontWeight(.medium).frame(width: 92, alignment: .trailing)
        }.font(.callout).monospacedDigit()
    }

    private func file(_ item: Diff.File?) -> String {
        guard let item else { return "—" }
        let size = ByteCountFormatter.string(fromByteCount: Int64(clamping: item.size), countStyle: .file)
        return size + " " + (NUPCompressionCodec(rawValue: item.codec)?.shortName ?? "—")
    }
}
