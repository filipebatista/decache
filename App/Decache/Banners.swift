import DecacheAppModel
import DecacheCore
import SwiftUI

/// Warnings shown above the results: unreadable settings, Full Disk Access, Gradle daemons, low space.
struct BannerStack: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            ForEach(model.warnings, id: \.self) { warning in
                Banner(systemImage: "exclamationmark.circle", tint: .orange, text: warning) {
                    Button {
                        model.dismissWarning(warning)
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Dismiss warning")
                }
            }
            if model.needsFullDiskAccess {
                Banner(systemImage: "lock.shield", tint: .blue,
                       text: "Some folders couldn't be read. Give Decache Full Disk Access to scan and clean them.") {
                    Button("Open Privacy Settings") { SystemActions.openFullDiskAccessSettings() }
                }
            }
            if model.resultsExpired && model.phase == .reviewing {
                Banner(systemImage: "clock.arrow.circlepath", tint: .orange,
                       text: "These results are more than a day old. Scan again before cleaning.") {
                    Button("Rescan") { model.startScan() }
                }
            }
            if model.gradleDaemonsBlocking && model.phase == .reviewing {
                Banner(systemImage: "lock.fill", tint: .gray,
                       text: "A Gradle or Kotlin daemon is running, so Gradle caches are blocked (\(ByteFormat.string(model.blockedBytes))).") {
                    Button("Stop Gradle Daemons") {
                        Task { @MainActor in
                            if await model.stopGradleDaemons() { model.startScan() }
                        }
                    }
                }
            }
            if model.isLowOnSpace, let free = model.freeSpace {
                Banner(systemImage: "exclamationmark.triangle.fill", tint: .red,
                       text: "Low disk space: only \(ByteFormat.string(free)) free.") {
                    EmptyView()
                }
            }
        }
    }
}

struct Banner<Actions: View>: View {
    let systemImage: String
    let tint: Color
    let text: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            actions
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        // Keep the tint out of the title bar: backgrounds otherwise bleed into the top safe area.
        .background(tint.opacity(0.12), ignoresSafeAreaEdges: [])
    }
}
