import AppKit
import DecacheAppModel
import Observation
import SwiftUI
import UserNotifications

enum WindowID {
    static let main = "main"
}

@main
struct DecacheApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// Bound straight to the (Observable) preferences, so SwiftUI re-reads it when it changes and the
    /// preference follows when the user ⌘-drags the icon out of the menu bar.
    private var menuBarInserted: Binding<Bool> {
        let model = appDelegate.model
        return Binding(get: { model.preferences.menuBarModeEnabled },
                       set: { model.preferences.menuBarModeEnabled = $0 })
    }

    var body: some Scene {
        // A single-instance window: "Open Decache" in the menu bar brings it back instead of
        // opening a second copy (which a WindowGroup would do).
        Window("Decache", id: WindowID.main) {
            ContentView()
                .environment(appDelegate.model)
                .environment(appDelegate.loginItem)
                .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 940, height: 660)

        Settings {
            SettingsView()
                .environment(appDelegate.model)
                .environment(appDelegate.loginItem)
        }

        MenuBarExtra(isInserted: menuBarInserted) {
            MenuBarMenu()
                .environment(appDelegate.model)
                .environment(appDelegate.loginItem)
        } label: {
            MenuBarLabel()
                .environment(appDelegate.model)
        }
        .menuBarExtraStyle(.menu)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let model: AppModel
    let loginItem = LoginItemController()
    private let scheduler = WeeklyScanScheduler()
    private var freeSpaceTimer: Timer?

    override init() {
        model = AppModel()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        applyActivationPolicy()
        observePreferences()
        model.refreshFreeSpace()
        // Cheap call (one statfs); keeps the menu-bar label current.
        let model = self.model
        freeSpaceTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { @Sendable _ in
            Task { @MainActor in model.refreshFreeSpace() }
        }
        scheduler.start(model: model)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        loginItem.refresh()
        model.refreshFreeSpace()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        model.preferences.terminatesAfterLastWindowClosed
    }

    private func applyActivationPolicy() {
        AppActivation.apply(model.preferences)
    }

    /// Re-apply the Dock/menu-bar policy whenever the preferences change.
    private func observePreferences() {
        withObservationTracking {
            _ = model.preferences
        } onChange: {
            // Called before the change is applied, on the thread that makes it: hop and read the new value.
            Task { @MainActor [weak self] in
                self?.applyActivationPolicy()
                self?.observePreferences()
            }
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Show the low-space banner even when Decache is the frontmost app.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

enum AppActivation {
    @MainActor
    static func apply(_ preferences: AppPreferences) {
        let wanted: NSApplication.ActivationPolicy = preferences.activationPolicy == .regular ? .regular : .accessory
        guard NSApp.activationPolicy() != wanted else { return }
        NSApp.setActivationPolicy(wanted)
        if wanted == .regular { NSApp.activate() }
    }
}
