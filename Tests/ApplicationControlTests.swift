import XCTest
import Darwin
@testable import NUPStudio

extension NUPCoreTests {
    private func controlData() -> Data {
        var data = Data(count: 0x4000)
        data.put(Data("Example Game".utf8), at: 0)
        data.put(Data("Example Publisher".utf8), at: 0x200)
        data.put(Data("Beispielspiel".utf8), at: 4 * 0x300)
        data.put(Data("Beispielverlag".utf8), at: 4 * 0x300 + 0x200)
        data.put(Data("2.0.1a".utf8), at: 0x3060)
        return data
    }

    func testControlDataReadsLocalizedTitlePublisherAndDisplayVersion() throws {
        let data = controlData()
        let control = try ApplicationControl(data, preferredLanguages: ["de-DE"])
        XCTAssertEqual(control.name, "Beispielspiel")
        XCTAssertEqual(control.publisher, "Beispielverlag")
        XCTAssertEqual(control.displayVersion, "2.0.1a")
        XCTAssertEqual(control.titles, ["de": "Beispielspiel", "en-us": "Example Game"])
        XCTAssertThrowsError(try ApplicationControl(Data(data.dropLast())))
    }

    func testControlDataReadsCompressedLanguageTable() throws {
        // Raw DEFLATE fixture for a 32-entry table containing "Polska" in slot 16.
        let deflate = try XCTUnwrap(Data(base64Encoded: "7c4xDQAgDACwSZwFbpZw4D+Zg71wtAoaAQAAAAAAAAAAAAAA/C5P3b1eLwAAAAAAAAAAAAAAgEkD"))
        var data = Data(count: 0x4000)
        data.put(UInt64(deflate.count), at: 0, width: 2)
        data.put(deflate, at: 2)
        data[0x3215] = 1
        let control = try ApplicationControl(data, preferredLanguages: ["pl-PL"])
        XCTAssertEqual(control.name, "Polska")
        XCTAssertEqual(control.titles, ["pl": "Polska"])
    }

    @MainActor func testPackageImportAndCoverCopyAreStagedAndKeepUpdateVersion() async throws {
        let directory = root.appendingPathComponent("application-data")
        try write("application-data/base/romfs/control.nacp", controlData())
        try write("application-data/updates/65536/romfs/update.bin", Data("payload".utf8))
        let url = root.appendingPathComponent("application-data.nup")
        var options = PackOptions()
        let icon = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQCmr4DwADogH8SmkI7gAAAABJRU5ErkJggg=="))
        options.icon = icon
        try NUPWriter.pack(source: directory, destination: url, options: options, context: JobContext())
        let archive = try NUPArchive(url: url)
        let suite = "NUPApplicationData-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: defaults)
        store.archive = archive
        store.editDraft = ArchiveEditDraft(archive: archive)
        store.editDraft?.packages[1].displayVersion = "3.0.0"
        let before = try Data(contentsOf: url)
        store.importApplicationData(package: 0)
        let deadline = Date().addingTimeInterval(10)
        while store.busy {
            if Date() > deadline { throw NUPError("NACP import did not finish") }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNil(store.error)
        XCTAssertEqual(store.editDraft?.packages[0].displayVersion, "2.0.1a")
        XCTAssertEqual(store.editDraft?.packages[0].localized.count, 2)
        XCTAssertThrowsError(try ApplicationControl.read(from: archive, package: 1, context: JobContext()))
        store.stageCover(from: 0, to: [1], onlyMissing: true)
        store.stageMissingApplicationText(from: 0, to: 1)
        let draft = try XCTUnwrap(store.editDraft)
        XCTAssertEqual(draft.packages[1].icon, icon)
        XCTAssertEqual(draft.packages[1].name, draft.packages[0].name)
        XCTAssertEqual(draft.packages[1].displayVersion, "3.0.0")
        XCTAssertEqual(try Data(contentsOf: url), before)
        let saved = try archive.applyEdits(draft.request(), context: JobContext())
        XCTAssertEqual(saved.packages[1].metadata[3], icon)
        XCTAssertEqual(saved.packages[1].metadata[4], Data("3.0.0".utf8))
        XCTAssertEqual(saved.packages[1].version, archive.packages[1].version)
        XCTAssertEqual(saved.revision.inode, archive.revision.inode)
    }
}

extension NUPCoreTests {
    private func controlIcon() throws -> Data {
        try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQCmr4DwADogH8SmkI7gAAAABJRU5ErkJggg=="))
    }

    private func incompleteApplication(_ key: String, codec: NUPCompressionCodec, original: Data, old: Data) throws -> NUPArchive {
        try write("\(key)/base/control.nacp", controlData())
        try write("\(key)/base/icon_AmericanEnglish.dat", original)
        try write("\(key)/base/icon_German.dat", original)
        try write("\(key)/base/icon_Japanese.dat", controlIcon())
        try write("\(key)/base/romfs/sample", Data(repeating: 23, count: 8192))
        let url = root.appendingPathComponent(key + ".nup")
        try NUPWriter.pack(source: root.appendingPathComponent(key), destination: url,
                           options: .init(codec: codec), context: JobContext())
        let archive = try NUPArchive(url: url)
        var fields = archive.packages[0].metadata
        fields[2] = nil
        fields[3] = old
        fields[4] = nil
        fields[5] = Data("My own title".utf8)
        fields[6] = nil
        fields[9] = try MetadataCodec.localizedData(["de": Data("Eigener Titel".utf8)])
        fields[10] = try MetadataCodec.localizedData(["de": old, "ja": old, "fr": old])
        fields[0xF001] = Data([3, 8, 11])
        return try archive.applyEdits(.init(metadata: [0: fields]))
    }

