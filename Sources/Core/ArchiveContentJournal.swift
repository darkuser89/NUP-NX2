import Foundation
import CryptoKit
import Darwin

/// Undo only the prefix that a TOC rewrite can overwrite, not the whole archive.
/// Appended extents are discarded on rollback. Journal I/O is streamed.
struct ArchiveContentJournal {
    static let prefixLimit = 256 * 1024 * 1024 + Int(UInt16.max)
    static let journalLimit = 208 + prefixLimit + 512 * 1024 * 1024
    let device: UInt64
    let inode: UInt64
    let originalSize: UInt64
    let prefixSize: UInt64
    let newHeader: Data
    let newTOC: Data
    let layoutRepair: Bool
    let orderRepair: Bool
    let oldTOC: Data

    init(archive: NUPArchive, plan: ArchiveFilePlan) {
        device = UInt64(UInt32(bitPattern: archive.revision.device))
        inode = UInt64(archive.revision.inode)
        originalSize = archive.fileSize; prefixSize = plan.prefixSize
        newHeader = plan.header; newTOC = plan.toc
        layoutRepair = !archive.hasCanonicalLayout
        orderRepair = !archive.orderRepairs.isEmpty
        oldTOC = layoutRepair ? archive.toc : Data()
    }

    static func journals(for url: URL) -> (pending: URL, committed: URL) {
        let name = ".nup-files-" + String(Data(url.lastPathComponent.utf8).sha256.hex.prefix(24))
        return (url.deletingLastPathComponent().appendingPathComponent(name + ".pending"),
                url.deletingLastPathComponent().appendingPathComponent(name + ".committed"))
    }
    static func requireAbsent(at url: URL) throws {
        let paths = journals(for: url)
        try require(!FileManager.default.fileExists(atPath: paths.pending.path) &&
                    !FileManager.default.fileExists(atPath: paths.committed.path),
                    L10n.text("Eine frühere Dateiänderung muss zuerst durch erneutes Öffnen wiederhergestellt werden."))
    }
    private static func requireNoMetadataJournal(at url: URL) throws {
        let paths = MetadataTransaction.journals(for: url)
        try require(!FileManager.default.fileExists(atPath: paths.pending.path) &&
                    !FileManager.default.fileExists(atPath: paths.committed.path),
                    L10n.text("Eine frühere Metadatenänderung muss zuerst wiederhergestellt werden."))
    }
    static func requireNoPendingChanges(at url: URL) throws {
        try ArchiveRepairJournal.requireAbsent(at: url)
        try requireAbsent(at: url); try requireNoMetadataJournal(at: url)
    }

    private var manifest: Data {
        var data = Data((orderRepair ? "NUPORD01" : (layoutRepair ? "NUPCONT2" : "NUPCONT1")).utf8)
        for value in [device, inode, originalSize, prefixSize, (try? newHeader.uint(64, 8)) ?? 0] {
            data.appendLE(value, width: 8)
        }
        data.append(newHeader)
        return data
    }

