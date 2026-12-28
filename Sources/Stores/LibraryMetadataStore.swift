import AppKit
import Combine

@MainActor
final class LibraryMetadataStore: ObservableObject {
    @Published private(set) var revision = 0
    @Published private(set) var completed = 0
    @Published private(set) var loading = false
    private(set) var items: [URL: LibraryItemMetadata] = [:]
    private(set) var generation = UUID()
    private let covers = NSCache<NSURL, NSImage>()
    let location: LibraryDiskCache.Location
    private let loader: LibraryMetadataLoader
    private final class RemoteReader {
        weak var value: LibraryMetadataLoader?
        init(_ value: LibraryMetadataLoader) { self.value = value }
    }
    private var remoteReaders: [URL: RemoteReader] = [:]

    // Reuse an in-flight lane when an unrelated volume publishes new rows.
    // Cancellation can't interrupt a system call already inside SMB.
    private func reader(for root: URL?) -> LibraryMetadataLoader {
        guard let root else { return loader }
        if let active = remoteReaders[root]?.value { return active }
        let active = LibraryMetadataLoader(cache: location.connect())
        remoteReaders[root] = RemoteReader(active)
        return active
    }
    private var snapshot: LibrarySnapshot?
    private var tasks = [Task<Void, Never>]()
    private var inventoryTask: Task<Void, Never>?
    private var remaining = 0
    var manualFolders = Set<URL>()
    private var requested = Set<URL>()
    private var context = JobContext()
    private var suspended = false
    private var waiting = [CheckedContinuation<Void, Never>]()

    // Suspend between files without tying up an executor thread or holding
    // a file descriptor open for the duration of a foreground job.
    func setSuspended(_ value: Bool) {
        suspended = value
        if !value { resumeWaiters() }
    }

    private func resumeWaiters() {
        let pending = waiting
        waiting.removeAll()
        for waiter in pending { waiter.resume() }
    }

    private func waitForAccess(_ job: JobContext) async {
        while suspended && job === context && !Task.isCancelled && (try? job.check()) != nil {
            await withCheckedContinuation { waiting.append($0) }
        }
    }
    private var artworkRequests = Set<URL>()
    private var entryRevisions: [URL: UUID] = [:]

    init(defaults: UserDefaults, cacheURL: URL? = nil) {
        let location = LibraryDiskCache.Location(defaults: defaults, url: cacheURL)
        self.location = location
        loader = location.shared ? LibraryMetadataLoader.shared : LibraryMetadataLoader(cache: location.connect())
        // Old profile preferences must never affect the specification-only app.
        defaults.removeObject(forKey: "libraryMetadataPolicy")
        covers.totalCostLimit = 32 * 1024 * 1024
        covers.countLimit = 512
    }

    func cancel() {
        context.cancel()
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        resumeWaiters()
        loading = false
    }

    func reset() {
        cancel()
        inventoryTask = nil
        generation = UUID()
        snapshot = nil
        items.removeAll()
        covers.removeAllObjects()
        artworkRequests.removeAll()
        requested.removeAll()
        entryRevisions.removeAll()
        completed = 0
        revision += 1
    }

    @discardableResult private func saveInventory(_ catalog: LibrarySnapshot) -> Task<Void, Never> {
        let task = Task { [loader] in await loader.remember(catalog) }
        inventoryTask = task
        return task
    }

