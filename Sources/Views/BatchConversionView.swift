import SwiftUI
import UniformTypeIdentifiers

struct BatchConversionView: View {
    private enum Destination { case adjacent, folder, individual }

    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    let entries: [LibraryEntry]
    @State private var sources: [ConversionSource] = []
    @State private var options = ArchiveConversionOptions()
    @State private var destination = Destination.adjacent
    @State private var folder: URL?
    @State private var individual: [URL: URL] = [:]
    @State private var deleteOriginals = false
    @State private var resumedFolders: [String] = []
    @State private var dropTarget = false
    @State private var appending = false
    @State private var dropError: String?
    @State private var saveOnly = false
    @State private var showingPlan = false
    @State private var scheduled: Date?
    @State private var plannedDate = Date(timeIntervalSinceNow: 3600)
    @State private var confirmReplacement = false
    @State private var confirmDeletion = false

    private var conversionCount: Int {
        sources.count { !$0.alreadyMatches(options.codec) }
    }

    private var subtitle: String {
        if let report = store.batchReport { return report.summary.text(in: language) }
        if store.busy { return language.text("Warteschlange") }
        if sources.isEmpty { return language.text("Dateien werden vorbereitet …") }
        let count = conversionCount
        if count == 0 { return language.text("Alle Dateien sind bereits unkomprimiert.") }
        return language.text("\(String(count)) zu konvertieren · \(String(sources.count - count)) werden übersprungen")
    }

    private func target(_ source: ConversionSource) -> URL? {
        switch destination {
        case .adjacent: source.destination(options: options)
        case .folder: folder.map { source.destination(options: options, folder: $0) }
        case .individual: individual[source.id]
        }
    }

    private func chooseTarget(_ source: ConversionSource) -> Bool {
        guard let url = FilePanels.save(name: options.outputName(for: source.id),
                                       title: language.text("Konvertierte NUP speichern"),
                                       detail: source.entry.relativePath) else { return false }
        individual[source.id] = url
        return true
    }

    private var needsTargets: Bool {
        destination == .individual && sources.contains { !$0.alreadyMatches(options.codec) && individual[$0.id] == nil }
    }

    private func move(_ source: ConversionSource, by offset: Int) {
        guard !store.busy, sources.map(\.id) == store.batchEntries.map(\.url),
              let index = sources.firstIndex(where: { $0.id == source.id }),
              sources.indices.contains(index + offset) else { return }
        sources.swapAt(index, index + offset)
        store.batchEntries.swapAt(index, index + offset)
    }

    private func start(save: Bool = false, at date: Date? = nil) {
        scheduled = date
        guard conversionCount > 0 else { return }
        saveOnly = save
        if needsTargets {
            for source in sources where !source.alreadyMatches(options.codec) && individual[source.id] == nil {
                guard chooseTarget(source) else { return }
            }
            return
        }
        if store.pendingBatch != nil, store.resumedBatch == nil, saveOnly || !deleteOriginals { confirmReplacement = true }
        else { authorize() }
    }

    private func authorize() {
        if deleteOriginals && !saveOnly { confirmDeletion = true }
        else { run() }
    }

    private func run() {
        let tasks = sources.compactMap { source -> ConversionTask? in
            // Keep skipped inputs in the report without asking for a save path.
            if source.alreadyMatches(options.codec) {
                return ConversionTask(source: source, destination: source.id)
            }
            return target(source).map { ConversionTask(source: source, destination: $0) }
        }
        guard tasks.count == entries.count else { return }
        if saveOnly { store.saveBatch(tasks, options: options, start: scheduled) }
        else { store.convertBatch(tasks, options: options, deleteOriginals: deleteOriginals) }
    }

