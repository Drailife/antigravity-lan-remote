import SwiftUI
import AntigravityRemoteShared

struct ConversationsView: View {
    @Bindable var store: ApprovalStore
    @State private var showNewConversationSheet = false
    @State private var newPrompt = ""

    var body: some View {
        NavigationStack {
            List {
                if store.conversations.isEmpty {
                    ContentUnavailableView(
                        "暂无活跃会话",
                        systemImage: "bubble.left.and.bubble.right",
                        description: Text("连接 Mac 后会自动同步 Antigravity 会话，或点击右上角 + 发起新任务。")
                    )
                } else {
                    ForEach(store.conversations) { conv in
                        NavigationLink {
                            ConversationDetailView(store: store, conversation: conv)
                        } label: {
                            ConversationRowView(conversation: conv)
                        }
                    }
                }
            }
            .navigationTitle("会话")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showNewConversationSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(store.activeProfile == nil)
                }
            }
            .refreshable {
                await store.refreshAll()
            }
            .sheet(isPresented: $showNewConversationSheet) {
                NavigationStack {
                    Form {
                        Section("新任务 Prompt") {
                            TextEditor(text: $newPrompt)
                                .frame(minHeight: 120)
                        }
                        Section {
                            Text("提示：通过 agentapi new-conversation 发起新会话前，需在 ~/.gemini/config/config.json 为本 Sidecar 配置 projectId。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .navigationTitle("新建会话")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { showNewConversationSheet = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("发起") {
                                let prompt = newPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !prompt.isEmpty else { return }
                                Task {
                                    let ok = await store.createConversation(prompt: prompt)
                                    if ok {
                                        newPrompt = ""
                                        showNewConversationSheet = false
                                    }
                                }
                            }
                            .disabled(newPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }
        }
    }
}

struct ConversationRowView: View {
    let conversation: ConversationSummary

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(stateColor)
                .frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(conversation.title)
                        .font(.subheadline.bold())
                        .lineLimit(1)
                    Spacer()
                    if conversation.pendingApprovalCount > 0 {
                        Text("\(conversation.pendingApprovalCount) 待审")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.orange.opacity(0.2), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                if let preview = conversation.lastMessagePreview, !preview.isEmpty {
                    Text(preview)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                HStack {
                    if let project = conversation.projectPath {
                        Text(URL(fileURLWithPath: project).lastPathComponent)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Text(conversation.updatedAt, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var stateColor: Color {
        switch conversation.runState {
        case .running: .blue
        case .waitingApproval: .orange
        case .cancelling: .red
        case .idle: .gray
        }
    }
}

struct ConversationDetailView: View {
    @Bindable var store: ApprovalStore
    let conversation: ConversationSummary
    @State private var draft = ""
    @State private var isSending = false

    private var items: [TranscriptItem] {
        store.transcriptsByConversation[conversation.id] ?? []
    }

    private var conversationApprovals: [ApprovalRequest] {
        store.pendingApprovals.filter { $0.conversationId == conversation.id }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let topApproval = conversationApprovals.first {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("待审批：\(topApproval.toolName)")
                            .font(.caption.bold())
                        Text(topApproval.redactedPreview)
                            .font(.caption2.monospaced())
                            .lineLimit(1)
                    }
                    Spacer()
                    Button("Approve") {
                        Task {
                            _ = await store.decide(approvalId: topApproval.id, decision: .allow, reason: "Approved in conversation view")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .controlSize(.small)

                    Button("Deny", role: .destructive) {
                        Task {
                            _ = await store.decide(approvalId: topApproval.id, decision: .deny, reason: "Denied in conversation view")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                }
                .padding(10)
                .background(.orange.opacity(0.14))
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(items) { item in
                            TranscriptItemRow(item: item)
                                .id(item.id)
                        }
                    }
                    .padding()
                }
                .onChange(of: items.count) { _, _ in
                    if let last = items.last {
                        withAnimation {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
            }

            Divider()

            HStack(spacing: 8) {
                TextField("向当前会话发送追问…", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                Button {
                    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    isSending = true
                    Task {
                        let ok = await store.sendMessage(conversationId: conversation.id, text: text)
                        if ok { draft = "" }
                        isSending = false
                    }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .disabled(isSending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(10)
            .background(.bar)
        }
        .navigationTitle(conversation.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await store.loadTranscript(conversationId: conversation.id)
            await store.subscribeTranscript(conversationId: conversation.id)
        }
        .onDisappear {
            Task {
                await store.unsubscribeTranscript(conversationId: conversation.id)
            }
        }
    }
}

struct TranscriptItemRow: View {
    let item: TranscriptItem

    var body: some View {
        switch item.kind {
        case .toolCall, .toolResult, .status:
            HStack(spacing: 6) {
                Image(systemName: activityIcon)
                    .font(.caption2)
                    .foregroundStyle(activityTint)
                Text(item.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            .padding(.trailing, 32)
        case .error:
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label("执行异常", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.red)
                    Text(item.text)
                        .font(.callout)
                        .textSelection(.enabled)
                    Text(item.timestamp, style: .time)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                Spacer(minLength: 40)
            }
        case .text:
            if item.role == .user {
                HStack {
                    Spacer(minLength: 44)
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(item.text)
                            .font(.callout)
                            .foregroundStyle(.white)
                            .textSelection(.enabled)
                        Text(item.timestamp, style: .time)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14))
                }
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(LocalizedStringKey(item.text))
                            .font(.callout)
                            .textSelection(.enabled)
                        Text(item.timestamp, style: .time)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
                    Spacer(minLength: 44)
                }
            }
        }
    }

    private var activityIcon: String {
        let name = (item.toolName ?? "").lowercased()
        if name.contains("read") || name.contains("view") || name.contains("outline") || name.contains("slice") {
            return "doc.text.magnifyingglass"
        }
        if name.contains("edit") || name.contains("write") || name.contains("apply_edits") {
            return "pencil.line"
        }
        if name.contains("command") || name.contains("checks") {
            return "terminal"
        }
        if name.contains("search") || name.contains("grep") || name.contains("find") {
            return "magnifyingglass"
        }
        return item.kind == .toolResult ? "checkmark.circle" : "wrench"
    }

    private var activityTint: Color {
        let name = (item.toolName ?? "").lowercased()
        if name.contains("edit") || name.contains("write") || name.contains("apply_edits") {
            return .orange
        }
        if name.contains("command") || name.contains("checks") {
            return .purple
        }
        return .blue
    }
}
