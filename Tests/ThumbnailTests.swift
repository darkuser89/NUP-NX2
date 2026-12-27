import AppKit
import XCTest
@testable import NUPStudio

final class ThumbnailTests: XCTestCase {
    func testFinderCoversAreUnavailableEvenWhenRequested() async throws {
        XCTAssertFalse(FinderCoverPreference.isAvailable)
        XCTAssertFalse(FinderCoverPreference.enabled)
        let settings = FinderCoverSettings(plugInsURL: nil)
        let enabled = try await settings.update(to: true)
        XCTAssertFalse(enabled)
        XCTAssertFalse(FinderCoverPreference.enabled)
    }

    private func le<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    private func field(_ tag: UInt16, _ data: Data) -> Data {
        le(tag) + Data([0, 0]) + le(UInt32(data.count)) + data
    }

    private func png(_ width: Int = 48) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 48,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        memset(try XCTUnwrap(rep.bitmapData), 255, rep.bytesPerRow * rep.pixelsHigh)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func fixture(_ entries: [(UInt8, Data)], trailing: Bool = false) -> Data {
        let length = 48 + 64 * entries.count
        let payload = entries.reduce(into: Data()) { $0.append($1.1) }
        let aligned = (payload.count + 15) / 16 * 16
        let size = 128 + length + aligned
        var h = Data([78,85,80,1,128,0,1,0]) + le(UInt64(trailing ? 128 + aligned : 128)) + le(UInt64(length))
        h += Data(count: 32) + le(UInt64(trailing ? size : 128 + length)) + le(UInt64(size))
        h += le(UInt32(entries.count)) + Data(count: 52)
        var table = Data([84,79,67,1]) + le(UInt32(entries.count)) + Data(count: 40)
        var offset = trailing ? 128 : 128 + length
        for (kind, metadata) in entries {
            table += Data(count: 24) + Data([kind]) + Data(count: 7)
            table += le(UInt64(offset)) + le(UInt32(metadata.count)) + Data(count: 20)
            offset += metadata.count
        }
        let content = payload + Data(count: aligned - payload.count)
        return h + (trailing ? content + table : table + content)
    }

