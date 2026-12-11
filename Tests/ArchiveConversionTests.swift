import XCTest
@testable import NUPStudio

extension NUPCoreTests {
    /// Independent RAW source builder: retain the original graph and logical
    /// hashes while writing decoded payloads and verbatim metadata records.
    private func rawConversionFixture() throws -> NUPArchive {
        var options = PackOptions(); options.name = "Konvertierung"
        options.localizedTitles = ["ja": "テスト", "de": "Prüfung"]
        let packed = try packed(options: options)
        let input = try regularFile(packed.url); defer { try? input.close() }
        var data = Data(count: Int(packed.blobOffset)), toc = packed.toc
        let first = 48 + packed.packages.count * 64 + packed.directories.count * 24
        for (index, file) in packed.files.enumerated() {
            data.append(Data(count: Int(try aligned(UInt64(data.count))) - data.count))
            let offset = file.size == 0 ? 0 : data.count
            try StreamCodec.consume(file, input: input, context: JobContext()) { data.append($0) }
            toc.put(UInt64(offset), at: first + index * 80 + 16, width: 8)
            toc.put(file.size, at: first + index * 80 + 24, width: 8)
            toc.put(0, at: first + index * 80 + 64, width: 1)
        }
        for package in packed.packages {
            var metadata = package.metadata
            metadata[0x8000] = Data([0, 7, 255, 9])
            let bytes = try MetadataCodec.serialize(metadata)
            toc.put(UInt64(data.count), at: 48 + package.id * 64 + 32, width: 8)
            toc.put(UInt64(bytes.count), at: 48 + package.id * 64 + 40, width: 4)
            data.append(bytes)
        }
        var header = packed.header
        header.put(toc.sha256, at: 24); header.put(UInt64(data.count), at: 64, width: 8)
        data.put(header, at: 0); data.put(toc, at: 128)
        let url = try write("raw.nup", data)
        return try NUPArchive(url: url)
    }

    func testRAWConversionToBothCodecsPreservesContentsMetadataAndOriginal() throws {
        let source = try rawConversionFixture(), original = try Data(contentsOf: source.url)
        XCTAssertEqual(source.compression.title(in: .de), "RAW (unkomprimiert)")
        for codec in [NUPCompressionCodec.zstandard, .lz4b] {
            let result = try source.converted(to: root.appendingPathComponent(codec.shortName + ".nup"),
                options: ArchiveConversionOptions(codec: codec), context: JobContext())
            XCTAssertLessThan(result.fileSize, source.fileSize / 4)
            XCTAssertEqual(result.files.map(\.name), source.files.map(\.name))
            XCTAssertEqual(result.files.map(\.size), source.files.map(\.size))
            XCTAssertEqual(result.files.map(\.hash), source.files.map(\.hash))
            XCTAssertEqual(result.directories.map(\.children), source.directories.map(\.children))
            XCTAssertEqual(result.directories.map(\.name), source.directories.map(\.name))
            XCTAssertEqual(result.uuid, source.uuid)
            XCTAssertTrue(result.permitsEditing)
            for package in source.packages {
                let converted = result.packages[package.id]
                XCTAssertEqual(converted.titleID, package.titleID)
                XCTAssertEqual(converted.version, package.version)
                XCTAssertEqual(converted.kind, package.kind)
                XCTAssertEqual(converted.flags, package.flags)
                XCTAssertEqual(converted.metadata, package.metadata)
                let a = try regularFile(source.url), b = try regularFile(result.url)
                defer { try? a.close(); try? b.close() }
                XCTAssertEqual(try readRange(a, offset: package.metaOffset, count: package.metaSize),
                               try readRange(b, offset: converted.metaOffset, count: converted.metaSize))
            }
            XCTAssertEqual(result.files.first { $0.name == "large.bin" }?.codec, codec.rawValue)
            XCTAssertEqual(result.files.first { $0.name == "large.bin" }?.offset,
                           result.files.first { $0.name == "duplicate.bin" }?.offset)
            for name in ["raw.bin", "main.npdm", "main", "empty"] {
                XCTAssertEqual(result.files.first { $0.name == name }?.codec, 0, name)
            }
            XCTAssertEqual(result.files.first { $0.name == "empty" }?.offset, 0)
            try result.verify(deep: true, context: JobContext())
            let extracted = root.appendingPathComponent("extracted-" + codec.shortName)
            try result.extract(package: 0, subtree: nil, destination: extracted, context: JobContext())
            XCTAssertEqual(try Data(contentsOf: extracted.appendingPathComponent("romfs/large.bin")),
                           Data(repeating: 65, count: 3 * 1024 * 1024 + 133))
            XCTAssertEqual(try Data(contentsOf: source.url), original)
        }
    }

