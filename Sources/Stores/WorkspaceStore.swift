import SwiftUI
import AppKit

enum WorkspaceSection: String, CaseIterable, Identifiable {
    case archive = "Container"
    case library = "Bibliothek"
    case pack = "Erstellen"
    var id: String { rawValue }
    func title(in language: AppLanguage) -> String {
        switch self {
        case .archive: language.text("Container")
        case .library: language.text("Bibliothek")
        case .pack: language.text("Erstellen")
        }
    }
    var symbol: String {
        switch self {
        case .archive: return "shippingbox"
        case .library: return "folder"
        case .pack: return "shippingbox.and.arrow.backward"
        }
    }
}

enum JobOutcome: Sendable {
    case idle, success, warning, failed, cancelled
}

struct JobResult: Sendable {
    var message: AppMessage
    var archive: NUPArchive? = nil
    var reveal: URL? = nil
    var library: LibrarySnapshot? = nil
    var coverDraft: LibraryCoverDraft? = nil
    var repairReport: ArchiveRepairReport? = nil
    var repaired = false
    var converted = false
    var conversionReport: ConversionReport?
    var namingPlan: LibraryNaming.Plan?
    var namingReport: LibraryNaming.Report?
    var metadataResult: LibraryMetadataBatch.Result?
    var editDraft: ArchiveEditDraft? = nil
    var preferLibrary = false
    var levelEstimate: (snapshot: UUID, result: ZstandardLevelEstimate)?

    var outcome: JobOutcome {
        if let report = namingReport {
            if report.cancelled { return .cancelled }
            if report.changes.count < report.rows.count { return report.changes.isEmpty ? .failed : .warning }
        }
        if let batch = metadataResult?.batch {
            if batch.cancelled { return .cancelled }
            if batch.items.allSatisfy({ $0.state == .failed }) { return .failed }
            if batch.issues > 0 || batch.readyCount > 0 { return .warning }
        }
        if let report = conversionReport {
            if report.cancelled { return .cancelled }
            if report.errorCount > 0 {
                return report.items.contains { $0.output != nil } ? .warning : .failed
            }
        }
        if let report = repairReport {
            if report.originalError != nil || !report.blockers.isEmpty || (report.fileCheck?.failed ?? 0) > 0 { return .failed }
            if report.canRepair || !report.warnings.isEmpty { return .warning }
        }
        return .success
    }
}

@MainActor
final class WorkspaceStore: ObservableObject {
    @Published var section: WorkspaceSection? = .archive
    @Published var archive: NUPArchive? {
        didSet {
            if archive?.snapshotID != oldValue?.snapshotID { levelEstimate = nil }
        }
    }
    @Published private(set) var levelEstimate: ZstandardLevelEstimate?
    @Published var editDraft: ArchiveEditDraft?
    @Published var pendingNavigation: EditorNavigation?
    var afterApply: EditorNavigation?
    @Published var library: LibrarySnapshot?
    let libraryMetadata: LibraryMetadataStore
    @Published var libraryCoverDraft: LibraryCoverDraft?
    @Published var libraryCoverError: String?
    @Published var namingPlan: LibraryNaming.Plan?
    @Published var namingReport: LibraryNaming.Report?
    @Published var metadataBatch: LibraryMetadataBatch?
    @Published var repairReport: ArchiveRepairReport?
    @Published var repairError: String?
    @Published var showingConversion = false {
        didSet {
            if !showingConversion { batchEntries = []; batchReport = nil; resumedBatch = nil }
        }
    }
    let batchJournal: BatchJournal
    @Published var pendingBatch: SavedBatch?
    var resumedBatch: SavedBatch?
    @Published var batchEntries: [LibraryEntry] = []
    @Published private(set) var batchReport: ConversionReport?
    @Published var conversionError: String?
    @Published var fileSelection: ArchiveFileSelection?
    @Published var lastInspection: ArchiveRepairReport?
    @Published private(set) var rememberedLibraryFolder: URL?
    @Published private(set) var libraryUnavailableMessage: AppMessage?
    @Published var packageIndex = 0
    let profile = MetadataProfile.specification
    @Published var busy = false
    @Published private(set) var paused = false
    @Published var fraction = 0.0
    @Published private(set) var outcome: JobOutcome = .idle
    @Published var status: AppMessage = .localized("Bereit") {
        didSet { if !busy { outcome = .idle } }
    }
    @Published var error: String?
    @Published var lastOutput: URL?
    @Published var recent: [String]
    @Published var sourceFolder: URL?
    @Published var options = PackOptions()
    @Published var packLanguages: [LocalizedEntry] = []
    @Published private(set) var readingDumpMetadata = false
    @Published private(set) var dumpMetadataNotice: AppMessage?
    private var dumpRead: JobContext?
    @Published var activity: [AppMessage] = []
    weak var workspaceWindow: NSWindow?
    var context: JobContext?
    private var jobID: UUID?
    private let defaults: UserDefaults
    private var attemptedLibraryRestore = false
    private var restoringLibrary = false
    private var pendingOpenURL: URL?