    func testQuickLookUsesBaseCoverAndLatestUpdateVersion() throws {
        let base = field(5, Data("Test".utf8)) + field(6, Data("Studio".utf8)) + field(3, try png())
        let update = field(4, Data("2.0".utf8))
        let data = fixture([(1, update), (0, base), (2, Data()), (2, Data())], trailing: true)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".nup")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        var reader = CartridgeReader()
        let info = try XCTUnwrap(reader.preview(at: url))
        XCTAssertEqual(info.title, "Test")
        XCTAssertEqual(info.version, "2.0")
        XCTAssertEqual(info.publisher, "Studio")
        XCTAssertEqual(info.updates, 1)
        XCTAssertEqual(info.dlcs, 2)
        XCTAssertEqual(info.cover?.width, 48)
        XCTAssertNil(info.compression)
        XCTAssertLessThanOrEqual(reader.bytesRead, 5 << 20)
        XCTAssertLessThanOrEqual(reader.readCount, 40)
        XCTAssertEqual(try Data(contentsOf: url), data)
        try Data(repeating: 0, count: 512).write(to: url)
        XCTAssertNil(reader.preview(at: url))
    }

    private func check(_ data: Data, expectedWidth: Int?, pixels: Int = 128, maxReads: Int = 8) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".nup")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        var reader = CartridgeReader()
        let image = reader.cover(at: url, pixels: pixels)
        XCTAssertEqual(image?.width, expectedWidth)
        XCTAssertLessThanOrEqual(reader.readCount, maxReads)
        XCTAssertLessThanOrEqual(reader.bytesRead, 1 << 20)
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    func testBaseBeforeUpdateAndLocalizedFallback() throws {
        let image = try png()
        let localized = Data([2,100,101]) + le(UInt32(image.count)) + image
        try check(fixture([(1, field(3, try png(24))), (0, field(10, localized))]), expectedWidth: 48)
        try check(fixture([(0, field(10, localized) + field(3, try png(72)))]), expectedWidth: 72)
        try check(fixture([(0, Data()), (1, field(3, image))]), expectedWidth: 48)
    }

    func testTrailingTOCAndResizing() throws {
        try check(fixture([(0, field(3, try png(200)))], trailing: true), expectedWidth: 80, pixels: 80)
    }

    func testSkipsLargeOpaqueFieldsAndRejectsExcessiveImages() throws {
        let huge = Data(count: 2 << 20)
        try check(fixture([(0, field(2, huge) + field(3, try png()))]), expectedWidth: 48, maxReads: 5)
        try check(fixture([(0, field(3, huge))]), expectedWidth: nil, maxReads: 3)
        try check(fixture([(0, field(3, try png(4097)))]), expectedWidth: nil)
    }

    func testPrefixBoundariesAndNoCoverFallback() throws {
        for length in [32749, 32753, 32760, 32762] {
            try check(fixture([(0, field(2, Data(count: length)) + field(3, try png()))]), expectedWidth: 48)
        }
        try check(fixture([(0, field(5, Data("Name".utf8)))]), expectedWidth: nil, maxReads: 3)
        try check(fixture(Array(repeating: (1, field(5, Data(count: 40))), count: 20)), expectedWidth: nil)
    }

    func testInvalidOffsetsAndShortRecordsFailClosed() throws {
        let valid = fixture([(0, field(3, try png()))])
        for range in [8..<16, 16..<24, 72..<76, 208..<216, 216..<220, 244..<248] {
            var data = valid
            data.replaceSubrange(range, with: Data(repeating: 255, count: range.count))
            try check(data, expectedWidth: nil)
        }
        for length in [0, 127, 239, valid.count - 1] { try check(valid.prefix(length), expectedWidth: nil) }
        try check(fixture([(0, field(10, Data([9, 1, 1, 1, 1, 1])))]), expectedWidth: nil)
    }

    func testSystemElectionIsScopedToOurProvider() {
        let id = FinderCoverSettings.identifier
        XCTAssertEqual(FinderCoverSettings.enabled(in: "+    \(id)(40)"), true)
        XCTAssertEqual(FinderCoverSettings.enabled(in: "     \(id)(40)"), true)
        XCTAssertEqual(FinderCoverSettings.enabled(in: "-    \(id)(40)"), false)
        XCTAssertNil(FinderCoverSettings.enabled(in: "+    \(id).other(40)"))
        XCTAssertNil(FinderCoverSettings.enabled(in: "?    \(id)(40)"))
        XCTAssertNil(FinderCoverSettings.enabled(in: ""))
    }

    func testRefusesLinksAndInvalidRequestsWithoutReading() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("real.nup")
        let link = directory.appendingPathComponent("link.nup")
        try fixture([(0, field(3, try png()))]).write(to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        var reader = CartridgeReader()
        XCTAssertNotNil(reader.cover(at: file, pixels: 128))
        for (url, pixels) in [(link, 128), (directory, 128), (file, 0)] {
            XCTAssertNil(reader.cover(at: url, pixels: pixels))
            XCTAssertEqual(reader.readCount, 0)
            XCTAssertEqual(reader.bytesRead, 0)
        }
    }

    func testExistingSettingsKeepCardStyleAndIconIsDistinct() {
        XCTAssertEqual(FinderCoverStyle(storedValue: nil), .card)
        XCTAssertEqual(FinderCoverStyle(storedValue: "unknown"), .card)
        XCTAssertEqual(FinderCoverStyle(storedValue: "card"), .card)
        XCTAssertEqual(FinderCoverStyle(storedValue: "icon"), .icon)
    }

    func testCancelledFinderRequestDoesNotReadTheFile() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".nup")
        try fixture([(0, field(3, try png()))]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            var reader = CartridgeReader()
            return reader.preview(at: file) == nil && reader.readCount == 0 &&
                reader.cover(at: file, pixels: 128) == nil && reader.readCount == 0
        }
        let skipped = await cancelled.value
        XCTAssertTrue(skipped)
    }

    private func bitmap(_ width: Int, _ height: Int) throws -> CGContext {
        let space = CGColorSpaceCreateDeviceRGB()
        let flags = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        return try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                       bytesPerRow: width * 4, space: space, bitmapInfo: flags))
    }

    func testIconOnlyUsesFullBoundsWithoutCroppingAtBothScales() throws {
        for (w, h) in [(8, 8), (16, 8), (8, 16)] {
            let source = try bitmap(w, h)
            source.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
            source.fill(CGRect(x: 0, y: 0, width: w, height: h))
            let icon = try XCTUnwrap(source.makeImage())
            let size = GameIconArtwork.size(for: icon, side: 128)
            XCTAssertEqual(max(size.width, size.height), 128)
            XCTAssertEqual(size.width / size.height, CGFloat(w) / CGFloat(h))
            for scale: CGFloat in [1, 2] {
                let width = Int(size.width), height = Int(size.height)
                let target = try bitmap(width, height)
                target.scaleBy(x: scale, y: scale)
                GameIconArtwork.draw(cover: icon, in: target)
                let bytes = try XCTUnwrap(target.data).assumingMemoryBound(to: UInt8.self)
                for y in [1, height / 2, height - 2] {
                    for x in [1, width / 2, width - 2] {
                        let index = (y * width + x) * 4
                        XCTAssertEqual(bytes[index + 1], 255)
                        XCTAssertEqual(bytes[index + 3], 255)
                    }
                }
            }
        }
    }

    func testRetinaPreviewFillsBothPixelAndPointContexts() throws {
        let solid = try bitmap(8, 8)
        solid.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        solid.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let card = try XCTUnwrap(solid.makeImage())
        solid.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        solid.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let cover = try XCTUnwrap(solid.makeImage())
        XCTAssertEqual(CartridgeArtwork.size(height: 120), CGSize(width: 83, height: 120))
        for scale: CGFloat in [1, 2] {
            let context = try bitmap(166, 240)
            context.scaleBy(x: scale, y: scale)
            CartridgeArtwork.draw(card: card, cover: cover, in: context)
            let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            for (x, y, channel) in [(83, 12, 0), (83, 228, 0), (83, 120, 2), (140, 120, 2)] {
                XCTAssertEqual(bytes[(y * 166 + x) * 4 + channel], 255)
            }
        }
    }
}

