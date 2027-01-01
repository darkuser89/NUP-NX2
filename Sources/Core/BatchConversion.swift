import Foundation
import Darwin

struct ConversionSource: Sendable, Identifiable {
    let entry: LibraryEntry
    let revision: FileRevision?
    let archiveHeader: Data?
    private let compression: ArchiveCompressionSummary?
    private let catalogRevision: FileRevision?
    var id: URL { entry.url }

    // Freeze the whole selection before asking for deletion approval, including
    // files which may spend hours waiting for their turn.
    init(_ entry: LibraryEntry, cached: LibraryItemMetadata? = nil, expectedHeader: Data? = nil, context: JobContext = JobContext()) {
        self.entry = entry
        let observed = try? FileRevision(at: entry.url)
        catalogRevision = cached?.revision
        if let observed, cached?.revision == observed, let known = cached?.compression {
            revision = cached?.revision
            archiveHeader = expectedHeader ?? cached?.archiveHeader
            compression = expectedHeader == nil || expectedHeader == cached?.archiveHeader ? known : nil
        } else if let observed, let archive = try? NUPArchive(url: entry.url, context: context,
                    recoverPendingMetadata: false, validation: .browsing), archive.revision == observed {
            revision = archive.revision
            archiveHeader = expectedHeader ?? archive.header
            compression = expectedHeader == nil || expectedHeader == archive.header ? archive.compression : nil
        } else {
            revision = observed
            archiveHeader = expectedHeader
            compression = nil
        }
    }

    func alreadyMatches(_ codec: NUPCompressionCodec) -> Bool {
        codec == .raw && compression?.isRawOnly == true
    }

    var workBytes: Double { Double(max(1, compression?.unpackedBytes ?? entry.size ?? 1)) }

    func destination(options: ArchiveConversionOptions, folder: URL? = nil) -> URL {
        (folder ?? id.deletingLastPathComponent()).appendingPathComponent(options.outputName(for: id), isDirectory: false)
    }

    // A remounted share may assign fresh file identifiers. Only accept
    // matching container metadata, size and modification time on that path.
    // Deletion still requires the exact original revision.
    func validate(opened: NUPArchive? = nil, deleteOriginals: Bool = false, context: JobContext = JobContext()) throws {
        let current = try FileRevision(at: id)
        if let opened {
            try require(opened.url == id && opened.revision == current &&
                        (archiveHeader == nil || opened.header == archiveHeader) &&
                        (revision?.smbContentID == nil || revision?.smbContentID == opened.revision.smbContentID),
                        L10n.text("Container wurde seit dem Öffnen verändert. Bitte erneut öffnen."))
        }
        let modified = Double(current.modifiedSeconds) + Double(current.modifiedNanoseconds) / 1_000_000_000
        let knownDate = entry.modified.map { abs($0.timeIntervalSince1970 - modified) < 0.000_001 } ?? true
        let stale = L10n.text("Datei seit dem Einlesen geändert. Bitte die Bibliothek aktualisieren.")
        try require(entry.size.map { $0 == current.size } ?? true, stale)
        if current == revision && knownDate { return }

        // A non-destructive job can refresh a stale SMB listing or selection.
        // Reopen the exact NUP and compare the TOC and metadata fingerprint.
        // The conversion verifies the actual payload before publishing it.
        if !deleteOriginals, let revision, revision.smbContentID != nil,
           current.isSMBRefreshCandidate(from: revision), let archiveHeader {
            let fresh = try opened ?? NUPArchive(url: id, context: context,
                                                 recoverPendingMetadata: false, validation: .browsing)
            try require(fresh.url == id && fresh.revision == current && fresh.header == archiveHeader &&
                        fresh.revision.matchesSMBArchive(revision), stale)
            if !knownDate, let catalogRevision {
                try require(fresh.revision.matchesSMBArchive(catalogRevision), stale)
            }
            try fresh.revision.requireCurrent(at: id)
            return
        }
        if current != revision {
            let remote = (try? id.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false
            try require(remote && archiveHeader != nil && entry.size != nil && entry.modified != nil &&
                        (current.device != revision?.device || current.inode != revision?.inode),
                        L10n.text("Die Originaldatei wurde inzwischen verändert. Bitte erneut öffnen, bevor du speicherst."))
        }
        try require(knownDate, stale)
    }
}

struct ConversionTask: Sendable {
    let source: ConversionSource
    let destination: URL

