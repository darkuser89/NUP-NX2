import AppKit
import XCTest
@testable import NUPStudio

final class MacIntegrationTests: XCTestCase {
    private var root: URL!
    private var suite: String!
    private var preferences: UserDefaults!

    override func setUpWithError() throws {
        suite = "StudioIntegrationTests-" + UUID().uuidString
        root = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        preferences = UserDefaults(suiteName: suite)
    }

    override func tearDownWithError() throws {
        preferences.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: root)
    }

    private func makeArchive(_ title: String) throws -> URL {
        let source = root.appendingPathComponent("Input " + title)
        let files = source.appendingPathComponent("romfs")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try Data(title.utf8).write(to: files.appendingPathComponent("item.txt"))
        let url = root.appendingPathComponent(title + ".NUP")
        var options = PackOptions()
        options.name = title
        try NUPWriter.pack(source: source, destination: url, options: options, context: JobContext())
        return url
    }

    @MainActor
    func testFinderServicesDeclareOnlyNUPAndUseProviderSelector() throws {
        let specs = try XCTUnwrap(Bundle.main.infoDictionary?["NSServices"] as? [[String: Any]])
        XCTAssertEqual(specs.count, 3)
        let provider = FinderServices()
        let actions = Set(specs.compactMap { $0["NSUserData"] as? String })
        XCTAssertEqual(actions, Set(FinderRequest.Action.allCases.map(\.rawValue)))
        for definition in specs {
            let name = try XCTUnwrap(definition["NSMessage"] as? String)
            XCTAssertTrue(provider.responds(to: NSSelectorFromString(name + ":userData:error:")))
            XCTAssertEqual(definition["NSSendFileTypes"] as? [String], ["de.local.nup-container"])
            XCTAssertEqual(definition["NSPortName"] as? String, "NUP Studio")
            XCTAssertEqual(definition["NSRequiredContext"] as? [String: String], ["NSApplicationIdentifier": "com.apple.finder"])
        }
    }

    func testFinderRequestsRejectPartialSelectionAndDuplicates() throws {
        let file = root.appendingPathComponent("Nüp 1.NUP", isDirectory: false)
        let web = URL(string: "https://example.invalid/input.nup")!
        let other = root.appendingPathComponent("not-a-nup.dat")
        for urls in [[], [file, web], [file, other], [file, file], [root.appendingPathComponent("folder.nup", isDirectory: true)]] {
            XCTAssertThrowsError(try FinderRequest(action: .verify, urls: urls))
        }
        XCTAssertEqual(try FinderRequest(action: .verify, urls: [file]).entries.first?.url, file.standardizedFileURL)
    }

    @MainActor
    func testFinderConversionWorksWithoutALibraryAndProtectsBusyWorkspaceAndDraft() throws {
        let url = try makeArchive("One")
        let second = try makeArchive("Two")
        let original = try Data(contentsOf: url)
        let workspace = WorkspaceStore(defaults: preferences)
        let services = FinderServices()
        let request = try FinderRequest(action: .convert, urls: [url, second])
        try services.receive(request)
        XCTAssertThrowsError(try services.receive(request))
        var shown = 0
        services.attach(workspace) { shown += 1 }
        XCTAssertEqual(shown, 1)
        XCTAssertNil(workspace.library)
        XCTAssertNil(workspace.archive)
        XCTAssertTrue(workspace.showingConversion)
        XCTAssertEqual(workspace.batchEntries.map(\.url), request.entries.map(\.url))
        XCTAssertThrowsError(try services.receive(request))
        workspace.showingConversion = false
        workspace.busy = true
        XCTAssertThrowsError(try services.receive(request))
        workspace.busy = false
        workspace.editDraft = ArchiveEditDraft(archive: try NUPArchive(url: url))
        workspace.editDraft?.packages[0].name = "Pending changes"
        XCTAssertTrue(workspace.hasPendingEdits)
        XCTAssertThrowsError(try services.receive(request))
        XCTAssertEqual(workspace.editDraft?.packages.first?.name, "Pending changes")
        XCTAssertFalse(workspace.showingConversion)
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testFinderExtractionPreflightsCollisionsAndPreservesSourceAndOutput() throws {
        let url = try makeArchive("One")
        let second = try makeArchive("Two")
        let original = try Data(contentsOf: url)
        let output = root.appendingPathComponent("One-Dump/base/romfs/item.txt")
        let request = try FinderRequest(action: .extract, urls: [url, second])
        let collision = try FinderRequest(action: .extract, urls: [url, root.appendingPathComponent("nested/one.nup")])
        XCTAssertThrowsError(try collision.extract(into: root, context: JobContext()))
        let full = JobContext(capacity: OutputSpace.Capacity { _ in 0 })
        XCTAssertThrowsError(try request.extract(into: root, context: full))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        try request.extract(into: root, context: JobContext())
        XCTAssertEqual(try Data(contentsOf: output), Data("One".utf8))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Two-Dump/base/romfs/item.txt")), Data("Two".utf8))
        XCTAssertThrowsError(try request.extract(into: root, context: JobContext()))
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(try Data(contentsOf: output), Data("One".utf8))
    }

    func testVerificationAndFinderExtractionNeverRecoverPendingJournals() throws {
        let url = try makeArchive("Unfinished")
        let archive = try NUPArchive(url: url)
        let original = try Data(contentsOf: url)
        let journal = ArchiveContentJournal.journals(for: url).pending
        try Data("pending".utf8).write(to: journal)
        XCTAssertThrowsError(try archive.verify(deep: false, context: JobContext()))
        let request = try FinderRequest(action: .extract, urls: [url])
        XCTAssertThrowsError(try request.extract(into: root, context: JobContext()))
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(try Data(contentsOf: journal), Data("pending".utf8))
    }

    func testProgressClampsInvalidNumbersAndDisplaysPause() {
        XCTAssertEqual(JobProgress(fraction: -.infinity, paused: false).percent, 0)
        XCTAssertEqual(JobProgress(fraction: .nan, paused: false).percent, 0)
        XCTAssertEqual(JobProgress(fraction: 1.2, paused: false).percent, 100)
        XCTAssertEqual(JobProgress(fraction: -0.1, paused: false).percent, 0)
        XCTAssertEqual(JobProgress(fraction: 0.75, paused: true).label, "Ⅱ 75%")
    }

    func testUpdateTagsRequireStableNumericVersionsAndFixedReleaseLocation() throws {
        let next = try StudioRelease.decode(Data(#"{"tag_name":"v1.10.0","prerelease":false,"draft":false}"#.utf8))
        XCTAssertTrue(next.newer(than: try XCTUnwrap(StudioRelease("1.9.99"))))
        XCTAssertFalse(next.newer(than: try XCTUnwrap(StudioRelease("1.10.0"))))
        XCTAssertFalse(next.newer(than: try XCTUnwrap(StudioRelease("v2.0.0"))))
        XCTAssertEqual(next.page.absoluteString, "https://github.com/darkuser89/NUP-NX2/releases/tag/v1.10.0")
        for bad in ["", "1.2", "v1.0.1-rc1", "v1.2.3/x", "v1.2.3?foo", "1.-2.3", "1.02.3", "1.0.3.5"] {
            XCTAssertNil(StudioRelease(bad))
        }
        XCTAssertThrowsError(try StudioRelease.decode(Data(#"{"tag_name":"v2.0.0","prerelease":true,"draft":false}"#.utf8)))
        XCTAssertThrowsError(try StudioRelease.decode(Data(#"{"tag_name":"v2.0.0","prerelease":false,"draft":true}"#.utf8)))
    }

    @MainActor
    func testAutomaticUpdateIsOptInRateLimitedAndCancellable() async throws {
        let latest = try XCTUnwrap(StudioRelease("v2.0.0"))
        let updates = StudioUpdates(defaults: preferences, version: "1.5.12", fetch: { latest })
        let now = Date()
        updates.checkIfEnabled(now: now)
        XCTAssertEqual(updates.state, .idle)
        preferences.set(true, forKey: StudioPreferences.updates)
        updates.checkIfEnabled(now: now)
        XCTAssertEqual(updates.state, .checking)
        for _ in 0..<100 where updates.state == .checking {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(updates.state, .available(latest))
        XCTAssertTrue(updates.showsBanner)
        let second = StudioUpdates(defaults: preferences, version: "1.5.12", fetch: { latest })
        second.checkIfEnabled(now: now.addingTimeInterval(86_399))
        XCTAssertEqual(second.state, .idle)
        second.checkIfEnabled(now: now.addingTimeInterval(86_400))
        XCTAssertEqual(second.state, .checking)
        preferences.set(false, forKey: StudioPreferences.updates)
        second.checkIfEnabled()
        await Task.yield()
        XCTAssertEqual(second.state, .idle)
        XCTAssertFalse(second.showsBanner)
        second.checkNow()
        for _ in 0..<100 where second.state == .checking {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(second.state, .available(latest))
        XCTAssertFalse(second.showsBanner)
    }
}
