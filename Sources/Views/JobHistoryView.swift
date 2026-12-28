import SwiftUI

private func performance(_ seconds: Double, rate: Double?) -> String {
    let duration = Duration.seconds(max(0, seconds)).formatted(.time(pattern: .hourMinuteSecond))
    guard let rate, rate > 0 else { return duration }
    return duration + "  ·  Ø " + (rate / 1_000_000).formatted(.number.precision(.fractionLength(1))) + " MB/s"
}

struct JobHistoryView: View {
    private enum Page { case queue, jobs, changes }
    @ObservedObject var store: WorkspaceStore
    @Environment(\.appLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    @State private var page: Page = .queue
    @State private var events: [StudioHistory.Event] = []
    @State private var search = ""
    @State private var selected: StudioHistory.Event?
    @State private var confirmClear = false
    @State private var clearing = false
    @State private var date = Date(timeIntervalSinceNow: 3600)

    private var filtered: [StudioHistory.Event] {
        events.filter { row in
            guard row.isJob == (page == .jobs) else { return false }
            if page == .changes, let filter = store.historyFilter, filter != row.url { return false }
            return search.isEmpty || [row.title, row.detail, row.url?.path ?? ""].contains { $0.localizedStandardContains(search) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkspaceHeading(title: language.text("Aufträge und Verlauf"), symbol: "list.bullet.rectangle",
                             subtitle: language.text("Lokal auf diesem Mac"))
            Picker("", selection: $page) {
                Text(language.text("Warteschlange")).tag(Page.queue)
                Text(language.text("Auftragsverlauf")).tag(Page.jobs)
                Text(language.text("Änderungsverlauf")).tag(Page.changes)
            }.labelsHidden().pickerStyle(.segmented)
            if store.busy {
                VStack(alignment: .leading) {
                    HStack {
                        Text(store.status.text(in: language)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if let started = store.startedJob {
                            TimelineView(.periodic(from: .now, by: 1)) { clock in
                                let elapsed = clock.date.timeIntervalSince(started.date)
                                Text(performance(elapsed, rate: (store.context?.meter?.transferred ?? 0) / max(0.1, elapsed)))
                                    .monospacedDigit().font(.callout)
                            }
                        }
                        if store.context?.meter != nil { PauseControl(store: store) }
                        Button(language.text("Abbrechen"), action: store.cancel)
                    }
                    ProgressView(value: store.fraction)
                }
            }
            if let error = store.jobNotice {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    .lineLimit(3).help(error).textSelection(.enabled)
            }
            if page == .queue { queue } else { timeline }
            Divider()
            HStack {
                Button(language.text("Schließen")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if page != .queue {
                    Button(language.text("Verlauf löschen …")) { confirmClear = true }
                        .disabled(store.busy || clearing || events.isEmpty)
                }
            }
        }
        .padding(22).frame(width: 760, height: 565)
        .onAppear {
            if store.historyFilter != nil { page = .changes }
            else if store.pendingBatch == nil && !store.busy { page = .jobs }
            if let saved = store.pendingBatch?.scheduledAt { date = saved }
        }
        .task(id: store.busy) { await refresh() }
        .confirmationDialog(language.text("Beide Verläufe und gesicherte Metadaten löschen?"),
                            isPresented: $confirmClear, titleVisibility: .visible) {
            Button(language.text("Verlauf löschen"), role: .destructive) {
                clearing = true
                Task { await refresh(clear: true); clearing = false }
            }
            Button(language.text("Abbrechen"), role: .cancel) {}
        } message: { Text(language.text("NUP-Dateien und offene Aufträge bleiben erhalten.")) }
        .alert(language.text("Letzte Änderung rückgängig machen?"), isPresented: Binding(
            get: { selected != nil }, set: { if !$0 { selected = nil } }), presenting: selected) { event in
            Button(language.text("Wiederherstellen")) { store.restoreHistory(event) }
            Button(language.text("Abbrechen"), role: .cancel) {}
        } message: { event in
            Text((event.url?.path ?? "") + "\n\n" + language.text("Die vorherigen Metadaten der betroffenen Pakete werden einschließlich Cover zurückgeschrieben."))
        }
    }

    private func refresh(clear: Bool = false) async {
        guard let history = store.history else { return }
        do {
            let result = try await Task.detached(priority: .utility) {
                if clear { try history.clear() }
                return try history.events()
            }.value
            if !Task.isCancelled { events = result }
        } catch { store.jobNotice = error.localizedDescription }
    }

    @ViewBuilder private var queue: some View {
        if let saved = store.pendingBatch {
            HStack {
                Label(saved.options.codec.shortName + " · " + language.text("\(String(saved.items.count)) ausstehend"),
                      systemImage: "tray.full").font(.headline)
                Spacer()
                if saved.runnable.contains(where: { $0.failed == true }) {
                    Button(language.text("Nur Fehler wiederholen")) { store.startAfterJobs = true; dismiss() }
                        .disabled(store.hasPendingEdits)
                }
                Button(language.text("Jetzt starten")) { store.startAfterJobs = false; dismiss() }
                    .disabled(saved.runnable.isEmpty || store.hasPendingEdits).buttonStyle(.borderedProminent)
            }.disabled(store.busy || store.recovering || store.readingDumpMetadata)
            if store.hasPendingEdits {
                Text(language.text("Vor der Konvertierung Änderungen übernehmen oder verwerfen.")).foregroundStyle(.orange)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(saved.items, id: \.source) { item in
                        HStack {
                            Image(systemName: item.held == true ? "pause.circle" :
                                    item.failed == true ? "exclamationmark.triangle" : "clock")
                                 .foregroundStyle(item.failed == true ? Color.orange : .secondary)
                                 .accessibilityLabel(item.held == true ? language.text("Pausiert") :
                                    item.failed == true ? language.text("Fehler") : language.text("Warteschlange"))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.source.lastPathComponent).fontWeight(.medium).help(item.source.path)
                                Text("→ " + item.destination.path).font(.callout).foregroundStyle(.secondary).help(item.destination.path)
                            }.lineLimit(1).truncationMode(.middle)
                            Spacer()
                            QueueButtons(up: saved.items.first?.source != item.source,
                                         down: saved.items.last?.source != item.source, held: item.held == true,
                                         skip: item.pendingOutput == nil) { store.changeSaved(item.source, action: $0) }
                        }
                        Divider()
                    }
                }.padding(.horizontal, 4)
            }.disabled(store.busy)
            HStack {
                if let scheduled = saved.scheduledAt {
                    Label(scheduled.formatted(date: .abbreviated, time: .shortened), systemImage: "calendar.badge.clock")
                    Button(language.text("Zeitplan entfernen")) { store.schedule(nil) }
                } else {
                    DatePicker(language.text("Startzeit"), selection: $date, displayedComponents: [.date, .hourAndMinute])
                    Button(language.text("Start planen")) {
                        guard date > Date() else { return }
                        store.schedule(date)
                        if store.pendingBatch?.scheduledAt == date { dismiss() }
                    }
                        .disabled(saved.runnable.isEmpty || date <= Date())
                }
                Spacer()
            }.disabled(store.busy)
            Text(language.text("Start bei geöffneter App und freier Warteschlange. Pausierte Aufträge warten. Alle Originale bleiben erhalten."))
                .font(.callout).foregroundStyle(.secondary)
        } else {
            ContentUnavailableView(language.text("Keine offenen Konvertierungen"), systemImage: "tray",
                description: Text(language.text("Wähle in der Konvertierung „Für später speichern“, um einen Start zu planen.")))
        }
    }

    private var timeline: some View {
        let rows = filtered
        return VStack(alignment: .leading) {
            HStack {
                TextField(language.text("Verlauf durchsuchen"), text: $search).textFieldStyle(.roundedBorder)
                if page == .changes, let url = store.historyFilter {
                    Button { store.historyFilter = nil } label: {
                        Label(url.lastPathComponent, systemImage: "xmark.circle").lineLimit(1).truncationMode(.middle)
                    }.help(url.path)
                }
            }
            if rows.isEmpty {
                ContentUnavailableView(language.text("Noch keine Vorgänge."), systemImage: "clock.arrow.circlepath")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(rows) { event in
                            HistoryRow(store: store, event: event, restore: { selected = event })
                            Divider()
                        }
                    }.padding(5)
                }
            }
        }
    }
}

