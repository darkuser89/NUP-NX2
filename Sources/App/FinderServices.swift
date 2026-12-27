import AppKit
import Combine

/// Finder supplies a pasteboard of file URLs. Do not resolve symlinks, access
/// NAS paths or hold the service call open while the user chooses options.
struct FinderRequest: Sendable {
    enum Action: String, CaseIterable { case convert, verify, extract }
    let action: Action
    let entries: [LibraryEntry]

    init(action: Action, urls: [URL]) throws {
        self.action = action
        var seen = Set<URL>()
        let invalid = L10n.text("Wähle im Finder ausschließlich NUP-Dateien aus.")
        try require(!urls.isEmpty, invalid)
        entries = try urls.map { input in
            try require(input.isFileURL && ["", "localhost"].contains(input.host ?? "") &&
                        input.path.hasPrefix("/") && !input.path.contains("\0") &&
                        input.pathExtension.lowercased() == "nup" && !input.hasDirectoryPath &&
                        input.query == nil && input.fragment == nil, invalid)
            let url = input.standardizedFileURL
            try require(seen.insert(url).inserted, invalid)
            return LibraryEntry(url: url, relativePath: url.path, size: nil, modified: nil,
                                searchKey: LibrarySnapshot.searchKey(url.path))
        }
    }

    func extract(into folder: URL, context: JobContext) throws {
        var names = Set<String>()
        // Detect conflicting names and occupied destinations before writing.
        let targets = try entries.map { entry in
            try context.check()
            let name = entry.url.deletingPathExtension().lastPathComponent + "-Dump"
            try safeName(name)
            try require(names.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted,
                        L10n.text("Mehrere NUPs haben denselben Zielordner. Entpacke sie einzeln."))
            let target = folder.appendingPathComponent(name, isDirectory: true)
            try requireNewDestination(target)
            return target
        }
        let count = Double(entries.count)
        for (index, entry) in entries.enumerated() {
            try context.check()
            try autoreleasepool {
                let child = JobContext(parent: context) { progress, message in
                    try? context.report((Double(index) + progress) / count, message)
                }
                try ArchiveContentJournal.requireNoPendingChanges(at: entry.url)
                let archive = try NUPArchive(url: entry.url, context: child,
                                             recoverPendingMetadata: false, validation: .browsing)
                if let free = context.capacity.read(folder) {
                    try OutputSpace.check(required: UInt64(archive.compression.unpackedBytes), free: free)
                }
                try archive.extractAll(destination: targets[index], context: child)
            }
        }
    }
}

@MainActor
final class FinderServices: NSObject {
    private var pending: FinderRequest?
    private var waiting: AnyCancellable?
    private weak var store: WorkspaceStore?
    private var showWindow: (() -> Void)?
    var selectingDestination: Bool { pending?.action == .extract }

    func attach(_ workspace: WorkspaceStore, showWindow: @escaping () -> Void) {
        self.showWindow = showWindow
        store = workspace
        deliver()
    }

    @objc(handleNUP:userData:error:)
    func handleNUP(_ pasteboard: NSPasteboard, userData: String?,
                   error outError: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        do {
            guard let action = FinderRequest.Action(rawValue: userData ?? "") else {
                throw NUPError(L10n.text("Unbekannter Finder-Dienst."))
            }
            let urls: [URL]
            if let paths = pasteboard.propertyList(forType: .init("NSFilenamesPboardType")) as? [String] {
                try require(paths.allSatisfy { $0.hasPrefix("/") && !$0.contains("\0") },
                            L10n.text("Wähle im Finder ausschließlich NUP-Dateien aus."))
                urls = paths.map { URL(fileURLWithPath: $0, isDirectory: false) }
            } else {
                urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
                try require(urls.count == pasteboard.pasteboardItems?.count,
                            L10n.text("Wähle im Finder ausschließlich NUP-Dateien aus."))
            }
            try receive(FinderRequest(action: action, urls: urls))
            NSApp.activate()
        } catch {
            outError?.pointee = error.localizedDescription as NSString
        }
    }

    private var blockedMessage: String {
        L10n.text("Schließe zuerst den laufenden Auftrag oder Dialog in NUP Studio ab. Sichere offene Änderungen vor der Konvertierung.")
    }

    private func canStart(_ request: FinderRequest, in store: WorkspaceStore) -> Bool {
        store.canReceiveFiles && store.libraryCoverDraft == nil && store.error == nil &&
            store.workspaceWindow?.attachedSheet == nil && NSApp?.modalWindow == nil &&
            (request.action != .convert || !store.hasPendingEdits)
    }

    func receive(_ request: FinderRequest) throws {
        guard pending == nil, store.map({ canStart(request, in: $0) }) ?? true else {
            throw NUPError(blockedMessage)
        }
        pending = request
        deliver()
    }

    private func deliver() {
        guard let store, let request = pending, waiting == nil else { return }
        if store.busy && store.canReceiveFiles {
            // The automatic startup scan is the only interruptible job. Wait
            // for it to finish. A later explicit job must never be displaced.
            waiting = store.$busy.filter { !$0 }.first().receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.waiting = nil
                    self?.deliver()
                }
            return
        }
        pending = nil
        showWindow?()
        guard !store.busy, canStart(request, in: store) else {
            if store.error == nil { store.error = blockedMessage }
            return
        }
        switch request.action {
        case .convert:
            store.showBatchConversion(request.entries)
        case .verify:
            store.checkLibraryIntegrity(request.entries, force: true)
        case .extract:
            pending = request
            Task { [weak self] in
                guard let self else { return }
                defer { self.pending = nil }
                let prompt = L10n.text("Zielordner auswählen. Pro NUP wird ein neuer Dump-Ordner erstellt.")
                guard let folder = await FilePanels.folder(title: prompt) else { return }
                guard !store.busy, self.canStart(request, in: store) else {
                    if store.error == nil { store.error = self.blockedMessage }
                    return
                }
                store.perform(.localized("Gesamte NUP entpacken")) { context in
                    try request.extract(into: folder, context: context)
                    return JobResult(message: .localized("\(String(request.entries.count)) NUPs entpackt und geprüft."),
                                     reveal: folder)
                }
            }
        }
    }
}
