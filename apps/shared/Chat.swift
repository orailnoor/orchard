import Foundation
import SwiftUI

// MARK: - Model

struct ChatMessage: Identifiable, Equatable {
    enum Role: String { case user, assistant }
    let id = UUID()
    var role: Role
    var text: String
    var reasoning: String = ""
    var stats: String?
    var failed = false
}

/// Streams chat completions from the Mac's llama-server (OpenAI API).
@MainActor
final class ChatModel: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var draft = ""
    @Published private(set) var isStreaming = false
    @Published var lastTokensPerSecond: Double?
    @Published var settings = ChatSettings.load() {
        didSet { settings.save() }
    }

    /// Where to send requests; nil = no server reachable yet.
    var baseURL: @MainActor () -> URL?
    private var task: Task<Void, Never>?

    init(baseURL: @escaping @MainActor () -> URL?) {
        self.baseURL = baseURL
    }

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isStreaming, baseURL() != nil else { return }
        draft = ""
        messages.append(ChatMessage(role: .user, text: text))
        reply()
    }

    /// Answers the last user message again (drops the previous reply).
    func regenerate() {
        guard !isStreaming, baseURL() != nil else { return }
        if messages.last?.role == .assistant { messages.removeLast() }
        guard messages.last?.role == .user else { return }
        reply()
    }

    private func reply() {
        guard let base = baseURL() else { return }
        var history: [[String: String]] = []
        let system = settings.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !system.isEmpty { history.append(["role": "system", "content": system]) }
        history += messages.filter { !$0.failed }.map { ["role": $0.role.rawValue, "content": $0.text] }
        messages.append(ChatMessage(role: .assistant, text: ""))
        isStreaming = true
        let fields = settings.requestFields
        task = Task { await stream(base: base, history: history, fields: fields) }
    }

    func stop() { task?.cancel() }

    func clear() {
        stop()
        messages.removeAll()
    }

    private func stream(base: URL, history: [[String: String]], fields: [String: Any]) async {
        defer { isStreaming = false }
        var req = URLRequest(url: base.appendingPathComponent("v1/chat/completions"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 600
        var body: [String: Any] = [
            "messages": history, "stream": true,
            "stream_options": ["include_usage": true],
            "timings_per_token": false,
        ]
        body.merge(fields) { _, new in new }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let started = Date()
        var firstToken: Date?
        var count = 0
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: req)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "Server returned \(http.statusCode)"])
            }
            for try await line in bytes.lines {
                if Task.isCancelled { break }
                guard line.hasPrefix("data: ") else { continue }
                let payload = line.dropFirst(6)
                if payload == "[DONE]" { break }
                guard let json = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { continue }
                if let choices = json["choices"] as? [[String: Any]], let delta = choices.first?["delta"] as? [String: Any] {
                    if let r = delta["reasoning_content"] as? String, !r.isEmpty {
                        appendToLast(reasoning: r)
                    }
                    if let c = delta["content"] as? String, !c.isEmpty {
                        if firstToken == nil { firstToken = Date() }
                        count += 1
                        appendToLast(text: c)
                    }
                }
                if let t = json["timings"] as? [String: Any], let tps = t["predicted_per_second"] as? Double {
                    let n = t["predicted_n"] as? Int ?? count
                    lastTokensPerSecond = tps
                    setLastStats(String(format: "%.1f tok/s · %d tokens", tps, n))
                }
            }
            if lastStatsMissing, count > 0 {
                let secs = Date().timeIntervalSince(firstToken ?? started)
                let tps = secs > 0 ? Double(count) / secs : 0
                lastTokensPerSecond = tps
                setLastStats(String(format: "%.1f tok/s · %d tokens", tps, count))
            }
        } catch is CancellationError {
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            if let i = messages.indices.last {
                messages[i].failed = true
                if messages[i].text.isEmpty { messages[i].text = error.localizedDescription }
            }
        }
    }

    private var lastStatsMissing: Bool { messages.last?.stats == nil }

    private func appendToLast(text: String = "", reasoning: String = "") {
        guard let i = messages.indices.last else { return }
        messages[i].text += text
        messages[i].reasoning += reasoning
    }

    private func setLastStats(_ s: String) {
        guard let i = messages.indices.last else { return }
        messages[i].stats = s
    }
}

