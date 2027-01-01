import Foundation
import Darwin

struct ArchiveConversionOptions: Sendable {
    var codec: NUPCompressionCodec = .zstandard
    var level = 3

    // Only strip delimited compression tags at the end. Preserve title IDs,
    // versions, regions and words like "RAW" within the game title.
    private static let compressionSuffixes: [String] = {
        let names = NUPCompressionCodec.allCases.map(\.shortName) + ["LZ4", "Zstandard"]
        return names.flatMap { ["-\($0)", "(\($0))", "[\($0)]"] }
    }()

    func outputName(for url: URL) -> String {
        var stem = url.deletingPathExtension().lastPathComponent
        // Older conversions may have appended multiple tags, e.g. -RAW-ZSTD.
        while let suffix = Self.compressionSuffixes.first(where: {
            stem.range(of: $0, options: [.backwards, .anchored, .caseInsensitive]) != nil
        }) {
            var base = stem.dropLast(suffix.count)
            while base.last?.isWhitespace == true { base = base.dropLast() }
            guard !base.isEmpty else { break }
            stem = String(base)
        }
        return stem + "-" + codec.shortName + ".nup"
    }
}

/// SMB shares can reject both RENAME_EXCL and hard links, and may derive
/// file IDs from the path. Reserve the final name there, but keep its NUP
/// header invalid until every payload has passed verification.
enum ConversionPublication {
    case staged, direct

    static func mode(in folder: URL) throws -> Self {
        let values = try folder.resourceValues(forKeys: [.volumeIsLocalKey])
        return values.volumeIsLocal == false ? .direct : .staged
    }
}

/// Keep the selected spelling as well as the physical directory. An alias
/// may be redirected, or the directory replaced at the same physical path.
struct ConversionDestination: Equatable {
    let requested: URL
    let target: URL
    private let device: dev_t
    private let inode: ino_t

