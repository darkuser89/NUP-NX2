import SwiftUI
import Darwin

struct ProcessReading {
    var time: Double
    var cpuSeconds: Double
    var footprint: UInt64
    var ioBytes: Double

    static func current() -> Self? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        var info = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { buffer in
                proc_pid_rusage(getpid(), RUSAGE_INFO_V2, buffer)
            }
        }
        guard status == 0 else { return nil }
        func seconds(_ value: timeval) -> Double { Double(value.tv_sec) + Double(value.tv_usec) / 1_000_000 }
        return Self(time: ProcessInfo.processInfo.systemUptime,
                    cpuSeconds: seconds(usage.ru_utime) + seconds(usage.ru_stime),
                    footprint: info.ri_phys_footprint,
                    ioBytes: Double(info.ri_diskio_bytesread) + Double(info.ri_diskio_byteswritten))
    }
}

struct TaskHistory {
    struct Sample {
        let cpu, memory, rate: Double
        let logical: Bool
    }

    static let capacity = 60
    private(set) var samples: [Sample] = []
    private var previous: ProcessReading?

    mutating func add(_ reading: ProcessReading, rate: Double?) {
        defer { previous = reading }
        guard let previous, reading.time > previous.time else { return }
        let elapsed = reading.time - previous.time
        let cpu = max(0, reading.cpuSeconds - previous.cpuSeconds) * 100 / elapsed
        let io = max(0, reading.ioBytes - previous.ioBytes) / elapsed
        let speed = rate.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        samples.append(Sample(cpu: cpu, memory: Double(reading.footprint) / 1_048_576,
                              rate: (speed ?? io) / 1_000_000, logical: speed != nil))
        if samples.count > Self.capacity { samples.removeFirst() }
    }
}

/// One sample per second across every display. No timer, I/O scan or
/// subprocess while idle. The history expires with the current job.
@MainActor
final class TaskMonitor: ObservableObject {
    static let shared = TaskMonitor()
    static let enabledKey = "showTaskDiagram"
    @Published private(set) var history = TaskHistory()
    private var sampler: Task<Void, Never>?

    func update(for store: WorkspaceStore?, enabled: Bool) {
        guard enabled, let store else {
            sampler?.cancel()
            sampler = nil
            if !history.samples.isEmpty { history = TaskHistory() }
            return
        }
        guard sampler == nil else { return }
        var values = TaskHistory()
        if let current = ProcessReading.current() { values.add(current, rate: nil) }
        sampler = Task { [weak store] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let store, store.busy, !Task.isCancelled else { return }
                guard let current = ProcessReading.current() else { continue }
                let rate = store.context?.meter?.snapshot().bytesPerSecond
                values.add(current, rate: rate)
                self.history = values
            }
        }
    }
}

private struct ActivitySparkline: View {
    let readings: [Double]
    let tint: Color

    var body: some View {
        Canvas { context, size in
            guard let maximum = readings.max(), !readings.isEmpty else { return }
            let scale = (size.height - 4) / max(1, maximum)
            let step = size.width / CGFloat(TaskHistory.capacity - 1)
            var path = Path()
            for (index, reading) in readings.enumerated() {
                let point = CGPoint(x: size.width - CGFloat(readings.count - index - 1) * step,
                                    y: size.height - 2 - reading * scale)
                if index == 0 { path.move(to: point) }
                else { path.addLine(to: point) }
            }
            context.stroke(path, with: .color(tint), lineWidth: 1.8)
        }
        .frame(height: 24)
        .accessibilityHidden(true)
    }
}

struct TaskCharts: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject private var monitor = TaskMonitor.shared

    var body: some View {
        let values = monitor.history.samples
        HStack(spacing: 12) {
            metric("CPU", values.map(\.cpu), "%", .orange)
                .help(language.text("CPU von NUP Studio. Ein ausgelasteter Kern entspricht 100 %."))
            metric("RAM", values.map(\.memory), "MiB", .teal)
                .help(language.text("Aktuell belegter Arbeitsspeicher von NUP Studio."))
            let logical = values.last?.logical == true
            // Keep disk throughput and logical throughput on independent scales.
            metric(logical ? language.text("Durchsatz") : "I/O",
                   values.reversed().prefix { $0.logical == logical }.reversed().map(\.rate), "MB/s", .accentColor)
                .help(language.text("Verarbeitete Daten pro Sekunde. Ohne Transfermessung zeigt I/O die Lese- und Schreibzugriffe der App."))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(language.text("Letzte 60 Sekunden"))
    }

    private func metric(_ label: String, _ values: [Double], _ unit: String, _ color: Color) -> some View {
        let value = values.last.map { $0.formatted(.number.precision(.fractionLength(1)).locale(language.locale)) } ?? "—"
        return VStack(spacing: 4) {
            HStack(spacing: 4) {
                Text(verbatim: label).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(verbatim: value + " " + unit).monospacedDigit().fontWeight(.medium)
            }
            .font(.caption).lineLimit(1).minimumScaleFactor(0.8)
            ActivitySparkline(readings: values, tint: color)
        }
        .padding(6)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .combine)
    }
}

struct CompactJobButton: View {
    @Environment(\.appLanguage) private var language
    let store: WorkspaceStore

    var body: some View {
        let title = language.text("Kompaktfenster")
        Button {
            CompactJobPanel.shared.show(store: store, language: language)
        } label: { Label(title, systemImage: "arrow.down.right.and.arrow.up.left").labelStyle(.iconOnly) }
        .help(title)
        .accessibilityLabel(title)
    }
}

/// Keep the original SwiftUI hierarchy, sheet state and library scroll
/// position alive while a small, non-restorable utility panel is visible.
@MainActor
final class CompactJobPanel: NSObject, NSWindowDelegate {
    static let shared = CompactJobPanel()
    private var panel: NSPanel?
    private var original: NSWindow?

    func show(store: WorkspaceStore, language: AppLanguage) {
        guard store.busy, let main = store.workspaceWindow else { return }
        if let panel { panel.makeKeyAndOrderFront(nil); return }
        let content = CompactJobView(store: store)
            .environment(\.appLanguage, language)
            .environment(\.locale, language.locale)
            .tint(.studioAccent)
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 220),
                             styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: true)
        window.title = "NUP Studio"
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isFloatingPanel = true
        window.worksWhenModal = true
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        window.contentViewController = NSHostingController(rootView: content)
        window.delegate = self
        window.center()
        panel = window
        original = main
        if !main.styleMask.contains(.fullScreen) { main.orderOut(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    func restore() { panel?.close() }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === panel else { return }
        let main = original
        panel = nil
        original = nil
        if NSApp.isActive { main?.makeKeyAndOrderFront(nil) } else { main?.orderFront(nil) }
    }
}

private struct CompactJobView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore

    var body: some View {
        VStack(spacing: 14) {
            WorkspaceProgress(store: store, compact: true)
            HStack {
                Button(language.text("Hauptfenster anzeigen")) { CompactJobPanel.shared.restore() }
                Spacer()
                Button(language.text("Abbrechen"), action: store.cancel).disabled(!store.busy)
            }
        }
        .padding(16).studioGlassPanel().frame(width: 540).fixedSize(horizontal: false, vertical: true)
    }
}
