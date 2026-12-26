import QuickLookThumbnailing
import ImageIO

final class ThumbnailProvider: QLThumbnailProvider {
    private static let work = DispatchQueue(label: "de.local.nupstudio.thumbnail", qos: .utility)
    private static let card: CGImage? = {
        guard let url = Bundle(for: ThumbnailProvider.self).url(forResource: "NUPDocument", withExtension: "icns"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceThumbnailMaxPixelSize: 1024]
        let indices = 0..<CGImageSourceGetCount(source)
        let best = indices.max { a, b in
            func width(_ i: Int) -> Int {
                let properties = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
                return properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
            }
            return width(a) < width(b)
        }
        guard let best else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, best, options as CFDictionary)
    }()

    override func provideThumbnail(for request: QLFileThumbnailRequest,
                                   _ handler: @escaping (QLThumbnailReply?, Error?) -> Void) {
        let size = request.maximumSize
        let side = min(size.width, size.height)
        let pixels = side * request.scale
        guard pixels.isFinite, pixels >= 32, side > 0, FinderCoverPreference.enabled else {
            return handler(nil, nil)
        }
        let file = request.fileURL
        Self.work.async {
            autoreleasepool {
                var reader = CartridgeReader()
                // Honor a switch-off while this request was waiting in the queue.
                guard FinderCoverPreference.enabled else { return handler(nil, nil) }
                let style = FinderCoverPreference.style
                let target = style == .icon ? pixels : pixels * 0.6
                guard let cover = reader.cover(at: file, pixels: Int(min(576, ceil(target)))),
                      FinderCoverPreference.enabled else { return handler(nil, nil) }
                let reply: QLThumbnailReply
                switch style {
                case .icon:
                    let size = GameIconArtwork.size(for: cover, side: side)
                    reply = QLThumbnailReply(contextSize: size, drawing: { context in
                        GameIconArtwork.draw(cover: cover, in: context)
                        return true
                    })
                case .card:
                    guard let card = Self.card else { return handler(nil, nil) }
                    reply = QLThumbnailReply(contextSize: CartridgeArtwork.size(height: side), drawing: { context in
                        CartridgeArtwork.draw(card: card, cover: cover, in: context)
                        return true
                    })
                }
                reply.extensionBadge = ""
                handler(reply, nil)
            }
        }
    }
}