    init(_ destination: URL) throws {
        try require(destination.isFileURL, L10n.text("Nur lokale Dateien werden unterstützt."))
        let folder = destination.deletingLastPathComponent()
        var info = stat()
        guard stat(folder.path, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try require(info.st_mode & S_IFMT == S_IFDIR, L10n.text("Ungültiger Zielordner."))
        requested = destination
        target = folder.resolvingSymlinksInPath().appendingPathComponent(destination.lastPathComponent, isDirectory: false)
        device = info.st_dev
        inode = info.st_ino
    }

    func requireCurrent() throws {
        try require(try Self(requested) == self,
                    L10n.text("Der Zielordner hat sich geändert. Das Original bleibt erhalten. Bitte wähle das Ziel erneut aus."))
    }
}

extension NUPArchive {
    /// Writes a new canonical container, preserving the tree, package records,
    /// unknown metadata values and logical hashes. The source is never edited.
    func converted(to destination: URL, options: ArchiveConversionOptions, context: JobContext,
                   publication: ConversionPublication? = nil,
                   confirmed: ConversionDestination? = nil,
                   willPublish: (NUPArchive) throws -> Void = { _ in }) throws -> NUPArchive {
        try require(url.isFileURL && destination.isFileURL, L10n.text("Nur lokale Dateien werden unterstützt."))
        if options.codec == .zstandard {
            try require((1...19).contains(options.level), L10n.text("Ungültige Zstandard-Stufe."))
        }
        let target = confirmed?.target ?? destination.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(destination.lastPathComponent, isDirectory: false)
        try require(target.standardizedFileURL != url.resolvingSymlinksInPath().standardizedFileURL,
                    L10n.text("Die konvertierte NUP benötigt einen neuen Dateinamen."))
        try requireNewDestination(target)
        try ArchiveContentJournal.requireNoPendingChanges(at: url)
        // Conversion verifies every source extent as it streams the input.
        var revision = try self.revision.revalidated(at: url, context: context, verifyPayload: false)
        let current = try NUPArchive(url: url, context: context, recoverPendingMetadata: false, validation: .browsing)
        try require(current.header == header && current.toc == toc, L10n.text("Container wurde seit dem Öffnen verändert. Bitte erneut öffnen."))
        let input = try regularFile(url); defer { try? input.close() }
        try require(FileRevision(handle: input) == revision, L10n.text("Die Originaldatei wurde inzwischen verändert. Bitte erneut öffnen, bevor du speicherst."))
        try context.check()
        var newTOC = try orderedTOC(context: context)
        let blob = try aligned(128 + UInt64(newTOC.count))
        let fileStart = 48 + packages.count * 64 + directories.count * 24
        let rawProgramFiles = try programFiles(for: options.codec, context: context)
        func targetCodec(_ index: Int) -> NUPCompressionCodec {
            rawProgramFiles.contains(index) ? .raw : options.codec
        }
        let total = max(1, files.reduce(0.0) { $0 + Double($1.size) })
        let space = try conversionSpace(prefix: blob, targetCodec: targetCodec, context: context)
        let monitor = try space.prepare(target: target, bytes: total, verification: true, context: context)
        try context.check()
        try confirmed?.requireCurrent()
        let writer = try NUPOutput(target: target, publication: publication)
        defer { writer.close() }
        let output = writer.output
        try writer.reservePrefix(blob)
        var completed = 0.0
        var seen: [NUPFile.ContentKey: NUPFile] = [:]
        for (index, file) in files.enumerated() {
            try context.check()
            var processed = 0.0
            let message = AppMessage.localized("Konvertiere \(String(index + 1))/\(String(files.count)): \(file.name)")
            try context.report(0.85 * completed / total, message)
            let desired = targetCodec(index)
            func advance(_ count: Int) throws {
                processed += Double(count)
                context.meter?.record(count)
                try monitor?.advance(count)
                try context.report(0.85 * (completed + processed) / total, message)
            }
            // Keep RAW program extents distinct from compressed data extents.
            let key = NUPFile.ContentKey(size: file.size, digest: file.hash, target: desired)
            let encoded: NUPFile
            if let shared = seen[key], file.size > 0 {
                try StreamCodec.consume(file, input: input, context: context) { data in
                    try advance(data.count)
                }
                encoded = shared
            } else {
                let cursor = try output.offset(), start = try aligned(cursor)
                try output.write(contentsOf: Data(count: Int(start - cursor)))
                encoded = try ArchiveFileCompressor.encode(file, input: input, output: output, codec: desired,
                    level: options.level, context: context, progress: advance)
                seen[key] = encoded
            }
            let at = fileStart + index * 80
            newTOC.put(encoded.offset, at: at + 16, width: 8)
            newTOC.put(encoded.storedSize, at: at + 24, width: 8)
            newTOC.put(UInt64(encoded.codec), at: at + 64, width: 1)
            completed += Double(file.size)
            // A first cache refresh can also arrive during a long read.
            // Recheck already consumed extents before accepting a new baseline.
            revision = try revision.revalidated(at: url, context: context)
        }
        try monitor?.checkMetadata()
        let result = try previewCopy(input: input, writer: writer, toc: &newTOC, blob: blob, context: context)
        var verified = 0.0
        context.meter?.beginVerification()
        for (index, file) in result.files.enumerated() {
            if options.codec == .raw {
                try require(file.codec == NUPCompressionCodec.raw.rawValue && file.storedSize == file.size,
                            L10n.text("Die Ausgabe stimmt nicht mit den geprüften Daten überein."))
            }
            let message = AppMessage.localized("Prüfe konvertierte Datei \(String(index + 1))/\(String(files.count)): \(file.name)")
            try StreamCodec.consume(file, input: output, context: context) { data in
                verified += Double(data.count)
                context.meter?.record(data.count)
                try context.report(0.85 + 0.15 * verified / total, message)
            }
        }
        revision = try revision.revalidated(at: url, context: context)
        try context.check()
        try confirmed?.requireCurrent()
        try willPublish(result)
        return try writer.publish(result, context: context, recheck: {
            try revision.requireCurrent(at: url)
            try confirmed?.requireCurrent()
        })
    }

