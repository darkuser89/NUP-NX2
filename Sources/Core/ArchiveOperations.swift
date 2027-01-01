import Foundation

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

    func extract(package: Int, selection: Set<Int>, destination: URL, context: JobContext) throws {
        let parents = try extractionAncestors(of: selection, package: package, context: context)
        try extract(roots: [(packages[package].root, [])], destination: destination, context: context,
                    selection: selection, parents: parents)
    }

    private func extract(roots: [(Int, [String])], destination: URL, context: JobContext,
                         selection: Set<Int>? = nil, parents: Set<Int> = []) throws {
        try requireNewDestination(destination)
        try verify(deep: false, context: context)
        // Walk the immutable tree twice. Retain one path and one cursor per
        // level instead of a separate full path for every file in a large dump.
        func walk(preflight: Bool, visit: (Int, [String]) throws -> Void) throws {
            func name(_ node: Int) -> String {
                node < directories.count ? directories[node].name : files[node - directories.count].name
            }
            for (root, base) in roots {
                try context.check()
                var path = base
                if !base.isEmpty { try visit(root, path) }
                var stack = [(directory: root, next: 0, whole: selection == nil)]
                while let frame = stack.popLast() {
                    try context.check()
                    let children = directories[frame.directory].children
                    if preflight && frame.next == 0 {
                        // Sibling names must be distinct even on a volume with
                        // case folding. Excluded branches cannot collide.
                        var keys = Set<String>()
                        for child in children where frame.whole || parents.contains(child) || selection?.contains(child) == true {
                            try context.check()
                            let component = name(child)
                            try safeName(component)
                            let key = component.precomposedStringWithCanonicalMapping.lowercased()
                            try require(keys.insert(key).inserted, L10n.text("Dateinamen kollidieren auf macOS: \(String(describing: (path + [component]).joined(separator: "/")))"))
                        }
                    }
                    guard frame.next < children.count else {
                        if !stack.isEmpty { path.removeLast() }
                        continue
                    }
                    stack.append((frame.directory, frame.next + 1, frame.whole))
                    let child = children[frame.next]
                    let whole = frame.whole || selection?.contains(child) == true
                    guard whole || parents.contains(child) else { continue }
                    path.append(name(child))
                    try visit(child, path)
                    if child < directories.count { stack.append((child, 0, whole)) }
                    else { path.removeLast() }
                }
            }
        }
        var total = 0.0
        var required: UInt64 = 0
        try walk(preflight: true) { node, _ in
            let bytes = node < directories.count ? 0 : files[node - directories.count].size
            try bounded(required, bytes, by: UInt64(Int64.max))
            required += bytes
            total += Double(max(1, bytes))
        }
        let stage = try StagedOutput(target: destination, prefix: "extract", folder: true, required: required, context: context)
        let revision = try self.revision.revalidated(at: url, context: context, verifyPayload: false)
        let input = try regularFile(url)
        defer { try? input.close() }
        try require(FileRevision(handle: input) == revision, L10n.text("Container wurde seit dem Öffnen verändert. Bitte erneut öffnen."))
        var completed = 0.0
        try walk(preflight: false) { node, parts in
            let message = AppMessage.localized("Entpacke \(String(describing: parts.joined(separator: "/")))")
            try context.report(completed / total, message)
            if node < directories.count {
                try stage.makeDirectory(parts[...])
                completed += 1
            } else {
                let file = files[node - directories.count]
                try stage.writeFile(parts, expectedSize: file.size, expectedHash: file.hash) { output in
                    try StreamCodec.consume(file, input: input, context: context) {
                        try context.write($0, to: output)
                        completed += Double($0.count)
                        if completed < total { try context.report(completed / total, message) }
                    }
                }
                if file.size == 0 { completed += 1 }
            }
        }
        let checked = try revision.revalidated(at: url, context: context)
        try stage.publish { try checked.requireCurrent(at: url) }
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
            try require(sourceRevision == revision || sourceRevision.differsOnlyInChangeTime(from: revision) ||
                        (revision.smbContentID != nil && sourceRevision.isSMBRefreshCandidate(from: revision)),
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
            let updated = try MetadataTransaction.update(archive: self, package: index, metadata: meta, context: context)
            context.history?.edited(self, updated, files: false)
            return
        }
        // Keep content offsets intact but discard previous metadata blocks.
        let dataEnd = files.reduce(blobOffset) { max($0, $1.offset + $1.storedSize) }
        var required = dataEnd
        for record in records {
            let block = try MetadataCodec.serialize(record.metadata)
            try require(block.count <= MetadataTransaction.metadataLimit, L10n.text("Metadaten überschreiten das Paketlimit."))
            try bounded(required, UInt64(block.count), by: UInt64(Int64.max))
            required += UInt64(block.count)
        }
        try ArchiveContentJournal.requireNoPendingChanges(at: destination)
        let stage = try StagedOutput(target: destination, prefix: "edit", required: required, context: context)
        let output = stage.handle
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
        try stage.finishWriting()
        let verified = try NUPArchive(url: stage.url, context: context, recoverPendingMetadata: false)
        try stage.publish {
            try ArchiveContentJournal.requireNoPendingChanges(at: destination)
            try sourceRevision.requireCurrent(at: url)
            try verified.revision.requireCurrent(at: stage.url)
        }
        try? context.report(1, .localized("Metadaten als neue NUP-Datei gespeichert."))
    }
}
