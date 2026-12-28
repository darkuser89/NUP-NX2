import CoreServices
import SwiftUI
import AppKit

/// Coalesce notifications while a modal sheet is open. A later local
/// change must not discard a pending reconnect or a remote refresh.
final class LibrarySignals: @unchecked Sendable {
    private let lock = NSLock()
    private var roots = Set<URL>()
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

    func request(_ folders: Set<URL>) {
        guard !folders.isEmpty else { return }
        lock.withLock { roots.formUnion(folders) }
        continuation.yield()
    }

    func take() -> Set<URL> {
        lock.withLock {
            defer { roots.removeAll() }
            return roots
        }
    }
}

/// The stream owns its callback box until invalidation has drained pending
/// callbacks. No archive descriptors or security scopes are kept open.
private final class LibraryEvents: @unchecked Sendable {
    private final class Target {
        let signal: LibrarySignals
        let roots: Set<URL>
        init(_ signal: LibrarySignals, _ roots: [URL]) {
            self.signal = signal
            self.roots = Set(roots)
        }
    }
    private let stream: FSEventStreamRef

    init?(_ folders: [URL], signal: LibrarySignals) {
        guard !folders.isEmpty else { return nil }
        let target = Target(signal, folders)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(target).toOpaque(),
            retain: { UnsafeRawPointer(Unmanaged<Target>.fromOpaque($0!).retain().toOpaque()) },
            release: { Unmanaged<Target>.fromOpaque($0!).release() }, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagIgnoreSelf)
        let created = withExtendedLifetime(target) {
            FSEventStreamCreate(nil, { _, info, _, _, _, _ in
                if let info {
                    let target = Unmanaged<Target>.fromOpaque(info).takeUnretainedValue()
                    target.signal.request(target.roots)
                }
            }, &context, folders.map(\.path) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.5, flags)
        }
        guard let created else { return nil }
        FSEventStreamSetDispatchQueue(created, DispatchQueue(label: "de.local.nupstudio.events", qos: .utility))
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return nil
        }
        stream = created
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

/// Monotonic times avoid immediate retries after a clock change. Keep the
/// penalty per root across changes to the SwiftUI observation plan.
struct LibraryPolling {
    static let key = "libraryNetworkMinutes"
    static let choices = [2, 5, 10, 15, 30, 60]
    static let standard = 10
    private var failures = [URL: Int]()
    private var retry = [URL: Double]()

    static func seconds(_ minutes: Int) -> Int {
        (choices.contains(minutes) ? minutes : standard) * 60
    }

    func ready(_ url: URL, now: Double) -> Bool { now >= (retry[url] ?? 0) }

    mutating func record(_ url: URL, failed: Bool, interval: Int, now: Double) {
        guard failed else {
            failures[url] = nil
            retry[url] = nil
            return
        }
        let count = min(5, failures[url, default: 0] + 1)
        failures[url] = count
        retry[url] = now + Double(min(7200, interval * (1 << count)))
    }
}

struct LibraryObservation: ViewModifier {
    static let disabledKey = "disableFolderObservation"
    @AppStorage(Self.disabledKey) private var disabled = false
    @AppStorage(LibraryPolling.key) private var minutes = LibraryPolling.standard
    @ObservedObject var store: WorkspaceStore

    private struct Plan: Equatable {
        let interval: Int
        let folders: [URL]
        let watched: [URL]
        let offline: Set<URL>
        let network: Set<URL>
    }

    func body(content: Content) -> some View {
        let watched = disabled ? [] : store.libraryFolders.filter { !store.manualLibraryFolders.contains($0) }
        let plan = Plan(interval: LibraryPolling.seconds(minutes), folders: store.libraryFolders, watched: watched,
                        offline: (store.library?.offlineFolders ?? Set(watched)).intersection(watched),
                        network: (store.library?.networkFolders ?? []).intersection(watched))
        content.task(id: plan) { await watch(plan) }
    }