    /// Conversion and file recovery both use the original package metadata.
    /// No field or image is imported from a replacement payload's container.
    func previewCopy(input: FileHandle, writer: NUPOutput, toc newTOC: inout Data,
                     blob: UInt64, context: JobContext) throws -> NUPArchive {
        let output = writer.output
        for package in packages {
            try context.check()
            let offset = package.metaSize == 0 ? 0 : try output.offset()
            if package.metaSize > 0 {
                try input.seek(toOffset: package.metaOffset)
                var remaining = package.metaSize
                while remaining > 0 {
                    try context.check()
                    let data = try readExactly(input, min(remaining, StreamCodec.chunkSize))
                    try context.network?.charge(input, count: data.count, context: context)
                    try context.write(data, to: output)
                    remaining -= data.count
                }
            }
            newTOC.put(offset, at: 48 + package.id * 64 + 32, width: 8)
        }
        var newHeader = header
        newHeader.put(128, at: 4, width: 2); newHeader.put(1, at: 6, width: 2)
        newHeader.put(128, at: 8, width: 8)
        newHeader.put(UInt64(newTOC.count), at: 16, width: 8)
        newHeader.put(newTOC.sha256, at: 24)
        newHeader.put(blob, at: 56, width: 8)
        newHeader.put(try output.offset(), at: 64, width: 8)
        newHeader.put(try ArchiveDiagnosis.uuid(toc: newTOC), at: 80)
        let result = try writer.preview(header: newHeader, toc: newTOC, context: context)
        try require(zip(packages, result.packages).allSatisfy { $0.metadata == $1.metadata },
                    L10n.text("Die Ausgabe stimmt nicht mit den geprüften Daten überein."))
        return result
    }

    private func conversionSpace(prefix: UInt64, targetCodec: (Int) -> NUPCompressionCodec,
                                 context: JobContext) throws -> OutputSpace {
        var unique = Set<NUPFile.ContentKey>()
        var payloads: [(UInt64, Bool)] = []
        for (index, file) in files.enumerated() {
            if index % 256 == 0 { try context.check() }
            let codec = targetCodec(index)
            let key = NUPFile.ContentKey(size: file.size, digest: file.hash, target: codec)
            if file.size == 0 || unique.insert(key).inserted {
                payloads.append((file.size, codec == .raw))
            }
        }
        return try OutputSpace(prefix: prefix, metadata: packages.reduce(0) { $0 + UInt64($1.metaSize) },
                               payloads: payloads)
    }
}

/// A new NUP owns either a hidden local file or an exclusively reserved
/// network destination. Both packing and transcoding use the same commit point.
final class NUPOutput {
    private let target: URL
    private let mode: ConversionPublication
    private let working: URL
    private let ticket: OutputRecovery.Ticket
    private var committed = false
    private var needsReadback = false
    let output: FileHandle

    init(target: URL, publication: ConversionPublication? = nil, recovery: OutputRecovery = .shared) throws {
        try ArchiveContentJournal.requireNoPendingChanges(at: target)
        self.target = target
        let folder = target.deletingLastPathComponent()
        mode = try publication ?? ConversionPublication.mode(in: folder)
        let id = UUID()
        working = mode == .direct ? target : folder.appendingPathComponent(".nup-convert-\(id.uuidString).partial")
        ticket = try recovery.begin(working, id: id)
        let fd = Darwin.open(working.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            ticket.finish(resolved: true)
            throw error
        }
        output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try output.write(contentsOf: ticket.marker)
            try output.synchronize()
        } catch {
            close()
            throw error
        }
    }

    func reservePrefix(_ size: UInt64) throws {
        try require(size >= 128 && size <= UInt64(Int.max), L10n.text("Ungültige Headergröße."))
        try output.write(contentsOf: Data(count: Int(size) - ticket.marker.count))
    }

    func close() {
        var resolved = committed
        defer {
            try? output.close()
            ticket.finish(resolved: resolved)
        }
        guard !committed, let owned = try? FileRevision(handle: output),
              let current = try? regularFile(working) else { return }
        defer { try? current.close() }
        if (try? FileRevision(handle: current)) == owned,
           mode == .staged || (try? readExactly(current, ticket.marker.count)) == ticket.marker {
            resolved = Darwin.unlink(working.path) == 0
        }
    }

