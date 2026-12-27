import Foundation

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
        let batch = SavedBatch(tasks: tasks, options: options, resuming: resuming)
        let keys = Self.keys(tasks, options)
        let work = Self.work(tasks, options: options)
        try journal.save(batch)
        lock.withLock {
            self.journal = journal
            remaining = batch
            occupied = Set(keys)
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
        }
    }

    func update(_ source: URL, output: PendingOutput?) throws {
        try lock.withLock {
            guard let journal, var updated = remaining,
                  let index = updated.items.firstIndex(where: { $0.source == source }) else {
                throw NUPError(L10n.text("Warteschlange konnte nicht gespeichert werden."))
            }
            if let output { updated.items[index].pendingOutput = output }
            else { updated.items.remove(at: index) }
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
                }, context: child) { url in try self.update(url, output: nil) }
            result.items.append(contentsOf: report.items)
            result.cancelled = report.cancelled
            result.stoppedForNetwork = report.stoppedForNetwork
            let stop = report.cancelled || report.stoppedForNetwork || report.items.count < group.count
            group = next(after: work, stopped: stop)
            // The original deletion confirmation never covers a later drop.
            mayDelete = false
            pending = [:]
        }
        return result
    }
}
