import SwiftUI
import WatchKit
import AntigravityRemoteShared

struct WatchConversationsView: View {
    @Bindable var store: ApprovalStore
    var connectivity: WatchConnectivityClient

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Circle()
                            .fill(connectivity.transportMode == .offline ? .red : .green)
                            .frame(width: 8, height: 8)
                        Text(store.hostName.isEmpty ? "未连接" : store.hostName)
                            .font(.caption.bold())
                            .lineLimit(1)
                        Spacer()
                        Text(connectivity.transportMode.rawValue)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                if store.conversations.isEmpty {
                    Text("暂无活跃会话")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.conversations.prefix(8)) { conv in
                        NavigationLink {
                            WatchQuickReplyView(conversation: conv, connectivity: connectivity)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(conv.title)
                                        .font(.caption.bold())
                                        .lineLimit(1)
                                    Spacer()
                                    if conv.runState == .running {
                                        Circle().fill(.blue).frame(width: 6, height: 6)
                                    }
                                }
                                if let preview = conv.lastMessagePreview, !preview.isEmpty {
                                    Text(preview)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("会话")
        }
    }
}

struct WatchQuickReplyView: View {
    let conversation: ConversationSummary
    var connectivity: WatchConnectivityClient
    @State private var dictatedText = ""
    @State private var isSending = false
    @State private var statusText: String?

    private let presets = ["继续", "查看报错并修复", "总结当前进度"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(conversation.title)
                    .font(.caption.bold())
                    .lineLimit(2)

                TextField("语音或输入追问…", text: $dictatedText)
                    .onSubmit {
                        send(dictatedText)
                    }

                if !dictatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("发送追问") {
                        send(dictatedText)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isSending)
                }

                ForEach(presets, id: \.self) { phrase in
                    Button(phrase) {
                        send(phrase)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isSending)
                }

                if let statusText {
                    Text(statusText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle("追问")
    }

    private func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        isSending = true
        statusText = nil
        Task {
            let ok = await connectivity.sendMessageWithFallback(conversationId: conversation.id, text: text)
            WKInterfaceDevice.current().play(ok ? .success : .failure)
            statusText = ok ? "已发送" : "发送失败"
            if ok { dictatedText = "" }
            isSending = false
        }
    }
}