extension ThumbnailTests {
    func testStalledVolumeTimesOutOnceAndOtherCoversRemainAvailable() {
        let queue = FinderReadQueue(.thumbnail, timeout: 0.2, cooldown: 0.35)
        let slow = URL(fileURLWithPath: "/Volumes/TestNAS/blocked.nup", isDirectory: false)
        let other = URL(fileURLWithPath: "/Volumes/Other/game.nup", isDirectory: false)
        let blocked = DispatchSemaphore(value: 0)
        let started = expectation(description: "read started")
        let timeout = expectation(description: "deadline")
        timeout.assertForOverFulfill = true
        let returned = expectation(description: "late result discarded")
        let rejected = expectation(description: "blocked requests suppressed")
        rejected.expectedFulfillmentCount = 2
        let independent = expectation(description: "another volume still responds")
        queue.submit(slow) { request -> Int? in
            started.fulfill()
            _ = blocked.wait(timeout: .now() + 3)
            XCTAssertTrue(request.stopped)
            returned.fulfill()
            return 1
        } completion: { value in
            XCTAssertNil(value)
            timeout.fulfill()
        }
        wait(for: [started], timeout: 1)
        queue.submit(other, read: { _ in 42 }) { value in
            XCTAssertEqual(value, 42)
            independent.fulfill()
        }
        wait(for: [independent, timeout], timeout: 1)
        func expectSkipped() {
            queue.submit(slow) { _ -> Int? in
                XCTFail("must not reopen a stalled volume")
                return 0
            } completion: { result in
                XCTAssertNil(result)
                rejected.fulfill()
            }
        }
        expectSkipped()
        blocked.signal()
        wait(for: [returned], timeout: 1)
        expectSkipped()
        wait(for: [rejected], timeout: 1)
        let resumed = expectation(description: "cover delivery resumes")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.45) {
            queue.submit(slow, read: { _ in 7 }) { value in
                XCTAssertEqual(value, 7)
                resumed.fulfill()
            }
        }
        wait(for: [resumed], timeout: 2)
    }

    func testQueuedPreviewCancellationAndCoverReadBudget() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".nup")
        let bytes = try fixture([(0, field(3, png()))])
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let queue = FinderReadQueue(.preview, timeout: 2)
        let stop = FinderReadQueue.Request()
        stop.cancel()
        let finished = expectation(description: "cancelled, icon and detailed preview")
        finished.expectedFulfillmentCount = 3
        queue.submit(file, request: stop) { _ -> Int? in
            XCTFail("cancelled request performed I/O")
            return nil
        } completion: { result in
            XCTAssertNil(result)
            finished.fulfill()
        }
        for preview in [false, true] {
            queue.submit(file) { request -> CGImage? in
                var reader = CartridgeReader()
                reader.shouldStop = { request.stopped }
                let image = preview ? reader.preview(at: file)?.cover : reader.cover(at: file, pixels: 128)
                XCTAssertLessThanOrEqual(reader.readCount, preview ? 40 : 8)
                XCTAssertLessThanOrEqual(reader.bytesRead, preview ? 5 << 20 : 1 << 20)
                return image
            } completion: { image in
                XCTAssertNotNil(image)
                finished.fulfill()
            }
        }
        wait(for: [finished], timeout: 3)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
}
