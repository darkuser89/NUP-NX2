import Foundation
import Darwin

extension NUPArchive {
    /// Keep package namespaces separate, even when base and update contain the same paths.
    func extractAll(destination: URL, context: JobContext) throws {
        var occurrences: [String: Int] = [:]
        let roots = try packages.map { package -> (Int, [String]) in
            try context.check()
            let version = String(package.version)
            var path: [String]
            switch package.kind {
            case 0: path = ["base"]
            case 1: path = ["updates", version]
            case 2: path = ["dlc", package.titleIDString]
            case 3: path = ["dlc-updates", package.titleIDString, version]
            default: path = ["system", package.titleIDString, version]
            }
            let key = path.joined(separator: "/")
            let occurrence = occurrences[key, default: 0]
            occurrences[key] = occurrence + 1
            if package.kind == 2 { path.append(String(occurrence)) }
            else if occurrence > 0 { path[path.count - 1] += "-\(occurrence + 1)" }
            return (package.root, path)
        }
        try extract(roots: roots, destination: destination, context: context)
    }

    func extract(package index: Int, subtree: String?, destination: URL, context: JobContext) throws {
        try require(packages.indices.contains(index), L10n.text("Paket existiert nicht."))
        var root = packages[index].root
        if let subtree {
            let content = subtree == "exefs" ? packages[index].exefs : (subtree == "romfs" ? packages[index].romfs : nil)
            guard let selected = content else { throw NUPError(L10n.text("Teilbaum \(String(describing: subtree)) fehlt im ausgewählten Paket.")) }
            root = selected
        }
        try extract(roots: [(root, [])], destination: destination, context: context)
    }