    var body: some View {
        sheetBody
            .padding(22).frame(width: 660)
            .interactiveDismissDisabled(store.busy)
            .overlay {
                if dropTarget && store.liveBatch != nil {
                    RoundedRectangle(cornerRadius: 14).strokeBorder(Color.studioAccent, lineWidth: 3)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [UTType.fileURL], isTargeted: $dropTarget, perform: receive)
            .onDisappear { dropTarget = false }
            .task { await prepare() }
            .confirmationDialog(language.text("Gespeicherte Warteschlange ersetzen?"), isPresented: $confirmReplacement, titleVisibility: .visible) {
                Button(language.text("Warteschlange ersetzen"), role: .destructive, action: authorize)
                Button(language.text("Abbrechen"), role: .cancel) {}
            }
            .confirmationDialog(language.text("Originale endgültig löschen?"), isPresented: $confirmDeletion, titleVisibility: .visible) {
                Button(language.text("Konvertieren und Originale löschen"), role: .destructive, action: run)
                Button(language.text("Abbrechen"), role: .cancel) {}
            } message: {
                if store.pendingBatch != nil, store.resumedBatch == nil {
                    Text(language.text("Gespeicherte Warteschlange ersetzen?"))
                }
                Text(removalMessage)
            }
    }

    private var sheetBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            WorkspaceHeading(title: language.text("Kompression konvertieren"), symbol: "arrow.triangle.2.circlepath",
                             subtitle: subtitle)
            BatchFinishControl(store: store, acceptingDrop: appending || dropError != nil)
            if let dropError {
                Label(dropError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if let report = store.batchReport {
                results(report)
            } else {
                if !resumedFolders.isEmpty {
                    Label(language.text("Quellbibliothek") + " · " + resumedFolders.joined(separator: " · "),
                          systemImage: "folder")
                        .font(.callout.weight(.medium)).textSelection(.enabled)
                        .lineLimit(2).truncationMode(.middle).help(resumedFolders.joined(separator: "\n"))
                }
                if !store.busy { settings.disabled(sources.isEmpty) }
                if let error = store.conversionError { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                if store.busy, let live = store.liveBatch { LiveQueueView(live: live, error: $dropError) }
                else { queue }
                if store.busy {
                    Label(appending ? language.text("Dateien werden vorbereitet …") :
                          language.text("Weitere NUPs hier ablegen. Nachträglich hinzugefügte Originale bleiben erhalten."),
                          systemImage: "plus.rectangle.on.folder").font(.callout).foregroundStyle(.secondary)
                    WorkspaceProgress(store: store)
                } else if conversionCount > 0 {
                    Toggle(language.text("Originale nach erfolgreicher Prüfung endgültig löschen"), isOn: $deleteOriginals)
                    Label(deleteOriginals
                         ? language.text("Jedes geprüfte Original wird sofort ohne Papierkorb gelöscht. Bei einem Abbruch bleiben bereits erfolgte Löschungen bestehen.")
                         : language.text("Alle Originale bleiben erhalten. Vorhandene Zieldateien werden übersprungen."),
                          systemImage: deleteOriginals ? "exclamationmark.triangle.fill" : "checkmark.shield")
                        .font(.callout).foregroundStyle(deleteOriginals ? Color.primary : .secondary).fixedSize(horizontal: false, vertical: true)
                    if store.hasPendingEdits {
                        Text(language.text("Vor der Konvertierung Änderungen übernehmen oder verwerfen.")).foregroundStyle(.orange)
                    }
                }
            }
            Divider()
            HStack {
                if store.busy {
                    Button(language.text("Abbrechen"), action: store.cancel)
                    Spacer()
                    Text(language.text("Offene Aufgaben bleiben gespeichert."))
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Button(language.text("Schließen")) { store.showingConversion = false }.keyboardShortcut(.cancelAction)
                    Spacer()
                    if store.batchReport == nil {
                        let incomplete = conversionCount == 0 || (destination == .folder && folder == nil)
                        scheduleButton.disabled(incomplete || needsTargets)
                        Button(language.text("Für später speichern")) { start(save: true) }
                            .disabled(incomplete || needsTargets)
                            .help(language.text("Speichert Ziele und Optionen ohne Löschfreigabe."))
                        Button(needsTargets
                               ? language.text("Ziele auswählen …") : language.text("Konvertieren")) { start() }
                            .buttonStyle(.borderedProminent)
                            .disabled(incomplete || store.hasPendingEdits)
                    } else if store.batchReport?.items.contains(where: { $0.output != nil }) == true {
                        Button(language.text("Im Finder"), action: store.reveal)
                    }
                }
            }
        }
    }

    private var scheduleButton: some View {
        Button { showingPlan = true } label: {
            Label(language.text("Start planen"), systemImage: "calendar.badge.clock").labelStyle(.iconOnly)
        }.help(language.text("Start planen"))
        .popover(isPresented: $showingPlan) {
            VStack(alignment: .leading, spacing: 12) {
                DatePicker(language.text("Startzeit"), selection: $plannedDate, displayedComponents: [.date, .hourAndMinute])
                Text(language.text("Start bei geöffneter App und freier Warteschlange. Pausierte Aufträge warten. Alle Originale bleiben erhalten."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(language.text("Abbrechen")) { showingPlan = false }
                    Spacer()
                    Button(language.text("Start planen")) {
                        showingPlan = false
                        start(save: true, at: plannedDate)
                    }.disabled(plannedDate <= Date()).buttonStyle(.borderedProminent)
                }
            }.frame(width: 330).padding(16)
        }
    }

    private var removalMessage: String {
        let folders = store.resumedBatch?.sourceFolders ?? Set(entries.map { entry in
            (store.library?.root(containing: entry.url) ?? entry.url.deletingLastPathComponent()).path
        }).sorted()
        return language.text("Quellbibliothek") + " · " + folders.joined(separator: " · ") + "\n\n" +
             language.text("Für \(String(conversionCount)) NUP-Datei(en) wird das Original nach erfolgreicher Prüfung der Ausgabe endgültig gelöscht. Übersprungene Originale bleiben erhalten.")
    }

    private func prepare() async {
        if let saved = store.resumedBatch {
            if let existing = saved.scheduledAt { plannedDate = existing }
            resumedFolders = saved.sourceFolders
            options = saved.options
            destination = .individual
            individual = Dictionary(uniqueKeysWithValues: saved.items.map { ($0.source, $0.destination) })
        }
        guard !store.busy else { return }
        let saved = store.resumedBatch
        let selection = entries, cached = store.libraryMetadata.items, context = JobContext()
        sources = await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                var prepared: [ConversionSource] = []
                for (index, entry) in selection.enumerated() {
                    guard (try? context.check()) != nil else { break }
                    prepared.append(autoreleasepool {
                        ConversionSource(entry, cached: cached[entry.url], expectedHeader: saved.flatMap { $0.items.indices.contains(index) ? $0.items[index].archiveHeader : nil }, context: context)
                    })
                }
                return prepared
            }.value
        } onCancel: { context.cancel() }
    }

    private func receive(_ providers: [NSItemProvider]) -> Bool {
        guard !appending, store.busy, let live = store.liveBatch, !providers.isEmpty else { return false }
        appending = true
        dropError = nil
        Task { @MainActor in
            store.conversionError = nil
            defer { appending = false }
            do {
                var urls = [URL]()
                for provider in providers { urls.append(try await FileDropReader.url(from: provider)) }
                let entries = try FinderRequest(action: .convert, urls: urls).entries
                let options = options
                let added = try await Task.detached(priority: .utility) {
                    try entries.map { entry -> ConversionSource in
                        let source = ConversionSource(entry)
                        try source.validate()
                        try require(source.archiveHeader != nil, L10n.text("Keine lesbare NUP-Datei."))
                        return source
                    }
                }.value
                var tasks: [ConversionTask] = []
                for source in added {
                    guard store.liveBatch === live else {
                        throw NUPError(language.text("Die Warteschlange nimmt keine Dateien mehr an."))
                    }
                    let skipped = source.alreadyMatches(options.codec)
                    if destination == .individual && !skipped && !chooseTarget(source) { return }
                    guard let url = skipped ? source.id : target(source) else { return }
                    tasks.append(ConversionTask(source: source, destination: url))
                }
                try await Task.detached(priority: .utility) { [tasks] in
                    try live.append(tasks, options: options)
                }.value
                guard store.showingConversion, store.liveBatch === live || store.batchReport != nil else { return }
                sources.append(contentsOf: added)
                store.batchEntries.append(contentsOf: added.map(\.entry))
            } catch {
                dropError = error.localizedDescription
            }
        }
        return true
    }

    private var settings: some View {
        VStack(spacing: 12) {
            ConversionSettings(options: Binding(get: { options }, set: { updated in
                if updated.codec != options.codec { individual.removeAll() }
                options = updated
            }))
            Divider()
            HStack {
                Text(language.text("Speicherort")).fontWeight(.medium)
                Spacer()
                Picker(language.text("Speicherort"), selection: $destination) {
                    Text(language.text("Neben dem Original")).tag(Destination.adjacent)
                    Text(language.text("Gemeinsamer Ordner")).tag(Destination.folder)
                    Text(language.text("Einzeln festlegen")).tag(Destination.individual)
                }.labelsHidden().frame(width: 250).accessibilityLabel(language.text("Speicherort"))
            }
            if destination == .folder {
                HStack {
                    Text(folder?.path ?? language.text("Ordner auswählen …")).font(.callout).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(language.text("Ordner auswählen …")) {
                        Task {
                            if let chosen = await FilePanels.folder(title: language.text("Gemeinsamer Ordner")) { folder = chosen }
                        }
                    }
                }
            }
        }
        .padding(14).background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))

    }

    private var queue: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 9) {
                if sources.isEmpty {
                    ProgressView(language.text("Dateien werden vorbereitet …")).controlSize(.small)
                }
                ForEach(sources) { source in
                    HStack {
                        NUPDocumentIcon(size: 32)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(store.resumedBatch == nil && store.libraryFolders.count < 2 ? source.entry.relativePath : source.id.path)
                                .fontWeight(.medium).help(source.id.path).accessibilityLabel(source.id.path)
                            if source.alreadyMatches(options.codec) {
                                Label(language.text("Übersprungen · Bereits RAW (unkomprimiert)"), systemImage: "forward.end")
                                    .font(.callout).foregroundStyle(.secondary)
                            } else if let url = target(source) {
                                Text("→ " + (destination == .individual ? url.path : url.lastPathComponent))
                                    .font(.callout).foregroundStyle(.secondary).help(url.path)
                            }
                        }.lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if !store.busy && sources.count > 1 {
                            HStack(spacing: 5) {
                                Button { move(source, by: -1) } label: {
                                    Label(language.text("Nach oben"), systemImage: "chevron.up")
                                }.disabled(sources.first?.id == source.id)
                                Button { move(source, by: 1) } label: {
                                    Label(language.text("Nach unten"), systemImage: "chevron.down")
                                }.disabled(sources.last?.id == source.id)
                            }.labelStyle(.iconOnly).controlSize(.small)
                        }
                        if !store.busy && !source.alreadyMatches(options.codec) {
                            CompressionPreviewButton(source: .archive(source.id, options))
                                .labelStyle(.iconOnly).accessibilityHint(source.entry.relativePath)
                        }
                        if destination == .individual && !store.busy && !source.alreadyMatches(options.codec) {
                            Button(language.text("Auswählen …")) { _ = chooseTarget(source) }.accessibilityHint(source.entry.relativePath)
                        }
                    }
                }
            }.padding(.horizontal, 5)
        }.frame(minHeight: 50, idealHeight: min(130, CGFloat(max(sources.count, entries.count)) * 48),
                maxHeight: min(130, CGFloat(max(1, sources.count, entries.count)) * 50))
    }

    private func results(_ report: ConversionReport) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if report.cancelled && report.items.isEmpty {
                    Label(language.text("Abgebrochen"), systemImage: "stop.circle").font(.headline)
                }
                ForEach(report.items) { item in
                    HStack(alignment: .top) {
                        if item.skipped {
                            Image(systemName: "forward.end.circle").foregroundStyle(.secondary).accessibilityHidden(true)
                        } else {
                            Image(systemName: item.error == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(item.error == nil ? Color.green : .orange)
                                .accessibilityLabel(item.error == nil ? language.text("Geprüft") : language.text("Fehler"))
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.id.lastPathComponent).fontWeight(.semibold).lineLimit(2).truncationMode(.middle)
                            Text(item.id.deletingLastPathComponent().path).font(.callout).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).help(item.id.path).textSelection(.enabled)
                            if let output = item.output {
                                Text("→ " + output.path).font(.callout).textSelection(.enabled)
                            }
                            Text(item.decision == .hold ? language.text("Für später pausiert") :
                                item.decision == .skip ? language.text("Übersprungen") :
                                item.skipped ? language.text("Übersprungen · Bereits RAW (unkomprimiert)") :
                                (item.deleted ? language.text("Original gelöscht") : language.text("Original nicht gelöscht")))
                                .font(.callout).foregroundStyle(.secondary)
                            if let error = item.error {
                                Text(error).font(.callout).textSelection(.enabled)
                            }
                        }
                    }
                }
            }
        }.frame(height: min(340, max(155, CGFloat(report.items.count) * 112)))
    }
}
