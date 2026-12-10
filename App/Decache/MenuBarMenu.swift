import AppKit
import DecacheAppModel
import DecacheCore
import SwiftUI

/// The menu-bar icon: a drive, or a warning triangle when free space is low; optionally "46 GB".
///
/// A `MenuBarExtra` label made of an `HStack { Image; Text }` is not reliably rendered in full (often
/// only the icon shows), so icon + text are drawn into one template `NSImage`. A single `Image` is
/// always rendered, and a template image follows the menu bar's light/dark appearance.
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let status = model.menuBarStatus(now: Date())
        Image(nsImage: MenuBarIconRenderer.image(systemName: status.icon.rawValue, text: status.label))
            .accessibilityLabel("Decache, \(status.header)")
    }
}

@MainActor
enum MenuBarIconRenderer {
    static func image(systemName: String, text: String?) -> NSImage {
        let image = render(systemName: systemName, text: text)
            ?? NSImage(systemSymbolName: systemName, accessibilityDescription: "Decache")
            ?? NSImage()
        image.isTemplate = true
        return image
    }

    private static func render(systemName: String, text: String?) -> NSImage? {
        let content = HStack(spacing: 4) {
            Image(systemName: systemName)
            if let text {
                Text(text)
                    .monospacedDigit()
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(Color.black)
        .fixedSize()
        .padding(.horizontal, 1)

        let renderer = ImageRenderer(content: content)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        return renderer.nsImage
    }
}

/// The drop-down menu (`.menuBarExtraStyle(.menu)`): every control here becomes a native menu item.
struct MenuBarMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(LoginItemController.self) private var loginItem
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let status = model.menuBarStatus(now: Date())

        // Grouped to stay well within ViewBuilder's child limits; Groups are flattened into the menu.
        Group {
            Text(status.header)
            Text(status.lastScan)
            Divider()
        }

        Group {
            if let scanning = status.scanning {
                Text(scanning)
                Button("Cancel Scan") { model.cancelScan() }
            } else {
                Button("Scan Now") { model.startScan() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(model.isBusy)
            }

            if status.canReview {
                Button("Review & Clean…") { showMainWindow() }
            } else {
                Button("Open Decache") { showMainWindow() }
            }

            Button(status.quickCleanBytes > 0 ? status.quickCleanTitle : "Quick Clean…") { quickClean() }
                .disabled(!status.canQuickClean)

            if status.canStopDaemons {
                Button("Stop Gradle Daemons") { stopDaemons() }
            }

            if status.canOpenTrash {
                Button("Open Trash") { SystemActions.open(model.trashURL) }
                Text("Space is freed when you empty the Trash")
            }
        }

        Divider()

        Group {
            Toggle("Show in Dock", isOn: showInDock)
                .disabled(!model.preferences.menuBarModeEnabled)
            Toggle("Show Free Space in Menu Bar", isOn: showFreeSpace)
            Toggle("Launch at Login", isOn: launchAtLogin)
        }

        Divider()

        Group {
            // No ⌘, here: the app menu's own "Settings…" item already owns that shortcut. The Settings
            // window fronts itself (see `BringWindowToFront`), also when Decache has no Dock icon.
            SettingsLink {
                Text("Settings…")
            }
            Button("Open Log") { SystemActions.open(model.historyLogURL) }
                .disabled(!FileManager.default.fileExists(atPath: model.historyLogURL.path))
        }

        Divider()

        Button("Quit Decache") { NSApp.terminate(nil) }
            .keyboardShortcut("q", modifiers: .command)
    }

    // MARK: Bindings

    private var showInDock: Binding<Bool> {
        Binding(get: { model.preferences.showInDock },
                set: { model.preferences.showInDock = $0 })
    }

    private var showFreeSpace: Binding<Bool> {
        Binding(get: { model.preferences.showFreeSpaceInMenuBar },
                set: { model.preferences.showFreeSpaceInMenuBar = $0 })
    }

    private var launchAtLogin: Binding<Bool> {
        Binding(get: { loginItem.isEnabled },
                set: { loginItem.set($0) })
    }

    // MARK: Actions

    private func showMainWindow() {
        NSApp.activate()
        openWindow(id: WindowID.main)
        // Covers the accessory case (no Dock icon), where activation alone may leave the window behind.
        Task { @MainActor in
            NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(WindowID.main) == true }?.orderFrontRegardless()
        }
    }

    /// Never deletes silently: a native alert describes exactly what Quick Clean removes.
    private func quickClean() {
        guard let summary = model.quickCleanSummary(now: Date()) else { return }
        var message = summary.message
        if !summary.permanentCommands.isEmpty {
            message += "\n\nPermanent even in Trash mode: " + summary.permanentCommands.map(\.title).joined(separator: ", ")
        }
        message += "\n\nOnly caches and build output that are rebuilt automatically are included."
        guard SystemActions.confirm(title: summary.title, message: message,
                                    confirmTitle: summary.confirmButtonTitle, destructive: true) else { return }
        model.startQuickClean()
        showMainWindow()
    }

    private func stopDaemons() {
        Task { @MainActor in
            guard await model.stopGradleDaemons() else {
                SystemActions.inform(title: "Couldn't stop the Gradle daemons",
                                     message: model.warnings.last ?? "pkill failed.")
                return
            }
            if SystemActions.confirm(title: "Gradle daemons stopped",
                                     message: "Scan again to include the Gradle caches that were blocked.",
                                     confirmTitle: "Scan Now", destructive: false) {
                model.startScan()
            }
        }
    }
}
