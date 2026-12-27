import Foundation
import OSLog

/// Shared read-only preference for both sandboxed Quick Look providers.
enum NASDiagnostics {
    static let domain = "de.local.nupstudio.findercovers" as CFString
    static let key = "slowAccessDiagnostics" as CFString
    private static let logger = Logger(subsystem: "de.local.nupstudio", category: "NAS")

    static var enabled: Bool {
        CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Bool == true
    }

    static func setEnabled(_ value: Bool) -> Bool {
        CFPreferencesSetValue(key, value as CFBoolean, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) && enabled == value
    }

    enum Operation: String { case thumbnail, preview, scan, metadata, open, image, recovery, files }

    static func shouldLog(seconds: Double, enabled: @autoclosure () -> Bool) -> Bool {
        seconds >= 2 && enabled()
    }

    static func report(_ operation: Operation, seconds: Double, timeout: Bool = false) {
        guard shouldLog(seconds: seconds, enabled: enabled) else { return }
        logger.notice("Slow access: \(operation.rawValue, privacy: .public), \(seconds, privacy: .public) s, timeout=\(timeout, privacy: .public)")
    }

    static func measure<T>(_ operation: Operation, _ work: () throws -> T) rethrows -> T {
        let start = ProcessInfo.processInfo.systemUptime
        defer { report(operation, seconds: ProcessInfo.processInfo.systemUptime - start) }
        return try work()
    }
}

/// Never probe the mount to decide whether a request can start. A stalled
/// SMB lookup can itself be the slowest operation. A deadline completes the
/// client callback, while the worker retains sole ownership of its descriptor.
final class FinderReadQueue: @unchecked Sendable {
    private final class Lane {
        let queue = DispatchQueue(label: "de.local.nupstudio.finder.read", qos: .utility)
        var outstanding = 0
        var retryAfter = 0.0
        var stalled = false
    }

    final class Request: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var stopped: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }

    private let lock = NSLock()
    private var lanes = [String: Lane]()
    private let timeout: Double
    private let cooldown: Double
    private let operation: NASDiagnostics.Operation
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    init(_ operation: NASDiagnostics.Operation, timeout: Double, cooldown: Double = 30) {
        self.operation = operation
        self.timeout = timeout
        self.cooldown = cooldown
    }

    func submit<Value>(_ url: URL, request: Request = Request(),
                       read: @escaping (Request) -> Value?, completion: @escaping (Value?) -> Void) {
        let parts = url.pathComponents
        let key = parts.count > 2 && parts[1] == "Volumes" ? parts[2] : "/"
        let lane: Lane? = lock.withLock {
            lanes = lanes.filter { $0.value.outstanding > 0 || $0.value.retryAfter > now }
            guard lanes[key] != nil || lanes.count < 32 else { return nil }
            let lane = lanes[key] ?? Lane()
            guard !lane.stalled, lane.retryAfter <= now, lane.outstanding < 128 else { return nil }
            lanes[key] = lane
            lane.outstanding += 1
            return lane
        }
        guard let lane else { return completion(nil) }
        // State belongs to this request and is accessed only under lock.
        let enqueued = now
        let state = State(completion)
        let timer = DispatchWorkItem { [self] in
            let callback: ((Value?) -> Void)? = lock.withLock {
                guard let callback = state.take() else { return nil }
                if let started = state.started {
                    lane.stalled = true
                    // Queue congestion alone does not indicate a slow disk.
                    if now - started >= timeout / 2 { lane.retryAfter = now + cooldown }
                }
                request.cancel()
                return callback
            }
            if let callback {
                callback(nil)
                NASDiagnostics.report(operation, seconds: now - enqueued, timeout: true)
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timer)
        lane.queue.async { [self] in
            let run = lock.withLock {
                guard !request.stopped, lane.retryAfter <= now else { return false }
                state.started = now
                return true
            }
            let result = run ? autoreleasepool { read(request) } : nil
            let callback = lock.withLock {
                lane.outstanding -= 1
                if run { lane.stalled = false }
                return state.take()
            }
            timer.cancel()
            if let callback {
                NASDiagnostics.report(operation, seconds: now - enqueued)
                callback(request.stopped ? nil : result)
            }
        }
    }

    private final class State<Value> {
        var started: Double?
        var completion: ((Value?) -> Void)?
        init(_ completion: @escaping (Value?) -> Void) { self.completion = completion }
        func take() -> ((Value?) -> Void)? {
            defer { completion = nil }
            return completion
        }
    }
}
