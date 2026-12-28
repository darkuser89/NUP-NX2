import SwiftUI

struct LibraryOverview: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var metadata: LibraryMetadataStore
    let library: LibrarySnapshot
    let checks: LibraryCheckIndex?
    let show: (LibraryFilter) -> Void
    let compare: () -> Void

    private struct Request: Equatable {
        let library: UUID
        let metadata: Int
        let history: UUID?
    }

    private struct Summary {
        let stats: LibraryInsights
        let counts: [URL: Int]
        let request: Request
    }

    @State private var summary: Summary?
    private var request: Request { Request(library: library.id, metadata: metadata.revision, history: checks?.id) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(language.text("Bibliotheksübersicht")).font(.title2.bold())
                    Spacer()
                    if metadata.loading {
                        Text(language.text("Metadaten \(String(describing: metadata.completed))/\(String(describing: library.entries.count))"))
                            .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if summary?.request != request || checks == nil || metadata.loading {
                        ProgressView().controlSize(.small)
                    }
                }
                if let summary, summary.request.library == library.id {
                    metrics(summary.stats)
                    Divider()
                    if checks != nil, summary.request.history == checks?.id {
                        LibraryConditionPanel(counts: summary.stats.conditions, selectedOnly: false) {
                            show(LibraryFilter(condition: $0))
                        }
                        Button { show(LibraryFilter(duplicatesOnly: true)) } label: {
                            HStack {
                                Label(language.text("Mehrfache Titel-IDs"), systemImage: "square.on.square")
                                Spacer()
                                Text(String(summary.stats.repeatedIDs)).monospacedDigit()
                                Image(systemName: "chevron.right").font(.caption2)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(summary.stats.repeatedIDs == 0)
                    } else {
                        Text(language.text("Prüfverlauf wird geladen …")).foregroundStyle(.secondary)
                    }
                    Divider()
                    HStack {
                        Text(language.text("Bibliotheksordner")).font(.headline)
                        Spacer()
                        if library.folders.count > 1 {
                            Button(action: compare) {
                                Label(language.text("Bibliotheken abgleichen …"), systemImage: "arrow.left.arrow.right")
                            }
                        } else {
                            Button(language.text("Bibliotheksordner hinzufügen …"), action: store.chooseLibrary)
                        }
                    }
                    ForEach(library.folders, id: \.self) { root in
                        folder(root, count: summary.counts[root, default: 0])
                    }
                }
            }
            .padding(.horizontal, 26).padding(.top, 6).padding(.bottom, 24)
            .frame(idealWidth: 790, maxWidth: 1040, alignment: .leading).frame(maxWidth: .infinity)
        }
        .task(id: request) {
            let key = request
            if metadata.loading && summary != nil {
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            }
            let snapshot = library, items = metadata.items, index = checks
            let worker = Task.detached(priority: .utility) {
                var counts = [URL: Int]()
                for root in snapshot.folders {
                    guard !Task.isCancelled else { break }
                    counts[root] = snapshot.entries.lazy.filter { LibrarySnapshot.contains($0.url, in: root) }.count
                }
                let stats = LibraryInsights(entries: snapshot.entries, metadata: items, checks: index, overview: true)
                return Summary(stats: stats, counts: counts, request: key)
            }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            if !Task.isCancelled && request == key { summary = result }
        }
    }

    private func folder(_ root: URL, count: Int) -> some View {
        let offline = library.offlineFolders.contains(root)
        let waiting = store.libraryScans[root] != nil
        let manual = store.manualLibraryFolders.contains(root)
        let status = waiting ? language.text("Warte auf Ordner …") :
            (offline ? language.text("Offline · Gespeicherter Stand") : language.text("Verfügbar"))
        return HStack(spacing: 12) {
            Image(systemName: library.networkFolders.contains(root) ? "network" : "externaldrive")
                .font(.title2).foregroundStyle(offline ? Color.secondary : Color.accentColor)
            Button { show(LibraryFilter(folder: library.folders.count == 1 ? nil : root)) } label: {
              HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: root.path).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    HStack {
                        Text(status)
                        if manual { Text(language.text("Nur manuell")) }
                        if let date = store.lastLibraryScan[root.path] {
                            Text(date.formatted(date: .abbreviated, time: .shortened))
                                .help(language.text("Zuletzt aktualisiert"))
                        }
                    }.font(.caption).foregroundStyle(.secondary)
                }.frame(minWidth: 120, idealWidth: 300, maxWidth: .infinity, alignment: .leading)
                Spacer()
                Text(language.text("\(String(count)) NUP-Dateien")).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption2)
              }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(root.path)
            Button { store.refreshLibraryFolder(root) } label: {
                Label(language.text("Jetzt aktualisieren"), systemImage: "arrow.clockwise").labelStyle(.iconOnly)
            }.disabled(waiting).help(language.text("Jetzt aktualisieren"))
        }
    }

    private func metrics(_ stats: LibraryInsights) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                metric(language.text("Spiele"), "gamecontroller", String(stats.gameCount))
                metric(language.text("NUP-Dateien"), "doc.on.doc", String(stats.count))
                metric(language.text("Gesamtgröße"), "externaldrive", size(stats.totalBytes))
                metric(language.text("Ersparnis"), "arrow.down.right.and.arrow.up.left", size(stats.savedBytes))
            }
            if stats.comparable < stats.count {
                Text(language.text("Größenvergleich für \(String(stats.comparable)) von \(String(stats.count)) NUPs verfügbar."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func size(_ value: Int64?) -> String {
        value.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—"
    }

    private func metric(_ name: String, _ symbol: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(name, systemImage: symbol).foregroundStyle(.secondary).font(.callout)
            Text(value).font(.title.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
