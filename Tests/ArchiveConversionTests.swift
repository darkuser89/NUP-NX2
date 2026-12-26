import XCTest
@testable import NUPStudio

extension NUPCoreTests {
    func testConversionReplacesPreviousCodecInsteadOfAppending() {
        let title = "Pokemon Legends Z-A Switch 2 Edition + Mega Dimension [0400F43008C44001]"
        func name(_ source: String, _ codec: NUPCompressionCodec) -> String {
            ArchiveConversionOptions(codec: codec).outputName(for: URL(fileURLWithPath: source))
        }
        let raw = name(title + ".nup", .raw)
        XCTAssertEqual(raw, title + "-RAW.nup")
        let compressed = name(raw, .zstandard)
        XCTAssertEqual(compressed, title + "-ZSTD.nup")
        XCTAssertEqual(name(compressed, .zstandard), compressed)
        XCTAssertEqual(name(title + "-RAW-ZSTD.nup", .zstandard), compressed)
        XCTAssertEqual(name(title + "-RAW-ZSTD.nup", .lz4b), title + "-LZ4B.nup")
        XCTAssertEqual(name(title + "-lz4b-Raw-Zstd.NUP", .raw), raw)
        XCTAssertEqual(name("Spiel [1.0.19] [RU] [LZ4].nup", .raw), "Spiel [1.0.19] [RU]-RAW.nup")
        XCTAssertEqual(name("Spiel (LZ4)-RAW.nup", .zstandard), "Spiel-ZSTD.nup")
        XCTAssertEqual(name("RAW.nup", .lz4b), "RAW-LZ4B.nup")
        XCTAssertEqual(name("Spiel-RAW-Edition [v2].nup", .zstandard), "Spiel-RAW-Edition [v2]-ZSTD.nup")
    }

    func testDirectConversionPublishesOnlyVerifiedContentsAndRefusesCollisions() throws {
        let source = try levelFixture(3)
        let target = root.appendingPathComponent("direct.nup")
        let observer = JobContext { fraction, _ in
            if fraction >= 1 {
                // Even at the last hash check the target must not be a readable NUP.
                XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
                XCTAssertNil(try? NUPArchive(url: target, recoverPendingMetadata: false))
            }
        }
        let converted = try source.converted(to: target, options: .init(codec: .raw), context: observer, publication: .direct)
        XCTAssertEqual(converted.files.map(\.hash), source.files.map(\.hash))
        XCTAssertEqual(converted.packages.map(\.metadata), source.packages.map(\.metadata))
        XCTAssertTrue(converted.files.allSatisfy { $0.codec == 0 })
        try converted.verify(deep: true, context: JobContext())
        XCTAssertThrowsError(try source.converted(to: target, options: .init(), context: JobContext(), publication: .direct))
        try converted.revision.requireCurrent(at: target)
        try source.revision.requireCurrent(at: source.url)
    }

    func testDirectConversionCancellationCleansOnlyOwnedFile() throws {
        final class Control: @unchecked Sendable { weak var job: JobContext? }
        let source = try levelFixture(3)
        let target = root.appendingPathComponent("cancel-direct.nup")
        let other = Data("replacement".utf8)
        for replace in [false, true] {
            let control = Control()
            let context = JobContext { fraction, _ in
                guard fraction >= 1 else { return }
                if replace { try? other.write(to: target, options: .atomic) }
                control.job?.cancel()
            }
            control.job = context
            XCTAssertThrowsError(try source.converted(to: target, options: .init(codec: .lz4b), context: context, publication: .direct))
            if replace { XCTAssertEqual(try Data(contentsOf: target), other) }
            else { XCTAssertFalse(fm.fileExists(atPath: target.path)) }
            try source.revision.requireCurrent(at: source.url)
        }
    }

