import Foundation
import CryptoKit
import Darwin

extension FileRevision {
    /// Only for a previously opened input, before an operation starts.
    /// Readers that check the consumed blocks themselves can skip the full
    /// readback. Callers making an in-place change must hold the write lock.
    func revalidated(at url: URL, context: JobContext, verifyPayload: Bool = true) throws -> Self {
        let observed = try FileRevision(at: url)
        if observed == self { return self }
        let changed = L10n.text("Die Originaldatei wurde inzwischen verändert. Bitte erneut öffnen, bevor du speicherst.")
        try require(smbContentID != nil && observed.isSMBRefreshCandidate(from: self), changed)
        try context.check()
        try ArchiveContentJournal.requireNoPendingChanges(at: url)
        let input = try regularFile(url)
        defer { try? input.close() }
        try require(try Self.isSMB(input.fileDescriptor) && FileRevision(handle: input) == observed, changed)
        let fresh = try NUPArchive(url: url, context: context, recoverPendingMetadata: false, validation: .browsing)
        try require(fresh.revision == observed && fresh.revision.matchesSMBArchive(self), changed)
        if verifyPayload {
            try context.report(0, .localized("Prüfe Inhalte · \(url.lastPathComponent)"), force: true)
            var checked = Set<UInt64>()
            for file in fresh.files {
                try context.check()
                if file.size == 0 || checked.insert(file.offset).inserted {
                    try StreamCodec.consume(file, input: input, context: context)
                }
            }
        }
        try context.check()
        try require(try FileRevision(handle: input) == observed, changed)
        try observed.requireCurrent(at: url)
        return fresh.revision
    }
}

struct NUPArchive: Sendable {
    let snapshotID = UUID()
    private let browserCache = BrowserTreeCache()
    let url: URL
    var packages: [NUPPackage]
    private(set) var directories: [NUPDirectory]
    let files: [NUPFile]
    let fileSize: UInt64
    let blobOffset: UInt64
    let uuid: Data
    let header: Data
    let toc: Data
    // Keep the exact on-disk TOC for revision checks and rollback. The parsed
    // tree and all canonical outputs use the same validated layout instead.
    let layoutTOC: Data
    private(set) var revision: FileRevision
    let hasCanonicalUUID: Bool
    let hasCanonicalLayout: Bool
    let hasDLCOverlay: Bool
    // Unlike legacy streaming containers, appended package tables retain
    // the original, aligned start of the payload area.
    var hasAppendedPackageTOC: Bool { !hasCanonicalLayout && blobOffset < fileSize }
    private(set) var openedReadOnly = false
    private(set) var permitsEditing = false

    func readOnlySnapshot() -> Self {
        var copy = self
        copy.openedReadOnly = true
        copy.permitsEditing = false
        return copy
    }

    /// Preserve the editor's snapshot identity, read-only flags and tree.
    func refreshedSMBSource(context: JobContext, verifyPayload: Bool = false) throws -> Self {
        guard revision.smbContentID != nil else { return self }
        var copy = self
        copy.revision = try revision.revalidated(at: url, context: context, verifyPayload: verifyPayload)
        return copy
    }
    private(set) var orderRepairs: [Int] = []
    let romfsRepairs: [ArchiveROMFSRepair]
    private var nodeParents: [Int] = []
    private var nodePackages: [Int] = []
    private(set) var compression = ArchiveCompressionSummary()
    private var packageCompressions: [ArchiveCompressionSummary] = []

    func compression(package index: Int) -> ArchiveCompressionSummary {
        packageCompressions.indices.contains(index) ? packageCompressions[index] : ArchiveCompressionSummary()
    }

