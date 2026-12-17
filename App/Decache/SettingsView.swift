import AppKit
import DecacheAppModel
import DecacheCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
            FoldersSettingsView()
                .tabItem { Label("Folders", systemImage: "folder") }
            SectionsSettingsView()
                .tabItem { Label("Sections", systemImage: "list.bullet") }
            RulesSettingsView()
                .tabItem { Label("Rules", systemImage: "slider.horizontal.3") }
        }
        .frame(width: 560, height: 520)
        // With the Dock icon hidden (accessory app), or when opened from the menu bar while another app
        // is active, the Settings window would open behind other windows: front it on every opening.
        .background(BringWindowToFront())
    }
}

struct GeneralSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(LoginItemController.self) private var loginItem

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Cleaning") {
                Picker("Removed items", selection: $model.settings.deletionMode) {
                    Text("Move to the Trash (recoverable)").tag(DeletionMode.trash)
                    Text("Delete right away").tag(DeletionMode.delete)
                }
                .pickerStyle(.radioGroup)
                Text("Docker, simulators and package-manager commands can't use the Trash and are always permanent.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                DisclosureGroup("Per-section overrides") {
                    ForEach(SectionID.allCases, id: \.self) { section in
                        Picker(section.title, selection: overrideBinding(for: section)) {
                            Text("Default").tag(DeletionMode?.none)
                            Text("Trash").tag(DeletionMode?.some(.trash))
                            Text("Delete").tag(DeletionMode?.some(.delete))
                        }
                    }
                }
            }
            Section("Disk space") {
                Stepper(value: $model.settings.lowSpaceWarningGB, in: 0...2000, step: 5) {
                    Text(model.settings.lowSpaceWarningGB == 0
                         ? "No low-space warning"
                         : "Warn when less than \(model.settings.lowSpaceWarningGB) GB is free")
                }
                Toggle("Scan weekly in the background", isOn: $model.settings.weeklyScan)
                Text("Background scans never delete anything; they only notify you when space is low.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("App") {
                Toggle("Keep Decache in the menu bar", isOn: $model.preferences.menuBarModeEnabled)
                Toggle("Show in Dock", isOn: $model.preferences.showInDock)
                    .disabled(!model.preferences.menuBarModeEnabled)
                Toggle("Show free space in the menu bar", isOn: $model.preferences.showFreeSpaceInMenuBar)
                    .disabled(!model.preferences.menuBarModeEnabled)
                Toggle("Launch at login", isOn: Binding(get: { loginItem.isEnabled }, set: { loginItem.set($0) }))
                if let error = loginItem.lastError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func overrideBinding(for section: SectionID) -> Binding<DeletionMode?> {
        Binding(get: { model.settings.deletionOverrides[section] },
                set: { model.settings.deletionOverrides[section] = $0 })
    }
}

struct FoldersSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var selectedRoot: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Decache looks for projects, build output and git worktrees in these folders.")
                .foregroundStyle(.secondary)
            List(selection: $selectedRoot) {
                ForEach(model.settings.projectRoots, id: \.self) { root in
                    Text(root).tag(root)
                }
            }
            .listStyle(.bordered)
            HStack(spacing: 4) {
                Button {
                    addFolders()
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add folder")
                .help("Add folder")
                Button {
                    if let root = selectedRoot {
                        model.removeProjectRoot(root)
                        selectedRoot = nil
                    }
                } label: {
                    Image(systemName: "minus")
                }
                .accessibilityLabel("Remove folder")
                .help("Remove the selected folder")
                .disabled(selectedRoot == nil)
                Spacer()
            }
        }
        .padding(20)
    }

    private func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose folders that contain your projects"
        if panel.runModal() == .OK {
            model.addProjectRoots(panel.urls)
        }
    }
}

struct SectionsSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("Scan these sections") {
                ForEach(SectionID.allCases, id: \.self) { section in
                    Toggle(section.title, isOn: Binding(
                        get: { model.settings.enabledSections.contains(section) },
                        set: { model.setSection(section, enabled: $0) }))
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct RulesSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Keep") {
                Stepper("Keep the \(model.settings.keepIDEs) newest IDE versions per product",
                        value: $model.settings.keepIDEs, in: 0...10)
                Stepper("Keep the \(model.settings.keepKotlinNative) newest Kotlin/Native toolchains",
                        value: $model.settings.keepKotlinNative, in: 0...10)
            }
            Section("Idle thresholds") {
                Stepper("Projects idle for \(model.settings.projectIdleDays) days",
                        value: $model.settings.projectIdleDays, in: 1...365)
                Stepper("Worktrees idle for \(model.settings.worktreeIdleDays) days",
                        value: $model.settings.worktreeIdleDays, in: 1...365)
                Stepper("DerivedData older than \(model.settings.derivedDataDays) days",
                        value: $model.settings.derivedDataDays, in: 1...365)
                Stepper("Emulators/simulators unused for \(model.settings.deviceIdleDays) days",
                        value: $model.settings.deviceIdleDays, in: 1...730)
            }
            Section("Scope") {
                Toggle("Build output in active projects too", isOn: $model.settings.allBuilds)
                Toggle("IntelliJ Platform sandboxes in active projects too", isOn: $model.settings.sandboxes)
                Toggle("Every linked worktree, ignoring the safety rules", isOn: $model.settings.allWorktrees)
                if model.settings.allWorktrees {
                    Text("Warning: worktrees with uncommitted changes or recent work become candidates. They are never pre-selected, but check each one before cleaning.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Toggle("Delete a removed worktree's branch when it is merged", isOn: $model.settings.deleteMergedBranches)
                Toggle("Stale emulators, simulators and unused system images", isOn: $model.settings.cleanDevices)
            }
            Section("Docker") {
                Picker("When scanning Docker", selection: $model.settings.dockerMode) {
                    Text("Offer unused images only").tag(DockerMode.reportOnly)
                    Text("Also offer build cache and untagged images").tag(DockerMode.safe)
                    Text("Also offer stopped containers and every unused image").tag(DockerMode.all)
                }
                .pickerStyle(.radioGroup)
                Text(dockerExplanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Volumes are never removed, in any mode.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var dockerExplanation: String {
        switch model.settings.dockerMode {
        case .reportOnly:
            return "Images that no container uses are listed for review and never pre-selected. Docker downloads them again when needed."
        case .safe:
            return "Build cache and untagged images are offered and pre-selected. Both are rebuilt or downloaded again when needed."
        case .all:
            return "Stopped containers and every image no running container uses are offered for review, never pre-selected, plus the build cache."
        }
    }
}
