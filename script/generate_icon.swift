import AppKit

// Draw in a 1024-point, bottom-left coordinate system. Keep all four margins transparent.
private typealias Path = NSBezierPath
private typealias Point = NSPoint
private typealias Rect = NSRect

private func color(_ rgb: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}

private func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) -> Path {
    Path(roundedRect: Rect(x: x, y: y, width: w, height: h), xRadius: radius, yRadius: radius)
}

private func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path {
    Path(ovalIn: Rect(x: x - r, y: y - r, width: r * 2, height: r * 2))
}

private func shade(_ path: Path, _ colors: [Int], angle: CGFloat = -90) {
    NSGradient(colors: colors.map { color($0) })!.draw(in: path, angle: angle)
}

private func outline(_ path: Path, _ ink: NSColor, _ width: CGFloat) {
    ink.setStroke()
    path.lineWidth = width
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    path.stroke()
}

private func shadow(_ path: Path, _ ink: NSColor, drop: CGFloat, blur: CGFloat) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -drop)
    shadow.shadowBlurRadius = blur
    shadow.shadowColor = ink
    shadow.set()
    ink.setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()
}

private func tile(inset: CGFloat) -> Path {
    // Use the same continuous corner on every side, including the inset highlights.
    let path = Path()
    for side in 0..<4 {
        func point(_ x: CGFloat, _ y: CGFloat) -> Point {
            let x = x + inset, y = y + inset
            switch side {
            case 0: return Point(x: x, y: y)
            case 1: return Point(x: 1024 - y, y: x)
            case 2: return Point(x: 1024 - x, y: 1024 - y)
            default: return Point(x: y, y: 1024 - x)
            }
        }
        if side == 0 { path.move(to: point(85, 330)) }
        else { path.line(to: point(85, 330)) }
        path.curve(to: point(330, 85), controlPoint1: point(85, 151), controlPoint2: point(151, 85))
    }
    path.close()
    return path
}

private func controls(x: CGFloat, left: Bool, pixels: Int) {
    let accent = left ? [0x7cefff, 0x00c8fc, 0x0078bb] : [0xffb28c, 0xff7347, 0xf44924]
    let y: CGFloat = pixels <= 32 ? (left ? 565 : 459) : (left ? 590 : 472)
    let radius: CGFloat = pixels <= 32 ? 45 : 39
    let rim = circle(x, y, radius)
    shadow(rim, color(0x000000, 0.75), drop: 6, blur: 8)
    shade(rim, accent)
    let stick = circle(x, y, radius - (pixels <= 64 ? 12 : 7))
    shade(stick, [0x222327, 0x060608])
    if pixels <= 32 { return }
    let top = circle(x, y + 3, radius - 12)
    shade(top, [0x595a5e, 0x242529, 0x101114], angle: -74)
    outline(top, color(0x000000, 0.6), 1.5)
    let buttonsY: CGFloat = left ? 468 : 594
    for (dx, dy): (CGFloat, CGFloat) in [(0, 27), (27, 0), (0, -27), (-27, 0)] {
        let button = circle(x + dx, buttonsY + dy, 15)
        shadow(button, color(0x000000, 0.8), drop: 3, blur: 4)
        shade(button, [0x77787e, 0x393a40, 0x17181b])
        outline(button, color(0x0a0a0e), 2)
    }
    if pixels >= 128 {
        let key = rounded(x + (left ? 7 : -35), 387, 28, 28, 6)
        shadow(key, color(0x000000, 0.6), drop: 2, blur: 3)
        shade(key, [0x55565a, 0x24252a])
        outline(key, color(0x141418), 2)
    }
}

