import SwiftUI
import UniformTypeIdentifiers

struct LibraryCoverEditor: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    let draft: LibraryCoverDraft
    @State private var packageIndex: Int
    @State private var chosen: LibraryCoverImage?
    @State private var preview: NSImage?
    @State private var imageLoading = false
    @State private var choosingImage = false
    @State private var imageError: String?

    init(store: WorkspaceStore, draft: LibraryCoverDraft) {
        self.store = store
        self.draft = draft
        _packageIndex = State(initialValue: draft.packageIndex)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            WorkspaceHeading(title: language.text("Cover vormerken"), symbol: "photo", subtitle: draft.archive.url.lastPathComponent)
            Divider()
            HStack(alignment: .top, spacing: 22) {
                Group {
                    if let preview { Image(nsImage: preview).resizable().scaledToFit() }
                    else { Image(systemName: "photo.badge.plus").font(.system(size: 48)).foregroundStyle(.secondary) }
                }.frame(width: 150, height: 150).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityLabel(preview == nil ? language.text("Kein Cover") : language.text("Cover"))
                VStack(alignment: .leading, spacing: 12) {
                    Picker(language.text("Paket"), selection: $packageIndex) {
                        ForEach(draft.archive.packages) { package in
                            Text("\(package.id + 1) · \(package.kindName(in: language)) · \(package.versionString)").tag(package.id)
                        }
                    }
                    LabeledContent(language.text("Metadaten-Format"), value: language.text("Spezifikation v1"))
                    Button(language.text("Bild auswählen …")) { choosingImage = true }
                    Text(language.text("PNG oder JPEG · maximal 16 MiB")).font(.callout).foregroundStyle(.secondary)
                    if imageLoading { ProgressView().controlSize(.small) }
                }.disabled(store.busy || imageLoading)
            }
            Text(language.text("Das Cover wird im gemeinsamen Entwurf vorgemerkt. Erst Übernehmen speichert Cover, Metadaten und Dateiänderungen gemeinsam in der NUP."))
                .font(.callout).foregroundStyle(.secondary)
            if let error = imageError ?? store.libraryCoverError { Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if store.busy { ProgressView(value: store.fraction).frame(width: 100) }
                Spacer()
                Button(language.text("Abbrechen")) {
                    if store.busy { store.cancel() }
                    else { store.libraryCoverDraft = nil }
                }.keyboardShortcut(.cancelAction).disabled(imageLoading)
                Button(language.text("Cover vormerken")) {
                    guard let chosen else { return }
                    store.saveLibraryCover(draft, package: packageIndex, cover: chosen.data)
                }.studioPrimaryAction().keyboardShortcut(.defaultAction).disabled(chosen == nil || store.busy || imageLoading)
            }
            .studioDialogActions()
        }
        .padding(24).frame(width: 610)
        .interactiveDismissDisabled(store.busy || imageLoading)
        .fileImporter(isPresented: $choosingImage, allowedContentTypes: [.png, .jpeg], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls): if let url = urls.first { loadImage(url) }
            case .failure(let error): imageError = error.localizedDescription
            }
        }
    }

    private func loadImage(_ url: URL) {
        imageLoading = true; imageError = nil
        Task {
            defer { imageLoading = false }
            do {
                let image = try await Task.detached(priority: .userInitiated) {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    return try NASDiagnostics.measure(.image) { try LibraryCoverService.loadImage(url) }
                }.value
                chosen = image; preview = NSImage(data: image.thumbnail)
            } catch { imageError = error.localizedDescription }
        }
    }
}