    func preview(header: Data, toc: Data, context: JobContext) throws -> NUPArchive {
        try output.seek(toOffset: 128)
        try output.write(contentsOf: toc)
        // Local files are still hidden. Seal before hashing, so no writes can
        // mask a change to already verified payloads when the user resumes.
        if mode == .staged {
            try ticket.prepareStagedSeal(output: output, header: header)
            try output.seek(toOffset: 0)
            try output.write(contentsOf: header)
        }
        try output.synchronize()
        // Direct outputs must remain unreadable until verification succeeds.
        let layout = mode == .direct
            ? try ArchiveRepairLayout(header: header, toc: readRange(output, offset: 128, count: toc.count))
            : nil
        let result = try NUPArchive(url: working, context: context, recoverPendingMetadata: false, repairLayout: layout)
        try checkPreview(result, input: output, context: context)
        try require(result.header == header && result.toc == toc,
                    L10n.text("Die Ausgabe stimmt nicht mit den geprüften Daten überein."))
        return result
    }

    /// Only a still-unpublished SMB output may be revalidated. Remember a
    /// mismatch even if a later cache lookup returns the old attributes.
    @discardableResult
    func checkPreview(_ result: NUPArchive, input: FileHandle, context: JobContext) throws -> FileRevision {
        let prior = result.revision
        let changed = L10n.text("Die Ausgabe stimmt nicht mit den geprüften Daten überein.")
        try require(input === output && result.url == working, changed)
        let opened = try FileRevision(handle: output)
        let named = try FileRevision(at: working)
        guard opened != prior || named != prior else { return opened }
        func sameOutput(_ now: FileRevision) -> Bool {
            now.device == prior.device && now.inode == prior.inode && now.size == prior.size &&
                (now.permissions == prior.permissions || (prior.permissions == 0o600 && now.permissions == 0o777))
        }
        try require(mode == .direct && sameOutput(opened) && sameOutput(named) &&
                    context.outputOperations.isSMB(output.fileDescriptor), changed)
        needsReadback = true
        return opened
    }

    /// A correction from the server and a same-size edit can look identical.
    /// Recheck the actual TOC and metadata, then stream each distinct extent
    /// against its original hash. The output stays locked until close.
    private func verifyRefreshedOutput(_ result: NUPArchive, context: JobContext) throws -> FileRevision {
        let changed = L10n.text("Die Ausgabe stimmt nicht mit den geprüften Daten überein.")
        try MetadataTransaction.lock(output)
        let baseline = try checkPreview(result, input: output, context: context)
        try require(try FileRevision(at: working) == baseline, changed)
        try require(try readRange(output, offset: 0, count: 128) == ticket.marker, changed)
        for start in stride(from: 0, to: result.toc.count, by: StreamCodec.chunkSize) {
            try context.check()
            let end = min(start + StreamCodec.chunkSize, result.toc.count)
            let data = try readExactly(output, end - start)
            try context.network?.charge(output, count: data.count, context: context)
            try require(data == result.toc[start..<end], changed)
        }
        for package in result.packages where package.metaSize > 0 {
            try context.check()
            try autoreleasepool {
                let data = try readRange(output, offset: package.metaOffset, count: package.metaSize)
                try context.network?.charge(output, count: data.count, context: context)
                try require(try MetadataCodec.parse(data) == package.metadata, changed)
            }
        }
        var verified = Set<UInt64>()
        for (index, file) in result.files.enumerated() {
            try context.check()
            if file.size > 0 && !verified.insert(file.offset).inserted { continue }
            try context.report(0.99, .localized("Prüfe Ausgabe \(String(index + 1))/\(String(result.files.count)): \(file.name)"))
            try StreamCodec.consume(file, input: output, context: context)
        }
        return baseline
    }

