import XCTest
@testable import NUPStudio

extension NUPCoreTests {
    private func artworkNUP(_ name: String, titleID: String = "0400123456789000",
                            cover: Data? = nil, icons: [String: Data] = [:]) throws -> NUPArchive {
        try write("\(name)/romfs/content", Data(repeating: 4, count: 8192))
        let options = PackOptions(titleID: titleID, name: name, icon: cover, localizedIcons: icons)
        return try NUPWriter.packVerified(source: root.appendingPathComponent(name),
                                         destination: root.appendingPathComponent(name + ".nup"),
                                         options: options, context: JobContext())
    }

    func testCoverPreviewProtectsExistingCoverTextOtherPackagesAndDraft() throws {
        let retained = try libraryCoverPNG(size: 32)
        let other = try libraryCoverPNG(size: 64)
        let target = try artworkNUP("target", cover: retained, icons: ["de": retained])
        let source = try artworkNUP("source", cover: other, icons: ["de": other, "fr": other, "it": other])
        var draft = ArchiveEditDraft(archive: target)
        draft.packages[0].publisher = "Manual"
        let proposal = try ArchiveArtwork.preview(archive: target, draft: draft.packages[0], donor: source.url)
        XCTAssertEqual(proposal.pictures.map(\.tag), ["fr", "it"])
        try proposal.apply(["fr"], to: &draft)
        let fields = try draft.packages[0].metadata()
        XCTAssertEqual(fields[3], retained)
        XCTAssertEqual(fields[5], Data("target".utf8))
        XCTAssertEqual(fields[6], Data("Manual".utf8))
        XCTAssertEqual(try MetadataCodec.localized(XCTUnwrap(fields[10])), ["de": retained, "fr": other])
        XCTAssertThrowsError(try proposal.apply(["it"], to: &draft))
        try source.revision.requireCurrent(at: source.url)
        try target.revision.requireCurrent(at: target.url)
        let gallery = try ArchiveArtwork.preview(archive: target, draft: draft.packages[0], donor: nil)
        XCTAssertEqual(gallery.pictures.map(\.tag), ["", "de", "fr"])
        XCTAssertTrue(gallery.pictures.allSatisfy { !$0.thumbnail.isEmpty })
    }

    func testCoverPreviewPrefersGameIconsAndRejectsWrongOrSameArchive() throws {
        let original = try libraryCoverPNG(size: 32)
        let external = try libraryCoverPNG(size: 128)
        try write("game/control/icon_German.dat", original)
        let game = try artworkNUP("game")
        var fields = game.packages[0].metadata
        fields[3] = nil
        fields[10] = nil
        let target = try game.applyEdits(.init(metadata: [0: fields]))
        let donor = try artworkNUP("other", cover: external, icons: ["de": external, "fr": external])
        let wrong = try artworkNUP("different", titleID: "0400123456789001", cover: external)
        var draft = ArchiveEditDraft(archive: target)
        for url in [target.url, wrong.url] {
            XCTAssertThrowsError(try ArchiveArtwork.preview(archive: target, draft: draft.packages[0], donor: url))
        }
        let plan = try ArchiveArtwork.preview(archive: target, draft: draft.packages[0], donor: donor.url)
        XCTAssertEqual(plan.pictures.filter { $0.source == .game }.map(\.tag), ["", "de"])
        try plan.apply(Set(plan.pictures.map(\.tag)), to: &draft)
        let records = try draft.packages[0].metadata()
        XCTAssertEqual(records[3], original)
        XCTAssertEqual(try MetadataCodec.localized(XCTUnwrap(records[10])), ["de": original, "fr": external])
    }

    func testArtworkDonorFolderRequiresCanonicalMatchingProgram() throws {
        let target = try artworkNUP("target")
        let folder = root.appendingPathComponent("dump")
        let draft = ArchivePackageDraft(target.packages[0])
        let icon = try libraryCoverPNG(size: 36)
        try write("dump/romfs/content")
        try write("dump/control/icon_German.dat", icon)
        XCTAssertThrowsError(try ArchiveArtwork.preview(archive: target, draft: draft, donor: folder))
        var npdm = Data(count: 192)
        npdm.put(Data("META".utf8), at: 0)
        npdm.put(0x80, at: 0x70, width: 4)
        npdm.put(0x40, at: 0x74, width: 4)
        npdm.put(Data("ACI0".utf8), at: 128)
        npdm.put(target.packages[0].titleID, at: 144, width: 8)
        try write("dump/exefs/main.npdm", npdm)
        let plan = try ArchiveArtwork.preview(archive: target, draft: draft, donor: folder)
        XCTAssertEqual(plan.pictures.map(\.tag), ["", "de"])
        XCTAssertEqual(plan.pictures.last?.bytes, icon)
        npdm[0] = 0
        try write("dump/exefs/main.npdm", npdm)
        XCTAssertThrowsError(try ArchiveArtwork.preview(archive: target, draft: draft, donor: folder))
    }

