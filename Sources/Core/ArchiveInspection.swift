import Foundation

struct ArchiveFileFailure: Identifiable, Sendable {
    let id: Int // file-table index, not a display row number
    let package: Int
    let path: String
    let message: String
}

struct ArchiveFileCheck: Sendable {
    var checked = 0
    var reused = 0
    var failed = 0
    var failures: [ArchiveFileFailure] = []
    // The report caps detailed strings, but a repair must account for every
    // failed file, including aliases of a shared payload beyond that cap.
    var failedIndices = IndexSet()
    static let detailLimit = 10_000
}

enum ArchiveInspection {
    /// Read-only, bounded streaming verification. A bad frame/hash belongs to
    /// one file; cancellation and a changed source invalidate the entire result.
    static func inspect(_ url: URL, deep: Bool, context: JobContext = JobContext()) throws -> ArchiveRepairReport {
        // Diagnosis reports 100% at the end of its own phase. During a full
        // check only the subsequent payload reads should advance the meter.
        var report = try ArchiveDiagnosis.inspect(url, context: deep ? JobContext(parent: context) : context)
        report.deepInspection = deep
        guard deep, let source = report.source else { return report }
        func inspectContents(_ archive: NUPArchive) throws -> ArchiveFileCheck {
            let input = try regularFile(url)
            defer { try? input.close() }
            return try verifyFiles(in: archive, input: input, context: context)
        }
        let check: ArchiveFileCheck
        do {
            check = try inspectContents(source)
        } catch is CancellationError { throw CancellationError() }
        catch {
            // Never attribute a partially completed check to a newer revision.
            // Start over once only for a proven SMB attribute refresh.
            let refreshed = try source.refreshedSMBSource(context: context)
            guard refreshed.revision != source.revision else { throw error }
            check = try inspectContents(refreshed)
            report.source = refreshed
        }
        report.fileCheck = check
        try context.report(1, .localized("\(String(describing: check.checked)) Dateien geprüft · \(String(describing: check.failed)) Dateifehler."))
        if LibraryIntegrity.stamp(report) != nil {
            context.history?.record(.init(kind: .verified, url: url, detail: "SHA-256"))
        }
        return report
    }

    /// The packer verifies the already parsed preview through its open output.
    /// On SMB the real header is still withheld, so reopening the name as a
    /// public archive would both fail and defeat the publication barrier.
    static func verifyFiles(in source: NUPArchive, input: FileHandle, context: JobContext,
                            creating writer: NUPOutput? = nil) throws -> ArchiveFileCheck {
        let url = source.url
        let creating = writer != nil
        func validateFile() throws {
            if let writer {
                try writer.checkPreview(source, input: input, context: context)
            } else {
                try source.revision.requireCurrent(at: url)
                try require(FileRevision(handle: input) == source.revision, L10n.text("Die NUP wurde während der Prüfung verändert. Bitte erneut prüfen."))
            }
        }
        try validateFile()
        var check = ArchiveFileCheck()
        // validateRegions guarantees equal stored size, codec, logical size and
        // SHA-256 for shared offsets. Never reuse failures or empty-file hashes.
        var verifiedOffsets = Set<UInt64>()
        let total = max(1, source.files.reduce(0.0) { $0 + Double(max(1, $1.size)) })
        if !creating { context.meter?.begin(bytes: total, verification: true, followingBytes: nil, spaceNotice: nil) }
        context.meter?.beginVerification()
        func fraction(_ bytes: Double) -> Double {
            creating ? 0.85 + 0.14 * bytes / total : bytes / total
        }
        var completed = 0.0
        for (index, file) in source.files.enumerated() {
            let message = creating
                ? AppMessage.localized("Prüfe Ausgabe \(String(index + 1))/\(String(source.files.count)): \(file.name)")
                : AppMessage.localized("Datei \(String(describing: index + 1))/\(String(describing: source.files.count)): \(String(describing: file.name))")
            try context.report(fraction(completed), message, force: index == 0)
            do {
                if file.size > 0 && verifiedOffsets.contains(file.offset) {
                    check.reused += 1
                    context.meter?.record(Int(clamping: file.size))
                } else {
                    var processed = 0.0
                    try StreamCodec.consume(file, input: input, context: context) { data in
                        processed += Double(data.count)
                        context.meter?.record(data.count)
                        if processed < Double(file.size) {
                            try context.report(fraction(completed + processed), message)
                        }
                    }
                    if file.size > 0 { verifiedOffsets.insert(file.offset) }
                }
            }
            catch is CancellationError { throw CancellationError() }
            catch {
                if creating { throw error }
                try source.revision.requireCurrent(at: url)
                check.failed += 1
                check.failedIndices.insert(index)
                if check.failures.count < ArchiveFileCheck.detailLimit {
                    let node = source.directories.count + index
                    guard let package = source.packageForNode(node),
                          let parent = source.fileLocation(node: node, package: package)?.path else { throw error }
                    check.failures.append(ArchiveFileFailure(id: index, package: package,
                        path: (parent == "/" ? "" : parent) + "/" + file.name, message: error.localizedDescription))
                }
            }
            check.checked += 1
            completed += Double(max(1, file.size))
        }
        try validateFile()
        try context.check()
        return check
    }
}
