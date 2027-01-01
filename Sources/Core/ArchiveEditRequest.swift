import Foundation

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

/// Exists only for an unpublished SMB copy, never for in-place edits.
struct StagedEditCopy {
    fileprivate let stage: StagedOutput
    fileprivate let name: String
    fileprivate let digest: Data

    /// A second open for writing can be the first operation that sees the
    /// server's final write time. Revalidate every byte under the edit lock
    /// before accepting this baseline, and only before starting a journal.
    func lockedRevision(of archive: NUPArchive, writer: FileHandle, context: JobContext) throws -> FileRevision {
        let current = try FileRevision(handle: writer)
        let prior = archive.revision
        let changed = L10n.text("Die NUP wurde während der Prüfung verändert. Bitte erneut prüfen.")
        try require(archive.url == stage.url && current.device == prior.device && current.inode == prior.inode &&
                    current.size == prior.size && (current.permissions == prior.permissions ||
                        (current.permissions == 0o777 && prior.permissions == 0o600 && FileRevision.isSMB(writer.fileDescriptor))), changed)
        try stage.validate()
        try current.requireCurrent(at: stage.url)
        guard current != prior else { return current }
        try context.report(0, .localized("Prüfe Kopie · \(name)"), force: true)
        try writer.seek(toOffset: 0)
        let actual = try StreamCodec.transfer(writer, output: nil, hash: true, context: context)
        try require(actual == digest, L10n.text("Die SHA-256-Prüfsumme der Kopie stimmt nicht mit der Quelle überein."))
        try context.check()
        try stage.validate()
        try require(try FileRevision(handle: writer) == current, changed)
        try current.requireCurrent(at: stage.url)
        return current
    }
}

extension NUPArchive {
    /// A document-open event can change ctime without changing the NUP.
    /// The TOC digest does not cover the contents of the metadata blocks.
    func matchesMetadataSnapshot(_ other: NUPArchive) -> Bool {
        (revision == other.revision || revision.differsOnlyInChangeTime(from: other.revision) ||
            revision.matchesSMBArchive(other.revision)) &&
        matchesMetadataContents(other)
    }

    private func matchesMetadataContents(_ other: NUPArchive) -> Bool {
        url == other.url && header == other.header && toc == other.toc && packages.count == other.packages.count &&
        zip(packages, other.packages).allSatisfy { $0.metadata == $1.metadata }
    }