    init(url: URL, context: JobContext = JobContext(), recoverPendingMetadata: Bool = true,
         validation: ArchiveValidation = .strict, repairLayout: ArchiveRepairLayout? = nil) throws {
        self.url = url
        try require(repairLayout == nil || !recoverPendingMetadata, L10n.text("Eine Reparaturvorschau darf keine Wiederherstellung auslösen."))
        if recoverPendingMetadata {
            try ArchiveRepairJournal.recoverIfNeeded(url: url)
            try ArchiveContentJournal.recoverIfNeeded(url: url)
            try MetadataTransaction.recoverIfNeeded(url: url)
        }
        let input = try regularFile(url)
        defer { try? input.close() }
        var initial = try FileRevision(handle: input)
        fileSize = try input.seekToEnd()
        try input.seek(toOffset: 0)
        header = try repairLayout?.header ?? readExactly(input, 128)
        try require(header.count == 128, L10n.text("Ungültige Headergröße."))
        try require(try header.bytes(0, 4) == Data([78, 85, 80, 1]), L10n.text("Keine unterstützte NUP-v1-Datei."))
        let headerSize = try header.uint(4, 2)
        let declaredSize = try header.uint(64, 8)
        try require(headerSize >= 128 && header.uint(6, 2) >= 1, L10n.text("Ungültiger NUP-Header."))
        try require(try header.uint(76, 4) == 0 && header.isZero(96, 32), L10n.text("Unbekannte Header-Flags oder reservierte Felder."))
        let tocOffset = try header.uint(8, 8)
        let tocSize = try header.uint(16, 8)
        try bounded(tocOffset, tocSize, by: fileSize)
        // Explicit resource limits avoid allocations controlled by malformed input.
        try require(tocSize <= 256 * 1024 * 1024, L10n.text("Inhaltsverzeichnis überschreitet das Limit von 256 MB."))
        blobOffset = try header.uint(56, 8)
        // Some streaming LZ4B producers append the TOC, leave blob_offset at
        // EOF and retain the original uncompressed container size. Accept only
        // this bounded layout for reading; never use it for normal editing.
        let atEnd = validation != .strict && repairLayout == nil && headerSize == 128 &&
            tocOffset > headerSize && tocOffset % 16 == 0 && tocOffset + tocSize == fileSize
        let appended = atEnd && declaredSize == fileSize && blobOffset < tocOffset &&
            blobOffset >= 128 + 112 && blobOffset % 16 == 0 && tocSize >= 112
        let trailingTOC = appended || (atEnd && blobOffset == fileSize && declaredSize >= fileSize)
        hasCanonicalLayout = !trailingTOC
        try require(declaredSize == fileSize || trailingTOC, L10n.text("Containergröße stimmt nicht mit der Datei überein."))
        try require(tocOffset == headerSize || trailingTOC, L10n.text("Ungültiger TOC-Offset."))
        try require(trailingTOC || (blobOffset % 16 == 0 && blobOffset >= tocOffset + tocSize && blobOffset <= fileSize),
                    L10n.text("Ungültiger Blob-Bereich."))
        let dataLimit = trailingTOC ? tocOffset : fileSize
        let fileStart = trailingTOC && !appended ? headerSize : blobOffset
        let metadataStart = trailingTOC ? fileStart : tocOffset + tocSize
        try context.check()
        let raw = try repairLayout?.toc ?? readRange(input, offset: tocOffset, count: integer(tocSize))
        try require(UInt64(raw.count) == tocSize, L10n.text("TOC-Größe stimmt nicht überein."))
        try require(try raw.sha256 == header.bytes(24, 32), L10n.text("TOC-SHA-256 stimmt nicht überein."))
        try require(try raw.bytes(0, 4) == Data([84, 79, 67, 1]), L10n.text("Ungültiges Inhaltsverzeichnis."))
        self.toc = raw
        let (toc, overlay) = try appended
            ? Self.appendedLayout(input, offset: 128, blob: blobOffset, active: raw, context: context)
            : (raw, false)
        hasDLCOverlay = overlay
        layoutTOC = toc
        // The header authenticates the on-disk TOC, including offsets, sizes
        // and logical file digests, but not the external metadata blocks.
        // Hash those as we parse them, without a second NAS read or retaining
        // any package payload. A virtual repair layout is never evidence.
        var identityHash: SHA256? = repairLayout == nil && FileRevision.isSMB(input.fileDescriptor) ? SHA256() : nil
        identityHash?.update(data: header)
        if overlay { identityHash?.update(data: toc) }
        let packageCount = try integer(toc.uint(4, 4))
        try require(try packageCount >= 1 && UInt64(packageCount) == header.uint(72, 4), L10n.text("Ungültige Paketanzahl."))
        let dirCount = try integer(toc.uint(8, 8))
        let fileCount = try integer(toc.uint(16, 8))
        // Bound counts before multiplying, preventing integer overflow.
        try require(packageCount <= toc.count / 64 && dirCount <= toc.count / 24 && fileCount <= toc.count / 80,
                    L10n.text("Knotenanzahl außerhalb des Inhaltsverzeichnisses."))
        let nodesEnd = 48 + packageCount * 64 + dirCount * 24 + fileCount * 80
        let poolOffset = try integer(toc.uint(24, 8))
        let poolSize = try integer(toc.uint(32, 8))
        // Producers may pad the TOC after the declared string pool. The full
        // TOC, including that padding, is already covered by its SHA-256.
        try require(nodesEnd <= poolOffset && poolOffset <= toc.count && poolSize <= toc.count - poolOffset &&
                    (poolOffset - nodesEnd) % 4 == 0, L10n.text("Ungültiger Stringpool oder Kindknotenbereich."))
        try require(try toc.uint(40, 8) == 0, L10n.text("Reserviertes TOC-Feld ist nicht null."))
        let pool = try toc.bytes(poolOffset, poolSize)
        func name(at position: Int) throws -> String {
            let offset = try integer(toc.uint(position, 4))
            let length = try integer(toc.uint(position + 4, 4))
            guard let name = String(data: try pool.bytes(offset, length), encoding: .utf8) else {
                throw NUPError(L10n.text("Dateiname ist kein gültiges UTF-8."))
            }
            return name
        }
        var children: [Int] = []
        children.reserveCapacity((poolOffset - nodesEnd) / 4)
        for position in stride(from: nodesEnd, to: poolOffset, by: 4) {
            let child = try integer(toc.uint(position, 4))
            try require(child < dirCount + fileCount, L10n.text("Kindknoten außerhalb der Tabelle."))
            children.append(child)
        }
        var parsedPackages: [NUPPackage] = []
        parsedPackages.reserveCapacity(packageCount)
        var position = 48
        var metadataBytes = 0
        for index in 0..<packageCount {
            try context.check()
            var package = NUPPackage(id: index)
            package.titleID = try toc.uint(position, 8)
            package.root = try integer(toc.uint(position + 8, 4))
            let exefs = try toc.uint(position + 12, 4)
            let romfs = try toc.uint(position + 16, 4)
            package.exefs = exefs == UInt32.max ? nil : try integer(exefs)
            package.romfs = romfs == UInt32.max ? nil : try integer(romfs)
            package.version = UInt32(try toc.uint(position + 20, 4))
            package.kind = UInt8(try toc.uint(position + 24, 1))
            package.flags = UInt8(try toc.uint(position + 25, 1))
            try require(package.kind < 5 && package.flags & ~1 == 0, L10n.text("Unbekannte Paketart oder Paket-Flags."))
            try require(try toc.isZero(position + 26, 6) && toc.isZero(position + 44, 20),
                        L10n.text("Reserviertes Paketfeld ist nicht null."))
            package.metaOffset = try toc.uint(position + 32, 8)
            package.metaSize = try integer(toc.uint(position + 40, 4))
            try require(package.metaSize <= 64 * 1024 * 1024 && metadataBytes <= 256 * 1024 * 1024 - package.metaSize,
                        L10n.text("Metadaten überschreiten das Speicherlimit."))
            metadataBytes += package.metaSize
            if package.metaSize > 0 {
                // SPEC §3.1/§5 gives metadata an absolute offset, independently
                // of the file-extents blob. It may occupy the post-TOC gap.
                try require(package.metaOffset >= metadataStart, L10n.text("Metadaten überlappen den Header oder die TOC."))
                try bounded(package.metaOffset, UInt64(package.metaSize), by: dataLimit)
                let block = try readRange(input, offset: package.metaOffset, count: package.metaSize)
                identityHash?.update(data: block)
                package.metadata = try MetadataCodec.parse(block)
            } else {
                try require(package.metaOffset == 0, L10n.text("Leere Metadaten mit ungültigem Offset."))
            }
            try require(package.root < dirCount && (package.exefs == nil || package.exefs! < dirCount) &&
                        (package.romfs == nil || package.romfs! < dirCount), L10n.text("Paketwurzel außerhalb der Verzeichnistabelle."))
            parsedPackages.append(package)
            position += 64
        }
        if let hash = identityHash { initial.smbContentID = Data(hash.finalize()) }
        revision = initial
        var parsedDirectories: [NUPDirectory] = []
        parsedDirectories.reserveCapacity(dirCount)
        var usedSlots = Array(repeating: false, count: children.count)
        var usedSlotCount = 0
        for _ in 0..<dirCount {
            try context.check()
            let first = try integer(toc.uint(position + 8, 4))
            let count = try integer(toc.uint(position + 12, 4))
            try require(first <= children.count && count <= children.count - first, L10n.text("Ungültiger Kindknotenbereich."))
            for slot in first..<(first + count) {
                try require(!usedSlots[slot], L10n.text("Überlappende Kindknotenbereiche."))
                usedSlots[slot] = true
            }
            usedSlotCount += count
            try require(try toc.uint(position + 16, 8) == 0, L10n.text("Reserviertes Verzeichnisfeld ist nicht null."))
            parsedDirectories.append(NUPDirectory(name: try name(at: position), children: Array(children[first..<(first + count)])))
            position += 24
        }
        if usedSlotCount != children.count && validation == .packageDiagnosis {
            romfsRepairs = try ArchiveROMFSRecovery.inspect(toc: toc, packages: parsedPackages,
                directories: &parsedDirectories, children: children, used: usedSlots, context: context)
        } else {
            try require(usedSlotCount == children.count, L10n.text("Unbenutzte Kindknotenplätze."))
            romfsRepairs = []
        }
        var parsedFiles: [NUPFile] = []
        parsedFiles.reserveCapacity(fileCount)
        for _ in 0..<fileCount {
            try context.check()
            let file = NUPFile(name: try name(at: position), size: try toc.uint(position + 8, 8),
                               offset: try toc.uint(position + 16, 8), storedSize: try toc.uint(position + 24, 8),
                               hash: try toc.bytes(position + 32, 32), codec: UInt8(try toc.uint(position + 64, 1)))
            try safeName(file.name)
            try require(file.codec <= 2, L10n.text("Unbekannter Kompressionscodec."))
            try require(try toc.isZero(position + 65, 15), L10n.text("Unbekannte Codec-Flags oder reservierte Felder."))
            if file.size == 0 {
                try require(file.offset == 0 && file.storedSize == 0 && file.codec == 0, L10n.text("Ungültige leere Datei."))
            } else {
                try require(file.offset >= fileStart && file.offset % 16 == 0 && file.storedSize > 0,
                            L10n.text("Ungültiger Dateibereich."))
                try bounded(file.offset, file.storedSize, by: dataLimit)
            }
            try require(file.codec != 0 || file.storedSize == file.size, L10n.text("Falsche Größe einer unkomprimierten Datei."))
            parsedFiles.append(file)
            position += 80
        }
        packages = parsedPackages
        directories = parsedDirectories
        files = parsedFiles
        uuid = try header.bytes(80, 16)
        var identity = Data()
        for package in packages {
            identity.appendLE(package.titleID, width: 8)
            identity.appendLE(UInt64(package.version), width: 4)
            identity.append(package.kind)
        }
        hasCanonicalUUID = Data(identity.sha256.prefix(16)) == uuid
        try validateGraph(context: context, validation: validation)
        try validateRegions(context: context)
        permitsEditing = validation != .packageDiagnosis && repairLayout == nil && hasCanonicalUUID &&
            hasCanonicalLayout && orderRepairs.isEmpty
        if validation == .strict {
            try require(hasCanonicalUUID, L10n.text("Paket-UUID stimmt nicht überein."))
        }
    }