    // Resolve the parent only. The final component may no longer exist when
    // we update the library after deleting a verified original.
    static func path(_ url: URL) -> String {
        url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent, isDirectory: false).path
    }

    static func deletedReferences(_ deleted: Set<URL>, among candidates: [String]) -> Set<String> {
        let canonical = Set(deleted.map(path))
        let names = Set(deleted.map(\.lastPathComponent))
        var removed = Set(deleted.map(\.path)).union(canonical)
        for candidate in Set(candidates) where !removed.contains(candidate) {
            let url = URL(fileURLWithPath: candidate, isDirectory: false)
            // No directory lookup at all for unrelated recent files.
            if names.contains(url.lastPathComponent), canonical.contains(path(url)) {
                removed.insert(candidate)
            }
        }
        return removed
    }

    // Even a missing file can have several spellings on APFS and SMB.
    var destinationKey: String {
        let folder = destination.deletingLastPathComponent()
        let key = Self.path(destination)
        let values = try? folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        return values?.volumeSupportsCaseSensitiveNames == true ? key : key.lowercased()
    }
}

struct ConversionReport: Sendable {
    struct Item: Sendable, Identifiable {
        let id: URL
        var output: URL?
        var deleted = false
        var skipped = false
        var decision: SavedBatch.Action?
        var error: String?
    }

    var items: [Item] = []
    var cancelled = false
    var stoppedForNetwork = false
    var interrupted: Bool { items.contains { $0.decision != nil } }
    var errorCount: Int { items.filter { $0.error != nil }.count }
    var skippedCount: Int { items.filter(\.skipped).count }
    var deleted: Set<URL> { Set(items.filter(\.deleted).map(\.id)) }
    var summary: AppMessage {
        let count = String(items.filter { $0.output != nil }.count)
        let removed = String(deleted.count)
        let issues = String(errorCount)
        let skipped = String(skippedCount)
        if cancelled {
            return .localized("Abgebrochen · Geprüft: \(count) · Übersprungen: \(skipped) · Gelöscht: \(removed) · Fehler: \(issues)")
        }
        return .localized("Geprüft: \(count) · Übersprungen: \(skipped) · Gelöscht: \(removed) · Fehler: \(issues)")
    }
}

