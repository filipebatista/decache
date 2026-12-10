import DecacheAppModel
import DecacheCore
import SwiftUI

/// Confirmation → progress → results, in one sheet that follows `model.phase`.
struct RunSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            switch model.phase {
            case .confirming:
                if let summary = model.confirmation {
                    ConfirmationView(summary: summary)
                }
            case .executing:
                ExecutionProgressView()
            case .done:
                ResultView()
            default:
                EmptyView()
            }
        }
        .padding(20)
        .frame(width: 500)
        .interactiveDismissDisabled(model.phase == .executing)
    }
}

struct ConfirmationView: View {
    @Environment(AppModel.self) private var model
    let summary: ConfirmationSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: summary.kind == .trash ? "trash" : "exclamationmark.triangle.fill")
                    .font(.title)
                    .foregroundStyle(summary.kind == .trash ? Color.secondary : Color.orange)
                    .accessibilityHidden(true)
                Text(summary.title)
                    .font(.title2.bold())
            }
            Text(summary.message)
                .fixedSize(horizontal: false, vertical: true)

            if !summary.dataLossItems.isEmpty {
                ItemWarningList(title: "These can lose work (uncommitted changes, data only you have):",
                                items: summary.dataLossItems, tint: .red)
            }
            if !summary.permanentCommands.isEmpty {
                ItemWarningList(title: "Permanent even in Trash mode (commands can't use the Trash):",
                                items: summary.permanentCommands, tint: .orange)
            }
            if summary.kind == .mixed {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(summary.sections) { plan in
                        LabeledContent(plan.section.title) {
                            Text("\(ByteFormat.string(plan.bytes)) · \(plan.mode == .trash ? "Trash" : "delete")")
                                .monospacedDigit()
                        }
                        .font(.caption)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.cancelClean() }
                    .keyboardShortcut(.cancelAction)
                Button(summary.confirmButtonTitle, role: .destructive) { model.confirmClean() }
            }
        }
    }
}

struct ItemWarningList: View {
    let title: String
    let items: [CleanupItem]
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(tint)
                .font(.callout.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(items) { item in
                        Text("• \(item.title) — \(item.detail)")
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxHeight: 120)
        }
    }
}

struct ExecutionProgressView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.lastRunWasQuickClean ? "Quick Clean…" : "Cleaning…")
                .font(.title2.bold())
            if let progress = model.progress {
                ProgressView(value: progress.fraction)
                HStack {
                    Text(progress.positionText)
                    Spacer()
                    Text("\(ByteFormat.string(progress.bytesDone)) of \(ByteFormat.string(progress.totalBytes))")
                        .monospacedDigit()
                }
                .font(.callout)
                if let item = progress.currentItem {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(item.section.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Spacer()
                let cancelling = model.progress?.isCancelling ?? false
                Button(cancelling ? "Stopping after this item…" : "Cancel") { model.cancelExecution() }
                    .disabled(cancelling)
                    .keyboardShortcut(.cancelAction)
            }
        }
    }
}

struct ResultView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let summary = model.summary {
                Text(summary.wasCancelled ? "Cleanup stopped" : "Cleanup finished")
                    .font(.title2.bold())
                LabeledContent("Freed", value: ByteFormat.string(summary.freedBytes))
                LabeledContent("Moved to the Trash", value: ByteFormat.string(summary.trashedBytes))
                if let free = model.freeSpace {
                    LabeledContent("Free space now", value: ByteFormat.string(free))
                }
                if summary.trashedBytes > 0 {
                    HStack {
                        Label("Empty the Trash to free \(ByteFormat.string(summary.trashedBytes)).", systemImage: "trash")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Open Trash") { SystemActions.open(model.trashURL) }
                    }
                }
                ResultIssues(summary: summary)
            }
            HStack {
                Button("Open Log") { SystemActions.open(model.historyLogURL) }
                Spacer()
                Button("Done") { model.dismissResults() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

struct ResultIssues: View {
    let summary: ExecutionSummary

    var body: some View {
        let skipped = summary.results.filter { if case .skipped = $0.outcome { return true }; return false }
        let withNotes = summary.results.filter { !$0.notes.isEmpty }
        if !summary.failures.isEmpty || !skipped.isEmpty || !withNotes.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(summary.failures) { result in
                        Text("Failed: \(result.item.title) — \(reason(result.outcome))")
                            .foregroundStyle(.red)
                    }
                    ForEach(skipped) { result in
                        Text("Skipped: \(result.item.title) — \(reason(result.outcome))")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(withNotes) { result in
                        Text("\(result.item.title): \(result.notes.joined(separator: "; "))")
                    }
                }
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 160)
        }
    }

    private func reason(_ outcome: ItemOutcome) -> String {
        switch outcome {
        case .failed(let why), .skipped(let why): return why
        default: return ""
        }
    }
}
