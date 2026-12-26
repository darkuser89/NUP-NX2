import Foundation

/// Matching encoder output is evidence for a level, not an on-disk setting.
struct ZstandardLevelEstimate: Equatable, Sendable {
    let candidates: [Int]
    let samples: Int

    var label: AppMessage {
        if samples == 0 { return .localized("Keine passende Stichprobe") }
        if candidates.isEmpty { return .localized("Stufe unbekannt") }
        if candidates.count == 1 { return .localized("Stufe ≈ \(String(candidates[0]))") }
        return .localized("Stufe mehrdeutig")
    }

    var details: AppMessage {
        if samples == 0 { return .localized("Keine Zstandard-Datei bis 4 MiB für den Vergleich gefunden.") }
        if candidates.isEmpty { return .localized("Keine gemeinsame Stufe von 1 bis 19 passt zu den Stichproben.") }
        let levels = candidates.map(String.init).joined(separator: ", ")
        return .localized("Zstandard · Stichproben: \(String(samples)) · Passende Stufen: \(levels)")
    }
}

enum NUPCompressionCodec: UInt8, CaseIterable, Sendable {
    case raw = 0, zstandard = 1, lz4b = 2

    var shortName: String {
        switch self {
        case .raw: "RAW"
        case .zstandard: "ZSTD"
        case .lz4b: "LZ4B"
        }
    }

    func name(in language: AppLanguage) -> String {
        switch self {
        case .raw: language.text("RAW (unkomprimiert)")
        case .zstandard: "Zstandard"
        case .lz4b: "LZ4B"
        }
    }
}

struct ArchiveCompressionSummary: Equatable, Sendable, Codable {
    private var counts = [Int](repeating: 0, count: NUPCompressionCodec.allCases.count)
    private(set) var unpackedBytes: Int64 = 0

    var unpackedSize: String {
        ByteCountFormatter.string(fromByteCount: unpackedBytes, countStyle: .file)
    }

    mutating func include(_ file: NUPFile) {
        guard file.size > 0, let codec = NUPCompressionCodec(rawValue: file.codec) else { return }
        // Shared extents are written once per path when extracting.
        unpackedBytes += min(Int64.max - unpackedBytes, Int64(clamping: file.size))
        counts[Int(codec.rawValue)] += 1
    }

    func count(_ codec: NUPCompressionCodec) -> Int { counts[Int(codec.rawValue)] }

    private var codecs: [NUPCompressionCodec] { NUPCompressionCodec.allCases.filter { count($0) > 0 } }

    // Use the same classification as the library's "RAW (unkomprimiert)" label.
    var isRawOnly: Bool { codecs == [.raw] }

    var validForLibrary: Bool {
        counts.count == NUPCompressionCodec.allCases.count && counts.allSatisfy { (0...4_000_000).contains($0) } && unpackedBytes >= 0
    }

    var filenameCodec: String {
        let compressed = codecs.filter { $0 != .raw }
        return (compressed.isEmpty ? codecs : compressed).map(\.shortName).joined(separator: "+")
    }

    func title(in language: AppLanguage) -> String {
        let used = codecs
        guard let first = used.first else { return language.text("Keine Dateidaten") }
        if used.count == 1 { return first.name(in: language) }
        let names = used.map { $0 == .raw ? $0.shortName : $0.name(in: language) }.joined(separator: " + ")
        return language.text("Gemischt: \(names)")
    }

    var details: String { codecs.map { "\(count($0)) × \($0.shortName)" }.joined(separator: " · ") }
}
