import WidgetKit
import SwiftUI
import AntigravityRemoteShared

struct AntigravityComplicationEntry: TimelineEntry {
    let date: Date
    let snapshot: ComplicationSnapshot
}

struct AntigravityComplicationProvider: TimelineProvider {
    private let store = AppGroupSnapshotStore()

    func placeholder(in context: Context) -> AntigravityComplicationEntry {
        AntigravityComplicationEntry(
            date: Date(),
            snapshot: ComplicationSnapshot(
                hostName: "Mac",
                mode: .remote,
                pendingApprovalCount: 1,
                runningConversationCount: 2,
                topApprovalSummary: "./gradlew test",
                updatedAt: Date()
            )
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (AntigravityComplicationEntry) -> Void) {
        completion(currentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AntigravityComplicationEntry>) -> Void) {
        let entry = currentEntry()
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: Date()) ?? Date().addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }

    private func currentEntry() -> AntigravityComplicationEntry {
        let snapshot = store.load() ?? ComplicationSnapshot(
            hostName: "Mac",
            mode: .remote,
            pendingApprovalCount: 0,
            runningConversationCount: 0,
            topApprovalSummary: nil,
            updatedAt: Date()
        )
        return AntigravityComplicationEntry(date: Date(), snapshot: snapshot)
    }
}

struct AntigravityComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: AntigravityComplicationEntry

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 1) {
                    Image(systemName: entry.snapshot.pendingApprovalCount > 0 ? "exclamationmark.shield.fill" : "checkmark.shield")
                        .font(.caption)
                    Text("\(entry.snapshot.pendingApprovalCount > 0 ? entry.snapshot.pendingApprovalCount : entry.snapshot.runningConversationCount)")
                        .font(.headline.monospacedDigit())
                }
            }
        case .accessoryCorner:
            Text("\(entry.snapshot.pendingApprovalCount)")
                .font(.title3.bold().monospacedDigit())
                .widgetLabel {
                    Text(entry.snapshot.pendingApprovalCount > 0 ? "待审批" : "运行中 \(entry.snapshot.runningConversationCount)")
                }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Image(systemName: "bolt.shield.fill")
                    Text(entry.snapshot.hostName)
                        .font(.caption.bold())
                        .lineLimit(1)
                }
                if entry.snapshot.pendingApprovalCount > 0 {
                    Text("\(entry.snapshot.pendingApprovalCount) 条待审批")
                        .font(.caption2.bold())
                    if let summary = entry.snapshot.topApprovalSummary {
                        Text(summary)
                            .font(.caption2.monospaced())
                            .lineLimit(1)
                    }
                } else {
                    Text("运行中会话：\(entry.snapshot.runningConversationCount)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        default:
            Text("\(entry.snapshot.pendingApprovalCount)")
        }
    }
}

@main
struct AntigravityComplicationWidget: Widget {
    let kind = "AntigravityComplicationWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: AntigravityComplicationProvider()) { entry in
            AntigravityComplicationView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Antigravity Remote")
        .description("实时显示 Mac 上 Antigravity 的待审批数量与运行中任务数。")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular])
    }
}
