import DecacheAppModel
import DecacheCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            // With the split view the notices live inside its detail column (below the title bar);
            // only the idle screen shows them up here.
            if model.phase == .idle {
                TopNotices()
            }
            Group {
                if model.phase == .idle {
                    IdleView()
                } else {
                    ReviewSplitView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .sheet(isPresented: welcomePresented) {
                WelcomeSheet()
                    .environment(model)
            }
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
        // On the welcome screen "Scan Now" is the one way to start, so the toolbar button would only duplicate it.
        .toolbar(model.phase == .idle ? .hidden : .automatic, for: .windowToolbar)
        .sheet(isPresented: sheetPresented) {
            RunSheet()
                .environment(model)
        }
    }

    /// The first-run welcome stays until the user has made its one choice (it has no close button).
    private var welcomePresented: Binding<Bool> {
        Binding(get: { model.needsWelcome }, set: { _ in })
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
        // Cancel lives in the scan status strip, where the progress is; here the button just rests.
        // Only shown after a scan has started (see ContentView), so it always means "scan again".
        Button {
            model.startScan()
        } label: {
            Label("Rescan", systemImage: "arrow.clockwise")
        }
        .help("Scan again (⌘R)")
        .accessibilityLabel("Rescan")
        .keyboardShortcut("r", modifiers: .command)
        .disabled(model.isBusy)
    }
}

/// Banners plus, while scanning, the progress strip with its Cancel button.
struct TopNotices: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            BannerStack()
            if model.phase == .scanning {
                ScanStatusBar()
                Divider()
            }
        }
    }
}

struct IdleView: View {
    @Environment(AppModel.self) private var model

    private let topics: [(title: String, symbol: String)] = [
        ("Gradle and IDE caches", "shippingbox"),
        ("Build output", "hammer"),
        ("Stale worktrees", "arrow.triangle.branch"),
        ("Xcode data", "wrench.and.screwdriver"),
        ("Emulators and simulators", "iphone"),
        ("Docker leftovers", "cube"),
    ]

    var body: some View {
        VStack(spacing: 24) {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.294, green: 0.357, blue: 1),
                                                  Color(red: 0.18, green: 0.482, blue: 0.941),
                                                  Color(red: 0.078, green: 0.784, blue: 0.878)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 80, height: 80)
                Image(systemName: "internaldrive.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("Find what's safe to clear")
                    .font(.largeTitle.weight(.bold))
                if let free = model.freeSpace {
                    Text("\(ByteFormat.string(free)) free on this Mac")
                        .font(.title3)
                        .foregroundStyle(model.isLowOnSpace ? Color.orange : Color.secondary)
                }
            }

            VStack(spacing: 10) {
                Text("WHAT DECACHE LOOKS AT")
                    .font(.caption.weight(.semibold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .leading), count: 3),
                          alignment: .leading, spacing: 10) {
                    ForEach(topics, id: \.title) { topic in
                        Label(topic.title, systemImage: topic.symbol)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
            }
            .frame(maxWidth: 560)
            .accessibilityElement(children: .combine)

            VStack(spacing: 10) {
                Button("Scan Now") { model.startScan() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                Text("Nothing is removed until you review and confirm.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// First launch: how should removed items be handled? One decision, before anything can be removed.
struct WelcomeSheet: View {
    @Environment(AppModel.self) private var model
    @State private var choice: DeletionMode = .trash

    var body: some View {
        VStack(spacing: 20) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.294, green: 0.357, blue: 1),
                                                  Color(red: 0.18, green: 0.482, blue: 0.941),
                                                  Color(red: 0.078, green: 0.784, blue: 0.878)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 60, height: 60)
                Image(systemName: "internaldrive.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("Welcome to Decache")
                    .font(.title.weight(.bold))
                Text("It finds caches and leftovers from your developer tools. Nothing is removed until you review it and confirm.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("When you remove something, what should happen to it?")
                    .font(.headline)
                ChoiceCard(title: "Move it to the Trash",
                           detail: "You can Put Back anything from the Trash. The space comes back when you empty it.",
                           badge: "Recommended",
                           selected: choice == .trash) { choice = .trash }
                ChoiceCard(title: "Delete it right away",
                           detail: "The space comes back immediately. There is no undo.",
                           badge: nil,
                           selected: choice == .delete) { choice = .delete }
            }

            Text("Docker, simulators and package-manager commands can't use the Trash, so they are always deleted for good. Their rows say so before you confirm. You can change this later in Settings.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button("Continue") { model.chooseDeletionMode(choice) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .padding(32)
        .frame(width: 520)
        .interactiveDismissDisabled()
    }
}

/// A choice between two options: a radio mark, a title, one sentence. This one really is a control.
struct ChoiceCard: View {
    let title: String
    let detail: String
    let badge: String?
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(title).fontWeight(.semibold)
                        if let badge {
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.18), in: Capsule())
                        }
                    }
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.04),
                        in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .stroke(selected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: selected ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

struct FooterBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(model.selectedCount) selected · \(ByteFormat.string(model.selectedBytes))")
                    .fontWeight(.semibold)
                    .monospacedDigit()
                if let note = ActionBarText.note(for: model.selectedItems, settings: model.settings) {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            if !model.selectedDataLossItems.isEmpty {
                Label("\(model.selectedDataLossItems.count) can lose work", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            Spacer()
            if model.phase == .reviewing {
                Button("Reset Selection") { model.resetSelectionToDefaults() }
            }
            Button(ActionBarText.buttonTitle(for: model.selectedItems, settings: model.settings)) { model.requestClean() }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canClean)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}