private func mark(pixels: Int, in context: CGContext) {
    context.saveGState()
    if pixels == 16 {
        // At 16 px the display is only seven pixels wide. Give the parcel the full display.
        context.translateBy(x: 512, y: 512)
        context.scaleBy(x: 1.32, y: 1.18)
        context.translateBy(x: -438, y: -512)
    } else {
        context.translateBy(x: pixels <= 32 ? -20 : -9, y: 0)
    }
    let box = Path()
    box.move(to: Point(x: 438, y: 618))
    for (x, y): (CGFloat, CGFloat) in [(347, 568), (347, 460), (438, 407),
                                       (529, 460), (529, 568), (438, 618)] {
        box.line(to: Point(x: x, y: y))
    }
    box.close()
    box.move(to: Point(x: 347, y: 568))
    box.line(to: Point(x: 438, y: 516))
    box.line(to: Point(x: 529, y: 568))
    box.move(to: Point(x: 438, y: 516))
    box.line(to: Point(x: 438, y: 407))
    if pixels >= 64 {
        box.move(to: Point(x: 392.5, y: 593))
        box.line(to: Point(x: 483.5, y: 542))
    }
    outline(box, .white, pixels <= 16 ? 42 : pixels <= 32 ? 29 : pixels <= 64 ? 19 : 14)
    context.restoreGState()
    if pixels == 16 { return }

    // Outlined as a path so the mark stays identical across macOS font versions.
    let two = Path()
    two.move(to: Point(x: 551, y: 563))
    two.curve(to: Point(x: 618, y: 610), controlPoint1: Point(x: 561, y: 593), controlPoint2: Point(x: 586, y: 610))
    two.curve(to: Point(x: 683, y: 552), controlPoint1: Point(x: 658, y: 610), controlPoint2: Point(x: 683, y: 586))
    two.curve(to: Point(x: 646, y: 481), controlPoint1: Point(x: 683, y: 524), controlPoint2: Point(x: 665, y: 501))
    two.line(to: Point(x: 620, y: 455))
    two.line(to: Point(x: 686, y: 455))
    two.line(to: Point(x: 686, y: 414))
    two.line(to: Point(x: 554, y: 414))
    two.line(to: Point(x: 554, y: 448))
    two.line(to: Point(x: 612, y: 508))
    two.curve(to: Point(x: 637, y: 550), controlPoint1: Point(x: 627, y: 523), controlPoint2: Point(x: 637, y: 536))
    two.curve(to: Point(x: 615, y: 570), controlPoint1: Point(x: 637, y: 563), controlPoint2: Point(x: 628, y: 570))
    two.curve(to: Point(x: 584, y: 546), controlPoint1: Point(x: 601, y: 570), controlPoint2: Point(x: 591, y: 560))
    two.close()
    NSColor.white.setFill()
    two.fill()
}

private func drawIcon(pixels: Int) {
    let small = pixels <= 32
    let base = tile(inset: 0)
    shade(base, [0xff434c, 0xef0019, 0xc4000b, 0x9a0006], angle: -82)
    shade(tile(inset: 5), [0xff293a, 0xe60013, 0xb6000a], angle: -80)
    NSGraphicsContext.saveGraphicsState()
    base.addClip()
    let shell = rounded(123, 324, 778, 376, 124)
    shadow(shell, color(0x430006, 0.65), drop: 27, blur: 32)
    shade(shell, [0x696a72, 0x25252a, 0x0e0e10])
    shade(rounded(126, 331, 772, 365, 121), [0x44454b, 0x2d2e34, 0x212226], angle: -80)
    outline(shell, color(0x100d13), 2)
    let bezel = rounded(252, 324, 520, 376, 9)
    shade(bezel, [0x606167, 0x1e1f23, 0x121316, 0x07070a])
    shade(rounded(260, 339, 504, 345, 10), [0x111216, 0x050508])
    let rail: CGFloat = small ? 28 : pixels <= 64 ? 18 : 12
    shade(rounded(252 - rail / 2, 325, rail, 374, 3), [0x4ce7ff, 0x00c1f6, 0x009ad9])
    shade(rounded(772 - rail / 2, 325, rail, 374, 3), [0xff9973, 0xff6a43, 0xff4923])
    controls(x: 191, left: true, pixels: pixels)
    controls(x: 833, left: false, pixels: pixels)

    let screen = rounded(277, 366, 470, 292, 5)
    shade(screen, [0xff1321, 0xdf000b, 0xc6000a], angle: -77)
    if pixels >= 128 {
        let reflection = Path()
        reflection.move(to: Point(x: 264, y: 683))
        reflection.line(to: Point(x: 555, y: 683))
        reflection.line(to: Point(x: 344, y: 341))
        reflection.line(to: Point(x: 264, y: 341))
        reflection.close()
        NSGradient(starting: color(0xffffff, 0.12), ending: color(0xffffff, 0))!.draw(in: reflection, angle: -90)
    }
    mark(pixels: pixels, in: NSGraphicsContext.current!.cgContext)
    NSGraphicsContext.restoreGraphicsState()
}

