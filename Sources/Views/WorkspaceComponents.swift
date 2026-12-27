import SwiftUI

struct StudioGlass: DynamicProperty {
    @AppStorage(StudioPreferences.liquidGlass) var requested = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    static var supported: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { return true }
        #endif
        return false
    }

    static func enabled(requested: Bool, reduceTransparency: Bool, contrast: ColorSchemeContrast) -> Bool {
        supported && requested && !reduceTransparency && contrast != .increased
    }

    var active: Bool {
        Self.enabled(requested: requested, reduceTransparency: reduceTransparency, contrast: contrast)
    }
}

struct LibraryBackdropKey: PreferenceKey {
    static var defaultValue: NSImage? { nil }
    static func reduce(value: inout NSImage?, nextValue: () -> NSImage?) {
        if value == nil { value = nextValue() }
    }
}

private struct WindowGlassKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var studioWindowGlass: Bool {
        get { self[WindowGlassKey.self] }
        set { self[WindowGlassKey.self] = newValue }
    }
}

// Blur a small texture, then stretch the resulting colors across the
// window edge. The artwork itself stays confined to the library cells.
struct StudioCoverLight: View {
    let image: NSImage
    var body: some View {
        GeometryReader { proxy in
            Image(nsImage: image).resizable()
                .frame(width: 40, height: 32)
                .saturation(1.35)
                .drawingGroup()
                .blur(radius: 5)
                .scaleEffect(x: proxy.size.width / 30, y: proxy.size.height / 24)
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .clipped()
        .mask(LinearGradient(colors: [.white, .white.opacity(0.65), .clear],
                             startPoint: .top, endPoint: .bottom))
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

// Sample the desktop behind the header without changing NSWindow.
// The split view already provides its own material for the sidebar.
struct StudioWindowBackdrop: NSViewRepresentable {
    let material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
    }
}

extension View {
    // Changing the style must preserve the view tree, including focus and drafts.
    @ViewBuilder func studioGlassSurface(_ active: Bool, radius: CGFloat = 16, clear: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let material: Glass = clear ? .clear : .regular
            glassEffect(active ? material : .identity, in: .rect(cornerRadius: radius))
        } else { self }
        #else
        self
        #endif
    }

    @ViewBuilder func studioGlassActions(_ active: Bool) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), active {
            GlassEffectContainer(spacing: 0) {
                // The window tint would otherwise fill every enabled action.
                buttonStyle(.glass(.clear))
                    .buttonBorderShape(.capsule)
                    .tint(nil as Color?)
            }
        } else { self }
        #else
        self
        #endif
    }

    func studioWindowHeader(_ active: Bool, vertical: CGFloat = 16) -> some View {
        studioGlassActions(active)
            .padding(.horizontal, 22)
            .padding(.vertical, vertical)
    }
}

private struct StudioGlassPanel: ViewModifier {
    private var glass = StudioGlass()

    func body(content: Content) -> some View {
        content.studioGlassSurface(glass.active).padding(glass.active ? 6 : 0)
    }
}

private struct StudioPopover: ViewModifier {
    private var glass = StudioGlass()

    @ViewBuilder func body(content: Content) -> some View {
        // Let the presentation own the single glass surface. Adding a
        // material beneath it would hide the content behind the popover.
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), glass.active {
            content.studioGlassActions(true)
                .presentationBackground {
                    Color.clear.glassEffect(.clear, in: .rect(cornerRadius: 20))
                }
        } else { content }
        #else
        content
        #endif
    }
}

private struct StudioDialogActions: ViewModifier {
    private var glass = StudioGlass()

    func body(content: Content) -> some View {
        content.studioGlassActions(glass.active)
    }
}

private struct StudioPrimaryAction: ViewModifier {
    private var glass = StudioGlass()

    @ViewBuilder func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), glass.active {
            content.buttonStyle(.glassProminent).tint(Color.studioAccent)
        } else { content.buttonStyle(.borderedProminent) }
        #else
        content.buttonStyle(.borderedProminent)
        #endif
    }
}

extension View {
    func studioPopover() -> some View { modifier(StudioPopover()) }
    func studioGlassPanel() -> some View { modifier(StudioGlassPanel()) }
    func studioDialogActions() -> some View { modifier(StudioDialogActions()) }
    func studioPrimaryAction() -> some View { modifier(StudioPrimaryAction()) }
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
    var glass = false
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
        .background(.quaternary.opacity(glass ? 0 : 0.55), in: RoundedRectangle(cornerRadius: 8))
        .studioGlassSurface(glass, radius: 16, clear: true)
        .overlay {
            RoundedRectangle(cornerRadius: glass ? 16 : 8)
                .strokeBorder(focused ? Color.studioAccent : Color.primary.opacity(contrast == .increased ? 0.65 : 0.16), lineWidth: focused ? 2 : (glass ? 0 : 1))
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
