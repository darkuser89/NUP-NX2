import XCTest
@testable import NUPStudio

extension NUPCoreTests {
    func testReadOnlyUUIDRepairExplainsWriteAccessAndPreservesOriginal() throws {
        let archive = try packed()
        var data = try Data(contentsOf: archive.url)
        data[80] ^= 1
        let url = try write("locked.nup", data)
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        let report = try ArchiveDiagnosis.inspectUUID(url)
        XCTAssertTrue(report.canRepair)
        XCTAssertTrue(try XCTUnwrap(report.source).revision.hasNoWriteBits)
        XCTAssertThrowsError(try ArchiveRepair.apply(report)) { error in
            XCTAssertTrue(error.localizedDescription.contains("Finder"))
            XCTAssertTrue(error.localizedDescription.contains("locked.nup"))
        }
        XCTAssertEqual(try Data(contentsOf: url), data)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        XCTAssertThrowsError(try ArchiveRepair.apply(report))
        let updated = try ArchiveRepair.apply(ArchiveDiagnosis.inspectUUID(url))
        XCTAssertTrue(updated.hasCanonicalUUID)
        XCTAssertFalse(updated.revision.hasNoWriteBits)
    }

    func testInvalidPackageIsRejectedBeforeMetadataWrite() throws {
        let archive = try packed()
        for index in [-1, archive.packages.count, Int.max] {
            XCTAssertThrowsError(try MetadataTransaction.update(archive: archive, package: index, metadata: [:], context: JobContext()))
        }
        try archive.revision.requireCurrent(at: archive.url)
    }

