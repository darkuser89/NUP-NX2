import SwiftUI
import XCTest
@testable import NUPStudio

final class StudioControlsTests: XCTestCase {
    @MainActor func testSettingsFitTheWindowInEveryLanguage() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let updates = StudioUpdates(defaults: defaults)
        for language in [AppLanguage.de, .en, .ro] {
            for scheme in [ColorScheme.light, .dark] {
                let settings = AppSettingsView(choice: .constant(language), updates: updates, refreshJobs: {})
                    .environment(\.appLanguage, language)
                    .environment(\.locale, language.locale)
                    .environment(\.colorScheme, scheme)
                    .defaultAppStorage(defaults)
                let size = NSHostingView(rootView: settings).fittingSize
                XCTAssertEqual(size.width, 550, accuracy: 1)
                XCTAssertTrue((420...900).contains(size.height))
            }
        }
    }

    @MainActor func testWorkspaceSearchKeepsItsSizeWithClearButton() {
        for language in [AppLanguage.de, .en, .ro] {
            let placeholder = language.text("Titel, ID, Publisher, Pfad …")
            let sizes = ["", String(repeating: "Search ", count: 100)].map { query in
                let field = WorkspaceSearchField(placeholder: placeholder, text: .constant(query))
                    .environment(\.appLanguage, language)
                return NSHostingView(rootView: field).fittingSize
            }
            XCTAssertEqual(sizes[0].height, sizes[1].height, accuracy: 1)
            for size in sizes {
                XCTAssertTrue((165...290).contains(size.width))
                XCTAssertGreaterThanOrEqual(size.height, 32)
            }
        }
    }

    func testProcessUsageIsMeasuredForThisApp() throws {
        let reading = try XCTUnwrap(ProcessReading.current())
        XCTAssertGreaterThan(reading.time, 0)
        XCTAssertGreaterThan(reading.footprint, 0)
        XCTAssertGreaterThanOrEqual(reading.cpuSeconds, 0)
        XCTAssertGreaterThanOrEqual(reading.ioBytes, 0)
    }

    func testMeasuredCPUAndThroughputUseActualIntervalsAndBoundedHistory() throws {
        var history = TaskHistory()
        var reading = ProcessReading(time: 100, cpuSeconds: 4, footprint: 100 << 20, ioBytes: 0)
        history.add(reading, rate: nil)
        history.add(reading, rate: nil)
        XCTAssertTrue(history.samples.isEmpty)
        reading.time += 2
        reading.cpuSeconds += 5
        reading.ioBytes += 40_000_000
        history.add(reading, rate: .nan)
        let sample = try XCTUnwrap(history.samples.first)
        XCTAssertEqual(sample.cpu, 250)
        XCTAssertEqual(sample.memory, 100)
        XCTAssertEqual(sample.rate, 20)
        XCTAssertFalse(sample.logical)
        for i in 1...100 {
            reading.time += 1
            history.add(reading, rate: Double(i) * 1_000_000)
        }
        XCTAssertEqual(history.samples.count, 60)
        XCTAssertEqual(history.samples.first?.rate, 41)
        XCTAssertEqual(history.samples.last?.rate, 100)
        XCTAssertEqual(history.samples.last?.logical, true)
        XCTAssertEqual(history.samples.last?.cpu, 0)
        reading.time += 1
        reading.ioBytes = 0
        history.add(reading, rate: -1)
        XCTAssertEqual(history.samples.last?.rate, 0)
    }

    func testShortcutDefaultsAreUniqueAndCustomizationsSurviveReload() throws {
        let defaults = StudioShortcuts()
        let keys = StudioCommand.allCases.map(\.initial)
        XCTAssertTrue(keys.allSatisfy(\.allowed))
        XCTAssertEqual(Set(keys).count, keys.count)
        XCTAssertNil(defaults.assigning(defaults[.open], to: .verify))
        for key in ["", "oo", "é", "x", "q", "w", "z"] {
            XCTAssertNil(defaults.assigning(StudioKey(key), to: .open))
        }
        let custom = StudioKey("k", .option)
        let data = try XCTUnwrap(defaults.assigning(custom, to: .open))
        let restored = StudioShortcuts(data)
        XCTAssertEqual(restored[.open], custom)
        XCTAssertEqual(restored[.open].label, "⌥⌘K")
        XCTAssertEqual(restored[.refresh], defaults[.refresh])
        XCTAssertNil(restored.assigning(custom, to: .refresh))
        let reset = try XCTUnwrap(restored.assigning(defaults[.open], to: .open))
        XCTAssertEqual(StudioShortcuts(reset)[.open], defaults[.open])
    }

    func testInvalidStoredShortcutsNeverReachTheMenu() throws {
        for key in [StudioKey(""), StudioKey("s"), StudioKey("q")] {
            let data = try PropertyListEncoder().encode(["open": key])
            XCTAssertEqual(StudioShortcuts(data)[.open], StudioCommand.open.initial)
        }
        XCTAssertEqual(StudioShortcuts(Data([1, 2]))[.save], StudioCommand.save.initial)
    }

    func testBatchFinishRequiresCompleteSuccessAndAtLeastOneOutput() {
        let one = URL(fileURLWithPath: "/source/one.nup")
        let two = URL(fileURLWithPath: "/source/two.nup")
        let output = URL(fileURLWithPath: "/output/one.nup")
        let sources = [one, two]
        var report = ConversionReport(items: [.init(id: one, output: output), .init(id: two, skipped: true)])
        XCTAssertTrue(BatchFinish.completed(report, sources: sources))
        XCTAssertFalse(BatchFinish.completed(report, sources: [one]))
        XCTAssertFalse(BatchFinish.completed(report, sources: [one, one]))
        report.items[0].output = two
        XCTAssertFalse(BatchFinish.completed(report, sources: sources))
        report.items[0].output = output
        report.cancelled = true
        XCTAssertFalse(BatchFinish.completed(report, sources: sources))
        report.cancelled = false
        report.stoppedForNetwork = true
        XCTAssertFalse(BatchFinish.completed(report, sources: sources))
        report.stoppedForNetwork = false
        report.items[0].error = "failed"
        XCTAssertFalse(BatchFinish.completed(report, sources: sources))
        report.items[0] = .init(id: one)
        XCTAssertFalse(BatchFinish.completed(report, sources: sources))
        report.items[0].skipped = true
        XCTAssertFalse(BatchFinish.completed(report, sources: sources))
        XCTAssertFalse(BatchFinish.completed(ConversionReport(), sources: []))
    }

    @MainActor
    func testFinishProtectionIncludesPackDraftsAndNavigation() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let journal = BatchJournal(file: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
        let store = WorkspaceStore(defaults: defaults, batchJournal: journal)
        for action in [BatchFinish.quit, .sleep] {
            XCTAssertTrue(action.protectsWork(in: store))
            store.options.publisher = "Draft"
            XCTAssertFalse(action.protectsWork(in: store))
            store.options.publisher = ""
            store.sourceFolder = journal.file
            XCTAssertFalse(action.protectsWork(in: store))
            store.sourceFolder = nil
            store.pendingNavigation = .quit
            XCTAssertFalse(action.protectsWork(in: store))
            store.pendingNavigation = nil
        }
    }
}
