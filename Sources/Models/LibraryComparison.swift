import Foundation

/// Compare only the already loaded catalog. A package match is not proof that
/// two files have identical bytes. Ambiguous titles never become copy jobs.
struct LibraryComparison: Sendable {
    enum Difference: String, CaseIterable, Sendable {
        case missing, destinationOnly, newerSource, newerDestination, version, packages, matching, ambiguous, unknown

        func label(_ language: AppLanguage) -> String {
            switch self {
            case .missing: language.text("Fehlt im Ziel")
            case .destinationOnly: language.text("Nur im Ziel")
            case .newerSource: language.text("Quelle neuer")
            case .newerDestination: language.text("Ziel neuer")
            case .version: language.text("Version abweichend")
            case .packages: language.text("Andere Pakete")
            case .matching: language.text("Paketstände gleich")
            case .ambiguous: language.text("Mehrere NUPs")
            case .unknown: language.text("Nicht vergleichbar")
            }
        }
    }

    struct File: Sendable, Identifiable {
        let entry: LibraryEntry
        let item: LibraryItemMetadata?
        var id: URL { entry.url }
        var titleID: UInt64? {
            guard let item, item.notice == nil, let id = item.titleID, id != 0 else { return nil }
            return id
        }

        var complete: Bool {
            guard titleID != nil, let item, let packages = item.packages, !packages.isEmpty,
                  packages.allSatisfy({ $0.titleID != 0 }),
                  packages.filter({ $0.kind == 2 }).count == item.dlcCount else { return false }
            if let header = item.archiveHeader {
                return header.count == 128 && (try? header.uint(72, 4)) == UInt64(packages.count)
            }
            return packages.count < LibraryPackageSummary.limit
        }
    }

    struct Row: Identifiable, Sendable {
        let id: URL
        let title: String
        let source: [File]
        let destination: [File]
        let difference: Difference
        let dlcDiffers: Bool
        let nameConflict: Bool
        let copy: LibraryCopy.Item?

        var titleID: UInt64? { (source.first ?? destination.first)?.titleID }
    }

    let source: URL
    let destination: URL
    let rows: [Row]
    let unavailable: Bool
    let incomplete: Bool
    let overlapping: Bool
    let networkDestination: Bool
    let snapshotID: UUID

    private static func ordered(_ packages: [LibraryPackageSummary]) -> [LibraryPackageSummary] {
        packages.sorted {
            if $0.kind != $1.kind { return $0.kind < $1.kind }
            if $0.titleID != $1.titleID { return $0.titleID < $1.titleID }
            return $0.version < $1.version
        }
    }

    private static func compare(_ left: [File], _ right: [File]) -> (Difference, Bool) {
        guard left.count <= 1, right.count <= 1 else { return (.ambiguous, false) }
        guard (left.first ?? right.first)?.titleID != nil else { return (.unknown, false) }
        guard let a = left.first else { return (.destinationOnly, false) }
        guard let b = right.first else { return (.missing, false) }
        guard a.complete, b.complete, let x = a.item, let y = b.item,
              let p = x.packages, let q = y.packages else { return (.unknown, false) }
        let one = ordered(p), two = ordered(q)
        let dlcs = one.filter { $0.kind == 2 || $0.kind == 3 } != two.filter { $0.kind == 2 || $0.kind == 3 }
        if let v = x.internalVersion, let w = y.internalVersion, v != w,
           x.includesGame && y.includesGame {
            return (v > w ? .newerSource : .newerDestination, dlcs)
        }
        if x.displayVersion != y.displayVersion {
            if let v = x.displayVersion, let w = y.displayVersion,
               [v, w].allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isNumber || $0 == "." } }) {
                let order = v.compare(w, options: .numeric)
                if order != .orderedSame { return (order == .orderedDescending ? .newerSource : .newerDestination, dlcs) }
            }
            return (.version, dlcs)
        }
        return (one == two ? .matching : .packages, dlcs)
    }

    init(snapshot: LibrarySnapshot, metadata: [URL: LibraryItemMetadata], source: URL, destination: URL) {
        self.source = source
        self.destination = destination
        networkDestination = snapshot.networkFolders.contains(destination)
        snapshotID = snapshot.id
        let roots = [source, destination]
        let overlapping = source.path == destination.path || LibrarySnapshot.contains(source, in: destination)
            || LibrarySnapshot.contains(destination, in: source)
        self.overlapping = overlapping
        let unavailable = roots.contains { root in
            !snapshot.folders.contains(root) || snapshot.offlineFolders.contains {
                root == $0 || LibrarySnapshot.contains($0, in: root)
            }
        }
        self.unavailable = unavailable
        var left = [UInt64: [File]](), right = [UInt64: [File]]()
        var unknown = [([File], [File])]()
        var occupied = Set<String>()
        var incomplete = snapshot.warnings.contains { warning in roots.contains { warning.hasPrefix($0.path + " · ") } }
        for entry in snapshot.entries {
            if Task.isCancelled { break }
            let from = LibrarySnapshot.contains(entry.url, in: source)
            let to = LibrarySnapshot.contains(entry.url, in: destination)
            guard from || to else { continue }
            let file = File(entry: entry, item: metadata[entry.url])
            if entry.isOffline || file.item == nil { incomplete = true }
            if to {
                occupied.insert(entry.url.path.lowercased())
                if file.titleID == nil || file.item?.revision == nil { incomplete = true }
            }
            if let id = file.titleID {
                if from { left[id, default: []].append(file) }
                if to { right[id, default: []].append(file) }
            } else {
                unknown.append((from ? [file] : [], to ? [file] : []))
            }
        }
        self.incomplete = incomplete
        let enabled = !unavailable && !overlapping && !incomplete
        let pairs = Set(left.keys).union(right.keys).map { (left[$0] ?? [], right[$0] ?? []) } + unknown
        var names = [String: Int]()
        for (a, b) in pairs where a.count == 1 && b.isEmpty {
            names[a[0].entry.name.lowercased(), default: 0] += 1
        }
        var results = [Row]()
        for (a, b) in pairs {
            if Task.isCancelled { break }
            guard let file = a.first ?? b.first else { continue }
            let (difference, dlcs) = Self.compare(a, b)
            let entry = file.entry
            var copy: LibraryCopy.Item?
            let conflict = difference == .missing && (names[entry.name.lowercased()] != 1 ||
                occupied.contains(destination.appendingPathComponent(entry.name, isDirectory: false).path.lowercased()))
            if enabled, difference == .missing, !conflict,
               let revision = file.item?.revision, revision.size > 0, let header = file.item?.archiveHeader,
               header.count == 128 {
                copy = LibraryCopy.Item(entry: entry, revision: revision, header: header)
            }
            results.append(Row(id: file.id, title: file.item?.title ?? entry.name, source: a, destination: b,
                               difference: difference, dlcDiffers: dlcs, nameConflict: conflict, copy: copy))
        }
        rows = results.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id.path < $1.id.path : order == .orderedAscending
        }
    }
}