    private func levelFixture(_ level: Int, codec: NUPCompressionCodec = .zstandard) throws -> NUPArchive {
        let folder = UUID().uuidString
        var bytes = Data()
        for i in 0..<2400 {
            bytes.append(Data("file \(i % 115) · \(i * 331 % 875) · \(i % 11) / sample data \(i / 19)\n".utf8))
        }
        try write(folder + "/base/romfs/a", bytes)
        try write(folder + "/base/romfs/b", bytes)
        try write(folder + "/base/romfs/c", Data(bytes.reversed()))
        try write(folder + "/base/romfs/raw", Data([1, 2, 3]))
        var options = PackOptions()
        options.level = level
        options.codec = codec
        let destination = root.appendingPathComponent(folder + ".nup")
        try NUPWriter.pack(source: root.appendingPathComponent(folder), destination: destination,
                           options: options, context: JobContext())
        return try NUPArchive(url: destination)
    }

    func testLevelEstimateMatchesWriterWithoutOriginalOrDuplicateSamples() throws {
        for level in [1, 3, 10, 19] {
            let archive = try levelFixture(level)
            try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: archive.url.path)
            let source = try NUPArchive(url: archive.url)
            let before = try Data(contentsOf: source.url)
            let result = try source.estimateZstandardLevel(context: JobContext())
            XCTAssertEqual(result.samples, 2)
            XCTAssertTrue(result.candidates.contains(level))
            if level == 10 { XCTAssertEqual(result.candidates, [10]) }
            XCTAssertEqual(before, try Data(contentsOf: source.url))
            try source.revision.requireCurrent(at: source.url)
        }
    }

    func testLevelEstimateKeepsAmbiguityAndSkipsNonZstandard() throws {
        try write("small/base/romfs/tiny", Data(repeating: 65, count: 256))
        let url = root.appendingPathComponent("small.nup")
        try NUPWriter.pack(source: root.appendingPathComponent("small"), destination: url,
                           options: PackOptions(), context: JobContext())
        let result = try NUPArchive(url: url).estimateZstandardLevel(context: JobContext())
        XCTAssertTrue(result.candidates.contains(3))
        XCTAssertGreaterThan(result.candidates.count, 1)
        for codec in [NUPCompressionCodec.raw, .lz4b] {
            let archive = try levelFixture(10, codec: codec)
            XCTAssertEqual(try archive.estimateZstandardLevel(context: JobContext()).samples, 0)
        }
    }

    func testLevelEstimateDoesNotClaimOneLevelForMixedSamples() throws {
        let source = try levelFixture(10)
        var extra = Data()
        for i in 0..<2100 {
            extra.append(Data("Additional data \(i * 7 % 99) / \(i / 17) / \(i % 12)\n".utf8))
        }
        // Files added through the editor use level 3.
        var draft = ArchiveEditDraft(archive: source)
        try draft.stageFiles(package: 0, directory: XCTUnwrap(source.packages[0].romfs),
                             urls: [write("added.bin", extra)])
        let mixed = try source.applyEdits(draft.request())
        let result = try mixed.estimateZstandardLevel(context: JobContext())
        XCTAssertGreaterThan(result.samples, 1)
        XCTAssertTrue(result.candidates.isEmpty)
    }

    func testLevelEstimateRejectsStaleOrDamagedSamplesAndCancels() throws {
        let source = try levelFixture(10)
        let job = JobContext()
        job.cancel()
        XCTAssertThrowsError(try source.estimateZstandardLevel(context: job)) { XCTAssertTrue($0 is CancellationError) }
        var damaged = try Data(contentsOf: source.url)
        let sample = try XCTUnwrap(source.files.first { $0.codec == 1 })
        damaged[Int(sample.offset)] ^= 1
        try damaged.write(to: source.url, options: .atomic)
        XCTAssertThrowsError(try source.estimateZstandardLevel(context: JobContext()))
        let changed = try NUPArchive(url: source.url)
        XCTAssertThrowsError(try changed.estimateZstandardLevel(context: JobContext()))
        XCTAssertEqual(try Data(contentsOf: source.url), damaged)
    }

    @MainActor func testLevelEstimateRunsOnlyOnDemandAndKeepsDraft() async throws {
        let source = try levelFixture(10)
        let suite = "Level-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: defaults)
        store.archive = source
        store.editDraft = ArchiveEditDraft(archive: source)
        store.editDraft?.packages[0].name = "Entwurf"
        XCTAssertNil(store.levelEstimate)
        store.estimateZstandardLevel()
        let deadline = Date().addingTimeInterval(15)
        while store.busy {
            if Date() > deadline { throw NUPError("Estimate timed out") }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNil(store.error)
        XCTAssertEqual(store.levelEstimate?.candidates, [10])
        XCTAssertEqual(store.editDraft?.packages[0].name, "Entwurf")
        store.archive = try levelFixture(3, codec: .raw)
        XCTAssertNil(store.levelEstimate)
        store.estimateZstandardLevel()
        XCTAssertFalse(store.busy)
    }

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

    func testMixedContainersConvertToFullyUncompressedRAW() throws {
        let original = try rawConversionFixture()
        let options = ArchiveConversionOptions(codec: .raw, level: 0)
        for codec in [NUPCompressionCodec.zstandard, .lz4b] {
            let input = try original.converted(to: root.appendingPathComponent(codec.shortName + ".nup"),
                                               options: .init(codec: codec), context: JobContext())
            XCTAssertGreaterThan(input.compression.count(codec), 0)
            XCTAssertGreaterThan(input.compression.count(.raw), 0)
            let target = root.appendingPathComponent(options.outputName(for: input.url))
            XCTAssertEqual(target.lastPathComponent, codec.shortName + "-RAW.nup")
            let result = try input.converted(to: target, options: options, context: JobContext())
            XCTAssertEqual(result.compression.title(in: .de), "RAW (unkomprimiert)")
            XCTAssertTrue(result.files.allSatisfy { $0.codec == 0 && $0.storedSize == $0.size })
            XCTAssertEqual(result.files.map(\.hash), original.files.map(\.hash))
            XCTAssertEqual(result.packages.map(\.metadata), original.packages.map(\.metadata))
            XCTAssertEqual(result.uuid, original.uuid)
            try result.verify(deep: true, context: JobContext())
            try input.revision.requireCurrent(at: input.url)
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

    @MainActor func testSingleConversionUpdatesLibraryAndFailureClearsPreviousOutput() async throws {
        let source = try rawConversionFixture()
        let suite = "SingleConversion-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: defaults)
        defer { store.libraryMetadata.cancel() }
        let folder = root.appendingPathComponent("library")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let library = try LibraryScanner.scan(folder)
        XCTAssertNil(library.updatingFile(source))
        store.library = library
        store.libraryMetadata.load(library)
        store.archive = source
        let target = folder.appendingPathComponent("single.nup")
        let deadline = Date().addingTimeInterval(15)
        func waitFor(_ predicate: () -> Bool) async throws {
            while !predicate() {
                if Date() > deadline { throw NUPError("Timed out") }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        store.showConversion()
        store.convert(options: .init(codec: .lz4b), destination: target)
        try await waitFor { !store.busy }
        XCTAssertEqual(store.outcome, .success)
        XCTAssertNotNil(store.lastOutput)
        XCTAssertEqual(store.library?.entries.map(\.relativePath), ["single.nup"])
        let entry = try XCTUnwrap(store.library?.entries.first)
        try ConversionSource(entry).validate()
        try await waitFor { store.libraryMetadata.items[entry.url]?.compression != nil }
        XCTAssertEqual(store.libraryMetadata.completed, 1)
        store.showConversion()
        store.convert(options: .init(), destination: target)
        try await waitFor { !store.busy }
        XCTAssertEqual(store.outcome, .failed)
        XCTAssertNil(store.lastOutput)
        XCTAssertEqual(store.library?.entries.count, 1)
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
