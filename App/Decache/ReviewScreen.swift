import AppKit
import DecacheAppModel
import DecacheCore
import SwiftUI

// The review screen: a dark sidebar (what is safe to clear, where the space went) and one page per
// category with plain-language rows. Design: docs in the project roadmap, section 4.

enum SidebarSelection: Hashable {
    case overview
    case section(SectionID)
}

private enum Palette {
    static let navy = Color(red: 0.078, green: 0.125, blue: 0.169)        // #14202B
    static let teal = Color(red: 0.043, green: 0.478, blue: 0.459)        // #0B7A75
    static let tealBackground = Color(red: 0.867, green: 0.953, blue: 0.945)
    static let tealText = Color(red: 0.043, green: 0.373, blue: 0.357)
    static let amberText = Color(red: 0.478, green: 0.278, blue: 0)       // #7A4700
    static let amberBackground = Color(red: 1, green: 0.945, blue: 0.863) // #FFF1DC
    /// "No undo" text: dark red on light backgrounds, a lighter red on dark ones (4.5:1 or better on both).
    static let red = Color.adaptive(light: Color(red: 0.639, green: 0.122, blue: 0.078),   // #A31F14
                                    dark: Color(red: 1, green: 0.55, blue: 0.49))          // #FF8C7D
    /// Text on the navy sidebar (always dark): near-white, and a muted white that still passes contrast.
    static let sidebarText = Color.white.opacity(0.92)
    static let sidebarMuted = Color.white.opacity(0.74)
}

extension Color {
    /// A colour that follows the window's light or dark appearance.
    static func adaptive(light: Color, dark: Color) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(dark) : NSColor(light)
        })
    }
}

// MARK: Split view

struct ReviewSplitView: View {
    @State private var selection: SidebarSelection? = .overview

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $selection)
                .navigationSplitViewColumnWidth(min: 220, ideal: 244, max: 300)
        } detail: {
            Group {
                switch selection ?? .overview {
                case .overview: ResultsList()
                case .section(let id): CategoryView(sectionID: id)
                }
            }
            // Inside the detail column, so banners and scan progress sit below the title bar, not behind it.
            .safeAreaInset(edge: .top, spacing: 0) { TopNotices() }
        }
    }
}

// MARK: Sidebar

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: SidebarSelection?

    var body: some View {
        let ordered = ResultsLayout.orderedSections(model.sections)
        let unavailable = ordered.filter { $0.unavailable != nil }
        let withCandidates = ordered.filter { $0.unavailable == nil && !$0.candidates.isEmpty }
        let rest = ordered.filter { $0.unavailable == nil && $0.candidates.isEmpty }
        List(selection: $selection) {
            SafeNowCard()
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            Label("Overview", systemImage: "square.grid.2x2")
                .foregroundStyle(Palette.sidebarText)
                .tag(SidebarSelection.overview)
            if !withCandidates.isEmpty {
                Section {
                    ForEach(withCandidates) { section in
                        SidebarRow(section: section)
                            .tag(SidebarSelection.section(section.section))
                    }
                } header: {
                    sidebarHeader("Developer")
                }
            }
            if !unavailable.isEmpty {
                Section {
                    ForEach(unavailable) { section in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(section.section.title)
                                .lineLimit(1)
                            Text(section.unavailable ?? "")
                                .font(.caption)
                                .lineLimit(1)
                        }
                        .foregroundStyle(Palette.sidebarMuted)
                        .tag(SidebarSelection.section(section.section))
                    }
                } header: {
                    sidebarHeader("Not available")
                }
            }
            if !rest.isEmpty {
                Section {
                    ForEach(rest) { section in
                        Text(section.section.title)
                            .foregroundStyle(Palette.sidebarMuted)
                            .lineLimit(1)
                            .tag(SidebarSelection.section(section.section))
                    }
                } header: {
                    sidebarHeader("Nothing to clean")
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Palette.navy)
        .environment(\.colorScheme, .dark)
    }

    private func sidebarHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Palette.sidebarMuted)
    }
}

/// "Safe to clear now" with the total found underneath: two separate numbers on purpose.
struct SafeNowCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Safe to clear now")
                .font(.caption)
                .foregroundStyle(Palette.sidebarMuted)
            Text(ByteFormat.string(model.safeNowBytes()))
                .font(.system(.title, design: .monospaced).weight(.semibold))
                .foregroundStyle(.white)
            Text("\(ByteFormat.string(model.candidateBytes)) found in total")
                .font(.caption)
                .foregroundStyle(Palette.sidebarMuted)
                .padding(.top, 4)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}