    /// A second TOC is only accepted when the old table accounts for exactly
    /// the space before the payloads and belongs to the same base game.
    /// Only the header-selected, hash-checked table supplies offsets and names.
    static func appendedLayout(_ input: FileHandle, offset: UInt64, blob: UInt64, active: Data,
                               context: JobContext = JobContext()) throws -> (toc: Data, overlay: Bool) {
        let front = try readRange(input, offset: offset, count: 112)
        try require(front.count == 112 && active.count >= 112 && blob >= 240 && blob % 16 == 0,
                    L10n.text("Ungültiger TOC-Offset."))
        let packages = try front.uint(4, 4), dirs = try front.uint(8, 8), files = try front.uint(16, 8)
        let pool = try front.uint(24, 8), length = try front.uint(32, 8)
        // The old TOC has its own extent. Replacing empty DLC placeholders
        // with fewer populated packages can make the active TOC smaller.
        let current = try active.uint(4, 4)
        let limit = packages > current ? min(blob - 128, 256 * 1024 * 1024) : UInt64(active.count)
        try require(try front.bytes(0, 4) == Data([84, 79, 67, 1]) && front.isZero(40, 8) &&
                    packages > 0 && packages <= limit / 64 &&
                    current > 1 && current <= UInt64((active.count - 48) / 64) &&
                    dirs >= packages && dirs <= limit / 24 && files <= limit / 80 &&
                    pool <= limit && length <= limit - pool && aligned(128 + pool + length) == blob &&
                    front.uint(48, 8) == active.uint(48, 8) && front[72] == 0 && active[72] == 0,
                    L10n.text("Ungültiger TOC-Offset."))
        let nodes = 48 + packages * 64 + dirs * 24 + files * 80
        try require(pool >= nodes && (pool - nodes) / 4 == dirs + files - packages && (pool - nodes) % 4 == 0,
                    L10n.text("Ungültiger Kindknotenbereich."))
        if packages == current {
            if try active.uint(16, 8) > files {
                let previous = try readRange(input, offset: offset, count: integer(pool + length))
                try DLCOverlay.validate(front: previous, active: active, context: context)
                return (active, true)
            }
            let compact = try compactRepeatedDLCs(front: front, active: active, context: context)
            // Only the active base metadata location/length may have changed.
            try require(compact.prefix(80) == front.prefix(80), L10n.text("Ungültiger TOC-Offset."))
            var position = 92
            while position < compact.count {
                try context.check()
                let count = min(StreamCodec.chunkSize, compact.count - position)
                let bytes = try readRange(input, offset: offset + UInt64(position), count: count)
                try require(bytes == compact[position..<(position + count)], L10n.text("Ungültiger TOC-Offset."))
                position += count
            }
            return (compact, false)
        }
        if packages > current {
            // A removed placeholder accounts for a root and an empty romfs.
            // Require an unchanged base record (except metadata), actual new
            // files and only DLCs after the base. Use the same proof on rollback.
            let removedDirs = 2 * (packages - current)
            try require(try dirs >= removedDirs && dirs - removedDirs == active.uint(8, 8) &&
                        files < active.uint(16, 8) && front.bytes(48, 32) == active.bytes(48, 32) &&
                        (1..<Int(current)).allSatisfy({ active[48 + $0 * 64 + 24] == 2 }),
                        L10n.text("Ungültiger TOC-Offset."))
        }
        return (try normalizedDLCFields(active), false)
    }