    @MainActor private func watch(_ plan: Plan) async {
        guard !plan.watched.isEmpty else { return }
        let signal = LibrarySignals()
        let local = plan.watched.filter { !plan.offline.contains($0) && !plan.network.contains($0) }
        let events = await Task.detached(priority: .utility) { LibraryEvents(local, signal: signal) }.value
        guard !Task.isCancelled else { return }
        let notifications = NSWorkspace.shared.notificationCenter
        let observers = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didWakeNotification].map {
            notifications.addObserver(forName: $0, object: nil, queue: .main) { notice in
                if let mount = notice.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
                    signal.request(Set(plan.watched.filter { $0.path == mount.path || LibrarySnapshot.contains($0, in: mount) }))
                } else {
                    signal.request(Set(plan.watched))
                }
            }
        }
        // Remote filesystem events are not guaranteed across SMB clients.
        // Poll only when needed, never while a job or modal sheet is active.
        let fallback = !plan.network.isEmpty || !plan.offline.isEmpty || (!local.isEmpty && events == nil)
        let timer = Task {
            guard fallback else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(plan.interval)) } catch { return }
                var targets = plan.network.union(plan.offline)
                if events == nil { targets.formUnion(local) }
                signal.request(targets)
            }
        }
        defer {
            timer.cancel()
            observers.forEach { notifications.removeObserver($0) }
            signal.continuation.finish()
            withExtendedLifetime(events) {}
        }
        for await _ in signal.stream {
            var changed = Set<URL>()
            repeat {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                changed.formUnion(signal.take())
                if changed.isEmpty { break }
                // Keep listening even while an earlier SMB request is still pending.
                if store.scheduleRefresh(plan.folders, only: changed, interval: plan.interval) != nil { break }
            } while !Task.isCancelled
        }
    }
}

struct LibraryAndNetworkSettings: View {
    let language: AppLanguage
    @AppStorage(LibraryObservation.disabledKey) private var disabled = false
    @AppStorage(LibraryPolling.key) private var minutes = LibraryPolling.standard
    @State private var diagnostics = NASDiagnostics.enabled
    @State private var saveFailed = false
    @AppStorage(NetworkBudget.preference) private var limit = 0

    var body: some View {
        Section(language.text("Bibliothek und Netzwerk")) {
            Toggle(language.text("Bibliotheksordner automatisch überwachen"), isOn: Binding(
                get: { !disabled }, set: { disabled = !$0 }
            ))
            Picker(language.text("Netzlaufwerke abgleichen"), selection: $minutes) {
                ForEach(LibraryPolling.choices, id: \.self) { value in
                    Text(verbatim: "\(value) min").tag(value)
                }
            }.disabled(disabled)
            Text(language.text("Bei langsamen oder getrennten Laufwerken wartet die App länger. Mit aktivem Cache bleiben getrennte Spiele offline sichtbar."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle(language.text("Langsame Zugriffe protokollieren"), isOn: Binding(
                get: { diagnostics }, set: { value in
                    saveFailed = !NASDiagnostics.setEnabled(value)
                    diagnostics = NASDiagnostics.enabled
                }
            ))
            if saveFailed { Text(language.text("Einstellung konnte nicht gespeichert werden.")).foregroundStyle(.red) }
            Text(language.text("Ab 2 Sekunden erscheinen Vorgang und Dauer ohne Dateinamen in der macOS-Konsole (de.local.nupstudio, NAS)."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(language.text("NAS-Limit"))
                Spacer()
                TextField(language.text("NAS-Limit"), value: Binding(
                    get: { limit }, set: { limit = min(10_000, max(0, $0)) }
                ), format: .number).labelsHidden().frame(width: 90)
                Text("MB/s")
                Stepper(language.text("NAS-Limit"), value: $limit, in: 0...10_000).labelsHidden()
            }
            Text(language.text("0 bedeutet unbegrenzt. Gilt ab dem nächsten Auftrag für das gemeinsame Lesen und Schreiben von Nutzdaten auf Netzlaufwerken."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