private struct HistoryRow: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    let event: StudioHistory.Event
    let restore: () -> Void
    @State private var thumbnail: NSImage?
    @State private var expanded = false

    private var title: String {
        switch event.kind {
        case .job, .conversion: event.title
        case .metadata: language.text("Metadaten geändert")
        case .cover: language.text("Cover geändert")
        case .files: language.text("Dateien geändert")
        case .repair: language.text("Reparatur")
        case .restored: language.text("Metadaten wiederhergestellt.")
        case .verified: language.text("Vollständig geprüft")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Image(systemName: event.outcome == .success ? "checkmark.circle.fill" :
                    event.outcome == .cancelled ? "stop.circle" : "exclamationmark.triangle.fill")
                    .foregroundStyle(event.outcome == .success ? Color.green : .orange)
                Text(title).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Spacer()
                if let seconds = event.seconds { Text(performance(seconds, rate: event.rate)).monospacedDigit() }
                Text(event.date.formatted(date: .abbreviated, time: .standard)).foregroundStyle(.secondary)
            }
            if let url = event.url {
                Text(url.path).lineLimit(1).truncationMode(.middle).help(url.path).textSelection(.enabled)
            }
            if !event.detail.isEmpty {
                Text(event.detail).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if event.hasSnapshot {
                HStack {
                    Button(language.text("Vorheriges Cover")) { expanded.toggle() }
                    Spacer()
                    if store.canRestore(event) {
                        Button(language.text("Rückgängig machen …"), action: restore)
                    } else if event.restorable {
                        Text(language.text("Zum Wiederherstellen die NUP ohne offene Änderungen schreibbar öffnen."))
                            .foregroundStyle(.secondary)
                    }
                }.disabled(store.busy).controlSize(.small)
                if expanded {
                    if let thumbnail {
                        Image(nsImage: thumbnail).resizable().scaledToFit().frame(height: 86)
                    } else { Text(language.text("Kein vorheriges Cover verfügbar.")).foregroundStyle(.secondary) }
                }
            }
        }
        .font(.callout)
        .task(id: expanded) {
            guard expanded, let history = store.history else { return }
            let item = event
            let data = await Task.detached(priority: .utility) { history.previousCover(item) }.value
            if !Task.isCancelled { thumbnail = data.flatMap(NSImage.init(data:)) }
        }
    }
}

