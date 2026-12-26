import Cocoa
import Quartz
import SwiftUI

final class PreviewViewController: NSViewController, QLPreviewingController {
    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 670, height: 380))
        preferredContentSize = view.frame.size
    }

    func preparePreviewOfFile(at url: URL) async throws {
        let result = await Task.detached(priority: .userInitiated) {
            var reader = CartridgeReader()
            return reader.preview(at: url)
        }.value
        try Task.checkCancellation()
        guard let result else { throw CocoaError(.fileReadCorruptFile) }
        let host = NSHostingView(rootView: PreviewDetails(info: result, filename: url.lastPathComponent))
        host.frame = view.bounds
        host.autoresizingMask = [.width, .height]
        view.subviews = [host]
    }
}

struct PreviewDetails: View {
    let info: FinderPreviewInfo
    let filename: String

    private var art: some View {
        Group {
            if let cover = info.cover {
                Image(decorative: cover, scale: 1, orientation: .up).resizable().scaledToFit()
            } else {
                Image(systemName: "shippingbox.fill").font(.system(size: 55))
                    .foregroundStyle(.red).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary)
            }
        }
        .aspectRatio(1, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(0.14), radius: 8, y: 4)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 26) {
                        art.frame(width: 220, height: 220)
                        details.frame(minWidth: 300)
                    }
                    VStack(spacing: 20) {
                        art.frame(maxWidth: 168, maxHeight: 168)
                        details
                    }
                }
                .padding(26).frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(info.title ?? (filename as NSString).deletingPathExtension)
                .font(.title2.bold()).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            if let publisher = info.publisher { Text(publisher).foregroundStyle(.secondary).lineLimit(2) }
            Divider()
            LabeledContent("Titel-ID") { Text(info.titleID).monospaced() }
            LabeledContent("Version", value: info.version ?? "—")
            LabeledContent("Pakete", value: String(info.packages))
            LabeledContent("Updates / DLCs", value: "\(info.updates) / \(info.dlcs)")
            LabeledContent("Kompression", value: info.compression ?? "—")
            LabeledContent("Dateigröße", value: ByteCountFormatter.string(fromByteCount: Int64(info.size), countStyle: .file))
        }
        .textSelection(.enabled)
    }
}
