import DecacheAppModel
import DecacheCore
import SwiftUI

private struct OverviewGroup: Identifiable {
    let section: SectionResult
    let rows: [CleanupItem]
    var id: SectionID { section.id }
}

/// Overview: everything that can be removed, grouped by category, with the same rows as the category pages.
struct ResultsList: View {
    @Environment(AppModel.self) private var model
    @State private var expandedID: CleanupItem.ID?

    var body: some View {
        let now = Date()
        let all = model.phase == .scanning ? model.sections : ResultsLayout.orderedSections(model.sections)
        // Categories with nothing to remove are in the sidebar's "Nothing to clean" group; not repeated here.
        let groups: [OverviewGroup] = all.compactMap { section in
            let rows = ResultsLayout.split(section).visible.filter { $0.disposition != .info }
            return rows.isEmpty ? nil : OverviewGroup(section: section, rows: rows)
        }
        let keptCount = all.reduce(0) { $0 + ResultsLayout.split($1).kept.count }
        let notScanned = all.compactMap { s in s.unavailable.map { "\(s.section.title): \($0)" } }
        VStack(spacing: 0) {
            header
            Divider()
            List {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.rows) { item in
                            ReviewRow(item: item, now: now, expanded: expandedID == item.id) {
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    expandedID = expandedID == item.id ? nil : item.id
                                }
                            }
                        }
                    } header: {
                        SectionHeader(section: group.section)
                    }
                }
                if !notScanned.isEmpty {
                    Label("Not scanned: " + notScanned.joined(separator: " · "), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                        .help("These sections are listed under \"Not available\" in the sidebar")
                }
                if keptCount > 0 {
                    Label(keptCount == 1 ? "Kept: 1 item your projects still use. Not offered for removal."
                                         : "Kept: \(keptCount) items your projects still use. Not offered for removal.",
                          systemImage: "checkmark")
                        .foregroundStyle(.secondary)
                        .help("Open a category to see its kept items")
                }
            }
            .listStyle(.inset)
            .overlay {
                if groups.isEmpty && notScanned.isEmpty && model.phase != .scanning {
                    ContentUnavailableView("Nothing to clean", systemImage: "checkmark.circle",
                                           description: Text("The scan found nothing that can be removed."))
                }
            }
        }
        .navigationTitle("Overview")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Overview").font(.title2.weight(.bold))
            Text("\(ByteFormat.string(model.safeNowBytes())) safe to clear now · \(ByteFormat.string(model.candidateBytes)) found in total")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }
}

/// Plain group header: name, total, and one text button to select or clear the whole group.
struct SectionHeader: View {
    @Environment(AppModel.self) private var model
    let section: SectionResult

    var body: some View {
        let state = model.selectionState(in: section.section)
        HStack(spacing: 12) {
            Text(section.section.title)
                .font(.headline)
            if state != .unavailable {
                Button(state == .all ? "Deselect all" : "Select all") {
                    model.setAllSelected(state != .all, in: section.section)
                }
                .buttonStyle(.link)
                .font(.callout)
            }
            Spacer()
            Text(ByteFormat.string(section.candidateBytes))
                .font(.system(.body, design: .monospaced).weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }
}

struct ItemRow: View {
    @Environment(AppModel.self) private var model
    let item: CleanupItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            leading
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    RiskBadge(risk: item.risk)
                }
                Text(detailText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 12)
            if let lastUsed = item.lastUsed {
                Text(lastUsed, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(item.bytes > 0 ? ByteFormat.string(item.bytes) : "—")
                .monospacedDigit()
                .frame(minWidth: 72, alignment: .trailing)
        }
        .opacity(isDimmed ? 0.55 : 1)
        .contextMenu {
            if let path = item.path {
                Button("Reveal in Finder") { SystemActions.revealInFinder(path) }
            }
        }
    }

    private var isDimmed: Bool { item.disposition == .blocked || item.disposition == .keep }

    private var detailText: String {
        switch item.disposition {
        case .blocked: return "\(item.detail) — blocked while a Gradle daemon runs (Stop Gradle daemons to clean it)"
        case .keep: return "\(item.detail) — kept"
        default: return item.detail
        }
    }

    @ViewBuilder private var leading: some View {
        if model.isSelectable(item) {
            Toggle(isOn: Binding(
                get: { model.isSelected(item) },
                set: { model.setSelected(item, $0) })
            ) {
                Text(item.title)
            }
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(model.phase != .reviewing && model.phase != .scanning)
        } else if item.disposition == .blocked {
            Image(systemName: "lock.fill")
                .foregroundStyle(.secondary)
                .help("Blocked: a Gradle daemon is running")
                .accessibilityLabel("Blocked")
        } else if item.disposition == .keep {
            Image(systemName: "checkmark.shield")
                .foregroundStyle(.secondary)
                .help("Kept by the rules")
                .accessibilityLabel("Kept")
        } else {
            // Info rows have no checkbox.
            Color.clear.frame(width: 14, height: 14)
        }
    }
}

struct RiskBadge: View {
    let risk: Risk

    var body: some View {
        switch risk {
        case .dataLoss: badge("data loss", color: .red)
        case .rebuildCost: badge("rebuild cost", color: .orange)
        case .none: EmptyView()
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
    }
}

struct SizeBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2))
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: max(0, min(1, fraction)) * geometry.size.width)
            }
        }
        .accessibilityHidden(true)
    }
}