    /// A producer may append fresh empty DLC roots while leaving the original
    /// empty pairs orphaned. Accept only the exact inverse of this expansion.
    /// No offsets, identities or file records are recovered from the stale TOC.
    private static func compactRepeatedDLCs(front: Data, active: Data, context: JobContext) throws -> Data {
        let error = L10n.text("Ungültiger TOC-Offset.")
        let pc = try integer(front.uint(4, 4)), dc = try integer(front.uint(8, 8))
        let fc = try integer(front.uint(16, 8)), pool = try integer(front.uint(24, 8))
        let size = try integer(front.uint(32, 8)), copies = pc - 1
        let dirs = 48 + 64 * pc, files = dirs + 24 * dc, children = files + 80 * fc
        let extraDirs = 2 * copies, newPool = pool + 52 * copies
        try require(try dc > extraDirs && active.uint(8, 8) == UInt64(dc + extraDirs) &&
                    active.uint(16, 8) == UInt64(fc) && active.uint(24, 8) == UInt64(newPool) &&
                    active.uint(32, 8) == UInt64(size + 5 * copies) &&
                    active.count == newPool + size + 5 * copies, error)
        let table = try normalizedDLCFields(active)
        var result = Data(table.prefix(files))
        result.put(UInt64(dc), at: 8, width: 8)
        result.put(UInt64(pool), at: 24, width: 8)
        result.put(UInt64(size), at: 32, width: 8)
        result.append(try table.bytes(files + 48 * copies, 80 * fc))
        // Only file IDs moved when the extra directories were inserted.
        for position in stride(from: children, to: pool, by: 4) {
            if position % 16384 == 0 { try context.check() }
            let node = try integer(table.uint(position + 48 * copies, 4))
            try require(node < dc || node >= dc + extraDirs, error)
            result.appendLE(UInt64(node < dc ? node : node - extraDirs), width: 4)
        }
        result.append(try table.bytes(newPool, size))
        for i in 0..<copies {
            try context.check()
            let package = 112 + i * 64, root = dc + 2 * i, original = root - extraDirs
            let old = dirs + original * 24, added = dirs + root * 24
            let slot = (pool - children) / 4 + i
            let name = try integer(table.uint(old + 24, 4))
            try require(try table[package + 24] == 2 && table.uint(package + 12, 4) == UInt32.max &&
                        table.uint(package + 8, 4) == UInt64(root) && table.uint(package + 16, 4) == UInt64(root + 1) &&
                        table.uint(old + 4, 4) == 0 && table.uint(old + 12, 4) == 1 &&
                        table.uint(old + 28, 4) == 5 && table.uint(old + 36, 4) == 0 &&
                        name + 5 <= size && table.bytes(newPool + name, 5) == Data("romfs".utf8), error)
            let oldSlot = try integer(table.uint(old + 8, 4))
            try require(try oldSlot < (pool - children) / 4 &&
                        result.uint(children + oldSlot * 4, 4) == UInt64(original + 1) &&
                        table.uint(added, 8) == 0 && table.uint(added + 8, 4) == UInt64(slot) &&
                        table.uint(added + 12, 4) == 1 && table.uint(added + 24, 4) == UInt64(size + 5 * i) &&
                        table.uint(added + 28, 4) == 5 && table.uint(added + 32, 4) == UInt64(slot + 1) &&
                        table.uint(added + 36, 4) == 0 && table.uint(pool + 48 * copies + 4 * i, 4) == UInt64(root + 1) &&
                        table.bytes(newPool + size + 5 * i, 5) == Data("romfs".utf8), error)
            result.put(UInt64(original), at: package + 8, width: 4)
            result.put(UInt64(original + 1), at: package + 16, width: 4)
        }
        return result
    }

