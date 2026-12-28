import AppKit
import SwiftUI

struct LibraryInsightsView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    let entries: [LibraryEntry]
    let selection: Set<URL>
    @ObservedObject var metadata: LibraryMetadataStore
    @ObservedObject var store: WorkspaceStore
    let checks: LibraryCheckIndex?
    let filterLibrary: (LibraryCondition) -> Void
    @State private var selectedOnly = false
    @State private var page = Page.totals
    @State private var insights: LibraryInsights?
    @StateObject private var comparison = Comparison()

    private enum Page { case totals, storage, versions, duplicates, files }

    init(entries: [LibraryEntry], selection: Set<URL>, metadata: LibraryMetadataStore,
         store: WorkspaceStore, compareFiles: Bool = false, checks: LibraryCheckIndex?,
         filterLibrary: @escaping (LibraryCondition) -> Void) {
        self.entries = entries
        self.selection = selection
        self.metadata = metadata
        self.store = store
        self.checks = checks
        self.filterLibrary = filterLibrary
        _selectedOnly = State(initialValue: compareFiles)
        _page = State(initialValue: compareFiles ? .files : .totals)
    }

    private struct Scope: Equatable {
        let selectedOnly: Bool
        let revision: Int
        let checksID: UUID?
    }

    @MainActor private final class Comparison: ObservableObject {
        @Published private(set) var report: LibraryDuplicateCheck.Report?
        @Published private(set) var estimate: LibraryStorageEstimate?
        @Published private(set) var files: LibraryFileComparison.Report?
        @Published private(set) var fileError: String?
        @Published private(set) var attempted = false
        private var request = UUID()

        func reset() {
            request = UUID()
            attempted = false
            report = nil
            estimate = nil
            files = nil
            fileError = nil
        }

        func measure(_ entries: [LibraryEntry], store: WorkspaceStore) {
            guard !store.busy, !entries.isEmpty else { return }
            estimate = nil
            request = UUID()
            let token = request
            store.perform(.localized("Ersparnis schätzen")) { context in
                let measured = try LibraryStorageEstimate.measure(entries, context: context)
                Task { @MainActor in
                    if self.request == token { self.estimate = measured }
                }
                var job = JobResult(message: .localized("Speicheranalyse abgeschlossen."))
                job.duplicateFailures = measured.failures.count
                return job
            }
        }

        func compare(_ entries: [LibraryEntry], deep: Bool, store: WorkspaceStore) {
            guard !store.busy, entries.count == 2 else { return }
            files = nil
            fileError = nil
            request = UUID()
            let token = request
            store.perform(.localized("Dateivergleich"), transfer: deep, reportFailure: { self.fileError = $0 }) { context in
                let result = try LibraryFileComparison.compare(entries, deep: deep, context: context)
                Task { @MainActor in
                    if self.request == token { self.files = result }
                }
                return JobResult(message: .localized("Dateivergleich abgeschlossen."))
            }
        }

        func run(entries: [LibraryEntry], store: WorkspaceStore) {
            guard !store.busy, entries.count > 1 else { return }
            request = UUID()
            report = nil
            attempted = true
            let token = request
            store.perform(.localized("Inhalte vergleichen"), transfer: true) { context in
                let result = try LibraryDuplicateCheck.scan(entries, context: context)
                Task { @MainActor in
                    if self.request == token { self.report = result }
                }
                var job = JobResult(message: result.message)
                job.duplicateFailures = result.failures.count
                return job
            }
        }
    }

    private var scope: [LibraryEntry] {
        selectedOnly || page == .files ? entries.filter { selection.contains($0.url) } : entries
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                WorkspaceHeading(title: language.text("Bibliotheksstatistik"), symbol: "chart.bar.fill",
                                 subtitle: language.text("\(String(scope.count)) NUP-Dateien"))
                if !selection.isEmpty && page != .files {
                    Picker(language.text("Umfang"), selection: $selectedOnly) {
                        Text(language.text("Bibliothek")).tag(false)
                        Text(language.text("Auswahl")).tag(true)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize().disabled(store.busy)
                }
            }
            Picker(language.text("Ansicht"), selection: $page) {
                Text(language.text("Statistik")).tag(Page.totals)
                Text(language.text("Speicher")).tag(Page.storage)
                Text(language.text("Versionen")).tag(Page.versions)
                Text(language.text("Gleiche Inhalte")).tag(Page.duplicates)
                if selection.count == 2 {
                    Text(language.text("Dateivergleich")).tag(Page.files)
                }
            }.labelsHidden().pickerStyle(.segmented).disabled(store.busy)
            if metadata.loading && page != .duplicates && page != .files {
                ProgressView(value: Double(metadata.completed), total: Double(max(1, entries.count))) {
                    Text(language.text("Vorläufige Statistik · Metadaten werden geladen …"))
                }
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            footer
        }
        .padding(24).frame(width: 760, height: 558)
        .interactiveDismissDisabled(store.busy)
        .onChange(of: selectedOnly) {
            comparison.reset()
            insights = nil
        }
        .task(id: Scope(selectedOnly: selectedOnly, revision: metadata.revision, checksID: checks?.id)) {
            // Coalesce publications while a large library is still loading.
            if metadata.loading {
                do { try await Task.sleep(for: .milliseconds(150)) }
                catch { return }
            }
            let files = selectedOnly ? entries.filter { selection.contains($0.url) } : entries
            let items = metadata.items, index = checks
            let snapshot = await Task.detached(priority: .utility) {
                LibraryInsights(entries: files, metadata: items, checks: index)
            }.value
            if !Task.isCancelled { insights = snapshot }
        }
    }

    @ViewBuilder private var content: some View {
        if page == .duplicates { duplicates }
        else if page == .files {
            LibraryComparisonPanel(entries: scope, store: store, report: comparison.files,
                                   error: comparison.fileError) { deep in
                comparison.compare(scope, deep: deep, store: store)
            }
        }
        else if let insights {
            if page == .totals { totals(insights) }
            else if page == .storage {
                LibraryStoragePanel(stats: insights, metadata: metadata, store: store, estimate: comparison.estimate) {
                    comparison.measure($0, store: store)
                }
            }
            else { versions(insights.comparisons) }
        } else { ProgressView() }
    }

    private var footer: some View {
        HStack {
            if store.busy {
                Button(language.text("Abbrechen"), action: store.cancel).keyboardShortcut(.cancelAction)
            } else {
                Button(language.text("Schließen")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if page == .duplicates {
                    Button(language.text("Inhalte vergleichen")) {
                        comparison.run(entries: scope, store: store)
                    }.buttonStyle(.borderedProminent).disabled(scope.filter { !$0.isOffline }.count < 2)
                }
            }
        }
    }

    private func bytes(_ count: Int64?) -> String {
        guard let count else { return "—" }
        return ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    private func metric(_ label: String, _ icon: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(label, systemImage: icon).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.title2.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private func totals(_ stats: LibraryInsights) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    metric(language.text("NUP-Dateien"), "doc.on.doc", String(stats.count))
                    metric(language.text("Spiele"), "gamecontroller", String(stats.gameCount))
                    metric(language.text("DLC-Pakete"), "shippingbox", String(stats.dlcs))
                }
                HStack {
                    metric(language.text("Gesamtgröße"), "internaldrive", bytes(stats.totalBytes))
                    metric(language.text("Entpackt"), "arrow.up.left.and.arrow.down.right",
                           bytes(stats.comparable > 0 ? stats.unpackedBytes : nil))
                    if let saved = stats.savedBytes, saved < 0 {
                        metric(language.text("Mehrbedarf"), "plus.circle", bytes(-saved))
                    } else {
                        metric(language.text("Ersparnis"), "arrow.down.right.and.arrow.up.left", bytes(stats.savedBytes))
                    }
                }
                if checks != nil {
                    LibraryConditionPanel(counts: stats.conditions, selectedOnly: selectedOnly) { condition in
                        filterLibrary(condition)
                        dismiss()
                    }
                }
                Text(language.text("Spiele zählen einmal je Titel-ID. DLC-Pakete zählen pro NUP."))
                Text(language.text("Die Ersparnis vergleicht die entpackten Dateien mit der Größe der NUPs einschließlich Metadaten."))
                if stats.comparable != stats.count {
                    Label(language.text("Größenvergleich für \(String(stats.comparable)) von \(String(stats.count)) NUPs verfügbar."),
                          systemImage: "info.circle")
                }
                if stats.missingID > 0 {
                    Label(language.text("Ohne Titel-ID · \(String(stats.missingID))"), systemImage: "exclamationmark.triangle")
                }
            }
            .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func versions(_ games: [LibraryInsights.Game]) -> some View {
        if games.isEmpty {
            ContentUnavailableView(language.text("Keine mehrfachen Titel-IDs"), systemImage: "rectangle.stack")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text(language.text("Verglichen werden NUPs mit gleicher Titel-ID. Die interne Version stammt aus dem neuesten Update oder dem Basispaket."))
                        .font(.callout).foregroundStyle(.secondary)
                    ForEach(games) { game in
                        VStack(alignment: .leading, spacing: 9) {
                            HStack {
                                Text(game.title).font(.headline).lineLimit(2)
                                Spacer()
                                Text(String(format: "%016llX", game.id)).font(.callout.monospaced())
                            }
                            ForEach(game.versions) { version in
                                Divider()
                                fileRow(version.entry, item: version.item)
                            }
                        }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }
    }

    private func fileRow(_ entry: LibraryEntry, item: LibraryItemMetadata?) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 14) {
                    if let item {
                        Text(item.displayVersion ?? "—").fontWeight(.semibold).lineLimit(1)
                            .help(language.text("Angezeigte Version"))
                        Text("NCM " + (item.internalVersion.map(String.init) ?? "—"))
                        Text(verbatim: "DLC × \(item.dlcCount)")
                        Text(item.compression?.filenameCodec ?? "—")
                    }
                    Spacer()
                    Text(bytes(item?.revision?.size ?? entry.size))
                }
                .monospacedDigit()
                Text(entry.url.path).font(.callout).lineLimit(2).truncationMode(.middle)
                    .textSelection(.enabled).foregroundStyle(.secondary).help(entry.url.path)
            }
            Button { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) } label: {
                Label(language.text("Im Finder anzeigen"), systemImage: "magnifyingglass")
            }.buttonStyle(.borderless).labelStyle(.iconOnly).help(language.text("Im Finder anzeigen"))
                .disabled(entry.isOffline)
        }
    }

    private var duplicates: some View {
        VStack(alignment: .leading, spacing: 12) {
            if scope.contains(where: \.isOffline) {
                Label(language.text("Offline-Dateien werden übersprungen."), systemImage: "info.circle")
            }
            Text(language.text("Nur bei übereinstimmenden Dateibäumen und Prüfsummen liest die App die Spieldaten vollständig. Sie prüft die entpackten Inhalte per SHA-256. Namen der NUPs, Kompression und Metadaten dürfen abweichen. Es wird nichts gelöscht."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if store.busy { WorkspaceProgress(store: store) }
            else if let report = comparison.report {
                Text(report.message.text(in: language)).fontWeight(.semibold)
                results(report)
            } else if comparison.attempted {
                Text(store.status.text(in: language)).foregroundStyle(.secondary)
            } else if scope.count < 2 {
                Text(language.text("Bitte mindestens zwei NUP-Dateien auswählen."))
            }
        }
    }

    private func results(_ report: LibraryDuplicateCheck.Report) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(report.groups) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        Label(language.text("Gleiche Inhalte") + " × \(group.entries.count)", systemImage: "checkmark.seal")
                            .font(.headline)
                        ForEach(group.entries) { entry in
                            Divider()
                            fileRow(entry, item: metadata.items[entry.url])
                        }
                    }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                }
                ForEach(report.failures) { error in
                    VStack(alignment: .leading, spacing: 4) {
                        Label(error.id.path, systemImage: "exclamationmark.triangle")
                            .lineLimit(2).truncationMode(.middle).help(error.id.path)
                        Text(error.message).font(.callout).foregroundStyle(.secondary)
                    }.textSelection(.enabled)
                }
            }
        }
    }
}