    func publish(_ result: NUPArchive, context: JobContext,
                 recheck: () throws -> Void = {},
                 delays: [TimeInterval] = TransferRetry.backoff,
                 reopen: (URL) throws -> FileHandle = { try regularFile($0) }) throws -> NUPArchive {
        try context.check()
        try ArchiveContentJournal.requireNoPendingChanges(at: target)
        try checkPreview(result, input: output, context: context)
        var sealed = result.revision
        if needsReadback {
            sealed = try verifyRefreshedOutput(result, context: context)
            // A readback may take minutes or be paused. Recheck the inputs
            // after the last pause and keep the final comparisons exact.
            try context.check()
            try recheck()
            try ArchiveContentJournal.requireNoPendingChanges(at: target)
        }
        let expected = mode == .direct ? ticket.marker : result.header
        try require(try readRange(output, offset: 0, count: expected.count) == expected &&
                    FileRevision(handle: output) == sealed && FileRevision(at: working) == sealed,
                    L10n.text("Die Ausgabe stimmt nicht mit den geprüften Daten überein."))
        if mode == .direct {
            try output.seek(toOffset: 0)
            try output.write(contentsOf: result.header)
            // The server may already have the complete header even when the
            // flush/close acknowledgement is lost. Resolve that uncertainty
            // against the same file instead of creating another destination.
            var flushError: Error?
            do {
                try output.synchronize()
                try output.close()
            } catch {
                guard TransferRetry.transient(error, paths: [target]) else { throw error }
                flushError = error
                try? output.close()
            }
            committed = true
            // On SMB the first lock after closing a writer can refresh cached
            // timestamps. Capture the server's revision before the deletion check.
            return try TransferRetry.readPublished(target: target, context: context, delays: delays) { retry in
                if !retry, let flushError { throw flushError }
                let reader = try reopen(target)
                defer { try? reader.close() }
                try MetadataTransaction.lock(reader)
                try ArchiveContentJournal.requireNoPendingChanges(at: target)
                let published = try NUPArchive(url: target, recoverPendingMetadata: false)
                let sameFile = published.revision.device == result.revision.device &&
                               published.revision.inode == result.revision.inode
                let remounted = retry && (try? target.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false
                try require(try published.revision == FileRevision(handle: reader) &&
                            (sameFile || remounted) && published.header == result.header && published.toc == result.toc &&
                            zip(result.packages, published.packages).allSatisfy { $0.metadata == $1.metadata },
                            L10n.text("Die Ausgabe stimmt nicht mit den geprüften Daten überein."))
                if flushError != nil { try reader.synchronize() }
                if retry && !context.requiresReadback {
                    for file in published.files {
                        try context.check()
                        try StreamCodec.consume(file, input: reader, context: context)
                    }
                }
                try published.revision.requireCurrent(at: target)
                return published
            }
        }
        try sealed.requireCurrent(at: working)
        try publishFile(working, to: target)
        committed = true
        // Publication is the commit point. A late cancellation must not report
        // failure after a complete, verified destination has been published.
        let published = try NUPArchive(url: target, recoverPendingMetadata: false)
        // Renaming can change ctime. The file we just hashed must still be the
        // one behind the final name, including on volumes using link/unlink.
        try require(try published.revision == FileRevision(handle: output) &&
                    (published.revision == sealed || published.revision.differsOnlyInChangeTime(from: sealed)) &&
                    published.header == result.header && published.toc == result.toc &&
                    published.packages.map(\.metadata) == result.packages.map(\.metadata),
                    L10n.text("Die Ausgabe stimmt nicht mit den geprüften Daten überein."))
        return published
    }
}

extension NUPArchive {
    func programFiles(for codec: NUPCompressionCodec, context: JobContext) throws -> Set<Int> {
        var rawProgramFiles = Set<Int>()
        for package in packages where codec != .raw {
            var stack = package.exefs.map { [$0] } ?? []
            while let directory = stack.popLast() {
                try context.check()
                for child in directories[directory].children {
                    if child < directories.count { stack.append(child) }
                    else { rawProgramFiles.insert(child - directories.count) }
                }
            }
        }
        return rawProgramFiles
    }
}
