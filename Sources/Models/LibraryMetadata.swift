import Foundation

enum LibraryMetadataAction: Sendable {
    case edit, fillFromArchive
}

/// Keep only the package identifiers needed by the inspector. An unusually
/// large package table must never turn the preview cache into a copy of a TOC.
struct LibraryPackageSummary: Codable, Equatable, Sendable {
    let kind: UInt8
    let titleID: UInt64
    let version: UInt32
    static let limit = 1024

    init(_ package: NUPPackage) {
        kind = package.kind
        titleID = package.titleID
        version = package.version
    }
}

struct LibraryItemMetadata: Sendable {
    let id = UUID()
    var title: String? {
        didSet { searchKey = title.map(LibrarySnapshot.searchKey) }
    }
    var titleID: UInt64? {
        didSet { idKey = titleID.flatMap { $0 == 0 ? nil : String(format: "%016llx", $0) } }
    }
    var displayVersion: String? {
        didSet { versionKey = displayVersion.map(LibrarySnapshot.searchKey) }
    }
    var internalVersion: UInt32?
    var includesGame = false
    var hasPublisher = false
    var publisher: String? {
        didSet { publisherKey = publisher.map(LibrarySnapshot.searchKey) }
    }
    var packages: [LibraryPackageSummary]?
    var hasDisplayVersion = false
    var dlcCount = 0
    var hasCover = false
    var notice: String?
    var compression: ArchiveCompressionSummary?
    var revision: FileRevision?
    var archiveHeader: Data?
    private(set) var searchKey: String?
    private(set) var publisherKey: String?
    private(set) var versionKey: String?
    private(set) var idKey: String?

    init(title: String? = nil, hasCover: Bool = false, notice: String? = nil) {
        self.title = title
        self.hasCover = hasCover
        self.notice = notice
        searchKey = title.map(LibrarySnapshot.searchKey)
    }

    private var missingEditableMetadata: Bool {
        includesGame && (title == nil || !hasPublisher || !hasDisplayVersion || !hasCover)
    }

    var canCorrectMetadata: Bool { notice == nil && missingEditableMetadata }

    var missingMetadata: Bool {
        missingEditableMetadata || (includesGame && (titleID ?? 0) == 0)
    }

    func warning(in language: AppLanguage) -> String? {
        if let notice { return notice }
        // Standalone DLC and system packages need not carry game artwork.
        guard missingMetadata else { return nil }
        var missing: [String] = []
        if title == nil { missing.append(language.text("Titel")) }
        if (titleID ?? 0) == 0 { missing.append(language.text("Titel-ID")) }
        if !hasPublisher { missing.append(language.text("Publisher")) }
        if !hasDisplayVersion { missing.append(language.text("Angezeigte Version")) }
        if !hasCover { missing.append(language.text("Cover")) }
        guard !missing.isEmpty else { return nil }
        return language.text("Fehlende Metadaten") + " · " + missing.joined(separator: ", ")
    }
}

struct LibraryMetadataResult: Sendable {
    var item: LibraryItemMetadata
    var thumbnail: Data?
}
