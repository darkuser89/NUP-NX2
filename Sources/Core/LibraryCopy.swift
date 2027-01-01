import Foundation
import CryptoKit
import Darwin

/// A one-way, explicitly selected addition. Never delete, update or rename a
/// library original. Only the file name is used inside the selected target.
struct LibraryCopy: Sendable {
    struct Item: Sendable {
        let entry: LibraryEntry
        let revision: FileRevision
        let header: Data
    }

    struct Report: Sendable {
        var copied = [LibraryEntry]()
        var failures = [String]()
        var cancelled = false
        var outcome: JobOutcome {
            if cancelled { return .cancelled }
            if !failures.isEmpty { return copied.isEmpty ? .failed : .warning }
            return .success
        }
        var message: AppMessage {
            if cancelled { return .localized("Abgebrochen · \(String(copied.count)) Kopien geprüft und gespeichert") }
            return .localized("\(String(copied.count)) Kopien geprüft und gespeichert · \(String(failures.count)) Fehler")
        }
    }

    let snapshotID: UUID
    let source: URL
    let destination: URL
    let items: [Item]
    let required: UInt64
    private let expected: [URL: FileRevision]
    private let networkDestination: Bool

    init?(_ comparison: LibraryComparison, selection: Set<URL>) {
        guard !selection.isEmpty, !comparison.overlapping, !comparison.unavailable, !comparison.incomplete else { return nil }
        var selected = [Item]()
        var inventory = [URL: FileRevision]()
        var sum: UInt64 = 0
        for row in comparison.rows {
            for file in row.destination {
                guard let revision = file.item?.revision else { return nil }
                inventory[file.id] = revision
            }
            guard selection.contains(row.id) else { continue }
            guard let copy = row.copy, copy.revision.size > 0 else { return nil }
            let (size, overflow) = sum.addingReportingOverflow(UInt64(copy.revision.size))
            guard !overflow, size <= Int64.max else { return nil }
            sum = size
            selected.append(copy)
        }
        guard selected.count == selection.count else { return nil }
        items = selected
        required = sum
        source = comparison.source
        destination = comparison.destination
        networkDestination = comparison.networkDestination
        snapshotID = comparison.snapshotID
        expected = inventory
    }

    private var changed: NUPError {
        NUPError(L10n.text("Der Bibliotheksstand hat sich geändert. Bitte die Ordner neu einlesen und erneut vergleichen."))
    }

    private func checkDestination(_ directory: FileHandle) throws {
        var pinned = stat(), current = stat()
        guard fstat(directory.fileDescriptor, &pinned) == 0, lstat(destination.path, &current) == 0,
              current.st_mode & S_IFMT == S_IFDIR, pinned.st_dev == current.st_dev,
              pinned.st_ino == current.st_ino, destination.resolvingSymlinksInPath().path == destination.path
        else { throw changed }
    }

