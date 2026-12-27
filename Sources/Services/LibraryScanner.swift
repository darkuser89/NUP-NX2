import Foundation

enum LibraryScanner {
    // Use the resolved root spelling even for a deleted/missing last
    // component. The last component must never resolve a symlink.
    static func fileURL(_ url: URL) -> URL {
        url.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(url.lastPathComponent, isDirectory: false)
    }

    /// Keep disconnected roots in the configuration. Include a file only once
    /// even if a previously separate folder is now nested in another root.
    static func scanFolders(_ urls: [URL], cache: LibraryDiskCache? = nil, allowOffline: Bool = false,
                            context: JobContext = JobContext(), slow: (URL) -> Void = { _ in }) throws -> LibrarySnapshot {
        var roots: [URL] = [], warnings: [String] = [], entries: [LibraryEntry] = []
        var seen = Set<URL>()
        var offline = Set<URL>(), network = Set<URL>()
        var firstError: Error?
        var complete = [URL]()
        var successes = 0
        for url in urls {
            try context.check()
            let start = ProcessInfo.processInfo.systemUptime
            defer {
                let duration = ProcessInfo.processInfo.systemUptime - start
                NASDiagnostics.report(.scan, seconds: duration)
                if duration >= 10 { slow(url) }
            }
            // Foundation drops the directory hint when a mount disappears.
            // Preserve the URL identity used by filters and folder observers.
            let root = URL(fileURLWithPath: url.standardizedFileURL.resolvingSymlinksInPath().path,
                           isDirectory: true)
            guard !roots.contains(where: { $0.path == root.path }) else { continue }
            roots.append(root)
            if complete.contains(where: { LibrarySnapshot.contains(root, in: $0) }) { continue }
            do {
                try context.check()
                let part = try scan(root, context: context)
                if (try? root.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) != true {
                    network.insert(root)
                }
                successes += 1
                if part.warnings.isEmpty { complete.append(root) }
                warnings += part.warnings.map { root.path + " · " + $0 }
                entries += part.entries.filter { seen.insert($0.url).inserted }
            } catch is CancellationError { throw CancellationError() }
            catch {
                offline.insert(root)
                if firstError == nil { firstError = error }
                warnings.append(root.path + " · " + error.localizedDescription)
            }
        }
        try context.check()
        for root in roots where offline.contains(root) {
            try context.check()
            if let cached = cache?.inventory(root) {
                entries += cached.filter { seen.insert($0.url).inserted }
            }
        }
        if !allowOffline, successes == 0, entries.isEmpty, let firstError { throw firstError }
        guard let first = roots.first else { throw NUPError(L10n.text("Bitte einen regulären Ordner auswählen.")) }
        if roots.count > 1 || !offline.isEmpty {
            entries.sort {
                let order = $0.relativePath.localizedStandardCompare($1.relativePath)
                return order == .orderedSame ? $0.url.path < $1.url.path : order == .orderedAscending
            }
        }
        return LibrarySnapshot(folder: first, entries: entries, warnings: warnings, additionalFolders: Array(roots.dropFirst()),
                               offlineFolders: offline, networkFolders: network)
    }

    /// A file arriving on an SSD should not wake a sleeping NAS. Keep the
    /// other roots and their cached rows unchanged for a scoped refresh.
    static func refresh(_ previous: LibrarySnapshot, only changed: Set<URL>,
                        cache: LibraryDiskCache?, context: JobContext, slow: (URL) -> Void = { _ in }) throws -> LibrarySnapshot {
        let folders = previous.folders
        let targets = folders.filter(changed.contains)
        let other = folders.filter { !changed.contains($0) }
        let overlap = targets.contains { target in
            other.contains { LibrarySnapshot.contains(target, in: $0) || LibrarySnapshot.contains($0, in: target) }
        }
        guard !targets.isEmpty else { return previous }
        guard !other.isEmpty, !overlap else { return try scanFolders(folders, cache: cache, context: context, slow: slow) }
        // A missing target must not cause a second pass across unrelated shares.
        let part = try scanFolders(targets, cache: cache, allowOffline: true, context: context, slow: slow)
        guard part.folders == targets else { return try scanFolders(folders, cache: cache, context: context, slow: slow) }
        var entries = previous.entries.filter { entry in
            !targets.contains { LibrarySnapshot.contains(entry.url, in: $0) }
        }
        entries.append(contentsOf: part.entries)
        try context.check()
        entries.sort {
            let order = $0.relativePath.localizedStandardCompare($1.relativePath)
            return order == .orderedSame ? $0.url.path < $1.url.path : order == .orderedAscending
        }
        let warnings = previous.warnings.filter { warning in
            !targets.contains { warning.hasPrefix($0.path + " · ") }
        } + part.warnings
        return LibrarySnapshot(folder: previous.folder, entries: entries, warnings: warnings,
            additionalFolders: previous.additionalFolders,
            offlineFolders: previous.offlineFolders.subtracting(changed).union(part.offlineFolders),
            networkFolders: previous.networkFolders.subtracting(changed).union(part.networkFolders))
    }

    /// Enumerates filenames and cached filesystem attributes. Never opens NUP contents.
    static func scan(_ folder: URL, context: JobContext = JobContext()) throws -> LibrarySnapshot {
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        let rootValues = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        try require(rootValues.isDirectory == true && rootValues.isSymbolicLink != true,
                    L10n.text("Bitte einen regulären Ordner auswählen."))
        var warnings: [String] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
            options: [], errorHandler: { url, error in
                warnings.append("\(url.lastPathComponent): \(error.localizedDescription)")
                return true
            }) else { throw NUPError(L10n.text("Der Ordner konnte nicht gelesen werden.")) }
        var entries: [LibraryEntry] = []
        var checked = 0
        for case let url as URL in enumerator {
            try context.check()
            checked += 1
            if checked % 128 == 0 {
                try context.report(0, .localized("\(String(describing: entries.count)) NUPs gefunden · \(String(describing: checked)) Einträge durchsucht"))
            }
            // FileManager does not follow symlink directories; skip symlink files too.
            guard url.pathExtension.lowercased() == "nup" else { continue }
            do {
                let values = try url.resourceValues(forKeys: Set(keys))
                guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                // The enumerator may canonicalize /var to /private/var. Use its depth,
                // rather than subtracting string prefixes with different spellings.
                let path = url.pathComponents.suffix(enumerator.level).joined(separator: "/")
                // Derive the same URL used by Finder actions, the cache and
                // reservations without resolving every network path again.
                let item = root.appendingPathComponent(path, isDirectory: false)
                entries.append(LibraryEntry(url: item, relativePath: path,
                    size: values.fileSize.map(Int64.init), modified: values.contentModificationDate,
                    searchKey: LibrarySnapshot.searchKey(path)))
            } catch { warnings.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        try context.check()
        entries.sort {
            let order = $0.relativePath.localizedStandardCompare($1.relativePath)
            return order == .orderedSame ? $0.relativePath < $1.relativePath : order == .orderedAscending
        }
        try context.check()
        return LibrarySnapshot(folder: root, entries: entries, warnings: warnings)
    }
}
