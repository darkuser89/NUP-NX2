import SwiftUI

struct LibraryGameRow: View {
    @Environment(\.appLanguage) private var language
    let entry: LibraryEntry
    @ObservedObject var metadata: LibraryMetadataStore
    var editCover: () -> Void
    var body: some View {
        let item = metadata.items[entry.url]
        HStack(spacing: 11) {
            Button(action: editCover) {
                LibraryArtwork(entry: entry, metadata: metadata, size: 46)
            }.buttonStyle(.plain)
                .accessibilityLabel(item?.hasCover == true ? language.text("Cover ändern") : language.text("Cover hinzufügen"))
                .help(language.text("Cover vormerken"))
            VStack(alignment: .leading, spacing: 3) {
                Text(item?.title ?? entry.url.deletingPathExtension().lastPathComponent)
                    .fontWeight(.semibold).lineLimit(1)
                Text(entry.relativePath)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            if let notice = item?.notice {
                Image(systemName: "info.circle").foregroundStyle(.secondary).help(notice)
            }
        }
        .padding(.vertical, 5)
        .help(item?.title.map { $0 + "\n" + entry.relativePath } ?? entry.relativePath)
    }
}

struct LibraryArtwork: View {
    let entry: LibraryEntry
    @ObservedObject var metadata: LibraryMetadataStore
    let size: CGFloat
    @State private var cover: NSImage?
    @State private var generation: UUID?
    @State private var itemID: UUID?

    var body: some View {
        let item = metadata.items[entry.url]
        let shape = RoundedRectangle(cornerRadius: size * 0.17)
        Group {
            if let cover { Image(nsImage: cover).resizable().scaledToFit() }
            else {
                Image(systemName: size > 60 ? "gamecontroller.fill" : "photo.badge.plus")
                    .font(.system(size: size * 0.38, weight: .medium)).foregroundStyle(.tint)
            }
        }
        .frame(width: size, height: size)
        .background(.tint.opacity(0.10), in: shape).clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.08)))
        .accessibilityHidden(true)
        .onAppear(perform: refreshCover)
        .onChange(of: item?.id) { refreshCover() }
    }

    private func refreshCover() {
        let item = metadata.items[entry.url]
        if generation != metadata.generation || itemID != item?.id {
            cover = nil; generation = metadata.generation; itemID = item?.id
        }
        guard item?.hasCover == true else { cover = nil; return }
        if let image = metadata.cover(for: entry.url) { cover = image }
        else if cover == nil { metadata.ensureCover(for: entry) }
    }
}