    private func preflight(_ context: JobContext) throws -> FileHandle {
        try context.report(0, .localized("Zielordner und freien Speicher prüfen …"), force: true)
        let fd = Darwin.open(destination.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw changed }
        let directory = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try checkDestination(directory)
        // A disconnected share can leave an empty local mount point behind.
        if networkDestination {
            var volume = statfs()
            guard fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) == 0 else { throw changed }
        }
        // A missing title in a stale index must not silently create a second
        // copy at another path. Do the potentially slow enumeration off-main.
        let current = try LibraryScanner.scan(destination, context: JobContext(parent: context))
        guard current.warnings.isEmpty, current.entries.count == expected.count else { throw changed }
        for entry in current.entries {
            try context.check()
            guard let revision = expected[entry.url] else { throw changed }
            // This inventory only identifies the existing titles. No destination
            // in it can be overwritten, even after a successful recheck.
            _ = try revision.revalidated(at: entry.url, context: context, verifyPayload: false)
        }
        if let free = context.capacity.read(destination) {
            try OutputSpace.check(required: required, free: free)
        }
        for item in items {
            try context.check()
            try safeName(item.entry.name)
            try requireNewDestination(destination.appendingPathComponent(item.entry.name, isDirectory: false))
        }
        return directory
    }

    func run(context: JobContext) throws -> Report {
        let directory = try preflight(context)
        defer { try? directory.close() }
        var report = Report()
        var completed: UInt64 = 0
        for item in items {
            do {
                let entry = try autoreleasepool {
                    try copy(item, completed: completed, directory: directory, context: context)
                }
                report.copied.append(entry)
            } catch is CancellationError {
                report.cancelled = true
                break
            } catch {
                report.failures.append(item.entry.name + " · " + error.localizedDescription)
            }
            completed += UInt64(item.revision.size)
        }
        return report
    }

    /// The first open on SMB may still see the pre-close timestamps. Only
    /// our private output may be rechecked, and only against the full digest
    /// of the original. The source and final publication guards stay exact.
    static func verifyStoredCopy(_ stage: StagedOutput, size: off_t, original: SHA256.Digest,
                                 context: JobContext, digest: (FileHandle) throws -> SHA256.Digest) throws -> NUPArchive {
        let reader = try regularFile(stage.url)
        defer { try? reader.close() }
        let smb = context.outputOperations.isSMB(reader.fileDescriptor)
        if smb { try MetadataTransaction.lock(reader) }
        try stage.validate()
        let before = try FileRevision(handle: reader)
        func verifyBytes() throws {
            try context.check()
            try reader.seek(toOffset: 0)
            guard before.size == size, try digest(reader) == original else {
                throw NUPError(L10n.text("Die SHA-256-Prüfsumme der Kopie stimmt nicht mit der Quelle überein."))
            }
        }
        try verifyBytes()
        let archive = try NUPArchive(url: stage.url, context: context, recoverPendingMetadata: false, validation: .browsing)
        let after = archive.revision
        if after != before {
            guard smb, after.device == before.device, after.inode == before.inode, after.size == before.size,
                  after.permissions == before.permissions || (before.permissions == 0o600 && after.permissions == 0o777),
                  try FileRevision(handle: reader) == after else {
                throw NUPError(L10n.text("Die NUP wurde während der Prüfung verändert. Bitte erneut prüfen."))
            }
            try stage.validate()
            try verifyBytes()
        }
        try require(try FileRevision(handle: reader) == after,
                    L10n.text("Die NUP wurde während der Prüfung verändert. Bitte erneut prüfen."))
        try after.requireCurrent(at: stage.url)
        return archive
    }

    private func copy(_ item: Item, completed: UInt64, directory: FileHandle,
                      context: JobContext) throws -> LibraryEntry {
        try context.check()
        let url = item.entry.url
        let size = UInt64(item.revision.size)
        let target = destination.appendingPathComponent(item.entry.name, isDirectory: false)
        guard LibrarySnapshot.contains(url, in: source), LibraryScanner.fileURL(url).path == url.path else { throw changed }
        try ArchiveRepairJournal.requireNoPendingChanges(at: url)
        // The byte comparison and the full payload verification below cover
        // this read. Keep the refreshed source pinned until publication.
        let sourceRevision = try item.revision.revalidated(at: url, context: context, verifyPayload: false)
        let input = try regularFile(url)
        defer { try? input.close() }
        guard try FileRevision(handle: input) == sourceRevision, try readExactly(input, 128) == item.header else { throw changed }
        try checkDestination(directory)
        let stage = try StagedOutput(target: target, prefix: "copy", required: size, context: context)
        func report(_ fraction: Double, _ message: @autoclosure () -> AppMessage) throws {
            let value = (Double(completed) + Double(size) * fraction) / Double(required)
            try context.report(value * 0.999, message())
        }

        func digest(_ handle: FileHandle, writing: Bool) throws -> SHA256.Digest {
            try handle.seek(toOffset: 0)
            var hash = SHA256()
            var done: UInt64 = 0
            while done < size {
                try context.check()
                let amount = min(UInt64(StreamCodec.chunkSize), size - done)
                let data = try readExactly(handle, Int(amount))
                try context.network?.charge(handle, count: data.count, context: context)
                hash.update(data: data)
                if writing { try context.write(data, to: stage.handle) }
                done += amount
                context.meter?.record(data.count)
                let part = Double(done) / Double(size)
                if writing { try report(part / 3, .localized("Kopiere \(item.entry.name)")) }
                else { try report((1 + part) / 3, .localized("Prüfe Kopie · \(item.entry.name)")) }
            }
            return hash.finalize()
        }

        context.meter?.begin(bytes: Double(size), verification: true, followingBytes: nil, spaceNotice: nil)
        let original = try digest(input, writing: true)
        try stage.finishWriting()
        context.meter?.beginVerification()
        let archive = try Self.verifyStoredCopy(stage, size: item.revision.size, original: original, context: context) {
            try digest($0, writing: false)
        }
        let revision = archive.revision
        // A bit-for-bit copy of an already damaged payload is still damaged.
        try LibraryDuplicateCheck.verifyPayload(archive, context: context) { part in
            try report((2 + part) / 3, .localized("Prüfe Inhalte · \(item.entry.name)"))
        }
        try stage.publish {
            try checkDestination(directory)
            try sourceRevision.requireCurrent(at: url)
            try ArchiveRepairJournal.requireNoPendingChanges(at: url)
            try revision.requireCurrent(at: stage.url)
        }
        // The rename has committed. A subsequent SMB disconnect must not
        // turn that completed copy into a failed job or trigger a retry.
        let finalRevision = (try? FileRevision(at: target)) ?? revision
        return LibraryEntry(url: target, relativePath: item.entry.name, revision: finalRevision)
    }
}
