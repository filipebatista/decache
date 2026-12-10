import DecacheAppModel
import DecacheCore
import SwiftUI

struct ResultsList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            if model.phase == .scanning {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Scanning… \(model.sections.count) of \(model.expectedSectionCount) sections")
                        .foregroundStyle(.secondary)
                }
            } else if model.sections.isEmpty {
                Text("Nothing found.")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.phase == .scanning ? model.sections : ResultsLayout.orderedSections(model.sections)) { section in
                Section {
                    SectionContent(section: section)
                } header: {
                    SectionHeader(section: section)
                }
            }
        }
        .listStyle(.inset)
    }
}

struct SectionHeader: View {
    @Environment(AppModel.self) private var model
    let section: SectionResult

    var body: some View {
        HStack(spacing: 10) {
            SelectAllToggle(section: section.section)
            Text(section.section.title)
                .font(.headline)
            Spacer()
            SizeBar(fraction: fraction)
                .frame(width: 120, height: 6)
            Text(ByteFormat.string(section.candidateBytes))
                .monospacedDigit()
                .frame(minWidth: 72, alignment: .trailing)
        }
        .padding(.vertical, 4)
    }

    private var fraction: Double {
        let largest = model.largestSectionBytes
        return largest > 0 ? Double(section.candidateBytes) / Double(largest) : 0
    }
}

struct SelectAllToggle: View {
    @Environment(AppModel.self) private var model
    let section: SectionID

    var body: some View {
        let state = model.selectionState(in: section)
        if state == .unavailable {
            // Keeps titles aligned with sections that have a checkbox.
            Color.clear.frame(width: 14, height: 14)
        } else {
            Toggle(isOn: Binding(
                get: { state == .all },
                set: { model.setAllSelected($0, in: section) })
            ) {
                Text("Select all in \(section.title)")
            }
            .toggleStyle(.checkbox)
            .labelsHidden()
            .help(state == .all ? "Deselect all" : "Select all")
        }
    }
}

struct SectionContent: View {
    let section: SectionResult
    @State private var showKept = false

    var body: some View {
        let parts = ResultsLayout.split(section)
        ForEach(section.notes, id: \.self) { note in
            Label(note, systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        ForEach(parts.visible) { item in
            ItemRow(item: item)
        }
        if !parts.kept.isEmpty {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { showKept.toggle() }
            } label: {
                Label(showKept ? "Hide \(parts.kept.count) kept" : "Show \(parts.kept.count) kept",
                      systemImage: showKept ? "chevron.down" : "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .padding(.leading, 26)
            if showKept {
                ForEach(parts.kept) { item in
                    ItemRow(item: item)
                }
            }
        }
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