enum BatchConversion {
    static func run(_ tasks: [ConversionTask], options: ArchiveConversionOptions,
                    deleteOriginals: Bool = false, publication: ConversionPublication? = nil,
                    pending: [URL: PendingOutput] = [:],
                    recordOutput: (URL, PendingOutput) throws -> Void = { _, _ in },
                    synchronize: (URL) throws -> Void = MetadataTransaction.requireDirectorySync,
                    position: ((Int) -> String)? = nil,
                    control: LiveBatch? = nil,
                    context: JobContext,
                    checkpoint: (URL) throws -> Void = { _ in }) -> ConversionReport {
        var report = ConversionReport()
        // An earlier deletion must never make an occupied name available to
        // a later conversion. Check all targets now and again when publishing.
        let weights = tasks.map { $0.source.alreadyMatches(options.codec) ? 0 : $0.source.workBytes }
        var readbacks = Array(repeating: 0.0, count: tasks.count)
        var destinations: [Result<ConversionDestination?, Error>] = []
        var firstIndex: [String: Int] = [:]
        for (index, task) in tasks.enumerated() {
            do { try context.check() } catch { report.cancelled = true; return report }
            // A skipped entry never claims a destination, even its own name.
            if task.source.alreadyMatches(options.codec) {
                destinations.append(.success(nil))
                continue
            }
            if deleteOriginals && pending[task.source.id] == nil {
                let mode = publication ?? (try? ConversionPublication.mode(in: task.destination.deletingLastPathComponent()))
                if mode == .direct { readbacks[index] = weights[index] }
            }
            let key = task.destinationKey
            if let previous = firstIndex[key] {
                // There is no safe winner when two originals share a target.
                let conflict = NUPError(L10n.text("Mehrere Dateien haben dasselbe Ziel „\(task.destination.lastPathComponent)“. Bitte unterschiedliche Namen wählen."))
                destinations[previous] = .failure(conflict)
                destinations.append(.failure(conflict))
            } else {
                firstIndex[key] = destinations.count
                destinations.append(Result {
                    let confirmed: ConversionDestination
                    do { confirmed = try ConversionDestination(task.destination) }
                    catch {
                        guard TransferRetry.transient(error, paths: [task.destination]) else { throw error }
                        return nil
                    }
                    if pending[task.source.id] != nil { return confirmed }
                    do { try requireNewDestination(confirmed.target) }
                    catch {
                        // Recheck transient failures at this item's turn.
                        if !TransferRetry.transient(error, paths: [task.destination]) { throw error }
                    }
                    return confirmed
                })
            }
        }
        var followingReadbacks = readbacks.reduce(0, +)
        let total = max(1, weights.reduce(0, +))
        var completed = 0.0
        for step in tasks.indices {
            if report.cancelled { break }
            let index = control?.claim(tasks, fallback: step) ?? step
            let task = tasks[index], url = task.source.id
            let started = Date(), clock = ProcessInfo.processInfo.systemUptime
            let baseline = context.meter?.transferred ?? 0
            let ordinal = position?(step) ?? "\(step + 1)/\(tasks.count)"
            let prefix = ordinal + " · " + url.lastPathComponent
            let start = completed, weight = weights[index]
            completed += weight
            let following = tasks.count > 1 ? max(0, total - completed) : nil
            followingReadbacks = max(0, followingReadbacks - readbacks[index])
            let child = JobContext(parent: context, followingBytes: following,
                                   followingReadbackBytes: followingReadbacks) { progress, message in
                try? context.report((start + weight * progress) / total,
                                    .verbatim(prefix + " · " + message.text(in: L10n.language)), force: true)
            }
            control?.attach(child, to: url)
            var item = ConversionReport.Item(id: url)
            defer {
                do { try control?.finish(url, failed: item.error != nil) }
                catch {
                    report.cancelled = true
                    if report.items.last?.id == url { report.items[report.items.count - 1].error = error.localizedDescription }
                }
                let detail = item.error ?? item.output?.path ?? (item.decision == .hold
                    ? L10n.text("Pausiert") : item.skipped ? L10n.text("Übersprungen") : L10n.text("Abgebrochen"))
                let outcome: JobOutcome = item.error != nil ? .failed : item.decision != nil ? .warning :
                    item.output == nil && !item.skipped ? .cancelled : .success
                context.history?.record(.init(date: started, kind: .conversion, url: url,
                    title: url.lastPathComponent, detail: detail, outcome: outcome,
                    seconds: ProcessInfo.processInfo.systemUptime - clock, bytes: (context.meter?.transferred ?? 0) - baseline))
            }
            do {
                try context.report(start / total, .verbatim(prefix), force: true)
                try child.check()
                // A known RAW entry is not a job. Its placeholder destination
                // is the source itself and it may already be offline.
                if task.source.alreadyMatches(options.codec) {
                    item.skipped = true
                    report.items.append(item)
                    continue
                }
                if control?.deferred(task) == true {
                    item.error = L10n.text("Laufwerk nicht erreichbar. Auftrag für später gespeichert.")
                    report.stoppedForNetwork = true
                    report.items.append(item)
                    continue
                }
                let pair = try transfer(task, options: options, publication: publication, deleteOriginals: deleteOriginals,
                                        destination: destinations[index], pending: pending[url],
                                        recordOutput: recordOutput, context: child)
                if let (source, output, readBack, confirmed) = pair {
                    // Keep the receipt until the last required read has passed.
                    // Persist completion before unlink, never retry a deletion.
                    func complete() throws {
                        try confirmed.requireCurrent()
                        try checkpoint(url)
                        item.output = output.url
                    }
                    if deleteOriginals {
                        try require(task.source.revision == source.revision,
                                    L10n.text("Dateikennung geändert. Original bleibt erhalten."))
                        try deleteVerifiedOriginal(source, output: output, readBack: readBack,
                                                   synchronize: synchronize, context: child, confirmed: confirmed,
                                                   beforeDelete: complete)
                        item.deleted = true
                    } else if readBack {
                        let reader = try checkedReader(output, check: .resumed, context: child)
                        defer { try? reader.close() }
                        try source.revision.requireCurrent(at: source.url)
                        try complete()
                    } else {
                        try complete()
                    }
                } else {
                    item.skipped = true
                    try checkpoint(url)
                }
            } catch let failure as TransferRetry.Unavailable {
                report.stoppedForNetwork = true
                item.error = failure.localizedDescription
                control?.unavailable(task, failedPath: failure.failedPath)
                report.items.append(item)
                if control != nil { continue }
                break
            } catch is CancellationError {
                if let decision = control?.decision(url), item.output == nil, (try? context.check()) != nil {
                    item.decision = decision
                    item.skipped = true
                    report.items.append(item)
                    continue
                }
                report.cancelled = true
                if item.output != nil { report.items.append(item) }
                break
            } catch {
                item.error = error.localizedDescription
            }
            report.items.append(item)
        }
        return report
    }