struct SidebarRow: View {
    @Environment(AppModel.self) private var model
    let section: SectionResult

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(section.section.title)
                    .foregroundStyle(Palette.sidebarText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(ByteFormat.string(section.candidateBytes))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Palette.sidebarMuted)
            }
            SizeBar(fraction: fraction)
                .frame(height: 4)
        }
        .padding(.vertical, 2)
    }

    private var fraction: Double {
        let largest = model.largestSectionBytes
        return largest > 0 ? max(0.02, Double(section.candidateBytes) / Double(largest)) : 0
    }
}

// MARK: Category page

struct CategoryView: View {
    @Environment(AppModel.self) private var model
    let sectionID: SectionID
    @State private var filter: ReviewFilter = .all
    @State private var expandedID: CleanupItem.ID?
    @State private var showKept = false

    var body: some View {
        if let section = model.section(sectionID), let reason = section.unavailable {
            // "Could not look" is never shown as an empty list or a size of 0.
            ContentUnavailableView {
                Label(reason, systemImage: "exclamationmark.triangle")
            } description: {
                Text(section.notes.first(where: { $0 != reason }) ?? "Decache did not scan this section.")
            } actions: {
                if PermissionHint.suggestsFullDiskAccess((section.notes + [reason]).joined(separator: " ")) {
                    Button("Open Privacy Settings") { SystemActions.openFullDiskAccessSettings() }
                        .buttonStyle(.borderedProminent)
                }
                Button("Rescan") { model.startScan() }
                    .disabled(model.isBusy)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let section = model.section(sectionID) {
            let now = Date()
            let parts = ResultsLayout.split(section)
            let counts = ReviewFilter.counts(in: parts.visible, now: now)
            // Info rows (context such as Docker's totals) stay visible under every filter.
            let rows = parts.visible.filter { $0.disposition == .info || filter.includes($0, now: now) }
            VStack(spacing: 0) {
                header(section)
                Picker("Show", selection: $filter) {
                    ForEach(ReviewFilter.allCases) { f in
                        Text("\(f.title) · \(counts[f] ?? 0)").tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
                Divider()
                List {
                    ForEach(section.notes, id: \.self) { note in
                        Label(note, systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(rows) { item in
                        ReviewRow(item: item, now: now, expanded: expandedID == item.id) {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                expandedID = expandedID == item.id ? nil : item.id
                            }
                        }
                    }
                    if !parts.kept.isEmpty { keptLines(parts.kept) }
                }
                .listStyle(.inset)
                .overlay {
                    if rows.isEmpty && section.notes.isEmpty {
                        ContentUnavailableView("Nothing here", systemImage: "checkmark.circle",
                                               description: Text("No items match this filter."))
                    }
                }
            }
            .navigationTitle(sectionID.title)
        } else {
            ContentUnavailableView("Not scanned", systemImage: "questionmark.circle",
                                   description: Text("This category has no results yet. Run a scan."))
        }
    }

    private func header(_ section: SectionResult) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(sectionID.title).font(.title2.weight(.bold))
                Text(subtitle(section)).foregroundStyle(.secondary)
            }
            Spacer()
            Text(ByteFormat.string(section.candidateBytes))
                .font(.system(.title3, design: .monospaced).weight(.semibold))
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    private func subtitle(_ section: SectionResult) -> String {
        let removable = section.candidates.count
        let kept = section.items.filter { $0.disposition == .keep }.count
        var text = removable == 1 ? "1 item you can remove" : "\(removable) items you can remove"
        if kept > 0 { text += " · \(kept) kept because they are in use" }
        return text
    }

    @ViewBuilder private func keptLines(_ kept: [CleanupItem]) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { showKept.toggle() }
        } label: {
            Label("Kept: \(kept.count) in use. Not offered for removal.",
                  systemImage: showKept ? "chevron.down" : "checkmark")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        if showKept {
            ForEach(kept) { item in
                ItemRow(item: item)
            }
        }
    }
}

// MARK: Row

/// Four things: checkbox, name with one plain line, one status pill, size. Details on expand.
struct ReviewRow: View {
    @Environment(AppModel.self) private var model
    let item: CleanupItem
    let now: Date
    let expanded: Bool
    let toggleExpanded: () -> Void
    @State private var showDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                checkbox
                    .frame(width: 18)
                Button(action: toggleExpanded) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .fontWeight(.semibold)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            plainLine
                        }
                        Spacer(minLength: 12)
                        if let confidence {
                            ConfidencePill(confidence: confidence)
                        }
                        Text(item.bytes > 0 ? ByteFormat.string(item.bytes) : "—")
                            .font(.system(.body, design: .monospaced).weight(.semibold))
                            .frame(minWidth: 78, alignment: .trailing)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(expanded ? "Hides details" : "Shows details")
            }
            if expanded { details }
        }
        .padding(.vertical, 4)
        .opacity(item.disposition == .blocked ? 0.55 : 1)
    }

    private var confidence: Confidence? { ItemPresentation.confidence(of: item, now: now) }
    private var isPermanent: Bool { ItemPresentation.isPermanent(item, settings: model.settings) }

    private var plainLine: some View {
        HStack(spacing: 6) {
            Text(ItemPresentation.plainLine(for: item, now: now))
                .foregroundStyle(.secondary)
                .lineLimit(2)
            if item.disposition == .remove && isPermanent {
                Label("No undo", systemImage: "lock.fill")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(Palette.red)
                    .fontWeight(.semibold)
            }
            if item.disposition == .blocked {
                Text("Blocked while a Gradle daemon runs")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
    }

    @ViewBuilder private var checkbox: some View {
        if model.isSelectable(item) {
            Toggle(isOn: Binding(get: { model.isSelected(item) }, set: { model.setSelected(item, $0) })) {
                Text(item.title)
            }
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(model.phase != .reviewing && model.phase != .scanning)
        } else {
            Color.clear.frame(width: 14, height: 14)
        }
    }

    /// What is lost and how to get it back (one or two plain sentences), then a "Details" disclosure.
    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let consequence = item.consequence {
                Text(consequence)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if item.disposition == .remove && isPermanent {
                // Inline second confirmation: this button is the "are you sure", for this one item.
                Text("Skips the Trash, so it can't be put back.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Button {
                        model.deleteNow(item)
                    } label: {
                        Label("Delete permanently", systemImage: "trash")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(model.phase != .reviewing || model.resultsExpired)
                    Button("Cancel", action: toggleExpanded)
                }
            }
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { showDetails.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .imageScale(.small)
                        .rotationEffect(.degrees(showDetails ? 90 : 0))
                    Text("Details")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel(showDetails ? "Hide details" : "Show details")
            if showDetails {
                VStack(alignment: .leading, spacing: 6) {
                    if let command = commandText {
                        HStack {
                            Text(command)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                            Button("Copy") { SystemActions.copyToClipboard(command) }
                                .controlSize(.small)
                        }
                    }
                    if let rebuild = item.rebuildCommand {
                        Text("To recreate: \(rebuild)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let path = item.path {
                        Text(path.path)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Button("Reveal in Finder") { SystemActions.revealInFinder(path) }
                            .controlSize(.small)
                    }
                }
                .padding(.top, 4)
            }
        }
        .font(.callout)
        .padding(.leading, 30)
    }

    private var commandText: String? {
        guard case .command(let executable, let arguments)? = item.action else { return nil }
        return ([executable] + arguments).joined(separator: " ")
    }
}

/// One pill per row. Shape and text carry the meaning, not colour alone.
struct ConfidencePill: View {
    let confidence: Confidence

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .imageScale(.small)
            Text(confidence.label)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(foreground)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(background, in: Capsule())
        .frame(minWidth: 112, alignment: .trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(confidence.label)
    }

    private var symbol: String {
        switch confidence {
        case .safe: return "circle.fill"
        case .likelySafe: return "circle.lefthalf.filled"
        case .review: return "exclamationmark.triangle.fill"
        }
    }

    private var foreground: Color {
        switch confidence {
        case .safe: return Palette.tealText
        case .likelySafe: return Color(red: 0.23, green: 0.275, blue: 0.318)
        case .review: return Palette.amberText
        }
    }

    private var background: Color {
        switch confidence {
        case .safe: return Palette.tealBackground
        case .likelySafe: return Color(red: 0.929, green: 0.941, blue: 0.953)
        case .review: return Palette.amberBackground
        }
    }
}

// MARK: Scan progress

/// One slim strip under the title bar while a scan runs. The toolbar only holds the Cancel button, so the
/// spinner no longer crowds the title area.
struct ScanStatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            ProgressView(value: Double(model.sections.count), total: Double(max(1, model.expectedSectionCount)))
                .frame(width: 180)
            Text("Scanning… \(model.sections.count) of \(model.expectedSectionCount) sections")
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
            Button {
                model.cancelScan()
            } label: {
                Label("Cancel Scan", systemImage: "xmark.circle.fill")
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .keyboardShortcut(".", modifiers: .command)
            .help("Stop scanning (⌘.)")
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar, ignoresSafeAreaEdges: [])
    }
}
