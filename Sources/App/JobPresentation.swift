import AppKit
import Combine
import UserNotifications

enum StudioPreferences {
    static let liquidGlass = "liquidGlassEnabled"
    static let dock = "showDockProgress"
    static let menu = "showTaskInMenuBar"
    static let notifications = "notifyAfterJobs"
    static let updates = "automaticallyCheckForStudioUpdates"

    static func migrateLiquidGlass(in defaults: UserDefaults) {
        guard defaults.object(forKey: liquidGlass) == nil else { return }
        // An opt-in for any former area enables the single preference.
        let previous = ["liquidGlassForMainWindow", "liquidGlassForSidebar", "liquidGlassForPopups"]
        defaults.set(previous.contains { defaults.bool(forKey: $0) }, forKey: liquidGlass)
    }
}

struct JobProgress: Equatable {
    let percent: Int
    let paused: Bool

    init(fraction: Double, paused: Bool) {
        percent = fraction.isFinite ? Int(min(1, max(0, fraction)) * 100) : 0
        self.paused = paused
    }

    var label: String { (paused ? "Ⅱ " : "") + "\(percent)%" }
}

/// Use the same job stream as the main window. No polling, background helper
/// or status item survives an idle workspace.
@MainActor
final class JobPresentation: NSObject, UNUserNotificationCenterDelegate {
    private weak var store: WorkspaceStore?
    private var subscriptions = Set<AnyCancellable>()
    private var active: JobProgress?
    private var title: AppMessage?
    private var statusItem: NSStatusItem?
    private var dockEnabled = true
    private var menuEnabled = false
    private var notify = false
    private var automaticScan = false
    private var chartsEnabled = true

    func attach(_ workspace: WorkspaceStore) {
        guard store !== workspace else { return }
        subscriptions.removeAll()
        store = workspace
        active = nil
        title = nil
        refresh()
        workspace.$busy.combineLatest(workspace.$fraction, workspace.$paused)
            .map { busy, fraction, paused in busy ? JobProgress(fraction: fraction, paused: paused) : nil }
            .removeDuplicates()
            .sink { [weak self] state in self?.changed(state) }
            .store(in: &subscriptions)
        workspace.$status.sink { [weak self] status in
            guard let self, self.active != nil, self.title == nil else { return }
            self.title = status
            self.automaticScan = self.store?.canReceiveFiles == true
            self.render()
        }.store(in: &subscriptions)
    }

    func refresh() {
        let defaults = UserDefaults.standard
        dockEnabled = defaults.object(forKey: StudioPreferences.dock) as? Bool ?? true
        menuEnabled = defaults.bool(forKey: StudioPreferences.menu)
        chartsEnabled = defaults.object(forKey: TaskMonitor.enabledKey) as? Bool ?? true
        TaskMonitor.shared.update(for: active == nil ? nil : store, enabled: chartsEnabled)
        let enabled = defaults.bool(forKey: StudioPreferences.notifications)
        if notify != enabled {
            notify = enabled
            UNUserNotificationCenter.current().delegate = enabled ? self : nil
        }
        render()
    }

    private func changed(_ state: JobProgress?) {
        if (active == nil) != (state == nil) {
            TaskMonitor.shared.update(for: state == nil ? nil : store, enabled: chartsEnabled)
        }
        if state == nil, active != nil {
            CompactJobPanel.shared.restore()
            if notify, !automaticScan, let title, let store { send(title, outcome: store.outcome) }
            automaticScan = false
            title = nil
        }
        active = state
        render()
    }

    private func render() {
        if dockEnabled, let active {
            NSApp.dockTile.badgeLabel = active.label
        } else if NSApp.dockTile.badgeLabel != nil {
            NSApp.dockTile.badgeLabel = nil
        }
        guard menuEnabled, let active else {
            if let statusItem {
                NSStatusBar.system.removeStatusItem(statusItem)
                self.statusItem = nil
            }
            return
        }
        let item = statusItem ?? makeStatusItem()
        statusItem = item
        let name = title?.text(in: L10n.language) ?? "NUP Studio"
        item.button?.title = " " + active.label
        item.button?.toolTip = name + " · " + active.label
        item.button?.setAccessibilityLabel("NUP Studio · " + name + " · " + active.label)
    }

    private func makeStatusItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "shippingbox", accessibilityDescription: "NUP Studio")
        item.button?.imagePosition = .imageLeading
        item.button?.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        item.button?.target = self
        item.button?.action = #selector(showJob)
        return item
    }

    @objc private func showJob() {
        NSApp.activate()
        CompactJobPanel.shared.restore()
        store?.workspaceWindow?.deminiaturize(nil)
        store?.workspaceWindow?.makeKeyAndOrderFront(nil)
    }

    private func send(_ job: AppMessage, outcome: JobOutcome) {
        let notice = UNMutableNotificationContent()
        switch outcome {
        case .idle: return
        case .success: notice.title = L10n.text("Auftrag abgeschlossen")
        case .failed: notice.title = L10n.text("Vorgang fehlgeschlagen")
        case .warning: notice.title = L10n.text("Auftrag mit Hinweisen abgeschlossen")
        case .cancelled: notice.title = L10n.text("Abgebrochen")
        }
        // The result can contain private paths. Only send the operation name.
        notice.body = job.text(in: L10n.language)
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: notice, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
}