    /// Some appended DLC tables store parent IDs in the reserved slot of
    /// an empty root/romfs pair. Cross-check both directions before clearing.
    /// The journal calls this on untrusted bytes as well as the normal reader.
    static func normalizedDLCFields(_ data: Data) throws -> Data {
        let pc = try integer(data.uint(4, 4)), dc = try integer(data.uint(8, 8)), fc = try integer(data.uint(16, 8))
        let pool = try integer(data.uint(24, 8)), size = try integer(data.uint(32, 8))
        try require(pc > 1 && pc <= data.count / 64 && dc <= data.count / 24 && fc <= data.count / 80 &&
                    pool <= data.count && size <= data.count - pool, L10n.text("Knotenanzahl außerhalb des Inhaltsverzeichnisses."))
        let dirs = 48 + pc * 64, children = dirs + dc * 24 + fc * 80
        try require(children <= pool, L10n.text("Ungültiger Kindknotenbereich."))
        var result = data
        for index in 1..<pc {
            let at = 48 + index * 64
            guard data[at + 24] == 2 else { continue }
            let root = try integer(data.uint(at + 8, 4)), rom = try integer(data.uint(at + 16, 4))
            guard root < dc, rom < dc else { continue }
            let r = dirs + 24 * root, child = dirs + 24 * rom
            let parent = try data.uint(r + 16, 8), back = try data.uint(child + 16, 8)
            if parent == 0 && back == 0 { continue }
            let slot = try integer(data.uint(r + 8, 4)), name = try integer(data.uint(child, 4))
            try require(try parent == UInt64(UInt32.max) && back == UInt64(root) && root != rom &&
                        data.uint(at + 12, 4) == UInt32.max && data.uint(r + 4, 4) == 0 &&
                        data.uint(r + 12, 4) == 1 && slot < (pool - children) / 4 &&
                        data.uint(children + 4 * slot, 4) == UInt64(rom) && data.uint(child + 12, 4) == 0 &&
                        data.uint(child + 4, 4) == 5 && name + 5 <= size && data.bytes(pool + name, 5) == Data("romfs".utf8),
                        L10n.text("Reserviertes Verzeichnisfeld ist nicht null."))
            result.put(0, at: r + 16, width: 8)
            result.put(0, at: child + 16, width: 8)
        }
        return result
    }

