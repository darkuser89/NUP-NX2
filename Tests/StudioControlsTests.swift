import SwiftUI
import XCTest
@testable import NUPStudio

final class StudioControlsTests: XCTestCase {
    func testGlassRequiresOptInAndRespectsAccessibility() {
        XCTAssertFalse(StudioGlass.enabled(requested: false, reduceTransparency: false, contrast: .standard))
        XCTAssertFalse(StudioGlass.enabled(requested: true, reduceTransparency: true, contrast: .standard))
        XCTAssertFalse(StudioGlass.enabled(requested: true, reduceTransparency: false, contrast: .increased))
        XCTAssertEqual(StudioGlass.enabled(requested: true, reduceTransparency: false, contrast: .standard),
                       StudioGlass.supported)
    }

    func testGlassMigrationCombinesEveryPreviousSelectionOnlyOnce() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = ["liquidGlassForMainWindow", "liquidGlassForSidebar", "liquidGlassForPopups"]
        StudioPreferences.migrateLiquidGlass(in: defaults)
        XCTAssertFalse(defaults.bool(forKey: StudioPreferences.liquidGlass))
        for mask in 0..<8 {
            defaults.removeObject(forKey: StudioPreferences.liquidGlass)
            for (index, key) in keys.enumerated() {
                defaults.set(mask & (1 << index) != 0, forKey: key)
            }
            StudioPreferences.migrateLiquidGlass(in: defaults)
            XCTAssertEqual(defaults.bool(forKey: StudioPreferences.liquidGlass), mask != 0)
            // A later explicit choice must win over all three old keys.
            defaults.set(mask == 0, forKey: StudioPreferences.liquidGlass)
            StudioPreferences.migrateLiquidGlass(in: defaults)
            XCTAssertEqual(defaults.bool(forKey: StudioPreferences.liquidGlass), mask == 0)
        }
    }

    @MainActor func testGlassReadsOnlyTheSharedPreferenceAfterMigration() throws {
        struct Probe: View {
            var glass = StudioGlass()
            var body: some View {
                Color.clear.frame(width: glass.requested ? 100 : 10, height: 10)
            }
        }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "liquidGlassForSidebar")
        StudioPreferences.migrateLiquidGlass(in: defaults)
        for requested in [true, false, true] {
            defaults.set(requested, forKey: StudioPreferences.liquidGlass)
            let host = NSHostingView(rootView: Probe().defaultAppStorage(defaults))
            XCTAssertEqual(host.fittingSize.width, requested ? 100 : 10, accuracy: 0.5)
        }
    }

    @MainActor func testGlassSettingsAndDialogActionsFitInBothAppearances() throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(defaults.bool(forKey: StudioPreferences.liquidGlass))
        for active in [false, true] {
            defaults.set(active, forKey: StudioPreferences.liquidGlass)
            for language in [AppLanguage.de, .en, .ro] {
                let view = VStack {
                    StudioGlassSettings()
                    Text(language.text("Sitzungsprotokoll")).padding(20).studioGlassPanel()
                    HStack {
                        Button(language.text("Schließen")) {}
                        Spacer()
                        Button(language.text("Übernehmen")) {}.studioPrimaryAction()
                    }.studioDialogActions()
                }
                .frame(width: 475)
                .defaultAppStorage(defaults)
                .environment(\.appLanguage, language)
                let size = NSHostingView(rootView: view).fittingSize
                XCTAssertEqual(size.width, 475, accuracy: 1)
                XCTAssertGreaterThan(size.height, 80)
                XCTAssertLessThan(size.height, 300)
            }
        }
    }

    @MainActor func testGlassBackdropBlendsBehindItsOwnColumnAndCanChangeMaterial() throws {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: StudioWindowBackdrop(material: .sidebar))
        host.frame = NSRect(x: 0, y: 0, width: 240, height: 320)
        host.layoutSubtreeIfNeeded()
        func backdrop(in view: NSView) -> NSVisualEffectView? {
            if let effect = view as? NSVisualEffectView { return effect }
            for child in view.subviews {
                if let found = backdrop(in: child) { return found }
            }
            return nil
        }
        let effect = try XCTUnwrap(backdrop(in: host))
        XCTAssertEqual(effect.blendingMode, .behindWindow)
        XCTAssertEqual(effect.material, .sidebar)
        XCTAssertEqual(effect.state, .followsWindowActiveState)
        host.rootView = StudioWindowBackdrop(material: .underWindowBackground)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(backdrop(in: host)?.material, .underWindowBackground)
    }

    @MainActor func testGlassPopoverUsesOnlyTheContentInsets() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for enabled in [true, false] {
            defaults.set(enabled, forKey: StudioPreferences.liquidGlass)
            let body = Text("Test").frame(width: 310, height: 90).padding(16)
                .studioPopover().defaultAppStorage(defaults)
            let size = NSHostingView(rootView: body).fittingSize
            XCTAssertEqual(size.width, 342, accuracy: 1)
            XCTAssertEqual(size.height, 122, accuracy: 1)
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