    func testAutoFillPreservesCustomArtworkTranslationsAndOpaqueRecords() throws {
        let custom = try libraryCoverPNG()
        let archive = try incompleteApplication("auto", codec: .zstandard, original: controlIcon(), old: custom)
        var draft = ArchiveEditDraft(archive: archive)
        XCTAssertEqual(try draft.fillMissingLibraryMetadata(context: JobContext()).package, 0)
        let fields = try draft.packages[0].metadata()
        for (key, value) in archive.packages[0].metadata { XCTAssertEqual(fields[key], value) }
        XCTAssertEqual(fields[4], Data("2.0.1a".utf8))
        XCTAssertNotNil(fields[6])
        XCTAssertNil(fields[2])
        try archive.revision.requireCurrent(at: archive.url)
    }

    func testAutoFillReadsEmbeddedControlAndDoesNotBorrowBaseVersion() throws {
        try write("auto-base/base/romfs/file", Data([1]))
        try write("auto-base/updates/1/romfs/file", Data([2]))
        let url = root.appendingPathComponent("auto-base.nup")
        try NUPWriter.pack(source: root.appendingPathComponent("auto-base"), destination: url,
                           options: .init(), context: JobContext())
        let archive = try NUPArchive(url: url).applyEdits(.init(metadata: [0: [2: controlData()], 1: [:]]))
        var draft = ArchiveEditDraft(archive: archive)
        XCTAssertEqual(try draft.fillMissingLibraryMetadata(context: JobContext()).package, 0)
        XCTAssertFalse(draft.packages[0].name.isEmpty)
        XCTAssertFalse(draft.packages[0].publisher.isEmpty)
        XCTAssertTrue(draft.packages[1].displayVersion.isEmpty)
        XCTAssertFalse(draft.packages[1].hasChanges)
    }

    func testGameIconsOverrideLargerEqualAndSmallerCoversWithoutRepacking() throws {
        let existing = try libraryCoverPNG()
        for (size, codec) in zip([384, 256, 96], NUPCompressionCodec.allCases) {
            let original = try libraryCoverPNG(size: size, red: 0.8)
            let archive = try incompleteApplication("case-\(size)", codec: codec, original: original, old: existing)
            let before = try Data(contentsOf: archive.url)
            _ = try LibraryMetadataReader.read(archive.url, context: JobContext())
            let report = try XCTUnwrap(ArchiveDiagnosis.metadataOnOpen(archive, context: JobContext()))
            XCTAssertTrue(report.canRepair, report.blockers.description)
            XCTAssertEqual(report.repairTargets, [.metadata(0)])
            let changes = try XCTUnwrap(report.packages.first?.applicationChanges)
            XCTAssertEqual(changes.oldCover?.width, 256)
            XCTAssertEqual(changes.newCover?.width, size)
            XCTAssertEqual(changes.iconsChanged, 3)
            XCTAssertEqual(changes.titlesAdded, 1)
            XCTAssertEqual(try Data(contentsOf: archive.url), before)
            let updated = try ArchiveRepair.apply(report)
            let fields = updated.packages[0].metadata
            XCTAssertEqual(fields[2], controlData())
            XCTAssertEqual(fields[3], original)
            XCTAssertEqual(fields[4], Data("2.0.1a".utf8))
            XCTAssertEqual(fields[5], Data("My own title".utf8))
            XCTAssertFalse(try XCTUnwrap(fields[6]).isEmpty)
            XCTAssertEqual(fields[0xF001], archive.packages[0].metadata[0xF001])
            XCTAssertEqual(try MetadataCodec.localized(XCTUnwrap(fields[9])),
                           ["de": Data("Eigener Titel".utf8), "en-us": Data("Example Game".utf8)])
            XCTAssertEqual(try MetadataCodec.localized(XCTUnwrap(fields[10])),
                           ["de": original, "en-us": original, "ja": try controlIcon(), "fr": existing])
            XCTAssertNil(try ArchiveDiagnosis.metadataOnOpen(updated, context: JobContext()))
            XCTAssertFalse(try ArchiveDiagnosis.inspect(archive.url).canRepair)
            XCTAssertEqual(archive.revision.inode, updated.revision.inode)
            XCTAssertEqual(archive.uuid, updated.uuid)
            XCTAssertEqual(archive.files.map(\.offset), updated.files.map(\.offset))
            let payload = Int(archive.blobOffset)..<Int(archive.packages[0].metaOffset)
            XCTAssertEqual(try Data(contentsOf: archive.url)[payload], before[payload])
            try updated.verify(deep: true, context: JobContext())
        }
    }