    private mutating func validateGraph(context: JobContext, validation: ArchiveValidation) throws {
        if validation != .packageDiagnosis {
            try require(packages.filter { $0.kind == 0 }.count <= 1, L10n.text("Mehrere Basispakete sind nicht zulässig."))
        }
        let hasBase = packages.contains { $0.kind == 0 }
        nodeParents = Array(repeating: -1, count: directories.count + files.count)
        nodePackages = Array(repeating: -1, count: nodeParents.count)
        compression = ArchiveCompressionSummary()
        packageCompressions = Array(repeating: ArchiveCompressionSummary(), count: packages.count)
        var visitedCount = 0
        for package in packages {
            if package.kind == 1 && validation != .packageDiagnosis {
                try require(hasBase || package.flags & 1 == 1, L10n.text("Update ohne Basis benötigt das Standalone-Flag."))
            }
            var stack: [(Int, Int)] = [(package.root, 0)]
            while let (index, depth) = stack.popLast() {
                try context.check()
                try require(depth <= 256, L10n.text("Verzeichnisstruktur ist tiefer als 256 Ebenen."))
                try require(nodePackages[index] == -1, L10n.text("Zyklus oder mehrfach referenziertes Verzeichnis."))
                nodePackages[index] = package.id
                visitedCount += 1
                let directory = directories[index]
                try safeName(directory.name, allowEmpty: index == package.root)
                var previous: String.UTF8View?
                var firstFile: Int?
                var foldersFirst = true
                var needsMerge = false
                for (slot, child) in directory.children.enumerated() {
                    if child >= directories.count {
                        if firstFile == nil { firstFile = slot }
                    } else if firstFile != nil { foldersFirst = false }
                    let name = child < directories.count ? directories[child].name : files[child - directories.count].name
                    let bytes = name.utf8
                    if let previous, !previous.lexicographicallyPrecedes(bytes) {
                        if previous.elementsEqual(bytes) { throw NUPError(L10n.text("Doppelte Dateinamen im Verzeichnis.")) }
                        // Only the transition between two ordered runs may be inverted.
                        try require(validation != .strict && hasCanonicalLayout && firstFile == slot,
                                    L10n.text("Kindknoten sind nicht nach UTF-8 sortiert."))
                        needsMerge = true
                    }
                    previous = bytes
                    nodeParents[child] = index
                    if child < directories.count { stack.append((child, depth + 1)) }
                    else {
                        try require(nodePackages[child] == -1, L10n.text("Mehrfach referenzierter Dateiknoten."))
                        nodePackages[child] = package.id
                        let file = files[child - directories.count]
                        compression.include(file)
                        packageCompressions[package.id].include(file)
                        visitedCount += 1
                    }
                }
                if needsMerge, let split = firstFile {
                    try require(foldersFirst, L10n.text("Kindknoten sind nicht nach UTF-8 sortiert."))
                    directories[index].children = try mergeChildren(directory.children, split: split, context: context)
                    orderRepairs.append(index)
                }
            }
            for content in [package.exefs, package.romfs].compactMap({ $0 }) {
                try require(nodePackages[content] == package.id && content != package.root, L10n.text("Content-Verzeichnis liegt außerhalb des Pakets."))
            }
        }
        try require(visitedCount == nodePackages.count, L10n.text("Nicht erreichbare Knoten im Inhaltsverzeichnis."))
    }