    /// Opening a document can update ctime. An SMB listing can also refresh
    /// the provisional mode without changing either timestamp.
    /// Only metadata-only saves may refresh their baseline, before any write.
    /// In-place callers hold the write lock throughout validation and commit.
    func metadataSaveRevision(file: FileHandle, context: JobContext) throws -> FileRevision {
        let current = try FileRevision(handle: file)
        try current.requireCurrent(at: url)
        if current == revision { return revision }
        if revision.smbContentID != nil && current.isSMBRefreshCandidate(from: revision) {
            let validated = try revision.revalidated(at: url, context: context)
            try require(try FileRevision(handle: file) == validated,
                        L10n.text("Die Originaldatei wurde inzwischen verändert. Bitte erneut öffnen, bevor du speicherst."))
            return validated
        }
        let conflict = L10n.text("Die Originaldatei wurde inzwischen verändert. Bitte erneut öffnen, bevor du speicherst.")
        try require(current.differsOnlyInChangeTime(from: revision) ||
                    current.isSMBModeRefresh(from: revision, handle: file), conflict)
        try context.check()
        try ArchiveContentJournal.requireNoPendingChanges(at: url)
        let fresh = try NUPArchive(url: url, context: context, recoverPendingMetadata: false)
        try require(fresh.revision == current && fresh.matchesMetadataContents(self), conflict)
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
            ? metadataSaveRevision(file: input, context: context) : revision.revalidated(at: url, context: context)
        try require(try FileRevision(handle: input) == source,
                    L10n.text("Die Originaldatei wurde inzwischen verändert. Bitte erneut öffnen, bevor du speicherst."))
        try source.requireCurrent(at: url)
        for (source, revision) in request.sourceRevisions { try revision.requireCurrent(at: source) }
        try context.check()
        try ArchiveContentJournal.requireNoPendingChanges(at: destination)
        let required = try copySpace(for: request, context: context)
        let stage = try StagedOutput(target: destination, prefix: "draft", required: required, context: context)
        try source.requireCurrent(at: url)
        let smb = context.outputOperations.isSMB(stage.handle.fileDescriptor)
        let digest = try StreamCodec.transfer(input, output: stage.handle, hash: smb, context: context)
        try stage.finishWriting()
        let copiedSource = try source.revalidated(at: url, context: context)
        let copy = try NUPArchive(url: stage.url, context: context, recoverPendingMetadata: false)
        try stage.validate()
        let proof = digest.map { StagedEditCopy(stage: stage, name: destination.lastPathComponent, digest: $0) }
        let updated = try copy.commitEdits(request, context: context, validateLocked: nil, stagedCopy: proof)
        let checkedSource = try copiedSource.revalidated(at: url, context: context)
        let checkedCopy = try updated.revision.revalidated(at: stage.url, context: context)
        try stage.publish {
            try ArchiveContentJournal.requireNoPendingChanges(at: destination)
            try checkedSource.requireCurrent(at: url)
            try checkedCopy.requireCurrent(at: stage.url)
        }
        // The destination is already published. A late cancellation cannot undo it.
        return try NUPArchive(url: destination, recoverPendingMetadata: false)
    }

    /// The original is copied first. Include the peak cost of the undo record,
    /// displaced extents and both staged and appended versions of additions.
    private func copySpace(for request: ArchiveEditRequest, context: JobContext) throws -> UInt64 {
        let changes = request.metadata.filter { packages.indices.contains($0.key) && $0.value != packages[$0.key].metadata }
        let mutations = request.files.filter { !$0.additions.isEmpty || !$0.removing.isEmpty }
        if mutations.isEmpty && changes.isEmpty { return fileSize }
        if mutations.isEmpty && changes.count == 1, let entry = changes.first {
            let block = try MetadataCodec.serialize(entry.value)
            try require(block.count <= MetadataTransaction.metadataLimit, L10n.text("Metadaten überschreiten das Paketlimit."))
            let old = packages[entry.key]
            let atEnd = old.metaOffset >= blobOffset && old.metaOffset + UInt64(old.metaSize) == fileSize
            let tail = atEnd ? old.metaSize : 0
            let extra = UInt64(480 + tail + block.count + max(0, block.count - tail))
            try bounded(fileSize, extra, by: UInt64(Int64.max))
            return fileSize + extra
        }
        var staging: UInt64 = 0
        let groups = try mutations.map { mutation in
            let additions = try mutation.additions.map { file -> NUPFile in
                try context.check()
                let source = try request.sourceRevisions[file] ?? FileRevision(at: file)
                staging = try aligned(staging)
                let bytes = UInt64(clamping: source.size)
                try bounded(staging, bytes, by: UInt64(Int64.max))
                staging += bytes
                return NUPFile(name: file.lastPathComponent.precomposedStringWithCanonicalMapping)
            }
            return ArchiveFilePlanGroup(package: mutation.package, directory: mutation.directory,
                                        additions: additions, removing: mutation.removing)
        }
        let plan = try ArchiveFilePlan(archive: self, groups: groups, stageSize: staging, metadata: changes)
        let result = try plan.header.uint(64, 8)
        let journal = 208 + plan.prefixSize + UInt64(plan.toc.count)
        try bounded(result, staging, by: UInt64(Int64.max))
        try bounded(result + staging, journal, by: UInt64(Int64.max))
        return result + staging + journal
    }
}