    func testMetadataComparisonReportsOnlyChangedValuesAndLocalizedThumbnails() throws {
        let small = try libraryCoverPNG(size: 24), large = try libraryCoverPNG(size: 48)
        let old: [UInt16: Data] = [3: small, 5: Data("old".utf8), 6: Data("studio".utf8),
                                   10: try MetadataCodec.localizedData(["de": small])]
        var new = old
        new[3] = large
        new[5] = Data("new".utf8)
        new[10] = try MetadataCodec.localizedData(["de": small, "fr": large])
        let changes = try ArchiveMetadataDifference.rows(before: old, after: new, language: .de)
        XCTAssertEqual(changes.map(\.id), ["3", "5", "10-fr"])
        XCTAssertEqual(changes.first?.before.text, "24 × 24")
        XCTAssertEqual(changes.first?.after.text, "48 × 48")
        XCTAssertEqual(changes.first(where: { $0.id == "5" })?.after.text, "new")
        XCTAssertNil(changes.last?.before.thumbnail)
        XCTAssertNotNil(changes.last?.after.thumbnail)
    }

    func testIncompleteAndOfflineEvidenceHaveSeparateReasons() throws {
        let archive = try artworkNUP("manual", cover: libraryCoverPNG(size: 24))
        let entry = LibraryEntry(url: archive.url, relativePath: "manual.nup", revision: archive.revision)
        var offline = entry
        offline.isOffline = true
        let onlineReport = LibraryMetadataBatch.check([entry], context: JobContext())
        let offlineReport = LibraryMetadataBatch.check([offline], context: JobContext())
        XCTAssertEqual(onlineReport.items.first?.state, .unavailable)
        XCTAssertEqual(onlineReport.items.first?.detail.contains("control.nacp"), true)
        XCTAssertEqual(offlineReport.items.first?.state, .unavailable)
        XCTAssertNotEqual(onlineReport.items.first?.detail, offlineReport.items.first?.detail)
        try archive.revision.requireCurrent(at: archive.url)
    }

    func testVerifiedPackNeverPublishesAfterCancellationDuringReadback() throws {
        try write("input/romfs/file", Data(repeating: 42, count: 65536))
        let target = root.appendingPathComponent("cancelled.nup")
        final class Box: @unchecked Sendable { weak var job: JobContext? }
        let box = Box()
        let context = JobContext { _, phase in
            if phase.text(in: L10n.language) == L10n.text("Prüfe Ausgabe \(String(1))/\(String(1)): \("file")") {
                box.job?.cancel()
            }
        }
        box.job = context
        XCTAssertThrowsError(try NUPWriter.packVerified(source: root.appendingPathComponent("input"),
                                                       destination: target, options: .init(), context: context)) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasSuffix(".partial") })
    }

    func testWriterRejectsCorruptedPayloadBeforePublication() throws {
        try write("input/romfs/file", Data(repeating: 42, count: 65536))
        let target = root.appendingPathComponent("bad-output.nup")
        let context = JobContext { _, phase in
            guard phase.text(in: L10n.language) == L10n.text("Prüfe Ausgabe \(String(1))/\(String(1)): \("file")") else { return }
            do {
                let entries = try FileManager.default.contentsOfDirectory(at: target.deletingLastPathComponent(),
                                                                          includingPropertiesForKeys: nil)
                let hidden = try XCTUnwrap(entries.first { $0.lastPathComponent.hasSuffix(".partial") })
                let preview = try NUPArchive(url: hidden, recoverPendingMetadata: false)
                let output = try regularFile(hidden, writable: true)
                defer { try? output.close() }
                try output.seek(toOffset: XCTUnwrap(preview.files.first).offset)
                try output.write(contentsOf: Data([43]))
                try output.synchronize()
            } catch { XCTFail(error.localizedDescription) }
        }
        XCTAssertThrowsError(try NUPWriter.packVerified(source: root.appendingPathComponent("input"),
                                                       destination: target, options: .init(codec: .raw), context: context)) {
            XCTAssertTrue($0.localizedDescription.contains("SHA-256"))
        }
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasSuffix(".partial") })
    }

    func testVerifiedPackRecordsPublishedRevisionAndRechecksChangedFiles() throws {
        try write("shared/romfs/duplicate", Data(repeating: 4, count: 8192))
        let archive = try artworkNUP("shared")
        let history = IntegrityHistory(url: root.appendingPathComponent("history.sqlite"))
        LibraryIntegrity.recordCreated(archive, history: history)
        var entry = LibraryEntry(url: archive.url, relativePath: "shared.nup", revision: archive.revision)
        let first = LibraryIntegrity.check([entry], history: history, context: JobContext())
        XCTAssertEqual(first.items.first?.state, .skipped)
        XCTAssertNotNil(first.items.first?.lastSuccess)
        entry.isOffline = true
        XCTAssertEqual(LibraryIntegrity.check([entry], history: history, context: JobContext()).items.first?.state, .failed)
        XCTAssertNotNil(history.last(entry.url))
        entry.isOffline = false
        var damaged = try Data(contentsOf: archive.url)
        damaged[Int(try XCTUnwrap(archive.files.first).offset)] ^= 1
        try damaged.write(to: archive.url, options: .atomic)
        let result = LibraryIntegrity.check([entry], history: history, context: JobContext())
        XCTAssertEqual(result.items.first?.state, .failed)
        XCTAssertEqual(Set(result.items.first?.failures.map(\.path) ?? []), ["/romfs/content", "/romfs/duplicate"])
        XCTAssertEqual(history.last(entry.url)?.valid, false)
    }
}
