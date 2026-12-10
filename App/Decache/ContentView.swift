import DecacheAppModel
import DecacheCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            BannerStack()
            Group {
                if model.phase == .idle {
                    IdleView()
                } else {
                    ResultsList()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if model.phase != .idle {
                Divider()
                FooterBar()
            }
        }
        .navigationTitle("Decache")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ScanToolbarButton()
            }
        }
        .sheet(isPresented: sheetPresented) {
            RunSheet()
                .environment(model)
        }
    }

    private var subtitle: String {
        guard let free = model.freeSpace else { return "" }
        return "\(ByteFormat.string(free)) free"
    }

    /// The sheet shows confirmation → progress → results.
    private var sheetPresented: Binding<Bool> {
        Binding(
            get: { [.confirming, .executing, .done].contains(model.phase) },
            set: { presented in
                guard !presented else { return }
                switch model.phase {
                case .confirming: model.cancelClean()
                case .done: model.dismissResults()
                default: break
                }
            })
    }
}

struct ScanToolbarButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.phase == .scanning {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Button {
                    model.cancelScan()
                } label: {
                    Label("Cancel Scan", systemImage: "xmark.circle")
                }
                .help("Cancel the scan")
                .accessibilityLabel("Cancel scan")
            }
        } else {
            Button {
                model.startScan()
            } label: {
                Label("Scan", systemImage: "arrow.clockwise")
            }
            .help("Scan for things to clean (⌘R)")
            .accessibilityLabel("Scan")
            .keyboardShortcut("r", modifiers: .command)
            .disabled(model.isBusy)
        }
    }
}

struct IdleView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label("Ready to scan", systemImage: "internaldrive")
        } description: {
            Text("Decache looks for Gradle and IDE caches, build output, stale worktrees, Xcode data, emulators and Docker leftovers. Nothing is removed until you review and confirm.")
        } actions: {
            Button("Scan Now") { model.startScan() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
    }
}

struct FooterBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            Text("\(model.selectedCount) selected · \(ByteFormat.string(model.selectedBytes))")
                .monospacedDigit()
            if !model.selectedDataLossItems.isEmpty {
                Label("\(model.selectedDataLossItems.count) can lose work", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            Spacer()
            if model.phase == .reviewing {
                Button("Reset Selection") { model.resetSelectionToDefaults() }
            }
            Button("Clean…") { model.requestClean() }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canClean)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}
