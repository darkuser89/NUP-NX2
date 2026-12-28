import Foundation

/// Written while the exclusively reserved output is still owned by the
/// encoder. A resumed task may only *read* this file, never replace it.
struct PendingOutput: Codable, Sendable {
    let header: Data
    let device: dev_t
    let inode: ino_t

    init(_ archive: NUPArchive) {
        header = archive.header
        device = archive.revision.device
        inode = archive.revision.inode
    }

    func reopen(at url: URL, source: NUPArchive, context: JobContext) throws -> NUPArchive {
        try ArchiveContentJournal.requireNoPendingChanges(at: url)
        let output = try NUPArchive(url: url, context: context, recoverPendingMetadata: false)
        let mismatch = L10n.text("Die Ausgabe stimmt nicht mit den geprüften Daten überein.")
        let identity = output.revision.device == device && output.revision.inode == inode
        // A remounted share can issue new file IDs. Require the exact header
        // (including the TOC digest), source contents and a full readback.
        try require(identity || (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false, mismatch)
        try require(output.header == header && output.packages.count == source.packages.count &&
                    output.files.count == source.files.count && output.directories.count == source.directories.count &&
                    zip(output.packages, source.packages).allSatisfy { $0.metadata == $1.metadata }, mismatch)
        // Reconstruct the only fields a conversion may change. This also
        // checks paths, logical hashes and package identities against source.
        var expected = try source.orderedTOC(context: context)
        for package in output.packages {
            expected.put(package.metaOffset, at: 48 + package.id * 64 + 32, width: 8)
        }
        let start = 48 + output.packages.count * 64 + output.directories.count * 24
        for (index, file) in output.files.enumerated() {
            if index % 4096 == 0 { try context.check() }
            let at = start + index * 80
            expected.put(file.offset, at: at + 16, width: 8)
            expected.put(file.storedSize, at: at + 24, width: 8)
            expected.put(UInt64(file.codec), at: at + 64, width: 1)
        }
        try require(output.toc == expected && (output.revision.device != source.revision.device ||
                    output.revision.inode != source.revision.inode), mismatch)
        return output
    }
}

/// Only the remaining work is durable. Deletion consent and partial encoder
/// state deliberately never leave the running job.
struct SavedBatch: Codable, Sendable {
    struct Item: Codable, Sendable {
        let source: URL
        let destination: URL
        let relativePath: String
        let size: Int64?
        let modified: Date?
        let archiveHeader: Data?
        var pendingOutput: PendingOutput?
        var held: Bool?
        var failed: Bool?

        var entry: LibraryEntry {
            LibraryEntry(url: source, relativePath: relativePath, size: size, modified: modified,
                         searchKey: LibrarySnapshot.searchKey(relativePath))
        }
    }

    private let codec: UInt8
    private let level: Int
    var items: [Item]
    var scheduledAt: Date?
    var runnable: [Item] { items.filter { $0.held != true } }

    enum Action { case up, down, hold, skip }
    mutating func change(_ url: URL, action: Action) {
        guard let index = items.firstIndex(where: { $0.source == url }) else { return }
        switch action {
        case .up: if index > 0 { items.swapAt(index, index - 1) }
        case .down: if index + 1 < items.count { items.swapAt(index, index + 1) }
        case .hold: items[index].held = items[index].held != true
        case .skip: if items[index].pendingOutput == nil { items.remove(at: index) }
        }
        if runnable.isEmpty { scheduledAt = nil }
    }
    var options: ArchiveConversionOptions {
        .init(codec: NUPCompressionCodec(rawValue: codec) ?? .raw, level: level)
    }

    init(tasks: [ConversionTask], options: ArchiveConversionOptions, resuming saved: SavedBatch? = nil) {
        codec = options.codec.rawValue
        level = options.level
        var previous: [URL: Item] = [:]
        if let saved, saved.codec == codec, saved.level == level {
            for item in saved.items { previous[item.source] = item }
        }
        items = tasks.compactMap { task in
            guard !task.source.alreadyMatches(options.codec) else { return nil }
            let entry = task.source.entry
            let old = previous[entry.url]
            let keep = old?.destination == task.destination && old?.archiveHeader == task.source.archiveHeader
            return Item(source: entry.url, destination: task.destination, relativePath: entry.relativePath,
                        size: entry.size, modified: entry.modified, archiveHeader: task.source.archiveHeader,
                        pendingOutput: keep ? old?.pendingOutput : nil, failed: keep ? old?.failed : nil)
        }
    }

    /// The active library may have changed since this queue was saved.
    /// Derive the origin from the stored paths without contacting the volume.
    var sourceFolders: [String] {
        let roots = items.map { item -> String in
            let suffix = "/" + item.relativePath
            let path = item.source.path
            guard !item.relativePath.isEmpty, path.hasSuffix(suffix) else {
                return item.source.deletingLastPathComponent().path
            }
            let folder = String(path.dropLast(suffix.count))
            return folder.isEmpty ? "/" : folder
        }
        return Set(roots).sorted()
    }

    var valid: Bool {
        NUPCompressionCodec(rawValue: codec) != nil && (1...19).contains(level) &&
        !items.isEmpty && Set(items.map(\.source)).count == items.count &&
        items.allSatisfy {
            $0.source.isFileURL && $0.destination.isFileURL &&
            $0.source.pathExtension.lowercased() == "nup" && $0.destination.pathExtension.lowercased() == "nup"
        }
    }
}

struct BatchJournal: Sendable {
    static let shared = BatchJournal(file: OutputRecovery.shared.directory.deletingLastPathComponent()
        .appendingPathComponent("PendingConversions.plist", isDirectory: false))
    let file: URL

    func run(_ tasks: [ConversionTask], options: ArchiveConversionOptions, resuming saved: SavedBatch? = nil,
             deleteOriginals: Bool, publication: ConversionPublication? = nil,
             live: LiveBatch = LiveBatch(), context: JobContext) throws -> ConversionReport {
        try live.run(tasks, options: options, resuming: saved, journal: self, deleteOriginals: deleteOriginals,
                     publication: publication, context: context)
    }

    func load() -> SavedBatch? {
        guard let data = try? Data(contentsOf: file),
              let batch = try? PropertyListDecoder().decode(SavedBatch.self, from: data),
              batch.valid else { return nil }
        return batch
    }

    func save(_ batch: SavedBatch) throws {
        guard !batch.items.isEmpty else { return try clear() }
        try require(batch.valid, L10n.text("Warteschlange konnte nicht gespeichert werden."))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try PropertyListEncoder().encode(batch).write(to: file, options: .atomic)
    }

    func clear() throws {
        if unlink(file.path) != 0 && errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