    func testConversionTranscodesAndNormalizesReadOnlyUUIDWithoutEditingSource() throws {
        let source = try packed(), original = try Data(contentsOf: source.url)
        let lz4 = try source.converted(to: root.appendingPathComponent("lz4.nup"),
            options: ArchiveConversionOptions(codec: .lz4b), context: JobContext())
        var bytes = try Data(contentsOf: lz4.url); bytes[80] ^= 0xff
        let brokenURL = try write("foreign-uuid.nup", bytes)
        let foreign = try NUPArchive(url: brokenURL, validation: .browsing)
        XCTAssertFalse(foreign.permitsEditing)
        let zstd = try foreign.converted(to: root.appendingPathComponent("zstd.nup"),
            options: ArchiveConversionOptions(), context: JobContext())
        XCTAssertTrue(zstd.permitsEditing)
        XCTAssertEqual(zstd.uuid, source.uuid)
        XCTAssertEqual(zstd.files.map(\.hash), source.files.map(\.hash))
        XCTAssertEqual(zstd.files.first { $0.name == "large.bin" }?.codec, 1)
        XCTAssertEqual(try Data(contentsOf: brokenURL), bytes)
        XCTAssertEqual(try Data(contentsOf: source.url), original)
    }

    func testConversionFailureCancellationAndExistingTargetsLeaveNoPartialOutput() throws {
        let source = try rawConversionFixture(), original = try Data(contentsOf: source.url)
        let target = root.appendingPathComponent("converted.nup")
        let cancelled = JobContext(); cancelled.cancel()
        XCTAssertThrowsError(try source.converted(to: target, options: ArchiveConversionOptions(), context: cancelled))
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        XCTAssertThrowsError(try source.converted(to: source.url, options: ArchiveConversionOptions(), context: JobContext()))
        try Data("keep existing".utf8).write(to: target)
        XCTAssertThrowsError(try source.converted(to: target, options: ArchiveConversionOptions(), context: JobContext()))
        XCTAssertEqual(try Data(contentsOf: target), Data("keep existing".utf8))
        try fm.removeItem(at: target)
        XCTAssertEqual(try Data(contentsOf: source.url), original)
        var corrupt = original
        let file = try XCTUnwrap(source.files.first { $0.name == "large.bin" })
        corrupt[Int(file.offset)] ^= 1
        let corruptURL = try write("corrupt.nup", corrupt)
        let damaged = try NUPArchive(url: corruptURL)
        XCTAssertThrowsError(try damaged.converted(to: target, options: ArchiveConversionOptions(codec: .lz4b), context: JobContext()))
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".nup-convert-") })
    }

    func testLZ4ConversionHandlesSingleByteTailAndMixedRawBlocks() throws {
        var bytes = Data(repeating: 0x61, count: 65536)
        var state: UInt64 = 123456789
        for _ in 0..<65536 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; bytes.append(UInt8(truncatingIfNeeded: state)) }
        bytes.append(0x7f)
        try write("tail/romfs/tail.bin", bytes)
        let url = root.appendingPathComponent("tail.nup")
        try NUPWriter.pack(source: root.appendingPathComponent("tail"), destination: url, options: PackOptions(), context: JobContext())
        let source = try NUPArchive(url: url)
        let result = try source.converted(to: root.appendingPathComponent("tail-lz4.nup"),
            options: ArchiveConversionOptions(codec: .lz4b), context: JobContext())
        let file = try XCTUnwrap(result.files.first)
        XCTAssertEqual(file.codec, 2)
        let input = try regularFile(result.url); defer { try? input.close() }
        let header = try readRange(input, offset: file.offset, count: 48)
        XCTAssertEqual(try header.uint(8, 4), 3)
        XCTAssertLessThan(try header.uint(24, 8) - header.uint(16, 8), 65536)
        XCTAssertEqual(try header.uint(32, 8) - header.uint(24, 8), 65536)
        XCTAssertEqual(try header.uint(40, 8) - header.uint(32, 8), 1)
        var decoded = Data()
        try StreamCodec.consume(file, input: input, context: JobContext()) { decoded.append($0) }
        XCTAssertEqual(decoded, bytes)
    }

    func testLZ4ConversionWritesPagedIndexForLargeLogicalFile() throws {
        let sparse = try write("sparse/romfs/large", Data())
        let handle = try regularFile(sparse, writable: true)
        try handle.seek(toOffset: 65536 * 8192)
        try handle.write(contentsOf: Data([1])); try handle.close()
        let url = root.appendingPathComponent("sparse.nup")
        try NUPWriter.pack(source: root.appendingPathComponent("sparse"), destination: url,
                           options: PackOptions(), context: JobContext())
        let source = try NUPArchive(url: url)
        let result = try source.converted(to: root.appendingPathComponent("paged-lz4.nup"),
            options: ArchiveConversionOptions(codec: .lz4b), context: JobContext())
        let file = try XCTUnwrap(result.files.first)
        XCTAssertEqual(file.codec, 2)
        XCTAssertEqual(file.size, 65536 * 8192 + 1)
        XCTAssertLessThan(file.storedSize, 4 * 1024 * 1024)
        XCTAssertEqual(file.hash, source.files.first?.hash)
        let input = try regularFile(result.url); defer { try? input.close() }
        let header = try readRange(input, offset: file.offset, count: 16)
        XCTAssertEqual(try header.uint(8, 4), 8193)
        try result.verify(deep: true, context: JobContext())
    }

    func testConversionCancellationDuringWritingAndVerificationCleansTemporaryFile() throws {
        final class Box: @unchecked Sendable { var context: JobContext? }
        let source = try rawConversionFixture(), before = try Data(contentsOf: source.url)
        for cancelAtEnd in [false, true] {
            let target = root.appendingPathComponent("cancelled.nup"), box = Box()
            box.context = JobContext { fraction, _ in
                if !cancelAtEnd || fraction >= 1 { box.context?.cancel() }
            }
            XCTAssertThrowsError(try source.converted(to: target, options: ArchiveConversionOptions(), context: box.context!)) {
                XCTAssertTrue($0 is CancellationError)
            }
            XCTAssertFalse(fm.fileExists(atPath: target.path))
            XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".nup-convert-") })
            XCTAssertEqual(try Data(contentsOf: source.url), before)
        }
    }

    func testConversionRejectsSourceChangesAndTargetCreatedDuringJob() throws {
        let source = try rawConversionFixture(), before = try Data(contentsOf: source.url)
        let target = root.appendingPathComponent("race.nup")
        let existing = Data("created during verification".utf8)
        let collision = JobContext { fraction, _ in if fraction >= 1 { try? existing.write(to: target) } }
        XCTAssertThrowsError(try source.converted(to: target, options: ArchiveConversionOptions(), context: collision))
        XCTAssertEqual(try Data(contentsOf: target), existing)
        try fm.removeItem(at: target)
        let changing = JobContext { _, _ in
            if let input = try? regularFile(source.url, writable: true) {
                _ = try? input.seekToEnd(); try? input.write(contentsOf: Data([0])); try? input.close()
            }
        }
        XCTAssertThrowsError(try source.converted(to: target, options: ArchiveConversionOptions(), context: changing))
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".nup-convert-") })
        // The conversion never rewrote the caller's externally changed source.
        XCTAssertEqual(try Data(contentsOf: source.url), before + Data([0]))
    }

    @MainActor func testWorkspaceConversionKeepsDraftAndBuffersFinderUntilClosed() async throws {
        let source = try rawConversionFixture()
        let suite = "Conversion-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: defaults)
        func finish() async throws {
            let deadline = Date().addingTimeInterval(10)
            while store.busy {
                if Date() > deadline { throw NUPError("Conversion timed out") }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        store.open(source.url); try await finish()
        store.showConversion(); XCTAssertTrue(store.showingConversion)
        store.editDraft?.packages[0].name = "Unsaved"
        let target = root.appendingPathComponent("workspace.nup")
        store.convert(options: ArchiveConversionOptions(), destination: target)
        XCTAssertFalse(store.busy); XCTAssertNotNil(store.conversionError)
        XCTAssertTrue(store.hasPendingEdits); XCTAssertFalse(fm.fileExists(atPath: target.path))
        store.editDraft = ArchiveEditDraft(archive: source)
        store.convert(options: ArchiveConversionOptions(codec: .lz4b), destination: target)
        try await finish()
        XCTAssertEqual(store.archive?.url, target); XCTAssertFalse(store.showingConversion)
        XCTAssertNil(store.conversionError); XCTAssertFalse(store.hasPendingEdits)
        store.showConversion()
        store.receiveExternalFileURLs([source.url])
        XCTAssertFalse(store.busy); XCTAssertEqual(store.archive?.url, target)
        store.showingConversion = false; store.drainPendingOpenIfPossible(); try await finish()
        XCTAssertEqual(store.archive?.url, source.url)
    }
}