// MARK: - Views

struct ChatView: View {
    @ObservedObject var model: ChatModel
    var isAvailable: Bool
    var unavailableTitle = "No model running"
    var unavailableMessage = "Start a model on your Mac to chat."
    var subtitle: String?

    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if model.messages.isEmpty {
                emptyState
            } else {
                messageList
            }
            inputBar
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: isAvailable ? "sparkles" : "bolt.horizontal.circle")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(isAvailable ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .symbolEffect(.pulse, isActive: isAvailable)
            Text(isAvailable ? "Ask anything" : unavailableTitle)
                .font(.title2.weight(.semibold))
            Text(isAvailable ? (subtitle ?? "Runs on your own devices. Nothing leaves your network.") : unavailableMessage)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding()
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(model.messages) { msg in
                        let isLast = msg.id == model.messages.last?.id
                        MessageRow(message: msg, streaming: model.isStreaming && isLast,
                                   onRegenerate: isLast && msg.role == .assistant && !model.isStreaming ? { model.regenerate() } : nil)
                            .id(msg.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: model.messages.last?.text) { _, _ in
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField(isAvailable ? "Message" : "Waiting for a model…", text: $model.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .focused($focused)
                .disabled(!isAvailable)
                .onSubmit { model.send() }
                .padding(.vertical, 10)
                .padding(.horizontal, 14)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.separator.opacity(0.6)))
            Button {
                model.isStreaming ? model.stop() : model.send()
            } label: {
                Image(systemName: model.isStreaming ? "stop.fill" : "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .frame(width: 34, height: 34)
                    .background(sendEnabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), in: Circle())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(!sendEnabled)
            .keyboardShortcut(.return, modifiers: .command)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: 792)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private var sendEnabled: Bool {
        isAvailable && (model.isStreaming || !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

private struct MessageRow: View {
    let message: ChatMessage
    let streaming: Bool
    var onRegenerate: (() -> Void)?
    @State private var showReasoning = false
    @State private var copied = false

    var body: some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 60)
                Text(message.text)
                    .textSelection(.enabled)
                    .contextMenu { Button("Copy") { Clipboard.copy(message.text) } }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 14)
                    .foregroundStyle(.white)
                    .background(.tint, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if !message.reasoning.isEmpty {
                    DisclosureGroup(isExpanded: $showReasoning) {
                        Text(message.reasoning)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .padding(.top, 4)
                    } label: {
                        Label(streaming && message.text.isEmpty ? "Thinking…" : "Thought process", systemImage: "brain")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
                if message.text.isEmpty && streaming && message.reasoning.isEmpty {
                    TypingDots()
                } else {
                    Text(Self.render(message.text))
                        .textSelection(.enabled)
                        .foregroundStyle(message.failed ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                        .lineSpacing(3)
                }
                if !streaming && !message.text.isEmpty {
                    HStack(spacing: 14) {
                        Button {
                            Clipboard.copy(message.text)
                            copied = true
                            Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                        } label: {
                            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        if let onRegenerate {
                            Button(action: onRegenerate) { Label("Regenerate", systemImage: "arrow.clockwise") }
                        }
                        if let stats = message.stats {
                            Label(stats, systemImage: "speedometer").monospacedDigit()
                        }
                    }
                    .buttonStyle(.plain)
                    .labelStyle(.titleAndIcon)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contextMenu {
                Button("Copy") { Clipboard.copy(message.text) }
                if let onRegenerate { Button("Regenerate", action: onRegenerate) }
            }
        }
    }

    static func render(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

private struct TypingDots: View {
    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate * 5
            HStack(spacing: 5) {
                ForEach(0..<3) { i in
                    Circle()
                        .frame(width: 7, height: 7)
                        .opacity(0.25 + 0.75 * max(0, sin(t - Double(i) * 0.8)))
                }
            }
            .foregroundStyle(.secondary)
        }
    }
}
