import XCTest
import os
@testable import NUPStudio

extension NUPCoreTests {
    func testTenMixedConversionsOnRequestedSMBFolderStayBounded() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("Set NUP_STUDIO_SMB_TEST_FOLDER to exercise streaming over SMB.")
        }
        let folder = URL(fileURLWithPath: path).appendingPathComponent(".nup-streaming-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        XCTAssertEqual(try ConversionPublication.mode(in: folder), .direct)
        let seed = root.appendingPathComponent("mixed.nup")
        try autoreleasepool {
            var random = Data(count: 8 << 20)
            random.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
            try write("dump/base/romfs/noise", random)
            try write("dump/base/romfs/solid", Data(repeating: 42, count: random.count))
            try NUPWriter.pack(source: root.appendingPathComponent("dump"), destination: seed,
                               options: PackOptions(codec: .lz4b), context: JobContext())
        }
        let source = try NUPArchive(url: seed)
        XCTAssertEqual(Set(source.files.map(\.codec)), [0, 2])
        for i in 1...10 {
            try fm.copyItem(at: seed, to: folder.appendingPathComponent("game-\(i).nup"))
        }
        let options = ArchiveConversionOptions(codec: .raw)
        let tasks = try LibraryScanner.scan(folder).entries.map {
            let source = ConversionSource($0)
            return ConversionTask(source: source, destination: source.destination(options: options))
        }
        XCTAssertEqual(tasks.count, 10)
        let start = try XCTUnwrap(ProcessReading.current()).footprint
        let observed = OSAllocatedUnfairLock(initialState: start)
        let context = JobContext { _, _ in
            if let sample = ProcessReading.current() {
                observed.withLock { $0 = max($0, sample.footprint) }
            }
        }
        let report = BatchConversion.run(tasks, options: options, context: context)
        let end = try XCTUnwrap(ProcessReading.current()).footprint
        let largest = observed.withLock { max($0, end) }
        print("MEMORY SMB 10x16 MiB, start \(start >> 20), max sampled \(largest >> 20), end \(end >> 20) MiB")
        XCTAssertLessThan(largest - start, 80 << 20)
        XCTAssertTrue(report.deleted.isEmpty)
        XCTAssertEqual(report.items.compactMap(\.output).count, 10, report.items.compactMap(\.error).joined(separator: "\n"))
        for task in tasks {
            XCTAssertTrue(fm.fileExists(atPath: task.source.id.path))
            let converted = try NUPArchive(url: task.destination)
            XCTAssertTrue(converted.compression.isRawOnly)
            XCTAssertEqual(converted.files.map(\.hash), source.files.map(\.hash))
            try converted.verify(deep: true, context: JobContext())
        }
    }

    // A worker can keep its surrounding autorelease pool alive for a whole
    // conversion. Sample inside it, including the read-back of the RAW file.
    func testMixedLZ4ToRawBoundsStreamingMemory() throws {
        let chunk = Data(repeating: 42, count: 1 << 20)
        var random = Data(count: 1 << 20)
        random.withUnsafeMutableBytes { bytes in arc4random_buf(bytes.baseAddress!, bytes.count) }
        let repetitions = 96
        for (index, bytes) in [chunk, random].enumerated() {
            let url = try write("large/base/romfs/part-\(index)", Data())
            let handle = try FileHandle(forWritingTo: url)
            for _ in 0..<repetitions { try autoreleasepool { try handle.write(contentsOf: bytes) } }
            try handle.close()
        }
        let initial = try XCTUnwrap(ProcessReading.current()).footprint
        let source = try autoreleasepool {
            var options = PackOptions()
            options.codec = .lz4b
            let url = root.appendingPathComponent("mixed.nup")
            try NUPWriter.pack(source: root.appendingPathComponent("large"), destination: url,
                               options: options, context: JobContext())
            return try NUPArchive(url: url)
        }
        XCTAssertEqual(Set(source.files.map(\.codec)), [0, 2])
        try autoreleasepool {
            let packed = try XCTUnwrap(ProcessReading.current()).footprint
            print("MEMORY packed \(packed / 1_048_576) MiB")
            XCTAssertLessThan((max(initial, packed) - initial) / 1_048_576, 80)
            for pass in 1...2 {
                let result = try source.converted(to: root.appendingPathComponent("raw-\(pass).nup"),
                                                  options: .init(codec: .raw), context: JobContext(), publication: .direct)
                let end = try XCTUnwrap(ProcessReading.current()).footprint
                let increase = (max(initial, end) - initial) / 1_048_576
                print("MEMORY mixed -> RAW \(repetitions * 2) MiB, start \(initial / 1_048_576) MiB, end \(end / 1_048_576) MiB, delta \(increase) MiB")
                XCTAssertLessThan(increase, 80)
                XCTAssertEqual(result.files.map(\.hash), source.files.map(\.hash))
                XCTAssertTrue(result.files.allSatisfy { $0.codec == 0 })
            }
        }
    }
}