private struct QueueButtons: View {
    @Environment(\.appLanguage) private var language
    let up: Bool
    let down: Bool
    let held: Bool
    let skip: Bool
    let change: (SavedBatch.Action) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button { change(.up) } label: { Label(language.text("Nach oben"), systemImage: "chevron.up") }.disabled(!up)
            Button { change(.down) } label: { Label(language.text("Nach unten"), systemImage: "chevron.down") }.disabled(!down)
            Button { change(.hold) } label: {
                Label(held ? language.text("Fortsetzen") : language.text("Pausieren"), systemImage: held ? "play.fill" : "pause.fill")
            }.help(held ? language.text("Fortsetzen") : language.text("Für später pausieren"))
            Button { change(.skip) } label: { Label(language.text("Überspringen"), systemImage: "forward.end.fill") }
                .help(language.text("Überspringen")).disabled(!skip)
        }.labelStyle(.iconOnly).controlSize(.small)
    }
}

struct LiveQueueView: View {
    @Environment(\.appLanguage) private var language
    let live: LiveBatch
    @Binding var error: String?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let state = live.state()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if state.order.isEmpty { ProgressView(language.text("Dateien werden vorbereitet …")).controlSize(.small) }
                    ForEach(state.order, id: \.self) { url in
                        HStack {
                            let active = state.current == url
                            Image(systemName: active ? "arrow.triangle.2.circlepath" : "clock")
                                .foregroundStyle(active ? Color.studioAccent : .secondary)
                            Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(url.path)
                            Spacer()
                            if let decision = state.decisions[url] {
                                Text(decision == .hold ? language.text("Pausiert") : language.text("Übersprungen"))
                            } else if !state.queued.contains(url) {
                                Text(language.text("Übersprungen · Bereits RAW (unkomprimiert)")).foregroundStyle(.secondary)
                            } else {
                                let appended = state.appended.contains(url)
                                QueueButtons(up: !active && state.order.first(where: {
                                                $0 != state.current && state.appended.contains($0) == appended
                                             }) != url,
                                             down: !active && state.order.last(where: {
                                                state.appended.contains($0) == appended
                                             }) != url, held: false,
                                             skip: !state.receipts.contains(url)) { action in
                                    Task {
                                        do { try await Task.detached { try live.change(url, action: action) }.value }
                                        catch { self.error = error.localizedDescription }
                                    }
                                }
                            }
                        }
                    }
                }.padding(.horizontal, 5)
            }
        }.frame(height: 130)
    }
}
