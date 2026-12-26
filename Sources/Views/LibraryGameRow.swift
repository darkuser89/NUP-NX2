import SwiftUI

struct LibraryGameRow: View {
    @Environment(\.appLanguage) private var language
    let entry: LibraryEntry
    @ObservedObject var metadata: LibraryMetadataStore
    let selected: Bool
    var showID = false
    var editCover: () -> Void
    var body: some View {
        let item = metadata.items[entry.url]
        HStack(spacing: 11) {
            Button(action: editCover) {
                LibraryArtwork(entry: entry, metadata: metadata, size: 46)
                    .overlay(alignment: .bottomTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.studioAccent).font(.headline).accessibilityHidden(true)
                        }
                    }
            }.buttonStyle(.plain)
                .accessibilityLabel(item?.hasCover == true ? language.text("Cover ändern") : language.text("Cover hinzufügen"))
                .accessibilityValue(item?.title ?? entry.name)
                .help(language.text("Cover vormerken"))
            VStack(alignment: .leading, spacing: 3) {
                Text(item?.title ?? entry.url.deletingPathExtension().lastPathComponent)
                    .fontWeight(.semibold).lineLimit(1)
                Text(entry.relativePath)
                    .font(.callout).foregroundStyle(selected ? Color.white : .secondary).lineLimit(1).truncationMode(.middle)
            }
            if showID, let id = item?.titleID {
                Text(String(format: "%016llX", id)).font(.caption.monospaced()).textSelection(.enabled)
            }
            if let notice = item?.notice {
                Image(systemName: "info.circle").foregroundStyle(selected ? Color.white : .secondary).accessibilityLabel(notice).help(notice)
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

// SwiftUI's macOS Table uses the system selection color even with an explicit
// tint. Keep native column resizing, range selection and keyboard navigation.
struct WorkspaceRowHighlight: NSViewRepresentable {
    let selected: Bool

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ marker: Marker, context: Context) { marker.selected = selected }
    static func dismantleNSView(_ marker: Marker, coordinator: ()) { marker.selected = false }

    final class Marker: NSView {
        private let fill = Fill()
        var selected = false { didSet { updateHighlight() } }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateHighlight()
        }

        private func updateHighlight() {
            var ancestor = superview
            while let view = ancestor, !(view is NSTableRowView) { ancestor = view.superview }
            guard selected, window != nil, let row = ancestor as? NSTableRowView else {
                fill.removeFromSuperview()
                return
            }
            guard fill.superview !== row else { return }
            fill.frame = row.bounds
            fill.autoresizingMask = [.width, .height]
            row.addSubview(fill, positioned: .below, relativeTo: nil)
        }
    }

    private final class Fill: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            NSColor(Color.studioAccent).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
    }
}