    func prepare(url: URL, file: FileHandle, context: JobContext = JobContext()) throws {
        try Self.requireNoPendingChanges(at: url)
        try require(prefixSize <= UInt64(Self.prefixLimit) && prefixSize <= originalSize,
                    L10n.text("Wiederherstellungsbereich ist zu groß."))
        let pending = Self.journals(for: url).pending
        let temporary = pending.appendingPathExtension(UUID().uuidString)
        let fd = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        try require(fd >= 0, L10n.text("Wiederherstellungsprotokoll kann nicht angelegt werden."))
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close(); try? FileManager.default.removeItem(at: temporary) }
        var hash = SHA256()
        func write(_ data: Data) throws { hash.update(data: data); try output.write(contentsOf: data) }
        try write(manifest)
        var offset: UInt64 = 0
        while offset < prefixSize {
            try context.check()
            let data = try readRange(file, offset: offset, count: Int(min(UInt64(StreamCodec.chunkSize), prefixSize - offset)))
            try write(data); offset += UInt64(data.count)
        }
        try write(oldTOC); try write(newTOC)
        try output.write(contentsOf: Data(hash.finalize()))
        try output.synchronize()
        try output.close()
        try context.check()
        try TransactionJournal.publish(temporary, to: pending,
                    failure: L10n.text("Wiederherstellungsprotokoll kann nicht veröffentlicht werden."))
        MetadataTransaction.syncDirectory(url.deletingLastPathComponent())
    }

    private init(input: FileHandle, url: URL) throws {
        let size = try input.seekToEnd()
        try require(size >= 336 && size <= UInt64(Self.journalLimit), L10n.text("Ungültige Größe des Datei-Protokolls."))
        let data = try readRange(input, offset: 0, count: 176)
        let magic = try data.bytes(0, 8)
        layoutRepair = magic == Data("NUPCONT2".utf8)
        orderRepair = magic == Data("NUPORD01".utf8)
        try require(orderRepair || layoutRepair || magic == Data("NUPCONT1".utf8), L10n.text("Unbekanntes Datei-Protokoll."))
        device = try data.uint(8, 8); inode = try data.uint(16, 8)
        originalSize = try data.uint(24, 8); prefixSize = try data.uint(32, 8)
        newHeader = try data.bytes(48, 128)
        let tocSize = try newHeader.uint(16, 8)
        try require(prefixSize >= 128 && prefixSize <= UInt64(Self.prefixLimit) && prefixSize <= originalSize &&
                    tocSize <= 256 * 1024 * 1024,
                    L10n.text("Ungültige Längen im Datei-Protokoll."))
        let oldHeader = try readRange(input, offset: 176, count: 128)
        let start = try oldHeader.uint(8, 8), oldCount = try oldHeader.uint(16, 8)
        try require(oldCount <= 256 * 1024 * 1024 && size == 208 + prefixSize + tocSize + (layoutRepair ? oldCount : 0),
                    L10n.text("Ungültige Längen im Datei-Protokoll."))
        try require(try data.uint(40, 8) == newHeader.uint(64, 8), L10n.text("Widersprüchliche Dateigröße im Protokoll."))
        var hash = SHA256(), offset: UInt64 = 0
        while offset < size - 32 {
            let bytes = try readRange(input, offset: offset, count: Int(min(UInt64(StreamCodec.chunkSize), size - 32 - offset)))
            hash.update(data: bytes); offset += UInt64(bytes.count)
        }
        try require(try Data(hash.finalize()) == readRange(input, offset: size - 32, count: 32), L10n.text("Datei-Protokoll ist beschädigt."))
        oldTOC = layoutRepair ? try readRange(input, offset: 176 + prefixSize, count: integer(oldCount)) : Data()
        newTOC = try readRange(input, offset: 176 + prefixSize + UInt64(oldTOC.count), count: integer(tocSize))
        try require(try oldHeader.bytes(0, 4) == Data([78,85,80,1]) && start >= 128,
                    L10n.text("Ungültiger Originalheader im Datei-Protokoll."))
        if layoutRepair {
            try bounded(start, oldCount, by: originalSize)
            let oldBlob = try oldHeader.uint(56, 8), declared = try oldHeader.uint(64, 8)
            try require(try oldHeader.uint(4, 2) == 128 && start % 16 == 0 && start > 128 &&
                        start + oldCount == originalSize && declared >= originalSize &&
                        newHeader.uint(8, 8) == 128 && oldCount == tocSize &&
                        prefixSize == min(originalSize, 128 + tocSize), L10n.text("Ungültiger Wiederherstellungsbereich."))
            try require(try oldTOC.sha256 == oldHeader.bytes(24, 32), L10n.text("Original-TOC im Protokoll ist beschädigt."))
            if oldBlob != originalSize {
                try require(declared == originalSize && oldBlob < start && prefixSize >= 240,
                            L10n.text("Ungültiger Wiederherstellungsbereich."))
                // Read the pre-repair prefix from the journal even after a torn TOC write.
                try NUPArchive.validatePreviousTOC(readRange(input, offset: 176 + 128, count: 112),
                                                   blob: oldBlob, active: oldTOC)
            }
            // Normalization may relocate extents and metadata, but preserves
            // every file hash, codec, name, tree edge and package identity.
            var expectedTOC = try oldBlob == originalSize ? oldTOC : NUPArchive.normalizedDLCFields(oldTOC)
            let pc = try integer(oldTOC.uint(4, 4)), dc = try integer(oldTOC.uint(8, 8)), fc = try integer(oldTOC.uint(16, 8))
            try require(pc <= oldTOC.count / 64 && dc <= oldTOC.count / 24 && fc <= oldTOC.count / 80 &&
                        48 + pc * 64 + dc * 24 + fc * 80 <= oldTOC.count, L10n.text("Ungültige Knotenanzahl im Datei-Protokoll."))
            for index in 0..<pc { let at = 48 + index * 64 + 32; expectedTOC.put(try newTOC.bytes(at, 8), at: at) }
            for index in 0..<fc { let at = 48 + pc * 64 + dc * 24 + index * 80 + 16; expectedTOC.put(try newTOC.bytes(at, 8), at: at) }
            try require(expectedTOC == newTOC, L10n.text("Datei-Protokoll verändert die Paketidentität."))
        } else {
            try require(try oldHeader.uint(64, 8) == originalSize && start == oldHeader.uint(4, 2), L10n.text("Ungültiger Originalheader im Datei-Protokoll."))
            try bounded(start, oldCount, by: prefixSize)
            try require(prefixSize == min(originalSize, start + max(oldCount, tocSize)), L10n.text("Ungültiger Wiederherstellungsbereich."))
            var oldHash = SHA256(), position: UInt64 = 0
            while position < oldCount {
                let bytes = try readRange(input, offset: 176 + start + position,
                    count: Int(min(UInt64(StreamCodec.chunkSize), oldCount - position)))
                oldHash.update(data: bytes); position += UInt64(bytes.count)
            }
            try require(try Data(oldHash.finalize()) == oldHeader.bytes(24, 32), L10n.text("Original-TOC im Protokoll ist beschädigt."))
        }
        var expected = oldHeader
        if orderRepair {
            // Recompute the only permitted permutation from the original prefix
            // before accepting an interrupted write, including a torn header.
            try require(tocSize == oldCount, L10n.text("Ungültige Längen im Datei-Protokoll."))
            let original = try readRange(input, offset: 176 + start, count: integer(oldCount))
            let source = try NUPArchive(url: url, recoverPendingMetadata: false, validation: .browsing,
                repairLayout: ArchiveRepairLayout(header: oldHeader, toc: original))
            let plan = try ArchiveFilePlan.repair(source, context: JobContext())
            try require(plan.header == newHeader && plan.toc == newTOC,
                        L10n.text("Datei-Protokoll verändert die Paketidentität."))
            expected.put(try ArchiveDiagnosis.uuid(toc: newTOC), at: 80)
        }
        expected.put(tocSize, at: 16, width: 8); expected.put(newTOC.sha256, at: 24)
        expected.put(try newHeader.uint(56, 8), at: 56, width: 8)
        expected.put(try newHeader.uint(64, 8), at: 64, width: 8)
        if layoutRepair {
            expected.put(128, at: 8, width: 8)
            expected.put(try ArchiveDiagnosis.uuid(toc: newTOC), at: 80)
        }
        try require(expected == newHeader, L10n.text("Datei-Protokoll verändert die Paketidentität."))
        let blob = try newHeader.uint(56, 8), newSize = try newHeader.uint(64, 8)
        let newStart = try newHeader.uint(8, 8)
        try require(try (layoutRepair || blob >= oldHeader.uint(56, 8)) && blob % 16 == 0 && blob >= newStart + tocSize &&
                    newSize >= originalSize && blob <= newSize && newTOC.bytes(0, 4) == Data([84,79,67,1]) &&
                    newTOC.uint(4, 4) == newHeader.uint(72, 4), L10n.text("Ungültiger neuer Containeraufbau im Protokoll."))
    }

    private func requireIdentity(_ file: FileHandle) throws {
        let revision = try FileRevision(handle: file)
        try require(UInt64(UInt32(bitPattern: revision.device)) == device && UInt64(revision.inode) == inode,
                    L10n.text("Das Datei-Protokoll gehört zu einer anderen NUP."))
    }

    private func restore(url: URL, file: FileHandle, input: FileHandle) throws {
        try requireIdentity(file)
        let size = try file.seekToEnd(), expectedSize = try newHeader.uint(64, 8), tocStart = try newHeader.uint(8, 8)
        try require(size >= originalSize && size <= expectedSize, L10n.text("Die NUP wurde außerhalb der Dateiänderung verändert."))
        if layoutRepair {
            let oldHeader = try readRange(input, offset: 176, count: 128)
            let oldStart = try oldHeader.uint(8, 8), untouched = max(oldStart, prefixSize)
            let skip = try integer(untouched - oldStart)
            try require(try readRange(file, offset: untouched, count: oldTOC.count - skip) == oldTOC.bytes(skip, oldTOC.count - skip),
                        L10n.text("Die ursprüngliche TOC wurde inzwischen anderweitig verändert."))
        }
        // Refuse unrelated changes, including an externally changed prefix. A
        // torn write may contain old/new bytes, but never arbitrary third bytes.
        var offset: UInt64 = 0
        while offset < prefixSize {
            let count = Int(min(UInt64(StreamCodec.chunkSize), prefixSize - offset))
            let old = try readRange(input, offset: 176 + offset, count: count)
            let current = try readRange(file, offset: offset, count: count)
            for i in 0..<count where current[i] != old[i] {
                let position = offset + UInt64(i)
                if position < 128 {
                    try require(current[i] == newHeader[Int(position)], L10n.text("Der Header wurde inzwischen anderweitig verändert."))
                } else if position >= tocStart && position - tocStart < UInt64(newTOC.count) {
                    try require(current[i] == newTOC[Int(position - tocStart)], L10n.text("Die TOC wurde inzwischen anderweitig verändert."))
                } else { throw NUPError(L10n.text("Die NUP wurde inzwischen anderweitig verändert.")) }
            }
            offset += UInt64(count)
        }
        offset = 0
        while offset < prefixSize {
            let data = try readRange(input, offset: 176 + offset, count: Int(min(UInt64(StreamCodec.chunkSize), prefixSize - offset)))
            try file.seek(toOffset: offset); try file.write(contentsOf: data); offset += UInt64(data.count)
        }
        try file.truncate(atOffset: originalSize); try file.synchronize()
        _ = try NUPArchive(url: url, recoverPendingMetadata: false, validation: (layoutRepair || orderRepair) ? .browsing : .strict)
    }

    static func rollback(url: URL, file: FileHandle) throws {
        let paths = journals(for: url)
        let input = try TransactionJournal.open(paths.pending)
        defer { try? input.close() }
        let journal = try Self(input: input, url: url)
        try journal.restore(url: url, file: file, input: input)
        try input.close()
        try FileManager.default.removeItem(at: paths.pending)
        MetadataTransaction.syncDirectory(url.deletingLastPathComponent())
    }
    static func markCommitted(url: URL) throws {
        let paths = journals(for: url)
        try TransactionJournal.commit(paths.pending, to: paths.committed,
                    failure: L10n.text("Dateiänderung konnte nicht abgeschlossen werden."))
        MetadataTransaction.syncDirectory(url.deletingLastPathComponent())
    }
    static func recoverIfNeeded(url: URL) throws {
        let paths = journals(for: url), fm = FileManager.default
        let pending = fm.fileExists(atPath: paths.pending.path), committed = fm.fileExists(atPath: paths.committed.path)
        guard pending || committed else { return }
        try require(!(pending && committed), L10n.text("Mehrere Datei-Protokolle gefunden."))
        try requireNoMetadataJournal(at: url)
        let file = try regularFile(url, writable: true)
        defer { try? file.close() }
        try MetadataTransaction.lock(file)
        let input = try TransactionJournal.open(pending ? paths.pending : paths.committed)
        defer { try? input.close() }
        let journal = try Self(input: input, url: url)
        try journal.requireIdentity(file)
        if pending { try journal.restore(url: url, file: file, input: input) }
        else {
            let current = try NUPArchive(url: url, recoverPendingMetadata: false)
            try require(current.header == journal.newHeader && current.toc == journal.newTOC,
                        L10n.text("Die abgeschlossene Dateiänderung wurde danach verändert."))
        }
        try input.close()
        try fm.removeItem(at: pending ? paths.pending : paths.committed)
        MetadataTransaction.syncDirectory(url.deletingLastPathComponent())
    }
}