    private static func transfer(_ task: ConversionTask, options: ArchiveConversionOptions,
                                 publication: ConversionPublication?, deleteOriginals: Bool,
                                 destination: Result<ConversionDestination?, Error>, pending: PendingOutput?,
                                 recordOutput: (URL, PendingOutput) throws -> Void, context: JobContext)
        throws -> (source: NUPArchive, output: NUPArchive, readBack: Bool, confirmed: ConversionDestination)? {
        let url = task.source.id
        func checkDestination() throws -> ConversionDestination {
            try TransferRetry.at(task.destination) {
                if let confirmed = try destination.get() {
                    try confirmed.requireCurrent()
                    return confirmed
                }
                // A share unavailable throughout preflight has no approved
                // directory identity. A fresh run must authorize deletion.
                let current = try ConversionDestination(task.destination)
                try require(!deleteOriginals,
                            L10n.text("Der Zielordner konnte vor dem Start nicht geprüft werden. Das Original bleibt erhalten. Bitte starte den Auftrag erneut."))
                return current
            }
        }
        func openSource() throws -> NUPArchive {
            try TransferRetry.at(url) {
                try ArchiveContentJournal.requireNoPendingChanges(at: url)
                let source = try NUPArchive(url: url, context: context, recoverPendingMetadata: false, validation: .browsing)
                try task.source.validate(opened: source, deleteOriginals: deleteOriginals, context: context)
                return source
            }
        }
        if let pending {
            let resumed = try TransferRetry.readPublished(target: task.destination, context: context) { retry -> (NUPArchive, NUPArchive, ConversionDestination)? in
                let confirmed = try checkDestination()
                if !retry { _ = OutputRecovery.shared.recover(only: confirmed.target) }
                guard try destinationExists(confirmed.target) else { return nil }
                let source = try openSource()
                return (source, try pending.reopen(at: task.destination, source: source, context: context), confirmed)
            }
            if let (source, output, confirmed) = resumed {
                context.meter?.begin(bytes: task.source.workBytes, verification: true, followingBytes: context.followingBytes,
                                     spaceNotice: nil, followingReadbackBytes: context.followingReadbackBytes)
                return (source, output, true, confirmed)
            }
        }
        return try TransferRetry.run(source: url, target: task.destination, context: context) { _ in
            try autoreleasepool {
                let source = try openSource()
                if options.codec == .raw && source.compression.isRawOnly { return nil }
                let confirmed = try checkDestination()
                let mode = try publication ?? TransferRetry.at(task.destination) {
                    try ConversionPublication.mode(in: confirmed.target.deletingLastPathComponent())
                }
                let readBack = deleteOriginals && mode == .direct
                let job = readBack ? JobContext(parent: context, followingBytes: context.followingBytes,
                    requiresReadback: true, followingReadbackBytes: context.followingReadbackBytes) { fraction, message in
                        try? context.report(0.9 * fraction, message, force: true)
                    } : context
                let output = try source.converted(to: task.destination, options: options, context: job,
                                                  publication: mode, confirmed: confirmed) {
                    try recordOutput(url, PendingOutput($0))
                }
                return (source, output, readBack, confirmed)
            }
        }
    }