    init(defaults: UserDefaults = .standard, batchJournal: BatchJournal = .shared) {
        self.batchJournal = batchJournal
        pendingBatch = batchJournal.load()
        self.defaults = defaults
        libraryMetadata = LibraryMetadataStore(defaults: defaults)
        recent = defaults.stringArray(forKey: "recentNUPFiles") ?? []
        if let path = defaults.string(forKey: "libraryFolderPath"), path.hasPrefix("/"), !path.contains("\0") {
            rememberedLibraryFolder = URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    func recoverIncompleteOutputs(using recovery: OutputRecovery = .shared) async {
        let removed = await Task.detached(priority: .utility) { recovery.recover() }.value
        guard !removed.isEmpty else { return }
        let message = AppMessage.localized("Unvollständige Ausgaben entfernt: \(String(removed.count))")
        activity = Array(([message] + activity).prefix(20))
        if !busy { status = message }
        // A share can reconnect after the library has already been displayed.
        if let library {
            let paths = Set(removed.map(\.path))
            let remaining = library.entries.filter { !paths.contains($0.url.path) }
            if remaining.count != library.entries.count {
                self.library = LibrarySnapshot(folder: library.folder, entries: remaining, warnings: library.warnings)
            }
        }
    }

    func restoreLibraryIfNeeded() {
        guard !attemptedLibraryRestore else { return }
        attemptedLibraryRestore = true
        guard !busy, archive == nil, library == nil, let folder = rememberedLibraryFolder else { return }
        scanLibrary(folder, restoring: true)
    }

    func openPanel() {
        guard !busy, let url = FilePanels.archive() else { return }
        open(url)
    }

    var canReceiveFiles: Bool { pendingNavigation == nil && repairReport == nil && metadataBatch == nil && namingPlan == nil && !showingConversion && (!busy || restoringLibrary) }

    @discardableResult
    func receiveFileURLs(_ urls: [URL]) -> Bool {
        guard canReceiveFiles, libraryCoverDraft == nil else { return false }
        do {
            let url = try FileDropReader.validate(urls)
            if !busy && section == .pack && DumpDiscovery.isDirectory(url) {
                selectDump(url)
            } else {
                open(url)
            }
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    /// Finder events also arrive during startup, jobs and modal previews. Keep
    /// the latest valid request instead of dropping it through the drag/drop guard.
    @discardableResult
    func receiveExternalFileURLs(_ urls: [URL]) -> Bool {
        do {
            let url = try FileDropReader.validate(urls)
            if libraryCoverDraft != nil || repairReport != nil || metadataBatch != nil || namingPlan != nil || pendingNavigation != nil || showingConversion {
                pendingOpenURL = url
            } else { open(url) }
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    func drainPendingOpenIfPossible() {
        guard !busy, libraryCoverDraft == nil, repairReport == nil, metadataBatch == nil, namingPlan == nil, pendingNavigation == nil, !showingConversion,
              let url = pendingOpenURL else { return }
        pendingOpenURL = nil
        open(url)
    }

    func receiveDrop(_ providers: [NSItemProvider]) -> Bool {
        guard canReceiveFiles, libraryCoverDraft == nil else { return false }
        guard providers.count == 1 else {
            error = L10n.text("Bitte eine NUP-Datei oder einen Ordner auf einmal ablegen.")
            return false
        }
        Task {
            do { receiveFileURLs([try await FileDropReader.url(from: providers[0])]) }
            catch { self.error = error.localizedDescription }
        }
        return true
    }

    func open(_ url: URL) {
        // An explicit Finder open takes precedence over the automatic startup scan.
        if busy || metadataBatch != nil || namingPlan != nil {
            pendingOpenURL = url
            if restoringLibrary { context?.cancel() }
            return
        }
        if DumpDiscovery.isDirectory(url) { scanLibrary(url); return }
        if deferNavigation(.open(url)) { return }
        section = .archive
        perform(.localized("Container öffnen")) { context in
            do {
                let archive = try NUPArchive(url: url, context: context, validation: .browsing)
                if !archive.hasCanonicalLayout && !archive.hasAppendedPackageTOC {
                    return JobResult(message: .localized("Nur Lesen · Containeraufbau weicht ab. Inhalte können geprüft und entpackt werden."), archive: archive)
                }
                var current = archive
                let structuralRepair = archive.hasAppendedPackageTOC || !archive.orderRepairs.isEmpty || !archive.hasCanonicalUUID
                do {
                    if structuralRepair {
                        current = try ArchiveRepair.correctOnOpen(archive, context: context)
                    }
                    let updated = try ArchiveRepair.correctTitleIDsOnOpen(current, context: context)
                    if let report = try ArchiveDiagnosis.metadataOnOpen(updated, context: context) {
                        return JobResult(message: .localized("Metadaten geprüft · Vorschau verfügbar."),
                                         archive: updated, repairReport: report)
                    }
                    let message: AppMessage
                    if updated.toc != current.toc {
                        message = .localized("Titel-ID anhand von main.npdm automatisch korrigiert · UUID aktualisiert.")
                    } else if archive.hasAppendedPackageTOC {
                        message = .localized("Containeraufbau repariert · Bearbeitung freigeschaltet. Vorhandene Spieldaten erhalten.")
                    } else if !structuralRepair {
                        message = .localized("\(String(describing: archive.packages.count)) Pakete · Struktur und TOC-Hash geprüft")
                    } else if archive.orderRepairs.isEmpty {
                        message = .localized("UUID automatisch korrigiert · Bearbeitung möglich.")
                    } else if archive.hasCanonicalUUID {
                        message = .localized("Sortierung automatisch korrigiert · Bearbeitung möglich.")
                    } else {
                        message = .localized("Sortierung und UUID automatisch korrigiert · Bearbeitung möglich.")
                    }
                    return JobResult(message: message, archive: updated, repaired: structuralRepair || updated.toc != current.toc)
                } catch is CancellationError { throw CancellationError() }
                catch {
                    // A structural repair may already have committed before the title check.
                    try ArchiveContentJournal.requireNoPendingChanges(at: url)
                    let intact = try NUPArchive(url: url, context: context, recoverPendingMetadata: false, validation: .browsing)
                    guard intact.header == current.header, intact.toc == current.toc,
                          intact.revision.inode == current.revision.inode,
                          intact.revision.device == current.revision.device else { throw error }
                    try intact.revision.requireCurrent(at: url)
                    let message: AppMessage = intact.permitsEditing
                        ? .localized("Titel-ID unverändert · \(error.localizedDescription)")
                        : .localized("Nur Lesen · Automatische Reparatur nicht möglich. \(error.localizedDescription)")
                    return JobResult(message: message, archive: intact, repaired: current.snapshotID != archive.snapshotID)
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                guard FileManager.default.isReadableFile(atPath: url.path) else {
                    throw NUPError(L10n.text("„\(url.lastPathComponent)“ ist am gespeicherten Ort nicht lesbar. Prüfe den Datenträger und die Zugriffsrechte oder öffne die Datei an ihrem neuen Ort."))
                }
                let report = try ArchiveDiagnosis.inspect(url, originalError: error.localizedDescription, context: context)
                return JobResult(message: .localized("Öffnen fehlgeschlagen · Diagnose liegt vor · Datei unverändert."), repairReport: report)
            }
        }
    }
    func diagnosePanel() {
        guard !busy, let url = FilePanels.archive(forDiagnosis: true) else { return }
        diagnose(url)
    }
    func diagnose(_ url: URL, uuidOnly: Bool = false) {
        guard !busy, metadataBatch == nil, namingPlan == nil else { return }
        if deferNavigation(uuidOnly ? .diagnoseUUID(url) : .diagnose(url)) { return }
        repairError = nil
        perform(.localized("NUP diagnostizieren")) { context in
            let report = try uuidOnly ? ArchiveDiagnosis.inspectUUID(url, context: context) : ArchiveDiagnosis.inspect(url, context: context)
            return JobResult(message: .localized("Diagnose abgeschlossen · Datei unverändert."), repairReport: report)
        }
    }
    func repair(_ report: ArchiveRepairReport, selection: Set<ArchiveRepairTarget>? = nil) {
        guard !busy, repairReport?.id == report.id, report.canRepair else { return }
        guard !hasPendingEdits else {
            repairError = L10n.text("Bitte den Entwurf zuerst übernehmen oder verwerfen und danach erneut prüfen.")
            return
        }
        repairError = nil
        perform(.localized("NUP direkt reparieren"), reportFailure: { [weak self] in self?.repairError = $0 }) { context in
            let archive = try ArchiveRepair.apply(report, selection: selection, context: context)
            if !report.metadataRepairs.isEmpty {
                return JobResult(message: .localized("Metadaten repariert und geprüft · Spieldaten unverändert."),
                                 archive: archive, repaired: true)
            }
            if report.repairsOrder {
                return JobResult(message: .localized("Sortierung korrigiert und UUID geprüft · Bearbeitung möglich."),
                                 archive: archive, reveal: archive.url, repaired: true)
            }
            if report.layoutPlan != nil {
                return JobResult(message: .localized("Containeraufbau repariert · Bearbeitung freigeschaltet. Vorhandene Spieldaten erhalten."),
                                 archive: archive, reveal: archive.url, repaired: true)
            }
            if report.uuidOnly {
                return JobResult(message: .localized("UUID repariert · Container wieder zur Bearbeitung geöffnet. Dateiinhalte unverändert."),
                                 archive: archive, reveal: archive.url, repaired: true)
            }
            return JobResult(message: .localized("Ausgewählte Korrekturen gespeichert · Struktur, TOC-Hash und UUID geprüft. Dateiinhalte unverändert; gemeldete Inhaltsfehler bleiben bestehen."),
                             archive: archive, reveal: archive.url, repaired: true)
        }
    }
    func chooseLibrary() {
        guard !busy else { return }
        Task {
            guard let url = await FilePanels.folder(title: L10n.text("Ordner mit NUP-Dateien auswählen")) else { return }
            scanLibrary(url)
        }
    }
    func refreshLibrary() {
        guard let folder = library?.folder ?? rememberedLibraryFolder else { chooseLibrary(); return }
        scanLibrary(folder)
    }
    func scanLibrary(_ url: URL, restoring: Bool = false) {
        guard !busy, metadataBatch == nil, namingPlan == nil else { return }
        // load(_:) cancels the previous catalog only once a new scan succeeds.
        restoringLibrary = restoring
        libraryUnavailableMessage = nil
        section = .library
        let reportFailure: ((String) -> Void)? = restoring ? { [weak self] _ in
            self?.libraryUnavailableMessage = .localized("Der gespeicherte Ordner ist momentan nicht verfügbar. Datenträger verbinden und erneut versuchen oder einen anderen Ordner auswählen.")
        } : nil
        perform(.localized("NUP-Ordner durchsuchen"), reportFailure: reportFailure) { context in
            let snapshot = try LibraryScanner.scan(url, context: context)
            let count = String(snapshot.entries.count)
            let message: AppMessage = snapshot.warnings.isEmpty
                ? .localized("\(count) NUP-Dateien gefunden")
                : .localized("\(count) NUP-Dateien gefunden · \(String(snapshot.warnings.count)) Hinweise")
            return JobResult(message: message, library: snapshot)
        }
    }
    func chooseSource() {
        Task {
            if let url = await FilePanels.folder(title: L10n.text("Dump-Quellordner auswählen")) { selectDump(url) }
        }
    }

    func prepareNames(_ entries: [LibraryEntry]) {
        guard !busy, !entries.isEmpty, let library, namingPlan == nil, metadataBatch == nil,
              !showingConversion, pendingNavigation == nil, libraryCoverDraft == nil, repairReport == nil else { return }
        let protected = Set((pendingBatch?.items.flatMap { [$0.source, $0.destination] } ?? []) +
                            [archive?.url].compactMap { $0 })
        namingReport = nil
        perform(.localized("Dateinamen vorbereiten")) { context in
            let plan = try LibraryNaming.prepare(entries, catalog: library, protected: protected, context: context)
            return JobResult(message: .localized("Vorschau der Dateinamen"), namingPlan: plan)
        }
    }

    func applyNames(template: String, excluding: Set<URL>) {
        guard !busy, let namingPlan, namingReport == nil else { return }
        let rows = namingPlan.rows(template: template).filter { $0.destination != nil && !excluding.contains($0.id) }
        guard !rows.isEmpty else { return }
        defaults.set(template, forKey: LibraryNaming.templateKey)
        perform(.localized("Umbenennen …")) { context in
            let report = LibraryNaming.apply(rows, context: context)
            let message: AppMessage = report.cancelled ? .localized("Umbenennen abgebrochen")
                : .localized("Dateien umbenannt: \(String(report.changes.count)) von \(String(rows.count))")
            return JobResult(message: message, namingReport: report)
        }
    }

    private var dumpTitleID = ""
    private var dumpDLCs = 0

    func selectDump(_ url: URL) {
        guard !busy else { return }
        dumpRead?.cancel()
        if sourceFolder != nil {
            // Compression preferences belong to the user. Game-specific
            // metadata and title-ID overrides belong to the selected dump.
            options = PackOptions(codec: options.codec, level: options.level, keepListings: options.keepListings)
            packLanguages = []
        }
        dumpTitleID = ""
        dumpDLCs = 0
        sourceFolder = url
        status = .localized("Dump-Quellordner ausgewählt: \(String(describing: url.lastPathComponent))")
        dumpMetadataNotice = nil
        readingDumpMetadata = true
        let context = JobContext()
        dumpRead = context
        let settings = PackOptions(keepListings: options.keepListings)
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try DumpDiscovery.discover(url, options: settings, context: context) }
            }.value
            guard let self, self.dumpRead === context else { return }
            self.dumpRead = nil
            self.readingDumpMetadata = false
            do {
                let packages = try result.get()
                guard let package = packages.first else { return }
                self.dumpTitleID = package.record.titleID == 0 ? "" : package.record.titleIDString
                self.dumpDLCs = packages.count { $0.record.kind == 2 }
                self.applyDumpMetadata(package)
            } catch {
                self.dumpMetadataNotice = .verbatim(error.localizedDescription)
            }
        }
    }

    private func applyDumpMetadata(_ package: DumpPackage) {
        let draft = ArchivePackageDraft(package.record)
        if options.name.isEmpty { options.name = draft.name }
        if options.publisher.isEmpty { options.publisher = draft.publisher }
        if options.displayVersion.isEmpty { options.displayVersion = draft.displayVersion }
        if options.icon == nil { options.icon = draft.icon }
        for row in draft.localized {
            if let i = packLanguages.firstIndex(where: { $0.tag == row.tag }) {
                if packLanguages[i].title.isEmpty { packLanguages[i].title = row.title }
                if packLanguages[i].icon == nil { packLanguages[i].icon = row.icon }
            } else {
                packLanguages.append(row)
            }
        }
        options.reviewedSources = package.metadataSources
        if package.invalidApplicationData {
            dumpMetadataNotice = .localized("Einige NACP- oder Icon-Dateien konnten nicht übernommen werden. Bitte prüfe die Metadaten.")
        } else if package.record.metadata[2] != nil || draft.icon != nil {
            let covers = draft.localized.count { $0.icon != nil }
            dumpMetadataNotice = .localized("Aus dem Dump übernommen · \(String(draft.localized.count)) Sprachen · \(String(covers)) Sprachcover")
        }
    }

    func packSettings() throws -> PackOptions {
        if let message = LocalizedEntry.validationError(in: packLanguages) { throw NUPError(message) }
        var settings = options
        settings.profile = .specification
        settings.localizedTitles = [:]
        settings.localizedIcons = [:]
        for entry in packLanguages {
            if !entry.title.isEmpty { settings.localizedTitles[entry.tag] = entry.title }
            if let icon = entry.icon { settings.localizedIcons[entry.tag] = icon }
        }
        return settings
    }
    func pack() {
        guard !busy, !readingDumpMetadata else { return }
        let capturedSettings: PackOptions
        do { capturedSettings = try packSettings() }
        catch { self.error = error.localizedDescription; return }
        if deferNavigation(.create) { return }
        guard let source = sourceFolder else { return }
        let titleID = capturedSettings.titleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let fields = LibraryNaming.Values(title: capturedSettings.name,
            id: titleID.isEmpty ? dumpTitleID : titleID.uppercased(),
            version: capturedSettings.displayVersion, dlcs: dumpDLCs, codec: capturedSettings.codec.shortName)
        let template = defaults.string(forKey: LibraryNaming.templateKey) ?? LibraryNaming.standard
        let proposed = defaults.bool(forKey: LibraryNaming.useFolderKey) ? nil : try? fields.filename(template)
        guard let target = FilePanels.save(name: proposed ?? source.lastPathComponent + ".nup", title: L10n.text("NUP-Container erstellen")) else { return }
        perform(.localized("Container erstellen"), transfer: true) { context in
            try NUPWriter.pack(source: source, destination: target, options: capturedSettings, context: context)
            return JobResult(message: .localized("Container erstellt; Struktur geprüft."), archive: try NUPArchive(url: target), reveal: target)
        }
    }
    func estimateZstandardLevel() {
        guard !busy, let archive, archive.compression.count(.zstandard) > 0 else { return }
        levelEstimate = nil
        perform(.localized("Zstandard-Stufe ermitteln")) { context in
            let result = try archive.estimateZstandardLevel(context: context)
            return JobResult(message: result.details, levelEstimate: (archive.snapshotID, result))
        }
    }

    func verify(deep: Bool) {
        guard !busy, let archive else { return }
        inspect(archive.url, deep: deep)
    }
    func inspect(_ url: URL, deep: Bool) {
        guard !busy else { return }
        repairError = nil
        perform(deep ? .localized("Dateien per SHA-256 prüfen") : .localized("Struktur prüfen")) { context in
            let report = try ArchiveInspection.inspect(url, deep: deep, context: context)
            let message = report.fileCheck.map {
                AppMessage.localized("\(String($0.checked)) Dateien geprüft · \(String($0.failed)) Dateifehler · Ergebnis liegt vor.")
            } ?? .localized("Strukturdiagnose abgeschlossen · Ergebnis liegt vor. Dateiinhalte nicht vollständig geprüft.")
            return JobResult(message: message, repairReport: report)
        }
    }

    func canSelectFailedFiles(_ report: ArchiveRepairReport) -> Bool {
        guard let archive, let source = report.source else { return false }
        return archive.url.standardizedFileURL == report.url.standardizedFileURL &&
            archive.revision == source.revision && archive.header == source.header && archive.toc == source.toc
    }
    func selectFailedFiles(_ report: ArchiveRepairReport, files: Set<Int>) {
        guard !busy, canSelectFailedFiles(report), let archive else { return }
        let failures = report.fileCheck?.failures.filter { files.contains($0.id) } ?? []
        guard !failures.isEmpty, Set(failures.map(\.id)) == files, Set(failures.map(\.package)).count == 1,
              let package = failures.first?.package else { return }
        do { try archive.revision.requireCurrent(at: archive.url) }
        catch { repairError = error.localizedDescription; return }
        packageIndex = package; section = .archive
        fileSelection = ArchiveFileSelection(snapshot: archive.snapshotID, package: package,
            nodes: Set(files.map { archive.directories.count + $0 }))
        repairReport = nil; repairError = nil
    }
    func addFiles(directory: Int) {
        guard !busy, let archive,
              let location = archive.fileLocation(node: directory, package: packageIndex) else { return }
        let urls = FilePanels.filesToAdd(target: location.path)
        guard !urls.isEmpty else { return }
        editFiles(directory: directory, adding: urls)
    }
    func editFiles(directory: Int, adding: [URL] = [], removing: Set<Int> = []) {
        guard !busy, var draft = editDraft, !adding.isEmpty || !removing.isEmpty else { return }
        do {
            try draft.stageFiles(package: packageIndex, directory: directory, urls: adding, removing: removing)
            editDraft = draft; status = draft.summary
        } catch { self.error = error.localizedDescription }
    }
    func extractAll() {
        guard !busy, let archive else { return }
        let name = archive.url.deletingPathExtension().lastPathComponent + "-Dump"
        let title = L10n.text("Gesamte NUP entpacken") + " · " + archive.compression.unpackedSize
        guard let target = FilePanels.save(name: name, title: title, folder: true,
            detail: L10n.text("Alle Pakete werden getrennt entpackt. Entpackte Größe: \(archive.compression.unpackedSize)")) else { return }
        perform(.localized("Gesamte NUP entpacken")) { context in
            try archive.extractAll(destination: target, context: context)
            return JobResult(message: .localized("Gesamte NUP entpackt · \(String(archive.files.count)) Dateien per SHA-256 geprüft."), reveal: target)
        }
    }

    func extract(subtree: String? = nil) {
        guard !busy, let archive, archive.packages.indices.contains(packageIndex) else { return }
        let index = packageIndex
        let kind = archive.packages[index].kindName(in: L10n.language)
        let name = archive.url.deletingPathExtension().lastPathComponent + "-" + kind + (subtree.map { "-" + $0 } ?? "")
        let detail = subtree == nil
            ? L10n.text("Nur das ausgewählte Paket wird entpackt: \(kind) · \(archive.compression(package: index).unpackedSize)")
            : nil
        guard let target = FilePanels.save(name: name, title: L10n.text("Paket entpacken"), folder: true, detail: detail) else { return }
        perform(.localized("Paket entpacken")) { context in
            try archive.extract(package: index, subtree: subtree, destination: target, context: context)
            return JobResult(message: .localized("Paket entpackt und alle geschriebenen Dateien per SHA-256 geprüft."), reveal: target)
        }
    }
    // Kept as a form API: replacingOriginal now stages changes for the shared Apply action.
    func save(changes: MetadataEdit, replacingOriginal: Bool = false) {
        guard !busy, var draft = editDraft, draft.packages.indices.contains(packageIndex) else { return }
        var package = draft.packages[packageIndex]
        package.name = changes.name; package.publisher = changes.publisher; package.displayVersion = changes.displayVersion
        if changes.removeIcon { package.icon = nil } else if let icon = changes.icon { package.icon = icon }
        package.localized = Set(changes.localizedTitles.keys).union(changes.localizedIcons.keys).sorted().map {
            LocalizedEntry(language: $0, title: changes.localizedTitles[$0] ?? "", icon: changes.localizedIcons[$0])
        }
        draft.packages[packageIndex] = package; editDraft = draft; status = draft.summary
        if !replacingOriginal { saveDraftAs() }
    }
    func requestLibraryCover(_ url: URL) {
        guard !busy else { return }
        if archive?.url.standardizedFileURL != url.standardizedFileURL && deferNavigation(.cover(url)) { return }
        libraryCoverError = nil
        if let archive, archive.url.standardizedFileURL == url.standardizedFileURL {
            guard archive.permitsEditing else { diagnose(url); return }
            libraryCoverDraft = LibraryCoverDraft(archive: archive, packageIndex: archive.packages.first(where: { $0.kind == 0 })?.id ?? 0)
            return
        }
        let stayInLibrary = section == .library
        perform(.localized("Cover-Metadaten laden")) { context in
            let current = try NUPArchive(url: url, context: context)
            let index = current.packages.first(where: { $0.kind == 0 })?.id ?? 0
            return JobResult(message: .localized("Cover auswählen und vormerken; Übernehmen speichert den gesamten Entwurf."),
                archive: current, coverDraft: LibraryCoverDraft(archive: current, packageIndex: index), preferLibrary: stayInLibrary)
        }
    }
    func saveLibraryCover(_ coverDraft: LibraryCoverDraft, package: Int, cover: Data) {
        guard !busy, var draft = editDraft, draft.archive.snapshotID == coverDraft.archive.snapshotID,
              draft.packages.indices.contains(package) else { return }
        draft.packages[package].icon = cover
        editDraft = draft; libraryCoverDraft = nil; libraryCoverError = nil
        status = .localized("Cover vorgemerkt · Mit Übernehmen gemeinsam speichern.")
    }

    func togglePause() {
        guard busy, let context, context.meter != nil else { return }
        paused.toggle()
        context.setPaused(paused)
    }

    func cancel() { paused = false; context?.cancel(); status = .localized("Wird abgebrochen …") }
    func reveal() { if let lastOutput { NSWorkspace.shared.activateFileViewerSelecting([lastOutput]) } }

    func perform(_ title: AppMessage, transfer: Bool = false, reportFailure: ((String) -> Void)? = nil,
                         operation: @escaping @Sendable (JobContext) throws -> JobResult) {
        guard !busy else { return }
        busy = true; fraction = 0; status = title; outcome = .idle; lastOutput = nil
        let identifier = UUID()
        jobID = identifier
        let keepAwake = transfer && (defaults.object(forKey: TransferActivity.preference) as? Bool ?? true)
        let workers = ZstandardWorkers.configured(defaults)
        let job = JobContext(workers: workers, meter: transfer ? TransferMeter() : nil) { [weak self] progress, message in
            Task { @MainActor [weak self] in
                guard let self, self.busy, self.jobID == identifier else { return }
                self.fraction = progress; self.status = message
            }
        }
        context = job
        Task {
            var completedNavigation: EditorNavigation?
            do {
                let catalog = library
                let (result, updatedEntry, deleted) = try await Task.detached(priority: .userInitiated) {
                    var result = try TransferActivity.run(enabled: keepAwake) { try operation(job) }
                    // Prepare the first immutable tree off the main thread; later view updates reuse it.
                    if let opened = result.archive {
                        _ = opened.browserNodes(package: 0)
                        result.editDraft = opened.permitsEditing ? ArchiveEditDraft(archive: opened) : nil
                    }
                    // Resolving paths on a network share can block for seconds.
                    let entry = result.metadataResult == nil ? result.archive.flatMap { catalog?.updatingFile($0) } : nil
                    let deleted = result.conversionReport?.deleted ?? []
                    return (result, entry, deleted)
                }.value
                if let scanned = result.library {
                    library = scanned; section = .library
                    rememberedLibraryFolder = scanned.folder
                    libraryUnavailableMessage = nil
                    defaults.set(scanned.folder.path, forKey: "libraryFolderPath")
                    libraryMetadata.load(scanned)
                }
                if let plan = result.namingPlan { namingPlan = plan }
                if let report = result.namingReport {
                    namingReport = report
                    if !report.changes.isEmpty, let library {
                        let updated = library.renaming(report.changes)
                        self.library = updated
                        libraryMetadata.load(updated)
                        recent = recent.map { report.changes[URL(fileURLWithPath: $0, isDirectory: false)]?.path ?? $0 }
                        defaults.set(recent, forKey: "recentNUPFiles")
                        if let pendingOpenURL, let new = report.changes[pendingOpenURL] { self.pendingOpenURL = new }
                        lastInspection = nil
                    }
                }
                if let draft = result.coverDraft { libraryCoverDraft = draft }
                if let changes = result.metadataResult {
                    metadataBatch = changes.batch
                    if !changes.updates.isEmpty, let current = library, current.folder == catalog?.folder {
                        let updated = current.updatingMetadata(changes.updates)
                        library = updated
                        libraryMetadata.update(changes.updates, in: updated)
                        lastInspection = nil
                    }
                }
                if let report = result.repairReport { self.error = nil; repairError = nil; repairReport = report; lastInspection = report }
                if result.repaired { repairReport = nil; repairError = nil }
                if result.converted { showingConversion = false; conversionError = nil }
                if let report = result.conversionReport {
                    batchReport = report
                    if !deleted.isEmpty {
                        // Snapshot after the transfer so Finder opens received
                        // during a long batch are included. Never resolve aliases
                        // on the UI thread or apply a stale result to a new URL.
                        let candidates = recent + [pendingOpenURL?.path, archive?.url.path].compactMap { $0 }
                        let removed = await Task.detached(priority: .utility) {
                            ConversionTask.deletedReferences(deleted, among: candidates)
                        }.value
                        recent.removeAll { removed.contains($0) }
                        defaults.set(recent, forKey: "recentNUPFiles")
                        if let pendingOpenURL, removed.contains(pendingOpenURL.path) {
                            self.pendingOpenURL = nil
                        }
                        if let archive, removed.contains(archive.url.path) {
                            self.archive = nil; editDraft = nil; fileSelection = nil; packageIndex = 0
                        }
                        lastInspection = nil
                    }
                }
                if let estimate = result.levelEstimate, estimate.snapshot == archive?.snapshotID {
                    levelEstimate = estimate.result
                }
                if let opened = result.archive {
                    fileSelection = nil
                    lastInspection = result.repairReport
                    let sameFile = archive?.url.standardizedFileURL == opened.url.standardizedFileURL
                    archive = opened
                    editDraft = result.editDraft
                    if let updatedEntry, library?.id == catalog?.id {
                        library = updatedEntry.snapshot
                        libraryMetadata.update(opened, in: updatedEntry)
                    }
                    packageIndex = sameFile ? min(packageIndex, opened.packages.count - 1) : 0
                    if !result.preferLibrary { section = .archive }
                    recent.removeAll { $0 == opened.url.path }
                    recent.insert(opened.url.path, at: 0)
                    recent = Array(recent.prefix(8))
                    defaults.set(recent, forKey: "recentNUPFiles")
                } else if let staged = result.editDraft, staged.archive.snapshotID == editDraft?.archive.snapshotID {
                    editDraft = staged
                }
                if result.preferLibrary { section = .library }
                lastOutput = result.reveal
                status = result.message; outcome = result.outcome
                if outcome == .success || outcome == .warning { fraction = 1 }
                activity.insert(result.message, at: 0)
                if let action = afterApply { afterApply = nil; completedNavigation = action }
            } catch let failure as ArchiveEditFailure {
                afterApply = nil
                outcome = failure.underlying is CancellationError ? .cancelled : .failed
                if var draft = editDraft, (try? draft.rebase(on: failure.recovered)) != nil {
                    archive = failure.recovered; editDraft = draft
                }
                if failure.underlying is CancellationError { status = .localized("Abgebrochen · Entwurf bleibt zum Bearbeiten erhalten.") }
                else {
                    if let reportFailure { reportFailure(failure.localizedDescription) }
                    else { self.error = failure.localizedDescription }
                    status = .localized("Speichern fehlgeschlagen · Entwurf bleibt erhalten.")
                }
                activity.insert(status, at: 0)
            } catch is CancellationError {
                afterApply = nil
                outcome = .cancelled
                status = .localized("Abgebrochen. Temporäre Ausgaben wurden entfernt.")
                activity.insert(status, at: 0)
            } catch {
                afterApply = nil
                outcome = .failed
                if let reportFailure { reportFailure(error.localizedDescription) }
                else { self.error = error.localizedDescription }
                if restoringLibrary, let libraryUnavailableMessage { status = libraryUnavailableMessage }
                else { status = .localized("Vorgang fehlgeschlagen") }
                activity.insert(.verbatim(error.localizedDescription), at: 0)
            }
            activity = Array(activity.prefix(20))
            if !batchEntries.isEmpty { pendingBatch = batchJournal.load() }
            busy = false; paused = false; context = nil; jobID = nil
            restoringLibrary = false
            if let action = completedNavigation { continueNavigation(action) }
            drainPendingOpenIfPossible()
        }
    }
}
