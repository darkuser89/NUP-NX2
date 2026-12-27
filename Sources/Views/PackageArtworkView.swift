import SwiftUI
import UniformTypeIdentifiers

struct PackageArtworkButtons: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    let draft: ArchivePackageDraft
    @State private var selection: Request?

    struct Request: Identifiable {
        let id = UUID()
        let archive: NUPArchive
        let draft: ArchivePackageDraft
        let donor: URL?
    }

    private var candidates: [LibraryEntry] {
        (store.library?.entries ?? []).filter {
            !$0.isOffline && $0.url.standardizedFileURL != store.archive?.url.standardizedFileURL &&
                store.libraryMetadata.items[$0.url]?.titleID == draft.original.titleID
        }
    }

    var body: some View {
        HStack {
            Button { present(nil) } label: {
                Label(language.text("Sprach-Icons …"), systemImage: "photo.stack")
            }
            Spacer()
            Menu(language.text("Fehlende Cover ergänzen")) {
                Button(language.text("NUP oder Dump-Ordner auswählen …"), action: choose)
                if !candidates.isEmpty {
                    Divider()
                    ForEach(candidates) { item in
                        Button(item.url.path) { present(item.url) }.help(item.url.path)
                    }
                }
            }
            .fixedSize().disabled(draft.original.kind > 1 || draft.original.titleID == 0)
            .help(language.text("Nur für Basis und Update mit derselben eindeutigen Titel-ID."))
        }
        .sheet(item: $selection) { request in
            PackageArtworkView(store: store, request: request)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = language.text("NUP oder Dump-Ordner auswählen …")
        panel.message = language.text("Nur für Basis und Update mit derselben eindeutigen Titel-ID.")
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.folder, UTType(filenameExtension: "nup") ?? .data]
        if panel.runModal() == .OK, let url = panel.url { present(url) }
    }

    private func present(_ donor: URL?) {
        guard !store.busy, let archive = store.archive else { return }
        selection = Request(archive: archive, draft: draft, donor: donor)
    }
}

private struct PackageArtworkView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: WorkspaceStore
    let request: PackageArtworkButtons.Request
    @State private var plan: ArchiveArtwork?
    @State private var selected = Set<String>()
    @State private var error: String?

    private var importing: Bool { request.donor != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkspaceHeading(title: importing ? language.text("Fehlende Cover ergänzen") : language.text("Sprach-Icons"),
                             symbol: "photo.stack", subtitle: request.draft.original.titleIDString + " · " +
                             (request.donor?.path ?? request.archive.url.path))
            if importing {
                Text(language.text("Nur leere Plätze werden ergänzt. Original-Icons des geöffneten Spiels haben Vorrang. Prüfe die Auswahl und speichere sie später mit „Übernehmen“."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").textSelection(.enabled)
            }
            if let plan {
                if let notice = plan.notice {
                    Label(notice, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if plan.pictures.isEmpty {
                    ContentUnavailableView(importing ? language.text("Keine passenden freien Coverplätze.") :
                                            language.text("Keine lesbaren Icons gefunden."), systemImage: "photo")
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
                            ForEach(plan.pictures) { picture in
                                card(picture)
                            }
                        }
                    }
                }
            } else if error == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Spacer(minLength: 0)
            Divider()
            HStack {
                Button(language.text("Schließen")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if importing, let plan, !plan.pictures.isEmpty {
                    Button(language.text("Alle auswählen")) { selected = Set(plan.pictures.map(\.tag)) }
                    Button(language.text("Keine")) { selected.removeAll() }
                    Button(language.text("Vormerken (\(String(selected.count)))")) { apply(plan) }
                        .studioPrimaryAction().disabled(selected.isEmpty || store.busy)
                }
            }
            .studioDialogActions()
        }
        .padding(22).frame(width: 708, height: 535)
        .task {
            let context = JobContext()
            let request = request
            do {
                let result = try await withTaskCancellationHandler {
                    try await Task.detached(priority: .userInitiated) {
                        try ArchiveArtwork.preview(archive: request.archive, draft: request.draft,
                                                   donor: request.donor, context: context)
                    }.value
                } onCancel: { context.cancel() }
                guard !Task.isCancelled else { return }
                plan = result
                selected = Set(result.pictures.map(\.tag))
            } catch is CancellationError { }
            catch { self.error = error.localizedDescription }
        }
    }

    private func card(_ picture: ArchiveArtwork.Picture) -> some View {
        let label = picture.tag.isEmpty ? language.text("Cover") : picture.tag.uppercased()
        let source = switch picture.source {
        case .draft: language.text("Metadaten")
        case .game: language.text("Original-Icon im Spiel")
        case .donor: language.text("Anderer Dump")
        }
        return VStack(spacing: 5) {
            if let image = NSImage(data: picture.thumbnail) {
                Image(nsImage: image).resizable().scaledToFit().frame(width: 102, height: 102)
                    .clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityHidden(true)
            }
            if importing {
                Toggle(label, isOn: Binding(get: { selected.contains(picture.tag) }, set: { on in
                    if on { selected.insert(picture.tag) } else { selected.remove(picture.tag) }
                })).toggleStyle(.checkbox)
            } else { Text(label).fontWeight(.medium) }
            Text(source).font(.caption).foregroundStyle(.secondary)
            Text(picture.dimensions).font(.caption.monospacedDigit())
        }.padding(8).frame(maxWidth: .infinity)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
    }

    private func apply(_ plan: ArchiveArtwork) {
        guard !store.busy, var draft = store.editDraft else { return }
        do {
            try plan.apply(selected, to: &draft)
            store.editDraft = draft
            store.status = draft.summary
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
