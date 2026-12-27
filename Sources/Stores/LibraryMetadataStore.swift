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
    private let loader = LibraryMetadataLoader.shared
    private var snapshot: LibrarySnapshot?
    private var task: Task<Void, Never>?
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

    init(defaults: UserDefaults) {
        // Old profile preferences must never affect the specification-only app.
        defaults.removeObject(forKey: "libraryMetadataPolicy")
        covers.totalCostLimit = 32 * 1024 * 1024
        covers.countLimit = 512
    }

    func cancel() {
        context.cancel()
        task?.cancel()
        resumeWaiters()
        loading = false
    }

    func reset() {
        cancel()
        generation = UUID()
        snapshot = nil
        items.removeAll()
        covers.removeAllObjects()
        artworkRequests.removeAll()
        entryRevisions.removeAll()
        completed = 0
        revision += 1
    }

    func load(_ snapshot: LibrarySnapshot, incremental: Bool = false) {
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
        task = Task { [weak self, loader] in
            var processed = 0, unpublished = false
            let clock = ContinuousClock()
            var lastPublication = clock.now
            guard !Task.isCancelled else { return }
            await loader.remember(snapshot)
            for entry in pending {
                await self?.waitForAccess(job)
                guard !Task.isCancelled else { break }
                let entryRevision = self?.entryRevisions[entry.url]
                let result: LibraryMetadataResult
                do { result = try await loader.read(entry, context: job) }
                catch is CancellationError { break }
                catch { result = LibraryMetadataResult(item: LibraryItemMetadata(notice: L10n.text("Metadaten nicht lesbar: \(String(describing: error.localizedDescription))"))) }
                guard !Task.isCancelled, let self, self.generation == identifier else { break }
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
            if let self, self.generation == identifier {
                self.completed = self.items.count
                if unpublished { self.revision += 1 }
                self.loading = false
            }
        }
    }

    func cover(for url: URL) -> NSImage? { covers.object(forKey: url as NSURL) }

    func ensureCover(for entry: LibraryEntry) {
        guard items[entry.url]?.hasCover == true, cover(for: entry.url) == nil,
              artworkRequests.insert(entry.url).inserted else { return }
        let identifier = generation, job = context, entryRevision = entryRevisions[entry.url]
        Task { [weak self, loader] in
            await self?.waitForAccess(job)
            let result = try? await loader.read(entry, context: job)
            guard let self, self.generation == identifier else { return }
            self.artworkRequests.remove(entry.url)
            if let result, self.entryRevisions[entry.url] == entryRevision { self.apply(result, to: entry.url) }
        }
    }

    func update(_ changes: [URL: LibraryMetadataResult], in catalog: LibrarySnapshot) {
        snapshot = catalog
        Task { [loader] in await loader.remember(catalog) }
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
                Task { [loader] in await loader.remember(catalog.snapshot) }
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
