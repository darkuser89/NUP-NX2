import Foundation
import Darwin

/// The worker and the drop handler serialize only journal transitions. They
/// never hold this lock during a transfer, file inspection or a save panel.
final class LiveBatch: @unchecked Sendable {
    private let lock = NSLock()
    private var journal: BatchJournal?
    private var remaining: SavedBatch?
    private var waiting: [ConversionTask] = []
    private var occupied = Set<String>()
    private var acceptedWork = 0.0
    private var jobCount = 0
    private var meter: TransferMeter?
    private var finishedWork = 0.0
    private let retained: [SavedBatch.Item]
    private var order: [URL] = []
    private var current: URL?
    private var worker: JobContext?
    private var decisions = [URL: SavedBatch.Action]()
    private var offline = Set<String>()

    init(retaining items: [SavedBatch.Item] = []) { retained = items }

    struct State: Sendable {
        let order: [URL]
        let current: URL?
        let decisions: [URL: SavedBatch.Action]
        let receipts: Set<URL>
        let appended: Set<URL>
        let queued: Set<URL>
    }

    func state() -> State {
        lock.withLock {
            State(order: order, current: current, decisions: decisions,
                  receipts: Set(remaining?.items.filter { $0.pendingOutput != nil }.map(\.source) ?? []),
                  appended: Set(waiting.map(\.source.id)), queued: Set(remaining?.items.map(\.source) ?? []))
        }
    }

    // Persist the decision before notifying an encoder. Once the worker has
    // published an output, its receipt always wins over a late skip.
    func change(_ url: URL, action: SavedBatch.Action) throws {
        try lock.withLock {
            guard let journal, var updated = remaining,
                  let index = order.firstIndex(of: url), updated.items.contains(where: { $0.source == url }),
                  decisions[url] == nil else { return }
            switch action {
            case .up, .down:
                let other = index + (action == .up ? -1 : 1)
                // Appended jobs use a separate preflight and never inherit
                // permission to delete. Keep both groups separate in the UI.
                let boundary = order.count - waiting.count
                guard order.indices.contains(other), (index < boundary) == (other < boundary),
                      current != url, order[other] != current,
                      let i = updated.items.firstIndex(where: { $0.source == url }),
                      let j = updated.items.firstIndex(where: { $0.source == order[other] }) else { return }
                updated.items.swapAt(i, j)
                try journal.save(updated)
                order.swapAt(index, other)
            case .hold, .skip:
                if action == .skip && updated.items.contains(where: { $0.source == url && $0.pendingOutput != nil }) { return }
                // A running transfer can cross the publication boundary at
                // any moment. Only the worker may drop its journal entry.
                if action == .hold || current != url { updated.change(url, action: action) }
                try journal.save(updated)
                decisions[url] = action
                if current == url { worker?.cancel() }
            }
            remaining = updated
        }
    }

    func claim(_ tasks: [ConversionTask], fallback: Int) -> Int {
        lock.withLock {
            guard let url = order.first, let index = tasks.firstIndex(where: { $0.source.id == url }) else { return fallback }
            current = url
            return index
        }
    }

    func attach(_ child: JobContext, to url: URL) {
        lock.withLock {
            worker = child
            if decisions[url] != nil { child.cancel() }
        }
    }

    func decision(_ url: URL) -> SavedBatch.Action? { lock.withLock { decisions[url] } }

    func finish(_ url: URL, failed: Bool) throws {
        try lock.withLock {
            defer {
                current = nil
                worker = nil
                order.removeAll { $0 == url }
                decisions.removeValue(forKey: url)
            }
            guard let journal, var updated = remaining,
                  let index = updated.items.firstIndex(where: { $0.source == url }) else { return }
            if failed { updated.items[index].failed = true }
            else if decisions[url] == .skip && updated.items[index].pendingOutput == nil { updated.items.remove(at: index) }
            else { return }
            try journal.save(updated)
            remaining = updated
        }
    }

    private func volume(_ url: URL) -> String? {
        let parts = url.pathComponents
        return parts.count > 2 && parts[1] == "Volumes" ? parts[2] : nil
    }

    private func volumes(_ task: ConversionTask) -> Set<String> {
        Set([task.source.id, task.destination].compactMap(volume))
    }

