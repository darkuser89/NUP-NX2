import Foundation
import Darwin

struct ArchiveFileMutation: Sendable {
    let package: Int
    let directory: Int
    var additions: [URL] = []
    var removing: Set<Int> = []
}

struct ArchiveFilePlanGroup {
    let package: Int
    let directory: Int
    let additions: [NUPFile]
    let removing: Set<Int>
}

struct ArchiveEditFailure: LocalizedError {
    let underlying: Error
    let recovered: NUPArchive
    var errorDescription: String? { underlying.localizedDescription }
}

struct ArchiveEditRequest: Sendable {
    var files: [ArchiveFileMutation] = []
    var metadata: [Int: [UInt16: Data]] = [:]
    var sourceRevisions: [URL: FileRevision] = [:]

    func validateImages(in archive: NUPArchive) throws {
        for (index, records) in metadata where archive.packages.indices.contains(index) {
            let old = archive.packages[index].metadata
            if records[3] != old[3], let cover = records[3] {
                try require(LibraryMetadataReader.makeThumbnail(cover) != nil, L10n.text("Das neue Cover ist kein unterstütztes PNG-/JPEG-Bild."))
            }
            if records[10] != old[10], let block = records[10] {
                let existing = old[10].flatMap { try? MetadataCodec.localized($0) } ?? [:]
                for (language, cover) in try MetadataCodec.localized(block) where existing[language] != cover {
                    try require(LibraryMetadataReader.makeThumbnail(cover) != nil, L10n.text("Ein neues Sprach-Cover ist kein unterstütztes PNG-/JPEG-Bild."))
                }
            }
        }
    }
}

extension NUPArchive {
    /// A document-open event can change ctime without changing the NUP.
    /// The TOC digest does not cover the contents of the metadata blocks.
    func matchesMetadataSnapshot(_ other: NUPArchive) -> Bool {
        url == other.url &&
        (revision == other.revision || revision.differsOnlyInChangeTime(from: other.revision)) &&
        header == other.header && toc == other.toc && packages.count == other.packages.count &&
        zip(packages, other.packages).allSatisfy { $0.metadata == $1.metadata }
    }

    /// macOS can change ctime alone when recording that a document was opened.
    /// Only metadata-only saves may refresh their baseline, before any write.
    /// In-place callers hold the write lock throughout validation and commit.
    func metadataSaveRevision(file: FileHandle, context: JobContext) throws -> FileRevision {
        let current = try FileRevision(handle: file)
        try current.requireCurrent(at: url)
        if current == revision { return current }
        let conflict = L10n.text("Die Originaldatei wurde inzwischen verändert. Bitte erneut öffnen, bevor du speicherst.")
        try require(current.differsOnlyInChangeTime(from: revision), conflict)
        try context.check()
        try ArchiveContentJournal.requireNoPendingChanges(at: url)
        let fresh = try NUPArchive(url: url, context: context, recoverPendingMetadata: false)
        try require(fresh.revision == current && fresh.matchesMetadataSnapshot(self), conflict)
        try current.requireCurrent(at: url)
        return current
    }

    func saveEditsAs(_ request: ArchiveEditRequest, destination: URL, context: JobContext) throws -> NUPArchive {
        try require(permitsEditing, L10n.text("Diagnose-Snapshots können nicht als Bearbeitung gespeichert werden."))
        try require(destination.standardizedFileURL != url.standardizedFileURL, L10n.text("Für die Originaldatei bitte Übernehmen verwenden."))
        try requireNewDestination(destination)
        let input = try regularFile(url)
        defer { try? input.close() }
        let source = try request.files.isEmpty && !request.metadata.isEmpty
            ? metadataSaveRevision(file: input, context: context) : revision
        try source.requireCurrent(at: url)
        for (source, revision) in request.sourceRevisions { try revision.requireCurrent(at: source) }
        try context.check()
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".nup-draft-\(UUID().uuidString).partial")
        let fd = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        try require(fd >= 0, L10n.text("Temporäre Datei kann nicht angelegt werden."))
        defer {
            for paths in [MetadataTransaction.journals(for: temporary), ArchiveContentJournal.journals(for: temporary)] {
                try? FileManager.default.removeItem(at: paths.pending); try? FileManager.default.removeItem(at: paths.committed)
            }
            try? FileManager.default.removeItem(at: temporary)
        }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close() }
        try source.requireCurrent(at: url)
        try StreamCodec.copy(input, output: output, context: context); try output.synchronize()
        try source.requireCurrent(at: url)
        let copy = try NUPArchive(url: temporary, context: context, recoverPendingMetadata: false)
        _ = try copy.applyEdits(request, context: context)
        try source.requireCurrent(at: url); try context.check()
        try publishFile(temporary, to: destination)
        // The destination is already published. A late cancellation cannot undo it.
        return try NUPArchive(url: destination, recoverPendingMetadata: false)
    }
}
