import SwiftUI

extension View {
    func studioWindowHeader(vertical: CGFloat = 16) -> some View {
        padding(.horizontal, 22).padding(.vertical, vertical)
    }
}

private enum WorkspaceSearchKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var focusWorkspaceSearch: (() -> Void)? {
        get { self[WorkspaceSearchKey.self] }
        set { self[WorkspaceSearchKey.self] = newValue }
    }
}

struct NUPDocumentIcon: View {
    let size: CGFloat
    private static let icon = Bundle.main.url(forResource: "NUPDocument", withExtension: "icns")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        Group {
            if let icon = Self.icon { Image(nsImage: icon).resizable().scaledToFit() }
            else { Image(systemName: "doc.zipper").resizable().scaledToFit().foregroundStyle(.tint) }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct PauseControl: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore

    var body: some View {
        Button(action: store.togglePause) {
            Label(store.paused ? language.text("Fortsetzen") : language.text("Pause"),
                  systemImage: store.paused ? "play.fill" : "pause.fill")
        }
    }
}

struct WorkspaceProgress: View {
    @Environment(\.appLanguage) private var language
    @AppStorage(TaskMonitor.enabledKey) private var charts = true
    @ObservedObject var store: WorkspaceStore
    var compact = false

    var body: some View {
        let message = store.status.text(in: language)
        let percent = store.fraction.formatted(.percent.precision(.fractionLength(0)))
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(message).lineLimit(2).truncationMode(.middle).help(message)
                Spacer()
                Text(percent).monospacedDigit().fontWeight(.semibold)
                if store.context?.meter != nil { PauseControl(store: store) }
                if !compact { CompactJobButton(store: store) }
            }
            ProgressView(value: store.fraction)
                .accessibilityLabel(message).accessibilityValue(percent)
            if let meter = store.context?.meter { TransferReadout(meter: meter) }
            if charts { TaskCharts() }
        }
    }
}

struct TransferReadout: View {
    @Environment(\.appLanguage) private var language
    let meter: TransferMeter

    private func time(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite else { return "—" }
        let t = Int(min(359_999_999, max(0, seconds.rounded(.up))))
        return String(format: "%02d:%02d:%02d", t / 3600, (t / 60) % 60, t % 60)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let value = meter.snapshot()
            let speed = value.bytesPerSecond.map {
                ($0 / 1_000_000).formatted(.number.precision(.fractionLength(1)).locale(language.locale))
            } ?? "—"
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 14) {
                    Label(speed + " MB/s", systemImage: "speedometer")
                        .help(language.text("Verarbeitete Daten pro Sekunde vor der Kompression oder beim Prüfen."))
                    Label(language.text("Restzeit") + " " + time(value.itemSeconds), systemImage: "clock")
                    if let seconds = value.batchSeconds {
                        Text(language.text("Stapel") + " " + time(seconds))
                    }
                }.monospacedDigit().foregroundStyle(.secondary).accessibilityElement(children: .combine)
                if let notice = value.spaceNotice {
                    Label(notice.text(in: language), systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.font(.callout)
        }
    }
}

struct WorkspaceSearchField: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focused: Bool
    let placeholder: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain).focused($focused)
                .accessibilityLabel(placeholder)
                .focusedSceneValue(\.focusWorkspaceSearch, enabled ? { focused = true } : nil)
                .help(placeholder)
                .onExitCommand {
                    if text.isEmpty { focused = false } else { text = "" }
                }
            if !text.isEmpty {
                Button { text = ""; focused = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(width: 24, height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(language.text("Suche löschen"))
            }
        }
        .padding(.leading, 10).padding(.trailing, 5).frame(minHeight: 32)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(focused ? Color.studioAccent : Color.primary.opacity(contrast == .increased ? 0.65 : 0.16), lineWidth: focused ? 2 : 1)
                .allowsHitTesting(false)
        }
        .frame(minWidth: 165, idealWidth: 245, maxWidth: 290)
    }
}

struct WorkspaceHeading: View {
    let title: String
    let symbol: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .medium)).foregroundStyle(.tint)
                .frame(width: 44, height: 44)
                .background(.tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader).accessibilityHeading(.h1)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(subtitle)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CompressionLabel: View {
    @Environment(\.appLanguage) private var language
    let summary: ArchiveCompressionSummary
    var compact = false

    var body: some View {
        let title = summary.title(in: language)
        let names = NUPCompressionCodec.allCases.filter { summary.count($0) > 0 }.map(\.shortName)
        Label(compact && !names.isEmpty ? names.joined(separator: " + ") : title,
              systemImage: "arrow.down.right.and.arrow.up.left")
            .font(.callout.weight(.medium)).lineLimit(2)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel(language.text("Kompression: \(title)"))
            .help(language.text("Kompression: \(title)") + "\n" + summary.details)
    }
}
