import SwiftUI

struct LibraryGameRow: View {
    @Environment(\.appLanguage) private var language
    let entry: LibraryEntry
    @ObservedObject var metadata: LibraryMetadataStore
    let selected: Bool
    var showID = false
    var favorite = false
    var fullPath = false
    let correctMetadata: (URL, LibraryMetadataAction) -> Void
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
                .disabled(entry.isOffline)
                .accessibilityLabel(item?.hasCover == true ? language.text("Cover ändern") : language.text("Cover hinzufügen"))
                .accessibilityValue(item?.title ?? entry.name)
                .help(language.text("Cover vormerken"))
            VStack(alignment: .leading, spacing: 3) {
                Text(item?.title ?? entry.url.deletingPathExtension().lastPathComponent)
                    .fontWeight(.semibold).lineLimit(1)
                Text(fullPath ? entry.url.path : entry.relativePath)
                    .font(.callout).foregroundStyle(selected ? Color.white : .secondary).lineLimit(1).truncationMode(.middle)
            }
            if favorite { LibraryFavoriteIcon() }
            if entry.isOffline { LibraryOfflineIcon() }
            if showID, let id = item?.titleID {
                Text(String(format: "%016llX", id)).font(.caption.monospaced()).textSelection(.enabled)
            }
            LibraryMetadataWarning(entry: entry, item: item, correctMetadata: correctMetadata)
        }
        .padding(.vertical, 5)
        .help([item?.title, entry.url.path, item?.warning(in: language)].compactMap { $0 }.joined(separator: "\n"))
    }
}

struct LibraryOfflineIcon: View {
    @Environment(\.appLanguage) private var language

    var body: some View {
        Image(systemName: "externaldrive.badge.exclamationmark")
            .foregroundStyle(.primary).padding(4).background(.regularMaterial, in: Circle())
            .accessibilityLabel(language.text("Offline · Gespeicherter Stand"))
            .help(language.text("Offline · Gespeicherter Stand"))
    }
}

struct LibraryFavoriteIcon: View {
    @Environment(\.appLanguage) private var language

    var body: some View {
        Image(systemName: "star.fill").foregroundStyle(.yellow)
            .padding(4).background(.regularMaterial, in: Circle())
            .accessibilityLabel(language.text("Favorit"))
    }
}

private struct WarningActionStyle: ViewModifier {
    private var glass = StudioGlass()

    @ViewBuilder func body(content: Content) -> some View {
        if glass.active {
            content.tint(nil as Color?)
        } else {
            content.buttonStyle(.bordered).tint(Color.studioAccent)
        }
    }
}

struct LibraryMetadataWarning: View {
    @Environment(\.appLanguage) private var language
    @State private var showingDetails = false
    let entry: LibraryEntry
    let item: LibraryItemMetadata?
    let correctMetadata: (URL, LibraryMetadataAction) -> Void

    var body: some View {
        if let item, let warning = item.warning(in: language) {
            Button { showingDetails = true } label: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.black, .yellow)
                    .frame(width: 24, height: 24)
                    .background(.regularMaterial, in: Circle())
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: warning))
            .accessibilityValue(Text(verbatim: item.title ?? entry.name))
            .help(warning)
            .popover(isPresented: $showingDetails) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top) {
                        Text(verbatim: item.title ?? entry.name)
                            .font(.headline).lineLimit(2).truncationMode(.middle)
                        Spacer()
                        Button { showingDetails = false } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(language.text("Schließen"))
                    }
                    let message = Text(verbatim: warning)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    ViewThatFits(in: .vertical) {
                        message
                        ScrollView { message.frame(maxWidth: .infinity, alignment: .leading) }
                    }
                    .frame(maxHeight: 240)
                    if entry.isOffline {
                        Text(language.text("Bibliothek offline. Verbinde das Laufwerk und lies die Bibliothek erneut ein."))
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        let editable = item.canCorrectMetadata
                        if editable {
                            Button {
                                showingDetails = false
                                correctMetadata(entry.url, .fillFromArchive)
                            } label: {
                                Label(language.text("Automatisch aus NUP ergänzen"), systemImage: "wand.and.stars")
                                    .frame(maxWidth: .infinity)
                            }
                            .studioPrimaryAction()
                            .tint(Color.studioAccent)
                            .help(language.text("Ergänzt nur fehlende Angaben im Entwurf. Erst „Übernehmen“ speichert die Änderungen."))
                        }
                        Button {
                            showingDetails = false
                            correctMetadata(entry.url, .edit)
                        } label: {
                            Label(editable ? language.text("Metadaten korrigieren …") : language.text("Diagnostizieren / reparieren …"),
                                  systemImage: editable ? "pencil" : "stethoscope")
                                .frame(maxWidth: .infinity)
                        }
                        .modifier(WarningActionStyle())
                    }
                }
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .frame(width: 310)
                .padding(16)
                .studioPopover()
            }
        }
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
    var color = Color.studioAccent

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ marker: Marker, context: Context) {
        marker.color = color
        marker.selected = selected
    }
    static func dismantleNSView(_ marker: Marker, coordinator: ()) { marker.selected = false }

    final class Marker: NSView {
        private let fill = Fill()
        var color = Color.studioAccent {
            didSet {
                guard oldValue != color else { return }
                fill.color = NSColor(color)
                fill.needsDisplay = true
            }
        }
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
        var color = NSColor(Color.studioAccent)
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            color.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
    }
}