    // Worker-only. Don't probe an unresponsive volume again for each sibling.
    func unavailable(_ task: ConversionTask, failedPath: URL? = nil) {
        var candidates = volumes(task)
        if let failedPath {
            guard let failed = volume(failedPath), candidates.contains(failed) else { return }
            candidates = [failed]
        }
        guard !candidates.isEmpty else { return }
        // A transfer may also involve a local external drive. Use the cached
        // kernel mount table, without asking the failed share for attributes.
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
        var missing = candidates
        if let mounts {
            defer { free(mounts) }
            for var mount in UnsafeBufferPointer(start: mounts, count: Int(max(0, count))) {
                let path = withUnsafeBytes(of: &mount.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                guard path.hasPrefix("/Volumes/") else { continue }
                let name = String(path.dropFirst(9))
                missing.remove(name)
                if mount.f_flags & UInt32(MNT_LOCAL) != 0 { candidates.remove(name) }
            }
        }
        // A mixed read/write error without a path identifies neither share.
        // Defer siblings only if exactly one endpoint can be singled out.
        if candidates.count == 1 { offline.formUnion(candidates) }
        else if missing.count == 1 { offline.formUnion(missing) }
    }
    func deferred(_ task: ConversionTask) -> Bool { !offline.isDisjoint(with: volumes(task)) }

    private static func keys(_ tasks: [ConversionTask], _ options: ArchiveConversionOptions) -> [String] {
        tasks.flatMap { task -> [String] in
            let urls = task.source.alreadyMatches(options.codec) ? [task.source.id] : [task.source.id, task.destination]
            return urls.map { ConversionTask.path($0).precomposedStringWithCanonicalMapping.lowercased() }
        }
    }

    private static func work(_ tasks: [ConversionTask], options: ArchiveConversionOptions) -> Double {
        tasks.reduce(0) { $0 + ($1.source.alreadyMatches(options.codec) ? 0 : $1.source.workBytes) }
    }

    func begin(_ tasks: [ConversionTask], options: ArchiveConversionOptions, resuming: SavedBatch?,
               journal: BatchJournal, meter: TransferMeter? = nil) throws -> [URL: PendingOutput] {
        var batch = SavedBatch(tasks: tasks, options: options, resuming: resuming)
        batch.items.append(contentsOf: retained)
        let keys = Self.keys(tasks, options)
        let work = Self.work(tasks, options: options)
        try journal.save(batch)
        lock.withLock {
            self.journal = journal
            remaining = batch
            occupied = Set(keys)
            for item in retained {
                occupied.insert(item.source.path.precomposedStringWithCanonicalMapping.lowercased())
                occupied.insert(item.destination.path.precomposedStringWithCanonicalMapping.lowercased())
            }
            order = tasks.map(\.source.id)
            acceptedWork = work
            jobCount = tasks.count
            self.meter = meter
        }
        var pending = [URL: PendingOutput]()
        for item in batch.items { pending[item.source] = item.pendingOutput }
        return pending
    }

    func append(_ tasks: [ConversionTask], options: ArchiveConversionOptions) throws {
        let keys = Self.keys(tasks, options)
        let batch = SavedBatch(tasks: tasks, options: options)
        let work = Self.work(tasks, options: options)
        try lock.withLock {
            guard let journal, var updated = remaining, !tasks.isEmpty,
                  updated.options.codec == options.codec, updated.options.level == options.level else {
                throw NUPError(L10n.text("Die Warteschlange nimmt keine Dateien mehr an."))
            }
            try require(Set(keys).count == keys.count && occupied.isDisjoint(with: keys),
                        L10n.text("Eine Quelle oder ein Ziel ist bereits in der Warteschlange."))
            updated.items.append(contentsOf: batch.items)
            try journal.save(updated)
            remaining = updated
            occupied.formUnion(keys)
            acceptedWork += work
            jobCount += tasks.count
            meter?.queueAdditional(bytes: work)
            waiting.append(contentsOf: tasks)
            order.append(contentsOf: tasks.map(\.source.id))
        }
    }

    func update(_ source: URL, output: PendingOutput?) throws {
        try lock.withLock {
            guard let journal, var updated = remaining,
                  let index = updated.items.firstIndex(where: { $0.source == source }) else {
                throw NUPError(L10n.text("Warteschlange konnte nicht gespeichert werden."))
            }
            if let output {
                // Serialize publication intent with change(). A skip that won
                // the race must stop publication before a receipt is saved.
                guard decisions[source] == nil else { throw CancellationError() }
                updated.items[index].pendingOutput = output
            } else { updated.items.remove(at: index) }
            try journal.save(updated)
            remaining = updated
        }
    }

    func progress(_ fraction: Double, work: Double) -> Double {
        lock.withLock { (finishedWork + fraction * work) / max(acceptedWork, 1) }
    }

    // Closing and claiming the next group must be atomic with append().
    func next(after work: Double, stopped: Bool) -> [ConversionTask] {
        lock.withLock {
            finishedWork += work
            meter?.startQueuedGroup()
            guard !stopped, !waiting.isEmpty else {
                journal = nil
                remaining = nil
                waiting.removeAll()
                return []
            }
            defer { waiting = [] }
            return waiting
        }
    }

    func run(_ tasks: [ConversionTask], options: ArchiveConversionOptions, resuming: SavedBatch?,
             journal: BatchJournal, deleteOriginals: Bool, publication: ConversionPublication?,
             context: JobContext) throws -> ConversionReport {
        var pending = try begin(tasks, options: options, resuming: resuming, journal: journal, meter: context.meter)
        var result = ConversionReport()
        var group = tasks
        var mayDelete = deleteOriginals
        while !group.isEmpty {
            let work = Self.work(group, options: options)
            let child = JobContext(parent: context) { [self] fraction, text in
                try? context.report(progress(fraction, work: work), text, force: true)
            }
            let completed = result.items.count
            let report = BatchConversion.run(group, options: options, deleteOriginals: mayDelete,
                publication: publication, pending: pending, recordOutput: { url, output in
                    try self.update(url, output: output)
                }, position: { index in
                    self.lock.withLock { "\(completed + index + 1)/\(self.jobCount)" }
                }, control: self, context: child) { url in try self.update(url, output: nil) }
            result.items.append(contentsOf: report.items)
            result.cancelled = report.cancelled
            result.stoppedForNetwork = result.stoppedForNetwork || report.stoppedForNetwork
            let stop = report.cancelled || report.items.count < group.count
            group = next(after: work, stopped: stop)
            // The original deletion confirmation never covers a later drop.
            mayDelete = false
            pending = [:]
        }
        return result
    }
}
