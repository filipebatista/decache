import AppKit
import DecacheAppModel
import SwiftUI
import Observation
import ServiceManagement
import UserNotifications

/// "Launch at Login" backed by `SMAppService.mainApp`, reflecting the real status.
@Observable
@MainActor
final class LoginItemController {
    private(set) var isEnabled = false
    private(set) var lastError: String?

    init() { refresh() }

    func refresh() {
        isEnabled = SMAppService.mainApp.status == .enabled
    }

    func set(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
    }
}

/// Local notifications. Only used after background scans; scans never delete anything.
enum Notifier {
    static func postLowSpace(body: String) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
        let content = UNMutableNotificationContent()
        content.title = "Low disk space"
        content.body = body
        let request = UNNotificationRequest(identifier: "decache.low-space", content: content, trigger: nil)
        try? await center.add(request)
    }
}

/// Runs the weekly background scan while the app is running. It checks every few hours and
/// scans only when `AppModel.shouldRunWeeklyScan` says a week has passed.
@MainActor
final class WeeklyScanScheduler {
    private var activity: NSBackgroundActivityScheduler?

    func start(model: AppModel) {
        let identifier = (Bundle.main.bundleIdentifier ?? "decache") + ".weekly-scan"
        let activity = NSBackgroundActivityScheduler(identifier: identifier)
        activity.repeats = true
        activity.interval = 6 * 3600
        activity.tolerance = 3600
        activity.qualityOfService = .utility
        // The block runs on a background queue: keep it nonisolated (@Sendable) and hop to the main actor.
        activity.schedule { @Sendable completion in
            Task { @MainActor in
                await WeeklyScanScheduler.runIfDue(model)
                completion(.finished)
            }
        }
        self.activity = activity

        // Also check shortly after launch.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(30))
            await WeeklyScanScheduler.runIfDue(model)
        }
    }

    static func runIfDue(_ model: AppModel) async {
        guard model.shouldRunWeeklyScan(now: Date()) else { return }
        guard let result = await model.runBackgroundScan() else { return }
        if let body = result.notificationBody {
            await Notifier.postLowSpace(body: body)
        }
    }
}

/// Small AppKit helpers used by several views.
enum SystemActions {
    static func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    static func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func openFullDiskAccessSettings() {
        guard let url = URL(string: PermissionHint.fullDiskAccessSettingsURL) else { return }
        NSWorkspace.shared.open(url)
    }

    /// Ask with a native alert; the destructive button has no Return shortcut. Returns true on confirm.
    @MainActor
    static func confirm(title: String, message: String, confirmTitle: String, destructive: Bool) -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = destructive ? .warning : .informational
        alert.messageText = title
        alert.informativeText = message
        let confirm = alert.addButton(withTitle: confirmTitle)
        if destructive {
            confirm.hasDestructiveAction = true
            confirm.keyEquivalent = ""
        }
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    @MainActor
    static func inform(title: String, message: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

/// Brings the window hosting this view to the front every time it is shown (not only the first time).
///
/// Needed for the Settings window: `SettingsLink` in the menu-bar menu opens it, but when Decache is an
/// accessory app (no Dock icon) or simply not active, the window appears behind other apps' windows.
/// SwiftUI reuses the Settings window, so `onAppear` alone does not fire on later openings; this watches
/// the window's own visibility instead.
struct BringWindowToFront: NSViewRepresentable {
    func makeNSView(context: Context) -> FrontingView { FrontingView() }
    func updateNSView(_ nsView: FrontingView, context: Context) {}

    final class FrontingView: NSView {
        private var wasVisible = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
            guard let window else { return }
            wasVisible = false
            // Selector-based observers are removed automatically when the view is deallocated.
            center.addObserver(self, selector: #selector(occlusionStateChanged(_:)),
                               name: NSWindow.didChangeOcclusionStateNotification, object: window)
            // First appearance: the window may already be on screen when the view is attached.
            Task { @MainActor [weak self] in self?.windowVisibilityChanged() }
        }

        @objc private func occlusionStateChanged(_ notification: Notification) {
            windowVisibilityChanged()
        }

        /// Front the window when it goes from ordered-out to on screen. Being covered by another app's
        /// window keeps `isVisible` true, so this never steals focus when the user merely uncovers it.
        private func windowVisibilityChanged() {
            guard let window else { return }
            let visible = window.isVisible
            defer { wasVisible = visible }
            guard visible, !wasVisible else { return }
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        }
    }
}