    private enum FinalCheck { case identity, beforeDeletion, resumed }

    // Keep the verified descriptor locked across the journal update and
    // deletion. Only this read-only phase is safe to retry after publication.
    private static func checkedReader(_ output: NUPArchive, check: FinalCheck, context: JobContext) throws -> FileHandle {
        try TransferRetry.readPublished(target: output.url, context: context) { _ in
            let converted = try regularFile(output.url)
            do {
                try MetadataTransaction.lock(converted)
                try output.revision.requireCurrent(at: output.url)
                let mismatch = L10n.text("Die Ausgabe stimmt nicht mit den geprüften Daten überein.")
                try require(try FileRevision(handle: converted) == output.revision, mismatch)
                if check != .identity {
                    var verified = 0.0
                    let total = max(1, output.files.reduce(0.0) { $0 + Double($1.size) })
                    context.meter?.beginVerification()
                    for (index, file) in output.files.enumerated() {
                        try context.check()
                        try StreamCodec.consume(file, input: converted, context: context) { data in
                            verified += Double(data.count)
                            context.meter?.record(data.count)
                            if check == .resumed {
                                try context.report(verified / total, .localized("Prüfe konvertierte Datei \(String(index + 1))/\(String(output.files.count)): \(file.name)"))
                            } else {
                                try context.report(0.9 + 0.1 * verified / total,
                                                   .localized("Prüfe Zieldatei vor dem Löschen …"))
                            }
                        }
                    }
                }
                try context.check()
                try ArchiveContentJournal.requireNoPendingChanges(at: output.url)
                try require(try FileRevision(handle: converted) == output.revision, mismatch)
                try output.revision.requireCurrent(at: output.url)
                return converted
            } catch {
                try? converted.close()
                throw error
            }
        }
    }

    static func deleteVerifiedOriginal(_ source: NUPArchive, output: NUPArchive, readBack: Bool,
                                       synchronize: (URL) throws -> Void, context: JobContext,
                                       confirmed: ConversionDestination? = nil,
                                       beforeDelete: () throws -> Void = {}) throws {
        try context.check()
        let original = try regularFile(source.url)
        defer { try? original.close() }
        try MetadataTransaction.lock(original)
        try require(try FileRevision(handle: original) == source.revision &&
                    (source.revision.device != output.revision.device || source.revision.inode != output.revision.inode),
                    L10n.text("Die Ausgabe stimmt nicht mit den geprüften Daten überein."))
        let converted = try checkedReader(output, check: readBack ? .beforeDeletion : .identity, context: context)
        defer { try? converted.close() }
        do { try synchronize(output.url.deletingLastPathComponent()) }
        catch {
            throw NUPError(L10n.text("Zielordner konnte nicht synchronisiert werden. Original bleibt erhalten. \(error.localizedDescription)"))
        }
        func validate() throws {
            try context.check()
            try ArchiveContentJournal.requireNoPendingChanges(at: source.url)
            try ArchiveContentJournal.requireNoPendingChanges(at: output.url)
            try require(try FileRevision(handle: original) == source.revision &&
                        FileRevision(handle: converted) == output.revision,
                        L10n.text("Die Ausgabe stimmt nicht mit den geprüften Daten überein."))
            try output.revision.requireCurrent(at: output.url)
            try source.revision.requireCurrent(at: source.url)
            try confirmed?.requireCurrent()
        }
        try validate()
        try beforeDelete()
        try validate()
        // Never use recursive removal on a path supplied by a library scan.
        guard Darwin.unlink(source.url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