    @MainActor func testMetadataSuggestionOnOpenAndManualPackageImportUseOriginalIcons() async throws {
        let original = try controlIcon(), old = try libraryCoverPNG()
        let archive = try incompleteApplication("open", codec: .zstandard, original: original, old: old)
        let suite = "NUPPreview-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: defaults)
        func wait() async throws {
            let deadline = Date().addingTimeInterval(10)
            while store.busy {
                if Date() > deadline { throw NUPError("Import timed out") }
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertNil(store.error)
        }
        store.open(archive.url)
        try await wait()
        let report = try XCTUnwrap(store.repairReport)
        XCTAssertEqual(report.metadataRepairs[0]?[3], original)
        XCTAssertEqual(store.editDraft?.packages.first?.icon, old)
        XCTAssertFalse(store.hasPendingEdits)
        store.repairReport = nil
        store.importApplicationData(package: 0)
        try await wait()
        let draft = try XCTUnwrap(store.editDraft?.packages.first)
        XCTAssertEqual(draft.icon, original)
        XCTAssertEqual(draft.localized.first { $0.tag == "de" }?.icon, original)
        XCTAssertEqual(draft.name, "My own title")
        XCTAssertEqual(try draft.metadata(), report.metadataRepairs[0])
        XCTAssertTrue(store.hasPendingEdits)
        try archive.revision.requireCurrent(at: archive.url)
    }

    func testIconOnlyRepairStaysInPackageAndKeepsCoverWhenArtworkIsInvalid() throws {
        let original = try controlIcon(), old = try libraryCoverPNG()
        try write("art/base/romfs/data")
        try write("art/base/icon_German.dat", original)
        try write("art/base/icon_Japanese.dat", Data([1,2,3]))
        try write("art/updates/1/romfs/other")
        try write("art/updates/1/icon_German.dat", Data([0xff,0xd8,0xff]))
        let url = root.appendingPathComponent("art.nup")
        try NUPWriter.pack(source: root.appendingPathComponent("art"), destination: url, options: .init(), context: JobContext())
        let initial = try NUPArchive(url: url)
        let fields: [UInt16: Data] = [3:old, 10:try MetadataCodec.localizedData(["ja":old])]
        let archive = try initial.applyEdits(.init(metadata: [0:fields, 1:fields]))
        let report = try ArchiveDiagnosis.inspect(url)
        XCTAssertEqual(report.repairTargets, [.metadata(0)])
        let updated = try ArchiveRepair.apply(report)
        XCTAssertEqual(updated.packages[0].metadata[3], original)
        XCTAssertEqual(try MetadataCodec.localized(XCTUnwrap(updated.packages[0].metadata[10])), ["de":original, "ja":old])
        XCTAssertEqual(updated.packages[1].metadata, archive.packages[1].metadata)
        XCTAssertNil(try ArchiveDiagnosis.metadataOnOpen(updated, context: JobContext()))
    }

    func testApplicationRepairPreservesOpaqueFieldsAndRejectsContradictoryNACP() throws {
        let archive = try incompleteApplication("conflict", codec: .raw, original: controlIcon(), old: libraryCoverPNG())
        var fields = archive.packages[0].metadata
        fields[9] = Data([255])
        fields[6] = Data([0xff,0xfe])
        fields[4] = Data("Manual version".utf8)
        let current = try archive.applyEdits(.init(metadata:[0:fields]))
        let report = try ArchiveDiagnosis.inspect(archive.url)
        let proposal = try XCTUnwrap(report.metadataRepairs[0])
        for tag: UInt16 in [4, 5, 6, 9, 10] { XCTAssertEqual(proposal[tag], fields[tag]) }
        var other = controlData()
        other[0] = 77
        fields[2] = other
        let conflict = try current.applyEdits(.init(metadata:[0:fields]))
        XCTAssertFalse(try ArchiveDiagnosis.inspect(archive.url).canRepair)
        XCTAssertThrowsError(try ArchiveRepair.apply(report))
        try conflict.revision.requireCurrent(at: archive.url)
    }

    private func acdFixture(_ key: String, baseID: UInt64 = 0x0400FF500E34A001,
                            updateID: UInt64 = 0x0100FF500E34A000) throws -> NUPArchive {
        for (path, id) in [("base", baseID), ("updates/44", updateID)] {
            let folder = "\(key)/\(path)"
            try write("\(folder)/exefs/main.npdm", repairNPDM(id))
            try write("\(folder)/control/control.nacp", controlData())
            try write("\(folder)/control/icon_German.dat", controlIcon())
            try write("\(folder)/control/icon_Japanese.dat", controlIcon())
            var variant = controlData()
            variant.put(Data("Edition 2 / \(path)".utf8), at: 0)
            variant.put(Data("Edition 2 / \(path)".utf8), at: 4 * 0x300)
            try write("\(folder)/control/Acd_1/control.nacp", variant)
            try write("\(folder)/control/Acd_1/icon_German.dat", libraryCoverPNG(size: path == "base" ? 64 : 96))
        }
        let url = root.appendingPathComponent(key + ".nup")
        try NUPWriter.pack(source: root.appendingPathComponent(key), destination: url,
                           options: .init(codec: .zstandard), context: JobContext())
        return try NUPArchive(url: url)
    }

    func testAcdVariantFollowsRelatedBaseForPackingImportAndRepair() throws {
        let initial = try acdFixture("editions")
        let base = initial.packages[0].metadata, update = initial.packages[1].metadata
        XCTAssertEqual(base[5], Data("Edition 2 / base".utf8))
        XCTAssertEqual(update[5], Data("Edition 2 / updates/44".utf8))
        XCTAssertNotEqual(base[2], update[2])
        XCTAssertNotEqual(base[3], update[3])
        var old = base
        old[10] = try MetadataCodec.localizedData(["de": controlIcon()])
        let incomplete = update.filter { [1, 4, 8].contains($0.key) }
        let archive = try initial.applyEdits(.init(metadata: [0: old, 1: incomplete]))
        for (i, expected) in [base, update].enumerated() {
            let (control, origin) = try ApplicationControl.read(from: archive, package: i, context: JobContext())
            XCTAssertEqual(origin, "/control/Acd_1/control.nacp")
            XCTAssertEqual(control.rawData, expected[2])
            XCTAssertEqual(control.icons.localized["de"], expected[3])
            XCTAssertNil(control.icons.localized["ja"])
        }
        let report = try XCTUnwrap(ArchiveDiagnosis.metadataOnOpen(archive, context: JobContext()))
        XCTAssertEqual(report.repairTargets, [.metadata(0), .metadata(1)])
        XCTAssertEqual(report.metadataRepairs, [0: base, 1: update])
        XCTAssertEqual(try ArchiveDiagnosis.inspect(archive.url).metadataRepairs, report.metadataRepairs)
        let fixed = try ArchiveRepair.apply(report)
        XCTAssertEqual(fixed.files.map(\.offset), archive.files.map(\.offset))
        XCTAssertEqual(fixed.packages.map(\.titleID), archive.packages.map(\.titleID))
        XCTAssertEqual(fixed.packages.map(\.metadata), [base, update])
        XCTAssertNil(try ArchiveDiagnosis.metadataOnOpen(fixed, context: JobContext()))
        try fixed.verify(deep: true, context: JobContext())
    }

    func testAcdVariantRespectsEmbeddedControlAndRejectsConflicts() throws {
        let initial = try acdFixture("embedded")
        var fields = initial.packages[1].metadata
        fields[2] = controlData()
        let regular = try initial.applyEdits(.init(metadata: [1: fields]))
        let (control, path) = try ApplicationControl.read(from: regular, package: 1, context: JobContext())
        XCTAssertEqual(path, "/control/control.nacp")
        XCTAssertEqual(control.icons.localized["ja"], try controlIcon())
        fields[2] = initial.packages[0].metadata[2]
        let conflict = try regular.applyEdits(.init(metadata: [1: fields]))
        XCTAssertThrowsError(try ApplicationControl.read(from: conflict, package: 1, context: JobContext()))
        XCTAssertNil(try ArchiveDiagnosis.inspect(conflict.url).metadataRepairs[1])
        try conflict.revision.requireCurrent(at: conflict.url)
    }

    func testAcdVariantEmbeddedBaseDeterminesMissingUpdateEdition() throws {
        let archive = try acdFixture("embedded-base")
        var base = archive.packages[0].metadata
        base[2] = controlData()
        var update = archive.packages[1].metadata
        update[2] = nil
        let current = try archive.applyEdits(.init(metadata: [0: base, 1: update]))
        let (data, path) = try ApplicationControl.read(from: current, package: 1, context: JobContext())
        XCTAssertEqual(data.rawData, controlData())
        XCTAssertEqual(path, "/control/control.nacp")
        XCTAssertEqual(try ArchiveDiagnosis.inspect(current.url).metadataRepairs[1]?[2], controlData())
    }

    func testAcdVariantDoesNotCrossGamesOrResolveUnrelatedDuplicates() throws {
        let archive = try acdFixture("unrelated", updateID: 0x0100FF500E37A000)
        XCTAssertEqual(archive.packages[1].metadata[2], controlData())
        let unknown = try archive.applyEdits(.init(metadata: [1: [1: try XCTUnwrap(archive.packages[1].metadata[1])]]))
        let imported = try ApplicationControl.read(from: unknown, package: 1, context: JobContext()).0
        XCTAssertEqual(imported.rawData, controlData())
        XCTAssertEqual(imported.icons.localized["ja"], try controlIcon())
        try write("multiple/base/romfs/archive/control.nacp", controlData())
        let multiple = try acdFixture("multiple")
        XCTAssertThrowsError(try ApplicationControl.read(from: multiple, package: 0, context: JobContext()))
        XCTAssertNil(try ArchiveDiagnosis.inspect(multiple.url).metadataRepairs[0])
    }

    func testAcdVariantLegacyRepairAndDirectoryLinks() throws {
        let archive = try acdFixture("legacy-acd")
        let metadata = archive.packages[0].metadata
        let legacy: [UInt16: Data] = [0: try XCTUnwrap(metadata[1]), 1: try XCTUnwrap(metadata[2])]
        let changed = try MetadataTransaction.update(archive: archive, package: 0, metadata: legacy, context: JobContext())
        let report = try XCTUnwrap(ArchiveDiagnosis.metadataOnOpen(changed, context: JobContext()))
        XCTAssertTrue(report.canRepair, report.blockers.description)
        XCTAssertEqual(report.metadataRepairs[0]?[2], metadata[2])
        XCTAssertEqual(report.metadataRepairs[0]?[3], metadata[3])

        let folder = root.appendingPathComponent("linked")
        try write("linked/control/control.nacp", controlData())
        try fm.createSymbolicLink(at: folder.appendingPathComponent("control/Acd_1"),
                                  withDestinationURL: root.appendingPathComponent("legacy-acd/base/control/Acd_1"))
        let data = try DumpApplicationData.read(in: folder, preferredVariant: 1, context: JobContext())
        XCTAssertEqual(data.rawControl, controlData())
        XCTAssertNil(data.cover)
    }

    private func legacyMetadataFixture(withUpdate: Bool = false) throws -> NUPArchive {
        let prefix = UUID().uuidString
        let npdm = repairNPDM(0x0400BD002562A000)
        let icon = try controlIcon()
        let localized = try XCTUnwrap(LibraryMetadataReader.makeThumbnail(icon))
        for path in withUpdate ? ["base", "updates/65536"] : ["base"] {
            try write("\(prefix)/\(path)/exefs/main.npdm", npdm)
            try write("\(prefix)/\(path)/control.nacp", controlData())
            try write("\(prefix)/\(path)/romfs/sample", Data(repeating: 75, count: 65536))
        }
        let url = root.appendingPathComponent(prefix + ".nup")
        try NUPWriter.pack(source: root.appendingPathComponent(prefix), destination: url,
                           options: .init(codec: .zstandard), context: JobContext())
        let archive = try NUPArchive(url: url)
        let fields: [UInt16: Data] = [
            0: npdm, 1: controlData(), 2: icon, 3: Data("2.0.1a".utf8), 4: Data("2.0.1a".utf8),
            5: Data("Edited Game".utf8), 6: Data("Edited Publisher".utf8), 7: Data("game".utf8),
            8: try MetadataCodec.localizedData(["en-us": Data("Example Game".utf8), "ja": Data("日本語".utf8)]),
            9: try MetadataCodec.localizedData(["en-us": icon, "ja": localized]), 511: Data([0, 255, 17])
        ]
        // Seed the foreign layout below the normal editor, which correctly
        // rejects a version string in the specification's image slot.
        var current = try MetadataTransaction.update(archive: archive, package: 0, metadata: fields, context: JobContext())
        if withUpdate {
            var zeroBased = fields
            zeroBased[4] = Data("Example Game".utf8)
            zeroBased[5] = Data("Example Publisher".utf8)
            zeroBased[6] = Data(repeating: 0xBE, count: 32)
            current = try MetadataTransaction.update(archive: current, package: 1, metadata: zeroBased, context: JobContext())
        }
        return current
    }

    @MainActor func testOpenOffersMetadataRepairAndRestoresEditableLanguagesWithoutRepacking() async throws {
        let archive = try legacyMetadataFixture()
        let url = archive.url, before = try Data(contentsOf: url)
        let old = archive.packages[0].metadata
        let suite = "MetadataRepair-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: defaults)
        func wait() async throws {
            let deadline = Date().addingTimeInterval(10)
            while store.busy {
                if Date() > deadline { throw NUPError("Metadata repair timed out") }
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertNil(store.error)
            XCTAssertNil(store.repairError)
        }
        _ = try LibraryMetadataReader.read(url, context: JobContext())
        store.open(url)
        try await wait()
        let report = try XCTUnwrap(store.repairReport)
        XCTAssertEqual(report.repairTargets, [.metadata(0)])
        XCTAssertTrue(report.canRepair, report.blockers.description)
        XCTAssertEqual(try Data(contentsOf: url), before)
        store.repair(report, selection: [.metadata(0)])
        try await wait()
        XCTAssertNil(store.repairReport)
        let updated = try XCTUnwrap(store.archive)
        XCTAssertEqual(updated.revision.inode, archive.revision.inode)
        XCTAssertEqual(updated.blobOffset, archive.blobOffset)
        XCTAssertEqual(updated.files.map(\.offset), archive.files.map(\.offset))
        XCTAssertEqual(updated.files.map(\.hash), archive.files.map(\.hash))
        XCTAssertEqual(updated.uuid, archive.uuid)
        let payload = Int(archive.blobOffset)..<Int(archive.packages[0].metaOffset)
        XCTAssertEqual(try Data(contentsOf: url)[payload], before[payload])
        let fields = updated.packages[0].metadata
        XCTAssertNil(fields[0])
        XCTAssertNil(fields[7])
        for (key, original): (UInt16, UInt16) in [(1,0), (2,1), (3,2), (4,4), (5,5), (6,6), (8,7), (10,9), (511,511)] {
            XCTAssertEqual(fields[key], old[original])
        }
        var expectedTitles = try MetadataCodec.localized(XCTUnwrap(old[8]))
        expectedTitles["de"] = Data("Beispielspiel".utf8)
        XCTAssertEqual(try MetadataCodec.localized(XCTUnwrap(fields[9])), expectedTitles)
        var draft = try XCTUnwrap(store.editDraft?.packages.first)
        XCTAssertNil(draft.decodingNotice)
        XCTAssertEqual(draft.name, "Edited Game")
        XCTAssertEqual(draft.publisher, "Edited Publisher")
        XCTAssertEqual(draft.displayVersion, "2.0.1a")
        XCTAssertEqual(draft.source, "game")
        XCTAssertEqual(draft.localized.map(\.title), ["Beispielspiel", "Example Game", "日本語"])
        XCTAssertEqual(draft.localized.compactMap(\.icon).count, 2)
        XCTAssertNotNil(try LibraryMetadataReader.read(url, context: JobContext()).thumbnail)
        draft.publisher = "Changed again"
        let edited = try updated.applyEdits(.init(metadata: [0: draft.metadata()]))
        XCTAssertEqual(edited.packages[0].metadata[10], old[9])
        let check = try ArchiveInspection.inspect(url, deep: true)
        XCTAssertEqual(check.fileCheck?.failed, 0)
        XCTAssertTrue(check.blockers.isEmpty)
        XCTAssertTrue(check.repairTargets.isEmpty)
        store.open(url)
        try await wait()
        XCTAssertNil(store.repairReport)
        XCTAssertEqual(store.editDraft?.packages.first?.publisher, "Changed again")
    }

    func testMetadataRepairSupportsSelectedPackagesAndZeroBasedBuildID() throws {
        for selection: Set<ArchiveRepairTarget> in [[.metadata(1)], [.metadata(0), .metadata(1)]] {
            let archive = try legacyMetadataFixture(withUpdate: true)
            let report = try ArchiveDiagnosis.inspect(archive.url)
            XCTAssertEqual(report.repairTargets, [.metadata(0), .metadata(1)], report.blockers.description)
            let updated = try ArchiveRepair.apply(report, selection: selection)
            XCTAssertEqual(updated.packages[0].metadata == archive.packages[0].metadata, selection.count == 1)
            let fields = updated.packages[1].metadata
            for key: UInt16 in 1...10 where key != 9 { XCTAssertEqual(fields[key], archive.packages[1].metadata[key - 1]) }
            var expected = try MetadataCodec.localized(XCTUnwrap(archive.packages[1].metadata[8]))
            expected["de"] = Data("Beispielspiel".utf8)
            XCTAssertEqual(try MetadataCodec.localized(XCTUnwrap(fields[9])), expected)
            XCTAssertEqual(fields[511], archive.packages[1].metadata[511])
            XCTAssertEqual(updated.files.map(\.offset), archive.files.map(\.offset))
            XCTAssertEqual(updated.uuid, archive.uuid)
            try updated.verify(deep: true, context: JobContext())
            XCTAssertEqual(try ArchiveDiagnosis.inspect(archive.url).repairTargets, report.repairTargets.subtracting(selection))
        }
    }

    func testMetadataRepairRejectsAmbiguousOrConflictingRecords() throws {
        let archive = try legacyMetadataFixture()
        var current = archive
        var changedNACP = controlData()
        changedNACP[0] = 65
        for (key, invalid): (UInt16, Data) in [
            (0, repairNPDM(0x0400BD002562A001)), (1, changedNACP), (2, Data("bad".utf8)),
            (4, Data("9.9.9".utf8)), (8, Data([255])), (9, try MetadataCodec.localizedData(["de": Data([0])])),
            (10, try controlIcon())
        ] {
            var fields = archive.packages[0].metadata
            fields[key] = invalid
            current = try MetadataTransaction.update(archive: current, package: 0, metadata: fields, context: JobContext())
            let report = try ArchiveDiagnosis.inspect(archive.url)
            XCTAssertFalse(report.canRepair, "tag \(key)")
            XCTAssertFalse(report.blockers.isEmpty)
            XCTAssertThrowsError(try ArchiveRepair.apply(report))
            try current.revision.requireCurrent(at: archive.url)
        }
    }

    func testMetadataRepairAllowsAttributeChangeAfterOpen() throws {
        let icon = try libraryCoverPNG(size: 384)
        let archive = try incompleteApplication("open-attributes", codec: .zstandard, original: icon, old: libraryCoverPNG())
        let report = try XCTUnwrap(ArchiveDiagnosis.metadataOnOpen(archive, context: JobContext()))
        let selection: Set<ArchiveRepairTarget> = [.metadata(0)]
        let expected = try report.selectedMetadata(selection)
        XCTAssertEqual(setxattr(archive.url.path, "de.local.nupstudio.test", nil, 0, 0, 0), 0)
        XCTAssertTrue(try FileRevision(at: archive.url).differsOnlyInChangeTime(from: archive.revision))
        XCTAssertEqual(try report.selectedMetadata(selection), expected)
        let updated = try ArchiveRepair.apply(report, selection: selection)
        XCTAssertEqual(updated.packages[0].metadata, expected[0])
        XCTAssertEqual(updated.packages[0].metadata[3], icon)
        XCTAssertEqual(updated.revision.inode, archive.revision.inode)
        XCTAssertEqual(updated.files.map(\.offset), archive.files.map(\.offset))
        XCTAssertNil(try ArchiveDiagnosis.metadataOnOpen(updated, context: JobContext()))
        try updated.verify(deep: true, context: JobContext())
    }

    func testMetadataRepairRefreshesAttributesBeforeWriteLock() throws {
        for multiple in [false, true] {
            let archive = try legacyMetadataFixture(withUpdate: multiple)
            let report = try ArchiveDiagnosis.inspect(archive.url)
            let job = JobContext { _, message in
                if message.text(in: L10n.language) == L10n.text("Bereite Änderungen vor …") {
                    XCTAssertEqual(setxattr(archive.url.path, "de.local.nupstudio.test", nil, 0, 0, 0), 0)
                }
            }
            let updated = try ArchiveRepair.apply(report, context: job)
            XCTAssertEqual(getxattr(archive.url.path, "de.local.nupstudio.test", nil, 0, 0, 0), 0)
            for (index, values) in report.metadataRepairs { XCTAssertEqual(updated.packages[index].metadata, values) }
            try ArchiveContentJournal.requireNoPendingChanges(at: archive.url)
        }
    }

    func testMetadataRepairRejectsChangedCoverEvenIfProposalAndModificationDateMatch() throws {
        let seed = try incompleteApplication("external-cover", codec: .raw, original: controlIcon(), old: libraryCoverPNG())
        let url = seed.url
        let attrs: [FileAttributeKey: Any] = [.modificationDate: Date(timeIntervalSince1970: 1234567890)]
        try fm.setAttributes(attrs, ofItemAtPath: url.path)
        let report = try ArchiveDiagnosis.inspect(url)
        let archive = try XCTUnwrap(report.source)
        let package = archive.packages[0]
        let image = try XCTUnwrap(package.metadata[3])
        let handle = try regularFile(url, writable: true)
        let block = try readRange(handle, offset: package.metaOffset, count: package.metaSize)
        let offset = try XCTUnwrap(block.range(of: image)).lowerBound
        try handle.seek(toOffset: package.metaOffset + UInt64(offset))
        try handle.write(contentsOf: Data([image[0] ^ 1]))
        try handle.close()
        try fm.setAttributes(attrs, ofItemAtPath: url.path)
        let changed = try NUPArchive(url: url)
        XCTAssertTrue(changed.revision.differsOnlyInChangeTime(from: archive.revision))
        XCTAssertEqual(changed.toc, archive.toc)
        XCTAssertNotEqual(changed.packages[0].metadata[3], image)
        XCTAssertEqual(try ArchiveDiagnosis.inspect(url).metadataRepairs, report.metadataRepairs)
        XCTAssertThrowsError(try report.selectedMetadata([.metadata(0)]))
        XCTAssertThrowsError(try ArchiveRepair.apply(report))
        try changed.revision.requireCurrent(at: url)
        try ArchiveContentJournal.requireNoPendingChanges(at: url)
    }

    func testMetadataRepairRejectsReplacedFileOrChangedPermissions() throws {
        let archive = try legacyMetadataFixture()
        let url = archive.url
        let report = try ArchiveDiagnosis.inspect(url)
        try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: url.path)
        XCTAssertThrowsError(try report.selectedMetadata([.metadata(0)]))
        XCTAssertThrowsError(try ArchiveRepair.apply(report))
        try fm.setAttributes([.posixPermissions: NSNumber(value: archive.revision.permissions)], ofItemAtPath: url.path)
        let copy = root.appendingPathComponent("replacement.nup")
        try fm.copyItem(at: url, to: copy)
        try fm.removeItem(at: url)
        try fm.moveItem(at: copy, to: url)
        let replacement = try NUPArchive(url: url)
        XCTAssertNotEqual(replacement.revision.inode, archive.revision.inode)
        XCTAssertThrowsError(try ArchiveRepair.apply(report))
        try replacement.revision.requireCurrent(at: url)
    }

    func testMetadataRepairRejectsTamperedSelectionsAndStalePreview() throws {
        let archive = try legacyMetadataFixture()
        let report = try ArchiveDiagnosis.inspect(archive.url)
        var altered = report
        altered.metadataRepairs[0]?[5] = Data("Injected".utf8)
        XCTAssertThrowsError(try ArchiveRepair.apply(altered))
        XCTAssertThrowsError(try ArchiveRepair.apply(report, selection: []))
        XCTAssertThrowsError(try ArchiveRepair.apply(report, selection: [.metadata(0), .package(0)]))
        try archive.revision.requireCurrent(at: archive.url)
        var fields = archive.packages[0].metadata
        fields[5] = Data("Newer value".utf8)
        let newer = try archive.applyEdits(.init(metadata: [0: fields]))
        XCTAssertThrowsError(try ArchiveRepair.apply(report))
        try newer.revision.requireCurrent(at: archive.url)
    }

    func testMetadataRepairRollsBackOnCancellation() throws {
        final class Box: @unchecked Sendable { weak var job: JobContext? }
        let archive = try legacyMetadataFixture()
        let report = try ArchiveDiagnosis.inspect(archive.url)
        let before = try Data(contentsOf: archive.url)
        let box = Box()
        let job = JobContext { _, message in
            if message.text(in: L10n.language) == L10n.text("Prüfe Metadatenänderung …") { box.job?.cancel() }
        }
        box.job = job
        XCTAssertThrowsError(try ArchiveRepair.apply(report, context: job)) {
            XCTAssertTrue(($0 as? ArchiveEditFailure)?.underlying is CancellationError)
        }
        XCTAssertEqual(try Data(contentsOf: archive.url), before)
        try ArchiveContentJournal.requireNoPendingChanges(at: archive.url)
        XCTAssertTrue(try ArchiveDiagnosis.inspect(archive.url).canRepair)
    }

    func testDumpControlRoundTripKeepsPerLanguageIconsAndFiles() throws {
        let folder = root.appendingPathComponent("multilingual")
        let us = try controlIcon()
        let other = try XCTUnwrap(LibraryMetadataReader.makeThumbnail(us))
        var control = controlData()
        control.put(Data("UK title".utf8), at: 0x300)
        control.put(Data("日本語".utf8), at: 2 * 0x300)
        try write("multilingual/base/control.nacp", control)
        try write("multilingual/base/icon_AmericanEnglish.dat", us)
        try write("multilingual/base/icon_BritishEnglish.dat", us)
        try write("multilingual/base/icon_Japanese.dat", other)
        try write("multilingual/base/romfs/global-metadata.dat", us)
        try write("multilingual/base/romfs/icon_German.dat", other)
        try write("multilingual/updates/1/romfs/patch")
        for codec in NUPCompressionCodec.allCases {
            let target = root.appendingPathComponent("\(codec.shortName).nup")
            try NUPWriter.pack(source: folder, destination: target, options: .init(codec: codec), context: JobContext())
            let archive = try NUPArchive(url: target)
            try archive.verify(deep: true, context: JobContext())
            let meta = archive.packages[0].metadata
            XCTAssertEqual(meta[2], control)
            XCTAssertEqual(meta[4], Data("2.0.1a".utf8))
            XCTAssertNotNil(meta[5])
            XCTAssertNotNil(meta[6])
            XCTAssertEqual(try MetadataCodec.localized(XCTUnwrap(meta[9]))["ja"], Data("日本語".utf8))
            XCTAssertEqual(try MetadataCodec.localized(XCTUnwrap(meta[10])), ["en-us": us, "en-gb": us, "ja": other])
            XCTAssertEqual(archive.files.count, 7)
            XCTAssertNil(archive.packages[1].metadata[2])
            XCTAssertNil(archive.packages[1].metadata[3])
            XCTAssertNotNil(LibraryMetadataReader.metadata(from: archive.packages).thumbnail)
            let imported = try ApplicationControl.read(from: archive, package: 0, context: JobContext()).0
            XCTAssertEqual(imported.icons.localized["ja"], other)
            XCTAssertEqual(imported.icons.cover(for: "ja"), other)
            XCTAssertEqual(imported.icons.cover(for: "en-gb"), us)
        }
    }

    func testDumpApplicationDataIsPackageScopedAndManualValuesWin() throws {
        let control = controlData()
        let icon = try controlIcon()
        try write("per-package/base/control/control.nacp", control)
        try write("per-package/base/control/icon_German.dat", icon)
        var patch = control
        patch.put(Data("9.0.0b".utf8), at: 0x3060)
        try write("per-package/updates/44/romfs/control.nacp", patch)
        try write("per-package/updates/44/romfs/icon_AmericanEnglish.dat", icon)
        let settings = PackOptions(name: "Manual", publisher: "Manual publisher", displayVersion: "Custom",
                                   localizedTitles: ["de": "Manuell"])
        let packages = try DumpDiscovery.discover(root.appendingPathComponent("per-package"),
                                                  options: settings, context: JobContext())
        let base = ArchivePackageDraft(packages[0].record)
        XCTAssertEqual(base.name, "Manual")
        XCTAssertEqual(base.publisher, "Manual publisher")
        XCTAssertEqual(base.displayVersion, "Custom")
        XCTAssertEqual(base.localized.first { $0.tag == "de" }?.title, "Manuell")
        XCTAssertEqual(base.localized.first { $0.tag == "de" }?.icon, icon)
        XCTAssertEqual(base.localized.first { $0.tag == "en-us" }?.title, "Example Game")
        let update = ArchivePackageDraft(packages[1].record)
        XCTAssertEqual(update.displayVersion, "9.0.0b")
        XCTAssertEqual(update.original.version, 44)
        XCTAssertEqual(update.localized.first { $0.tag == "en-us" }?.icon, icon)
        XCTAssertNil(update.localized.first { $0.tag == "de" }?.icon)
        let target = root.appendingPathComponent("per-package.nup")
        try NUPWriter.pack(source: root.appendingPathComponent("per-package"), destination: target,
                           options: settings, context: JobContext())
        let archive = try NUPArchive(url: target)
        let baseControl = try ApplicationControl.read(from: archive, package: 0, context: JobContext()).0
        let updateControl = try ApplicationControl.read(from: archive, package: 1, context: JobContext()).0
        XCTAssertEqual(baseControl.icons.localized, ["de": icon])
        XCTAssertEqual(updateControl.icons.localized, ["en-us": icon])
    }

    func testOptionalBrokenControlAndNonArtworkDoNotBlockPacking() throws {
        try write("invalid/base/control.nacp", Data([1, 2]))
        try write("invalid/base/icon_AmericanEnglish.dat", Data([0xff, 0xd8, 0xff]))
        try write("invalid/base/other.dat", controlIcon())
        try write("invalid/base/icon_NotALanguage.dat", controlIcon())
        let folder = root.appendingPathComponent("invalid")
        let target = root.appendingPathComponent("invalid.nup")
        try NUPWriter.pack(source: folder, destination: target, options: .init(), context: JobContext())
        let archive = try NUPArchive(url: target)
        XCTAssertEqual(archive.files.count, 4)
        XCTAssertNil(archive.packages[0].metadata[2])
        XCTAssertNil(archive.packages[0].metadata[3])
        XCTAssertNil(archive.packages[0].metadata[10])
        try archive.verify(deep: true, context: JobContext())
    }

    func testDirectDumpRecognizesIconOnlyAndIgnoresSymlinks() throws {
        let icon = try controlIcon()
        try write("plain/romfs/data")
        try write("plain/icon_French.dat", icon)
        let outside = try write("unrelated/icon_Japanese.dat", icon)
        let folder = root.appendingPathComponent("plain")
        try fm.createSymbolicLink(at: folder.appendingPathComponent("icon_Japanese.dat"), withDestinationURL: outside)
        let data = try DumpApplicationData.read(in: folder, context: JobContext())
        XCTAssertEqual(data.icons.localized, ["fr": icon])
        XCTAssertEqual(data.cover, icon)
        XCTAssertFalse(data.invalidControl)
        XCTAssertTrue(data.icons.ignoredInvalidImage)
        XCTAssertThrowsError(try NUPWriter.plan(source: folder, options: .init(), context: JobContext()))
    }

    @MainActor func testDropPopulatesPackFormAndHonorsRemovalsAndNewSource() async throws {
        let icon = try controlIcon()
        let nacp = try write("first/base/control.nacp", controlData())
        try write("first/base/icon_AmericanEnglish.dat", icon)
        try write("first/base/icon_German.dat", icon)
        try write("second/base/romfs/empty")
        let source = root.appendingPathComponent("first")
        let store = WorkspaceStore()
        store.section = .pack
        store.options.codec = .lz4b
        func waitUntilLoaded() async throws {
            let deadline = Date().addingTimeInterval(5)
            while store.busy || store.readingDumpMetadata {
                if Date() > deadline { throw NUPError("Timed out loading dump metadata") }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        XCTAssertTrue(store.receiveFileURLs([source]))
        try await waitUntilLoaded()
        XCTAssertEqual(store.options.displayVersion, "2.0.1a")
        XCTAssertEqual(store.options.icon, icon)
        XCTAssertEqual(store.packLanguages.count, 2)
        XCTAssertTrue(store.packLanguages.allSatisfy { $0.icon == icon })
        store.options.name = "Override"
        store.options.icon = nil
        store.options.publisher = ""
        store.packLanguages.removeAll { $0.tag == "de" }
        let settings = try store.packSettings()
        let target = root.appendingPathComponent("reviewed.nup")
        try NUPWriter.pack(source: source, destination: target, options: settings, context: JobContext())
        let record = try NUPArchive(url: target).packages[0]
        XCTAssertEqual(record.metadata[2], controlData())
        XCTAssertEqual(record.metadata[5], Data("Override".utf8))
        XCTAssertNil(record.metadata[3])
        XCTAssertNil(record.metadata[6])
        XCTAssertEqual(try MetadataCodec.localized(XCTUnwrap(record.metadata[10])), ["en-us": icon])
        try controlData().write(to: nacp, options: .atomic)
        XCTAssertThrowsError(try NUPWriter.plan(source: source, options: settings, context: JobContext()))
        store.selectDump(source)
        store.selectDump(root.appendingPathComponent("second"))
        try await waitUntilLoaded()
        XCTAssertEqual(store.options.codec, .lz4b)
        XCTAssertTrue(store.options.name.isEmpty)
        XCTAssertNil(store.options.icon)
        XCTAssertTrue(store.packLanguages.isEmpty)
    }

    func testExternalControlAndCompanionIconFillOnlyMissingDraftFields() throws {
        let controlFile = try write("external/custom.nacp", controlData())
        let icon = try controlIcon()
        let old = try XCTUnwrap(LibraryMetadataReader.makeThumbnail(icon))
        try write("external/icon_AmericanEnglish.dat", icon)
        try write("external/icon_German.dat", icon)
        let control = try ApplicationControl.read(from: controlFile)
        var draft = ArchivePackageDraft(NUPPackage(id: 0))
        draft.name = "Keep"
        draft.icon = old
        draft.localized = [LocalizedEntry(language: "de", title: "Behalten", icon: old)]
        XCTAssertTrue(draft.fillMissing(name: control.name, publisher: control.publisher,
                                        version: control.displayVersion, titles: control.titles,
                                        cover: control.icons.cover(for: control.primaryLanguage), icons: control.icons.localized))
        XCTAssertEqual(draft.name, "Keep")
        XCTAssertEqual(draft.icon, old)
        XCTAssertEqual(draft.localized.first { $0.tag == "de" }?.title, "Behalten")
        XCTAssertEqual(draft.localized.first { $0.tag == "de" }?.icon, old)
        XCTAssertEqual(draft.localized.first { $0.tag == "en-us" }?.icon, icon)
    }
}