    /// Merge the directory and file runs without comparing localized or folded names.
    private func mergeChildren(_ children: [Int], split: Int, context: JobContext) throws -> [Int] {
        var merged: [Int] = []
        merged.reserveCapacity(children.count)
        var left = 0, right = split
        while left < split && right < children.count {
            if merged.count % 4096 == 0 { try context.check() }
            let a = directories[children[left]].name.utf8
            let b = files[children[right] - directories.count].name.utf8
            try require(!a.elementsEqual(b), L10n.text("Doppelte Dateinamen im Verzeichnis."))
            if a.lexicographicallyPrecedes(b) { merged.append(children[left]); left += 1 }
            else { merged.append(children[right]); right += 1 }
        }
        merged.append(contentsOf: children[left..<split])
        merged.append(contentsOf: children[right...])
        return merged
    }

    /// Patch only existing child slots. Preserve padding, pool spellings and all offsets.
    func orderedTOC(context: JobContext) throws -> Data {
        var result = layoutTOC
        let directoryStart = 48 + packages.count * 64
        let childStart = directoryStart + directories.count * 24 + files.count * 80
        for id in orderRepairs {
            let first = try integer(toc.uint(directoryStart + id * 24 + 8, 4))
            for (slot, node) in directories[id].children.enumerated() {
                if slot % 4096 == 0 { try context.check() }
                result.put(UInt64(node), at: childStart + (first + slot) * 4, width: 4)
            }
        }
        return result
    }

    private func validateRegions(context: JobContext) throws {
        struct Region { let offset: UInt64; let size: UInt64; let file: Int? }
        var regions: [Region] = []
        regions.reserveCapacity(files.count + packages.count)
        for index in files.indices where files[index].storedSize > 0 {
            try context.check()
            regions.append(Region(offset: files[index].offset, size: files[index].storedSize, file: index))
        }
        regions += packages.filter { $0.metaSize > 0 }.map {
            Region(offset: $0.metaOffset, size: UInt64($0.metaSize), file: nil)
        }
        regions.sort { $0.offset == $1.offset ? $0.size < $1.size : $0.offset < $1.offset }
        var last: Region?
        for region in regions {
            try context.check()
            if let previous = last, previous.offset + previous.size > region.offset {
                guard previous.offset == region.offset, previous.size == region.size,
                      let a = previous.file, let b = region.file,
                      files[a].size == files[b].size, files[a].codec == files[b].codec,
                      files[a].hash == files[b].hash else {
                    throw NUPError(L10n.text("Überlappende Datenbereiche oder widersprüchliche Deduplizierung."))
                }
            }
            last = region
        }
    }