    func testExtractionRejectsChangedSourceBeforePublishing() throws {
        let archive = try packed()
        let destination = root.appendingPathComponent("partial-extraction")
        let context = JobContext { _, _ in
            if let file = try? regularFile(archive.url, writable: true) {
                _ = try? file.seekToEnd()
                try? file.write(contentsOf: Data([0]))
                try? file.close()
            }
        }
        XCTAssertThrowsError(try archive.extract(package: 0, subtree: nil, destination: destination, context: context))
        XCTAssertFalse(fm.fileExists(atPath: destination.path))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".nup-extract-") })
    }

    func testLateCancellationKeepsCommittedMetadataAndReturnsFreshSnapshot() throws {
        final class Box: @unchecked Sendable { weak var job: JobContext? }
        let archive = try packed(), box = Box()
        var records = archive.packages[0].metadata
        records[5] = Data("Saved".utf8)
        let context = JobContext { fraction, _ in
            if fraction == 1 { box.job?.cancel() }
        }
        box.job = context
        let updated = try archive.applyEdits(ArchiveEditRequest(metadata: [0: records]), context: context)
        XCTAssertThrowsError(try context.check())
        XCTAssertEqual(updated.packages[0].metadata, records)
        XCTAssertEqual(updated.revision, try NUPArchive(url: archive.url).revision)
        XCTAssertEqual(updated.revision.inode, archive.revision.inode)
    }

    func testExistingTargetsFailBeforePackingCopyingOrExtracting() throws {
        let archive = try packed()
        let existing = try write("exists.nup")
        let link = root.appendingPathComponent("dangling.nup")
        try fm.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("absent"))
        for target in [existing, link] {
            let context = JobContext { _, _ in XCTFail("Processing began for an occupied destination") }
            XCTAssertThrowsError(try archive.saveEditsAs(ArchiveEditRequest(), destination: target, context: context))
            XCTAssertThrowsError(try NUPWriter.pack(source: root.appendingPathComponent("dump"), destination: target,
                                                     options: PackOptions(), context: context))
            XCTAssertThrowsError(try archive.extract(package: 0, subtree: nil, destination: target, context: context))
            XCTAssertThrowsError(try archive.converted(to: target, options: ArchiveConversionOptions(), context: context))
        }
        XCTAssertEqual(try Data(contentsOf: existing), Data("hello".utf8))
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("absent").path))
    }

    func testRebuildPreservesDistinctUTF8SpellingsAcrossPackages() throws {
        let archive = try packed()
        let names = ["é", "e\u{301}"]
        let indices = try ["update", "dlc"].map { name in
            try XCTUnwrap(archive.files.firstIndex { $0.name == name })
        }
        let changed = try mutate(archive) { toc in
            let pool = try integer(toc.uint(24, 8))
            for (index, name) in zip(indices, names) {
                let at = 48 + archive.packages.count * 64 + archive.directories.count * 24 + index * 80
                let offset = try integer(toc.uint(at, 4))
                toc.put(Data(name.utf8), at: pool + offset)
                toc.put(UInt64(name.utf8.count), at: at + 4, width: 4)
            }
        }
        let current = try NUPArchive(url: changed)
        let updated = try current.editFiles(package: 0, directory: current.packages[0].root, adding: [write("added")])
        XCTAssertEqual(indices.map { Data(updated.files[$0].name.utf8) }, names.map { Data($0.utf8) })
    }

    func testIndexedLocationsMatchEveryPackageAndRejectForeignNodes() throws {
        let source = try fixture()
        try write("dump/base/romfs/日本語/深い/leaf.bin")
        let url = root.appendingPathComponent("locations.nup")
        try NUPWriter.pack(source: source, destination: url, options: PackOptions(), context: JobContext())
        let archive = try NUPArchive(url: url)
        for package in archive.packages {
            var stack = [(package.root, "/")]
            while let (directory, path) = stack.popLast() {
                XCTAssertEqual(archive.fileLocation(node: directory, package: package.id)?.path, path)
                XCTAssertEqual(archive.fileLocation(node: directory, package: package.id)?.directory, directory)
                for other in archive.packages where other.id != package.id {
                    XCTAssertNil(archive.fileLocation(node: directory, package: other.id))
                }
                for child in archive.directories[directory].children {
                    if child < archive.directories.count {
                        stack.append((child, (path == "/" ? path : path + "/") + archive.directories[child].name))
                    } else {
                        XCTAssertEqual(archive.fileLocation(node: child, package: package.id)?.directory, directory)
                        XCTAssertEqual(archive.fileLocation(node: child, package: package.id)?.path, path)
                        XCTAssertTrue(archive.owns(node: child, package: package.id))
                    }
                }
            }
        }
        for node in [-1, archive.directories.count + archive.files.count, Int.max] {
            XCTAssertNil(archive.fileLocation(node: node, package: 0))
        }
        XCTAssertNil(archive.fileLocation(node: 0, package: -1))
        XCTAssertNil(archive.fileLocation(node: 0, package: archive.packages.count))
    }

    func testRegionValidationRejectsConflictingSharedExtentsAndMetadataOverlap() throws {
        let archive = try packed()
        let shared = try XCTUnwrap(archive.files.firstIndex { $0.name == "duplicate.bin" })
        let start = 48 + archive.packages.count * 64 + archive.directories.count * 24
        for field in [8, 32] {
            let changed = try mutate(archive) { toc in
                let at = start + shared * 80 + field
                if field == 8 { toc.put(archive.files[shared].size + 1, at: at, width: 8) }
                else { toc[at] ^= 1 }
            }
            XCTAssertThrowsError(try NUPArchive(url: changed))
        }
        let meta = archive.packages[0]
        XCTAssertGreaterThan(meta.metaSize, 0)
        let overlap = try mutate(archive) { toc in
            let at = start + shared * 80
            toc.put(UInt64(meta.metaSize), at: at + 8, width: 8)
            toc.put(meta.metaOffset, at: at + 16, width: 8)
            toc.put(UInt64(meta.metaSize), at: at + 24, width: 8)
            toc.put(0, at: at + 64, width: 1)
        }
        XCTAssertThrowsError(try NUPArchive(url: overlap))
        try archive.verify(deep: true, context: JobContext())
    }

    func testLargeTOCIndexedLookupsAndRemovalKeepSharedDataAndPackageOwnership() throws {
        let archive = try packed(), directory = try XCTUnwrap(archive.packages[0].romfs)
        let payload = Data([7]), count = 10_000
        let additions = (0..<count).map {
            NUPFile(name: String(format: "bulk-%05d.bin", $0), size: 1, offset: 0,
                    storedSize: 1, hash: payload.sha256, codec: 0)
        }
        let stage = try regularFile(write("stage.bin", payload)), input = try regularFile(archive.url)
        let output = try regularFile(archive.url, writable: true)
        let plan = try ArchiveFilePlan(archive: archive, package: 0, directory: directory,
                                      additions: additions, stageSize: 1, removing: [])
        _ = try plan.appendPayloads(input: input, output: output, stage: stage, context: JobContext())
        try plan.writeTOC(to: output); try plan.writeHeader(to: output)
        try stage.close(); try input.close(); try output.close()
        let clock = ContinuousClock(), parseStart = clock.now
        let large = try NUPArchive(url: archive.url)
        print("Large TOC (10,000 added files), parse: \(parseStart.duration(to: clock.now))")
        XCTAssertEqual(large.files.count, archive.files.count + count)
        let lookupStart = clock.now
        for file in stride(from: archive.files.count, to: large.files.count, by: 5) {
            let node = large.directories.count + file
            XCTAssertEqual(large.fileLocation(node: node, package: 0)?.path, "/romfs")
            XCTAssertEqual(large.fileLocation(node: node, package: 0)?.directory, directory)
            XCTAssertNil(large.fileLocation(node: node, package: 1))
        }
        print("Large TOC, 6,000 indexed lookups: \(lookupStart.duration(to: clock.now))")
        let updated = try large.editFiles(package: 0, directory: directory,
                                         removing: [archive.files.count, large.files.count - 1])
        XCTAssertEqual(updated.files.count, large.files.count - 2)
        XCTAssertFalse(updated.files.contains { $0.name == "bulk-00000.bin" || $0.name == "bulk-09999.bin" })
        let kept = try XCTUnwrap(updated.files.firstIndex { $0.name == "bulk-05000.bin" })
        XCTAssertEqual(updated.files[kept].offset, large.files[archive.files.count].offset)
        XCTAssertEqual(updated.fileLocation(node: updated.directories.count + kept, package: 0)?.path, "/romfs")
        try updated.verify(deep: true, context: JobContext())
    }
}
