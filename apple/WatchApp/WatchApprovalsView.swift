import SwiftUI
import WatchKit
import AntigravityRemoteShared

struct WatchApprovalsView: View {
    @Bindable var store: ApprovalStore
    var connectivity: WatchConnectivityClient
    @State private var isSubmitting = false

    var body: some View {
        NavigationStack {
            Group {
                if let approval = store.pendingApprovals.first {
                    approvalActionView(approval)
                } else if let question = store.pendingQuestions.first {
                    questionActionView(question)
                } else {
                    idleStatusView
                }
            }
            .navigationTitle(store.pendingApprovals.isEmpty ? "Antigravity" : "待审 (\(store.pendingApprovals.count))")
        }
    }

    private func approvalActionView(_ approval: ApprovalRequest) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = max(0, Int(ceil(approval.expiresAt.timeIntervalSince(context.date))))

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(approval.toolName.uppercased())
                            .font(.caption2.bold())
                            .foregroundStyle(riskColor(approval.riskLevel))
                            .lineLimit(1)
                        Spacer()
                        Text("\(remaining)s")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(remaining < 20 ? .red : .secondary)
                    }

                    Text(approval.redactedPreview)
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

                    Button {
                        submit(approval: approval, decision: .allow)
                    } label: {
                        Label("Approve", systemImage: "checkmark")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .disabled(isSubmitting)

                    HStack(spacing: 6) {
                        Button(role: .destructive) {
                            submit(approval: approval, decision: .deny)
                        } label: {
                            Text("Deny")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)

                        Button {
                            submit(approval: approval, decision: .ask)
                        } label: {
                            Text("Mac")
                        }
                        .buttonStyle(.bordered)
                    }
                    .disabled(isSubmitting)
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private func questionActionView(_ question: RemoteQuestion) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(question.question)
                    .font(.footnote.bold())
                ForEach(question.options, id: \.self) { option in
                    Button {
                        isSubmitting = true
                        Task {
                            let ok = await connectivity.answerQuestionWithFallback(
                                questionId: question.id,
                                selectedOption: option,
                                freeText: nil
                            )
                            WKInterfaceDevice.current().play(ok ? .success : .failure)
                            isSubmitting = false
                        }
                    } label: {
                        Text(option)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isSubmitting)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private var idleStatusView: some View {
        VStack(spacing: 8) {
            Image(systemName: store.activeProfile == nil ? "iphone.and.arrow.forward" : "checkmark.shield.fill")
                .font(.title2)
                .foregroundStyle(store.activeProfile == nil ? .orange : .green)
            Text(store.activeProfile == nil ? "请在 iPhone 配对 Mac" : "暂无待审批")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(connectivity.transportMode.rawValue)
                .font(.caption2)
                .foregroundStyle(.secondary)
            if store.activeProfile != nil {
                Button("刷新") {
                    Task { await store.refreshAll() }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding()
    }

    private func submit(approval: ApprovalRequest, decision: ApprovalDecision) {
        isSubmitting = true
        Task {
            let ok = await connectivity.decideWithFallback(
                approvalId: approval.id,
                decision: decision
            )
            if ok {
                switch decision {
                case .allow: WKInterfaceDevice.current().play(.success)
                case .deny: WKInterfaceDevice.current().play(.directionDown)
                case .ask: WKInterfaceDevice.current().play(.click)
                }
            } else {
                WKInterfaceDevice.current().play(.failure)
            }
            isSubmitting = false
        }
    }

    private func riskColor(_ risk: RiskLevel) -> Color {
        switch risk {
        case .low: .green
        case .medium: .orange
        case .high: .red
        }
    }
}
