import Foundation

enum PerformanceProfile: String, CaseIterable {
    case eco, balanced, maximum, custom
    static let key = "performanceProfile"
    static let ramKey = "zstandardMemoryMiB"
    static let energyKey = "followLowPowerMode"

    static func current(_ defaults: UserDefaults) -> Self {
        if let name = defaults.string(forKey: key), let profile = Self(rawValue: name) { return profile }
        return defaults.integer(forKey: ZstandardWorkers.preference) == 0 ? .balanced : .custom
    }
}

/// Limits are captured once per operation. A single encoder owns the worker
/// pool, so the library never multiplies this budget by its number of NUPs.
struct ZstandardWorkers: Sendable {
    static let preference = "zstandardThreadLimit"
    let limit: Int
    let processors: Int
    let memoryBudget: UInt64

    init(limit: Int = 0, processors: Int = ProcessInfo.processInfo.activeProcessorCount,
         memory: UInt64 = ProcessInfo.processInfo.physicalMemory, customMiB: Int = 0) {
        self.limit = limit
        self.processors = max(1, processors)
        let available = memory / 4
        self.memoryBudget = customMiB > 0 ? min(available, UInt64(min(65536, customMiB)) << 20) : available
    }

    static func configured(_ defaults: UserDefaults, lowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled,
                           processors: Int = ProcessInfo.processInfo.activeProcessorCount,
                           memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Self {
        let mode = PerformanceProfile.current(defaults)
        let savePower = lowPower && (defaults.object(forKey: PerformanceProfile.energyKey) as? Bool ?? true)
        var customMiB = 0
        var limit: Int
        switch mode {
        case .eco: limit = 2
        case .balanced: limit = 0
        case .maximum: limit = processors
        case .custom:
            let choice = defaults.integer(forKey: preference)
            limit = choice == -1 ? processors : max(0, choice)
            customMiB = defaults.integer(forKey: PerformanceProfile.ramKey)
        }
        if savePower { limit = limit == 1 ? 1 : 2 }
        return Self(limit: limit, processors: processors, memory: memory, customMiB: customMiB)
    }

    func maximum(level: Int) -> Int {
        let requested = limit > 0 ? limit : min(8, max(2, processors - 1))
        // Leave room for the OS, the streaming reader and the verification buffers.
        // Higher levels need substantially larger search tables per worker.
        let perWorkerMiB: UInt64 = level >= 17 ? 384 : level >= 10 ? 192 : 96
        let memoryLimit = Int(memoryBudget / (perWorkerMiB << 20))
        return max(1, min(processors, requested, memoryLimit))
    }

    func count(size: UInt64, level: Int) -> Int {
        // Tiny frames, including all level-estimation samples, stay synchronous.
        let jobs = Int(size / Self.jobSize(level: level))
        return max(1, min(maximum(level: level), jobs))
    }

    static func jobSize(level: Int) -> UInt64 { level >= 17 ? 16 << 20 : 8 << 20 }
}

enum TransferActivity {
    static let preference = "keepAwakeDuringTransfers"

    static func run<T>(enabled: Bool, operation: () throws -> T) rethrows -> T {
        guard enabled else { return try operation() }
        // Do not request display wakefulness or change the user's power settings.
        let process = ProcessInfo.processInfo
        let token = process.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                          reason: "NUP Studio – NUP transfer")
        defer { process.endActivity(token) }
        return try operation()
    }
}

/// The encoding loop supplies logical byte counts. Views sample the meter
/// independently, so a stalled network request cannot leave a stale speed.
final class TransferMeter: @unchecked Sendable {
    struct Snapshot: Sendable {
        var bytesPerSecond: Double?
        var itemSeconds: Double?
        var batchSeconds: Double?
        var spaceNotice: AppMessage?
    }

    private let lock = NSLock()
    private var total = 0.0
    private var replayBytes = 0.0
    private var done = 0.0
    private var cumulative = 0.0
    var transferred: Double { lock.withLock { cumulative } }
    private var following: Double?
    private var queuedAfterGroup = 0.0

    func queueAdditional(bytes: Double) {
        lock.withLock { queuedAfterGroup = max(0, queuedAfterGroup + bytes) }
    }

    func startQueuedGroup() {
        lock.withLock { queuedAfterGroup = 0 }
    }
    private var outstandingChecks = 0
    private var followingReadbackBytes = 0.0
    private var verifying = false
    private var lastSample = 0.0
    private var lastBytes = 0.0
    private var encodeRate: Double?
    private var verifyRate: Double?
    private var notice: AppMessage?
    private var paused = false

    func setPaused(_ value: Bool, now: Double = ProcessInfo.processInfo.systemUptime) {
        lock.withLock {
            paused = value
            lastSample = now
            lastBytes = done
            if verifying { verifyRate = nil } else { encodeRate = nil }
        }
    }

    func begin(bytes: Double, verification: Bool, followingBytes: Double?, spaceNotice: AppMessage?,
               readback: Bool = false, followingReadbackBytes: Double = 0,
               now: Double = ProcessInfo.processInfo.systemUptime) {
        lock.withLock {
            total = bytes
            replayBytes = 0
            following = followingBytes
            outstandingChecks = (verification ? 1 : 0) + (readback ? 1 : 0)
            self.followingReadbackBytes = followingReadbackBytes
            verifying = false
            notice = spaceNotice
            done = 0
            lastBytes = 0
            lastSample = now
            encodeRate = nil
            verifyRate = nil
        }
    }

    // When compression doesn't save space the encoder rereads the source.
    // Include that work in the ETA without counting it in the verification pass.
    func beginRawReplay(size: UInt64) {
        lock.withLock { replayBytes += Double(size) }
    }

    func beginVerification(now: Double = ProcessInfo.processInfo.systemUptime) {
        lock.withLock {
            outstandingChecks = max(0, outstandingChecks - 1)
            verifying = true
            replayBytes = 0
            lastBytes = 0
            done = 0
            lastSample = now
        }
    }

    func record(_ bytes: Int, now: Double = ProcessInfo.processInfo.systemUptime) {
        lock.withLock {
            cumulative += Double(bytes)
            done += Double(bytes)
            let elapsed = now - lastSample
            guard elapsed >= 0.5, done > lastBytes else { return }
            let current = (done - lastBytes) / elapsed
            let previous = verifying ? verifyRate : encodeRate
            let rate = previous.map { 0.65 * $0 + 0.35 * current } ?? current
            if verifying { verifyRate = rate } else { encodeRate = rate }
            lastSample = now
            lastBytes = done
        }
    }

    func snapshot(now: Double = ProcessInfo.processInfo.systemUptime) -> Snapshot {
        lock.withLock {
            var result = Snapshot(spaceNotice: notice)
            if paused || (total > 0 && now - lastSample > 3) {
                result.bytesPerSecond = 0
                return result
            }
            guard let rate = verifying ? verifyRate : encodeRate, rate > 0 else { return result }
            result.bytesPerSecond = rate
            // Until verification starts, use the same 85/15 weighting as the
            // progress bar. Once measured, use the readback rate for that phase.
            let checkRate = verifyRate ?? rate * 0.85 / 0.15
            let remaining = max(0, total + replayBytes - done) / rate
            let item = remaining + Double(outstandingChecks) * total / checkRate
            result.itemSeconds = item
            if let encodeRate, following != nil || queuedAfterGroup > 0 {
                let pending = (following ?? 0) + queuedAfterGroup
                result.batchSeconds = item + pending / encodeRate + (pending + followingReadbackBytes) / checkRate
            }
            return result
        }
    }
}
