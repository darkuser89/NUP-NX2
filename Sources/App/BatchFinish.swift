import SwiftUI

/// A completion action belongs only to this invocation. Never persist consent
/// with preferences, the saved queue or a resumed batch.
enum BatchFinish: CaseIterable {
    case none, quit, sleep

    func title(_ language: AppLanguage) -> String {
        switch self {
        case .none: language.text("Keine Aktion")
        case .quit: language.text("NUP Studio beenden")
        case .sleep: language.text("Mac in den Ruhezustand versetzen")
        }
    }

    static func completed(_ report: ConversionReport, sources: [URL]) -> Bool {
        let expected = Set(sources)
        guard !report.interrupted, !report.cancelled, !report.stoppedForNetwork, report.errorCount == 0,
              sources.count == expected.count, report.items.count == expected.count,
              Set(report.items.map(\.id)) == expected else { return false }
        var hasOutput = false
        for item in report.items where !item.skipped {
            guard let output = item.output, !expected.contains(output) else { return false }
            hasOutput = true
        }
        return hasOutput
    }

    @MainActor
    func protectsWork(in store: WorkspaceStore) -> Bool {
        if store.hasPendingEdits || store.libraryCoverDraft != nil || store.pendingNavigation != nil ||
            store.afterApply != nil || store.readingDumpMetadata { return false }
        // The pack form can contain unsaved custom fields even without a source.
        let form = store.options
        return store.sourceFolder == nil && form.name.isEmpty && form.publisher.isEmpty &&
            form.titleID.isEmpty && form.displayVersion.isEmpty && form.icon == nil &&
            form.localizedTitles.isEmpty && form.localizedIcons.isEmpty && store.packLanguages.isEmpty
    }
}

struct BatchFinishControl: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    var acceptingDrop = false
    @State private var choice = BatchFinish.none
    @State private var remaining: Int?
    @State private var failure = false

    private var settled: Bool { !store.busy && store.batchReport != nil }

    var body: some View {
        VStack(spacing: 0) {
            if store.batchReport == nil {
                Picker(language.text("Nach diesem Stapel"), selection: $choice) {
                    ForEach(BatchFinish.allCases, id: \.self) { option in
                        Text(option.title(language)).tag(option)
                            .disabled(option != .none && !option.protectsWork(in: store))
                    }
                }
                .help(language.text("Nur nach erfolgreicher Konvertierung. Du kannst die Aktion 30 Sekunden lang abbrechen."))
            } else if let remaining {
                HStack {
                    Label(choice.title(language) + " · " + String(remaining) + " s", systemImage: "timer")
                        .monospacedDigit()
                    Spacer()
                    Button(language.text("Aktion abbrechen")) { cancel() }
                }
            } else if failure {
                Text(language.text("Abschlussaktion entfällt. Prüfe den Stapel und offene Änderungen."))
                    .font(.callout).foregroundStyle(.orange)
            }
        }
        .task(id: settled) {
            guard settled, choice != .none else { return }
            await countDown(choice)
        }
        .onDisappear { if remaining != nil { cancel() } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
            .receive(on: DispatchQueue.main)) { _ in
            if remaining != nil { cancel() }
        }
    }

    private func cancel() {
        remaining = nil
        choice = .none
    }

    private func eligible(_ action: BatchFinish) -> Bool {
        !acceptingDrop && !store.hasPendingExternalOpen &&
            choice == action && store.showingConversion && settled && store.outcome == .success &&
            store.pendingBatch == nil && store.error == nil && store.conversionError == nil &&
            action.protectsWork(in: store)
    }

    @MainActor
    private func countDown(_ action: BatchFinish) async {
        guard let report = store.batchReport, eligible(action),
              BatchFinish.completed(report, sources: store.batchEntries.map(\.url)) else {
            failure = true
            return
        }
        for seconds in (1...30).reversed() {
            remaining = seconds
            let started = Date()
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !Task.isCancelled, choice == action else { return }
            guard eligible(action), (0..<5).contains(Date().timeIntervalSince(started)) else {
                cancel()
                failure = true
                return
            }
        }
        cancel()
        switch action {
        case .none: break
        case .quit: store.requestQuit()
        case .sleep:
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            process.arguments = ["sleepnow"]
            process.terminationHandler = { process in
                if process.terminationStatus != 0 {
                    Task { @MainActor in self.failure = true }
                }
            }
            do { try process.run() } catch { failure = true }
        }
    }
}