    func firstSeen(in catalog: LibrarySnapshot) async -> [URL: Date] {
        await inventoryTask?.value
        guard !Task.isCancelled else { return [:] }
        let worker = Task.detached(priority: .utility) { [location] in
            location.connect().firstSeen(in: catalog)
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }

    func load(_ snapshot: LibrarySnapshot, incremental: Bool = false, refreshed: Set<URL> = []) {
        cancel()
        let previous = incremental ? self.snapshot : nil
        self.snapshot = snapshot
        generation = UUID()
        let identifier = generation
        context = JobContext()
        let job = context
        var pending = snapshot.entries
        if let previous {
            let old = Dictionary(previous.entries.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
            let retained = Set(snapshot.entries.compactMap { entry -> URL? in
                if refreshed.contains(where: { LibrarySnapshot.contains(entry.url, in: $0) }) { return nil }
                guard old[entry.url] == entry, entry.modified != nil,
                      let item = items[entry.url], item.notice == nil else { return nil }
                return entry.url
            })
            for url in items.keys where !retained.contains(url) { covers.removeObject(forKey: url as NSURL) }
            items = items.filter { retained.contains($0.key) }
            pending.removeAll { retained.contains($0.url) }
        } else {
            items.removeAll(keepingCapacity: true)
            covers.removeAllObjects()
        }
        artworkRequests.removeAll()
        entryRevisions.removeAll()
        completed = items.count; loading = !pending.isEmpty; revision += 1
        // A second root may finish while a user-requested refresh is still
        // filling artwork. Preserve permission only for those outstanding rows.
        requested.formIntersection(pending.lazy.filter { !$0.isOffline }.map(\.url))
        var lanes = [URL?: [LibraryEntry]]()
        for var entry in pending {
            let root = snapshot.root(containing: entry.url)
            if let root, manualFolders.contains(root), !entry.isOffline {
                if refreshed.contains(root) { requested.insert(entry.url) }
                if !requested.contains(entry.url) { entry.isOffline = true }
            }
            let remote = !entry.isOffline && root.map(snapshot.networkFolders.contains) == true
            lanes[remote ? root : nil, default: []].append(entry)
        }
        remaining = lanes.count
        let save = saveInventory(snapshot)
        tasks = [save]
        remoteReaders = remoteReaders.filter { $0.value.value != nil }
        for (root, entries) in lanes {
            // One serial reader per active remote root, independent of the
            // local cache. Only hold that SQLite connection for this pass.
            let reader = reader(for: root)
            tasks.append(read(entries, with: reader, after: save, generation: identifier, job: job))
        }
    }

    private func read(_ pending: [LibraryEntry], with reader: LibraryMetadataLoader, after save: Task<Void, Never>,
                      generation identifier: UUID, job: JobContext) -> Task<Void, Never> {
        Task { [weak self] in
            var processed = 0, unpublished = false
            let clock = ContinuousClock()
            var lastPublication = clock.now
            guard !Task.isCancelled else { return }
            await save.value
            for entry in pending {
                if !entry.isOffline { await self?.waitForAccess(job) }
                guard !Task.isCancelled else { break }
                let entryRevision = self?.entryRevisions[entry.url]
                let result: LibraryMetadataResult
                do { result = try await reader.read(entry, context: job) }
                catch is CancellationError { break }
                catch { result = LibraryMetadataResult(item: LibraryItemMetadata(notice: L10n.text("Metadaten nicht lesbar: \(String(describing: error.localizedDescription))"))) }
                guard !Task.isCancelled, let self, self.generation == identifier else { break }
                self.requested.remove(entry.url)
                if self.entryRevisions[entry.url] == entryRevision {
                    self.apply(result, to: entry.url, publish: false)
                    unpublished = true
                }
                processed += 1
                let now = clock.now
                // Show the first result immediately, then coalesce fast reads.
                if processed == 1 || processed % 16 == 0 || lastPublication.duration(to: now) >= .milliseconds(100) {
                    self.completed = self.items.count
                    if unpublished { self.revision += 1; unpublished = false }
                    lastPublication = now
                }
            }
            if !Task.isCancelled, let self, self.generation == identifier {
                self.completed = self.items.count
                if unpublished { self.revision += 1 }
                self.remaining -= 1
                self.loading = self.remaining > 0
            }
        }
    }

    func cover(for url: URL) -> NSImage? { covers.object(forKey: url as NSURL) }

    func ensureCover(for entry: LibraryEntry) {
        guard items[entry.url]?.hasCover == true, cover(for: entry.url) == nil,
              snapshot?.entries.contains(entry) == true,
              artworkRequests.insert(entry.url).inserted else { return }
        let identifier = generation, job = context, entryRevision = entryRevisions[entry.url]
        var source = entry
        if manualFolders.contains(where: { LibrarySnapshot.contains(entry.url, in: $0) }) {
            source.isOffline = true
        }
        let remote = snapshot?.networkFolders.first { LibrarySnapshot.contains(entry.url, in: $0) }
        let lane = reader(for: source.isOffline ? nil : remote)
        Task { [weak self] in
            if !source.isOffline { await self?.waitForAccess(job) }
            let result = try? await lane.read(source, context: job)
            guard let self, self.generation == identifier else { return }
            self.artworkRequests.remove(entry.url)
            if var result, self.entryRevisions[entry.url] == entryRevision {
                if source.isOffline, let current = self.items[entry.url] {
                    guard result.thumbnail != nil else { return }
                    result.item = current
                }
                self.apply(result, to: entry.url)
            }
        }
    }

    func update(_ changes: [URL: LibraryMetadataResult], in catalog: LibrarySnapshot) {
        snapshot = catalog
        saveInventory(catalog)
        for entry in catalog.entries {
            guard let result = changes[entry.url] else { continue }
            entryRevisions[entry.url] = UUID()
            apply(result, to: entry.url, publish: false)
            Task { [loader] in await loader.save(result, at: entry.url) }
        }
        completed = items.count
        revision += 1
    }

    func update(_ archive: NUPArchive, in catalog: (snapshot: LibrarySnapshot, url: URL)? = nil) {
        if let catalog {
            let previous = snapshot?.entries.first { $0.url == catalog.url }
            snapshot = catalog.snapshot
            if previous != catalog.snapshot.entries.first(where: { $0.url == catalog.url }) {
                saveInventory(catalog.snapshot)
            }
        }
        let url = catalog?.url ?? archive.url
        guard snapshot?.entries.contains(where: { $0.url == url }) == true else { return }
        // Keep edits fresh without rebuilding the whole catalog or decoding images on the main thread.
        let identifier = generation, token = UUID(), packages = archive.packages, compression = archive.compression
        entryRevisions[url] = token
        Task { [weak self] in
            var result = await Task.detached(priority: .utility) {
                autoreleasepool { LibraryMetadataReader.metadata(from: packages, compression: compression) }
            }.value
            result.item.revision = archive.revision
            result.item.archiveHeader = archive.header
            guard let self, self.generation == identifier, self.entryRevisions[url] == token else { return }
            self.apply(result, to: url)
            self.completed = self.items.count
            await self.loader.save(result, at: url)
        }
    }

    private func apply(_ result: LibraryMetadataResult, to url: URL, publish: Bool = true) {
        items[url] = result.item
        covers.removeObject(forKey: url as NSURL)
        if let data = result.thumbnail, let image = NSImage(data: data) {
            covers.setObject(image, forKey: url as NSURL, cost: 128 * 128 * 4)
        }
        if publish { revision += 1 }
    }
}