    func owns(node: Int, package: Int) -> Bool {
        packages.indices.contains(package) && nodePackages.indices.contains(node) && nodePackages[node] == package
    }

    func packageForNode(_ node: Int) -> Int? {
        guard nodePackages.indices.contains(node), nodePackages[node] >= 0 else { return nil }
        return nodePackages[node]
    }

    /// File edits keep directory IDs and their parents intact.
    func packageRootChild(containing node: Int, package: Int) -> Int? {
        guard owns(node: node, package: package), node != packages[package].root else { return nil }
        var child = node
        while nodeParents[child] != packages[package].root { child = nodeParents[child] }
        return child
    }

    /// Only climb new branches. The tree already has validated ownership,
    /// parent pointers and depth limits, even for read-only archives.
    func extractionAncestors(of selection: Set<Int>, package: Int, context: JobContext) throws -> Set<Int> {
        try require(!selection.isEmpty && packages.indices.contains(package), L10n.text("Keine gültige Auswahl."))
        let root = packages[package].root
        var parents = Set<Int>()
        for node in selection {
            try context.check()
            try require(node != root && owns(node: node, package: package), L10n.text("Keine gültige Auswahl."))
            var current = nodeParents[node]
            while current != root && parents.insert(current).inserted { current = nodeParents[current] }
        }
        return parents
    }

    /// Validation builds parent/owner tables once, off the UI thread. Lookups
    /// then follow at most 256 parents instead of walking every file again.
    func fileLocation(node: Int, package: Int) -> ArchiveFileLocation? {
        guard owns(node: node, package: package) else { return nil }
        let directory = node < directories.count ? node : nodeParents[node]
        var current = directory, components: [String] = []
        while current != packages[package].root {
            components.append(directories[current].name)
            current = nodeParents[current]
        }
        return ArchiveFileLocation(directory: directory, path: "/" + components.reversed().joined(separator: "/"))
    }

    func browserNodes(package index: Int) -> [BrowserNode] {
        browserCache.nodes(package: packages[index].root) { buildBrowserNodes(package: index) }
    }

    private func buildBrowserNodes(package index: Int) -> [BrowserNode] {
        func node(_ id: Int) -> BrowserNode {
            if id < directories.count {
                let dir = directories[id]
                return BrowserNode(id: id, name: dir.name, children: dir.children.map(node))
            }
            let file = files[id - directories.count]
            return BrowserNode(id: id, name: file.name, size: file.size, storedSize: file.storedSize, codec: file.codec)
        }
        return directories[packages[index].root].children.map(node)
    }

    /// SMB servers may assign the final modification time only on close.
    /// Call after commit or completed rollback, never while a journal is pending.
    func finishingWrite(_ writer: FileHandle) throws -> NUPArchive {
        var volume = statfs()
        let local = fstatfs(writer.fileDescriptor, &volume) == 0 && volume.f_flags & UInt32(MNT_LOCAL) != 0
        try writer.close()
        if local { return self }
        let fresh = try NUPArchive(url: url, recoverPendingMetadata: false)
        try require(fresh.revision.device == revision.device && fresh.revision.inode == revision.inode &&
                    fresh.header == header && fresh.toc == toc &&
                    zip(fresh.packages, packages).allSatisfy { $0.metadata == $1.metadata },
                    L10n.text("Container wurde seit dem Öffnen verändert. Bitte erneut öffnen."))
        try fresh.revision.requireCurrent(at: url)
        return fresh
    }

    func verify(deep: Bool, context: JobContext) throws {
        // A read-only verification (also used by Finder extraction) must
        // never apply or discard a pending edit on the user's original.
        try ArchiveContentJournal.requireNoPendingChanges(at: url)
        let current = try NUPArchive(url: url, context: context, recoverPendingMetadata: false,
                                    validation: hasCanonicalUUID && hasCanonicalLayout && orderRepairs.isEmpty ? .strict : .browsing)
        try require(current.header == header && current.toc == toc, L10n.text("Container wurde seit dem Öffnen verändert. Bitte erneut öffnen."))
        guard deep else { return }
        let input = try regularFile(url)
        defer { try? input.close() }
        for (index, file) in files.enumerated() {
            try context.report(Double(index) / Double(max(1, files.count)), .localized("Prüfe \(String(describing: file.name))"))
            try StreamCodec.consume(file, input: input, context: context)
        }
        try context.report(1, .localized("Alle \(String(describing: files.count)) Dateien geprüft."))
    }
}