struct LibraryConditionPanel: View {
    @Environment(\.appLanguage) private var language
    let counts: [LibraryCondition: Int]
    let selectedOnly: Bool
    let show: (LibraryCondition) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(language.text("Zustand der Bibliothek")).font(.headline).foregroundStyle(.primary)
            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 4) {
                    row(.verified, "checkmark.circle", .green)
                    row(.unchecked, "clock", .secondary)
                    row(.fileErrors, "exclamationmark.octagon", .red)
                    row(.repairable, "wrench.and.screwdriver", .orange)
                    row(.unreadable, "doc.badge.ellipsis", .orange)
                }
                Divider()
                VStack(spacing: 4) {
                    row(.missingMetadata, "exclamationmark.triangle", .orange)
                    row(.missingCover, "photo", .secondary)
                    row(.missingVersion, "number", .secondary)
                    row(.offline, "externaldrive.badge.exclamationmark", .secondary)
                }
            }
            Text(language.text("Prüfstatus laut lokalem Verlauf für den geladenen Dateistand. Eine NUP kann mehrere Hinweise haben."))
                .font(.caption).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ condition: LibraryCondition, _ icon: String, _ color: Color) -> some View {
        let count = counts[condition, default: 0]
        let actionable = !selectedOnly && count > 0
        return Button { show(condition) } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).frame(width: 18).foregroundStyle(count > 0 ? color : Color.secondary)
                Text(condition.label(language))
                Spacer(minLength: 4)
                Text(String(count)).monospacedDigit().fontWeight(.medium)
                Image(systemName: "chevron.right").font(.caption2).opacity(actionable ? 1 : 0)
            }
            .foregroundStyle(count > 0 ? Color.primary : Color.secondary)
            .padding(.vertical, 3).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!actionable)
        .help(actionable ? language.text("In der Bibliothek anzeigen") : condition.label(language))
    }
}