// A separate document icon. At Finder list sizes keep only the silhouette,
// contrasting label and a compact mark instead of shrinking the fine print.
private func drawCartridge(pixels: Int) {
    let tiny = pixels <= 32
    let shell = rounded(183, 41, 658, 948, 86)
    shadow(shell, color(0x150006, 0.42), drop: 13, blur: 18)
    shade(shell, [0xff7e7c, 0xe11a22, 0xb5000c, 0x820006], angle: -75)
    shade(rounded(188, 50, 648, 934, 81), [0xff454a, 0xf0232d, 0xdf0918, 0xc60b18], angle: -73)
    outline(rounded(191, 54, 642, 926, 79), color(0xffffff, 0.24), 2)
    if !tiny {
        shade(rounded(410, 879, 204, 67, 10), [0x92000a, 0xcc000c])
        outline(rounded(410, 879, 204, 67, 10), color(0x720006, 0.48), 2)
    }
    let frame = rounded(222, 147, 580, 777, 33)
    shade(frame, [0xac0008, 0x8c0004, 0xff6266])
    let label = rounded(229, 155, 566, 761, 26)
    NSGraphicsContext.saveGraphicsState()
    label.addClip()
    shade(label, [0xff1122, 0xe60013, 0xc6000a], angle: -67)
    let paper = rounded(226, 247, 572, 477, 0)
    shade(paper, [0xf5f6f8, 0xffffff, 0xe8eaef], angle: -66)
    if !tiny {
        NSGraphicsContext.saveGraphicsState()
        paper.addClip()
        for x in stride(from: -220, to: 830, by: 24) {
            let stroke = Path()
            stroke.move(to: Point(x: x, y: 240))
            stroke.line(to: Point(x: x + 500, y: 740))
            outline(stroke, color(0x8893a5, 0.085), 6)
        }
        NSGraphicsContext.restoreGraphicsState()
    }
    // Split controller emblem with the generation numeral.
    let emblem = rounded(378, 754, 126, 128, 40)
    NSGraphicsContext.saveGraphicsState()
    rounded(375, 750, 59, 140, 0).addClip()
    outline(rounded(385, 761, 112, 114, 33), .white, 14)
    NSGraphicsContext.restoreGraphicsState()
    NSColor.white.setFill()
    rounded(423, 754, 12, 128, 0).fill()
    circle(406, 843, 11).fill()
    NSGraphicsContext.saveGraphicsState()
    rounded(448, 750, 60, 140, 0).addClip()
    emblem.fill()
    color(0xe60013).setFill()
    circle(476, 796, 13).fill()
    NSGraphicsContext.restoreGraphicsState()
    func text(_ value: String, y: CGFloat, size: CGFloat, ink: NSColor) {
        let font = NSFont.systemFont(ofSize: size, weight: .black)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
        let width = (value as NSString).size(withAttributes: attributes).width
        (value as NSString).draw(at: Point(x: 512 - width / 2 + (value == "2" ? 77 : 0),
                                         y: y - font.capHeight / 2 + font.descender), withAttributes: attributes)
    }
    text("2", y: 818, size: 178, ink: .white)
    if pixels <= 16 {
        let context = NSGraphicsContext.current!.cgContext
        context.saveGState()
        context.translateBy(x: 512, y: 490)
        context.scaleBy(x: 1.68, y: 1.68)
        context.translateBy(x: -512, y: -512)
        context.setBlendMode(.difference)
        mark(pixels: 16, in: context)
        context.restoreGState()
    } else {
        text("NUP", y: 485, size: 222, ink: color(0x14171f))
    }
    shade(rounded(226, 148, 572, 100, 0), [0x1f2028, 0x090a0f])
    if pixels >= 64 {
        for i in 0..<37 {
            color(0xc4c6ce, i % 3 == 0 ? 0.95 : 0.76).setFill()
            rounded(266 + CGFloat(i) * 13.5, 184, [4, 8, 3, 6, 7][i % 5], 36, 1).fill()
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    outline(label, color(0x220007, 0.27), 3)
    let arrow = Path()
    arrow.move(to: Point(x: 450, y: 121))
    arrow.line(to: Point(x: 574, y: 121))
    arrow.line(to: Point(x: 512, y: 73))
    arrow.close()
    shade(arrow, [0x98050c, 0xbe0610])
    outline(arrow, color(0xff7272, 0.48), 2)
}

private func render(pixels: Int, document: Bool = false) -> Data {
    // Supersample the smallest assets and keep the output in sRGB.
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    func canvas(_ side: Int) -> CGContext {
        CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }
    let context = canvas(1024)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    if document { drawCartridge(pixels: pixels) } else { drawIcon(pixels: pixels) }
    NSGraphicsContext.restoreGraphicsState()
    let result = canvas(pixels)
    result.interpolationQuality = .high
    result.draw(context.makeImage()!, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    return NSBitmapImageRep(cgImage: result.makeImage()!).representation(using: .png, properties: [:])!
}

let project = URL(fileURLWithPath: CommandLine.arguments[1])
if CommandLine.arguments.contains("--document") {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".iconset")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let name = "icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "") + ".png"
            try render(pixels: points * scale, document: true).write(to: folder.appendingPathComponent(name))
        }
    }
    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    iconutil.arguments = ["-c", "icns", folder.path, "-o", project.appendingPathComponent("Sources/Support/NUPDocument.icns").path]
    try iconutil.run()
    iconutil.waitUntilExit()
    if iconutil.terminationStatus != 0 { throw CocoaError(.fileWriteUnknown) }
} else {
    let directory = project.appendingPathComponent("Assets.xcassets/AppIcon.appiconset")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var entries: [[String: String]] = []
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let name = "icon-\(points)-\(scale)x.png"
            try render(pixels: points * scale).write(to: directory.appendingPathComponent(name), options: .atomic)
            entries.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
        }
    }
    let json: [String: Any] = ["images": entries, "info": ["author": "xcode", "version": 1]]
    try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("Contents.json"))
}
