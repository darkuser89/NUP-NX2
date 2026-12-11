import Foundation
import Darwin

struct ArchiveConversionOptions: Sendable {
    var codec: NUPCompressionCodec = .zstandard
    var level = 3
}

extension NUPArchive {
    /// Writes a new canonical container, preserving the tree, package records,
    /// unknown metadata values and logical hashes. The source is never edited.
    func converted(to destination: URL, options: ArchiveConversionOptions, context: JobContext) throws -> NUPArchive {
        try require(url.isFileURL && destination.isFileURL, L10n.text("Nur lokale Dateien werden unterstützt."))
        try require(options.codec == .zstandard || options.codec == .lz4b, L10n.text("Bitte Zstandard oder LZ4B auswählen."))
        try require((1...19).contains(options.level), L10n.text("Ungültige Zstandard-Stufe."))
        let target = destination.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(destination.lastPathComponent)
        try require(target.standardizedFileURL != url.resolvingSymlinksInPath().standardizedFileURL,
                    L10n.text("Die konvertierte NUP benötigt einen neuen Dateinamen."))
        try require(!FileManager.default.fileExists(atPath: target.path), L10n.text("Die Zieldatei existiert bereits."))
        try ArchiveContentJournal.requireNoPendingChanges(at: url)
        try revision.requireCurrent(at: url)
        let current = try NUPArchive(url: url, context: context, recoverPendingMetadata: false, validation: .browsing)
        try require(current.header == header && current.toc == toc, L10n.text("Container wurde seit dem Öffnen verändert. Bitte erneut öffnen."))
        let input = try regularFile(url); defer { try? input.close() }
        try require(FileRevision(handle: input) == revision, L10n.text("Die Originaldatei wurde inzwischen verändert. Bitte erneut öffnen, bevor du speicherst."))
        let temporary = target.deletingLastPathComponent().appendingPathComponent(".nup-convert-\(UUID().uuidString).partial")
        let fd = Darwin.open(temporary.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        try require(fd >= 0, L10n.text("Temporäre Zieldatei kann nicht angelegt werden."))
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close(); try? FileManager.default.removeItem(at: temporary) }
        let blob = try aligned(128 + UInt64(toc.count))
        try output.write(contentsOf: Data(count: Int(blob)))
        var newTOC = toc
        let fileStart = 48 + packages.count * 64 + directories.count * 24
        var rawProgramFiles = Set<Int>()
        for package in packages {
            var stack = package.exefs.map { [$0] } ?? []
            while let directory = stack.popLast() {
                try context.check()
                for child in directories[directory].children {
                    if child < directories.count { stack.append(child) }
                    else { rawProgramFiles.insert(child - directories.count) }
                }
            }
        }
        let total = max(1, files.reduce(0.0) { $0 + Double($1.size) })
        var completed = 0.0
        var seen: [String: NUPFile] = [:]
        for (index, file) in files.enumerated() {
            try context.check()
            var processed = 0.0
            let message = AppMessage.localized("Konvertiere \(String(index + 1))/\(String(files.count)): \(file.name)")
            try context.report(0.85 * completed / total, message)
            let desired = rawProgramFiles.contains(index) ? NUPCompressionCodec.raw : options.codec
            // Keep RAW program extents distinct from compressed data extents.
            let key = "\(file.size):\(file.hash.hex):\(desired.rawValue)"
            let encoded: NUPFile
            if let shared = seen[key], file.size > 0 {
                try StreamCodec.consume(file, input: input, context: context) { data in
                    processed += Double(data.count)
                    try context.report(0.85 * (completed + processed) / total, message)
                }
                encoded = shared
            } else {
                let cursor = try output.offset(), start = try aligned(cursor)
                try output.write(contentsOf: Data(count: Int(start - cursor)))
                encoded = try ArchiveFileCompressor.encode(file, input: input, output: output, codec: desired,
                    level: options.level, context: context) { count in
                        processed += Double(count)
                        try context.report(0.85 * (completed + processed) / total, message)
                    }
                seen[key] = encoded
            }
            let at = fileStart + index * 80
            newTOC.put(encoded.offset, at: at + 16, width: 8)
            newTOC.put(encoded.storedSize, at: at + 24, width: 8)
            newTOC.put(UInt64(encoded.codec), at: at + 64, width: 1)
            completed += Double(file.size)
            try revision.requireCurrent(at: url)
        }
        for package in packages {
            try context.check()
            let offset = package.metaSize == 0 ? 0 : try output.offset()
            if package.metaSize > 0 {
                try output.write(contentsOf: readRange(input, offset: package.metaOffset, count: package.metaSize))
            }
            newTOC.put(offset, at: 48 + package.id * 64 + 32, width: 8)
        }
        var newHeader = header
        newHeader.put(128, at: 4, width: 2); newHeader.put(1, at: 6, width: 2)
        newHeader.put(128, at: 8, width: 8)
        newHeader.put(newTOC.sha256, at: 24)
        newHeader.put(blob, at: 56, width: 8)
        newHeader.put(try output.offset(), at: 64, width: 8)
        newHeader.put(try ArchiveDiagnosis.uuid(toc: newTOC), at: 80)
        try output.seek(toOffset: 0); try output.write(contentsOf: newHeader); try output.write(contentsOf: newTOC)
        try output.synchronize()
        let result = try NUPArchive(url: temporary, context: context, recoverPendingMetadata: false)
        var verified = 0.0
        for (index, file) in result.files.enumerated() {
            let message = AppMessage.localized("Prüfe konvertierte Datei \(String(index + 1))/\(String(files.count)): \(file.name)")
            try StreamCodec.consume(file, input: output, context: context) { data in
                verified += Double(data.count)
                try context.report(0.85 + 0.15 * verified / total, message)
            }
        }
        try revision.requireCurrent(at: url); try context.check()
        try require(renamex_np(temporary.path, target.path, UInt32(RENAME_EXCL)) == 0,
                    L10n.text("Die konvertierte Zieldatei konnte nicht angelegt werden. Vorhandene Dateien werden nicht ersetzt."))
        // Publication is the commit point. A late cancellation must not report
        // failure after a complete, verified destination has been published.
        return try NUPArchive(url: target, recoverPendingMetadata: false)
    }
}