    private func extract(roots: [(Int, [String])], destination: URL, context: JobContext) throws {
        try requireNewDestination(destination)
        try verify(deep: false, context: context)
        var planned: [(Int, [String])] = []
        var stack = Array(roots.reversed())
        var total = 0.0
        var collisionKeys = Set<String>()
        while let (node, path) = stack.popLast() {
            try context.check()
            if !path.isEmpty {
                // Conservative on all volumes: refuse case/Unicode collisions before writing.
                let key = path.map { $0.precomposedStringWithCanonicalMapping.lowercased() }.joined(separator: "/")
                try require(collisionKeys.insert(key).inserted, L10n.text("Dateinamen kollidieren auf macOS: \(String(describing: path.joined(separator: "/")))"))
                planned.append((node, path))
                total += node < directories.count ? 1 : Double(max(1, files[node - directories.count].size))
            }
            if node < directories.count {
                for child in directories[node].children.reversed() {
                    let name = child < directories.count ? directories[child].name : files[child - directories.count].name
                    try safeName(name)
                    stack.append((child, path + [name]))
                }
            }
        }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".nup-extract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temporary) }
        let input = try regularFile(url)
        defer { try? input.close() }
        try require(FileRevision(handle: input) == revision, L10n.text("Container wurde seit dem Öffnen verändert. Bitte erneut öffnen."))
        let packageRoots = Set(roots.map { $0.0 })
        var completed = 0.0
        for (node, parts) in planned {
            let target = parts.reduce(temporary) { $0.appendingPathComponent($1) }
            let message = AppMessage.localized("Entpacke \(String(describing: parts.joined(separator: "/")))")
            try context.report(completed / total, message)
            if node < directories.count {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: packageRoots.contains(node))
                completed += 1
            } else {
                let descriptor = Darwin.open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                try require(descriptor >= 0, L10n.text("Zieldatei kann nicht angelegt werden."))
                let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                defer { try? output.close() }
                let file = files[node - directories.count]
                try StreamCodec.consume(file, input: input, context: context) {
                    try context.write($0, to: output)
                    completed += Double($0.count)
                    if completed < total { try context.report(completed / total, message) }
                }
                if file.size == 0 { completed += 1 }
                try output.synchronize()
            }
        }
        try context.check()
        try revision.requireCurrent(at: url)
        try publishDirectory(temporary, to: destination)
        try? context.report(1, .localized("Entpacken abgeschlossen. Alle geschriebenen Dateien wurden per SHA-256 geprüft."))
    }

    func saveMetadata(package index: Int, changes: MetadataEdit, profile: MetadataProfile,
                      destination: URL, replacingOriginal: Bool = false, context: JobContext) throws {
        try require(permitsEditing, L10n.text("Ein Diagnose-Snapshot darf nicht zur normalen Metadatenbearbeitung verwendet werden."))
        if !replacingOriginal { try requireNewDestination(destination) }
        let input = try regularFile(url)
        defer { try? input.close() }
        let sourceRevision = try FileRevision(handle: input)
        if replacingOriginal {
            try require(destination.standardizedFileURL == url.standardizedFileURL,
                        L10n.text("Nur die geöffnete Originaldatei darf mit dieser Aktion ersetzt werden."))
            // MetadataTransaction validates attribute-only differences under its lock.
            try require(sourceRevision == revision || sourceRevision.differsOnlyInChangeTime(from: revision),
                        L10n.text("Die Originaldatei wurde seit dem Öffnen verändert. Bitte erneut öffnen."))
        }
        try verify(deep: false, context: context)
        try require(packages.indices.contains(index), L10n.text("Paket existiert nicht."))
        var records = packages
        var meta = records[index].metadata
        for (type, text) in [(UInt16(5), changes.name), (6, changes.publisher), (4, changes.displayVersion)] {
            meta[profile.type(type)] = text.isEmpty ? nil : Data(text.utf8)
        }
        if changes.removeIcon { meta.removeValue(forKey: profile.type(3)) }
        else if let icon = changes.icon { meta[profile.type(3)] = icon }
        meta[profile.type(9)] = changes.localizedTitles.isEmpty ? nil : try MetadataCodec.localizedData(changes.localizedTitles.mapValues { Data($0.utf8) })
        meta[profile.type(10)] = changes.localizedIcons.isEmpty ? nil : try MetadataCodec.localizedData(changes.localizedIcons)
        records[index].metadata = meta
        if replacingOriginal {
            try MetadataTransaction.update(archive: self, package: index, metadata: meta, context: context)
            return
        }
        // Keep content offsets intact but discard previous metadata blocks.
        let dataEnd = files.reduce(blobOffset) { max($0, $1.offset + $1.storedSize) }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".nup-edit-\(UUID().uuidString).partial")
        try require(FileManager.default.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]),
                    L10n.text("Temporäre Datei kann nicht angelegt werden."))
        defer { try? FileManager.default.removeItem(at: temporary) }
        let output = try FileHandle(forWritingTo: temporary)
        defer { try? output.close() }
        var copied: UInt64 = 0
        while copied < dataEnd {
            try context.report(Double(copied) / Double(max(1, dataEnd)), .localized("Kopiere Containerinhalt …"))
            try autoreleasepool {
                let data = try readExactly(input, Int(min(UInt64(StreamCodec.chunkSize), dataEnd - copied)))
                try context.network?.charge(input, count: data.count, context: context)
                try context.write(data, to: output); copied += UInt64(data.count)
            }
        }
        var newTOC = toc
        for number in records.indices {
            let block = try MetadataCodec.serialize(records[number].metadata)
            try require(block.count <= 64 * 1024 * 1024, L10n.text("Metadaten überschreiten das Paketlimit."))
            records[number].metaOffset = block.isEmpty ? 0 : try output.offset()
            records[number].metaSize = block.count
            try output.write(contentsOf: block)
            NUPWriter.putPackage(records[number], into: &newTOC, at: 48 + number * 64)
        }
        var newHeader = header
        newHeader.put(try output.offset(), at: 64, width: 8)
        newHeader.put(newTOC.sha256, at: 24)
        try output.seek(toOffset: 0)
        try output.write(contentsOf: newHeader)
        try output.seek(toOffset: newHeader.uint(8, 8))
        try output.write(contentsOf: newTOC)
        try output.synchronize()
        _ = try NUPArchive(url: temporary, context: context)
        try sourceRevision.requireCurrent(at: url)
        try context.check()
        try publishFile(temporary, to: destination)
        try? context.report(1, .localized("Metadaten als neue NUP-Datei gespeichert."))
    }
}
