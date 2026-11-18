import SwiftUI

/// How the model answers: system prompt and sampling. Saved per device and
/// sent with every request (llama-server's OpenAI API takes all of these).
struct ChatSettings: Codable, Equatable {
    var systemPrompt = ""
    var temperature = 0.7
    var topP = 0.95
    var topK = 40
    var minP = 0.05
    var repeatPenalty = 1.0
    var maxTokens = 2048
    /// Qwen3-style models think before answering; off = faster replies.
    var thinking = true

    static let defaults = ChatSettings()
    private static let key = "orchard.chatSettings"

    static func load() -> ChatSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(ChatSettings.self, from: data) else { return ChatSettings() }
        return s
    }

    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    /// Request fields for /v1/chat/completions.
    var requestFields: [String: Any] {
        [
            "temperature": temperature,
            "top_p": topP,
            "top_k": topK,
            "min_p": minP,
            "repeat_penalty": repeatPenalty,
            "max_tokens": maxTokens,
            "chat_template_kwargs": ["enable_thinking": thinking],
        ]
    }
}

struct PromptPreset: Identifiable, Hashable {
    let name: String
    let symbol: String
    let prompt: String
    var id: String { name }

    static let all: [PromptPreset] = [
        PromptPreset(name: "None", symbol: "circle.dashed", prompt: ""),
        PromptPreset(name: "Concise", symbol: "text.alignleft",
                     prompt: "You are a helpful assistant. Answer briefly and directly. Use short paragraphs or bullet points. Don't repeat the question."),
        PromptPreset(name: "Coder", symbol: "chevron.left.forwardslash.chevron.right",
                     prompt: "You are an expert software engineer. Give correct, idiomatic code with brief explanations. When editing code, return the complete updated code. Point out bugs and edge cases."),
        PromptPreset(name: "Writer", symbol: "pencil",
                     prompt: "You are a skilled editor. Improve clarity and flow while keeping the author's voice and meaning. Return the revised text first, then a short list of what changed."),
        PromptPreset(name: "Translator", symbol: "character.bubble",
                     prompt: "You are a translator. Translate the user's text into English (or into the language they ask for). Keep tone, names and formatting. Return only the translation."),
        PromptPreset(name: "Tutor", symbol: "book",
                     prompt: "You are a patient tutor. Explain step by step with simple examples, check understanding, and avoid jargon unless you define it."),
    ]
}

/// Settings used by the Mac inspector (cards) and the iPhone/iPad sheet (Form).
struct ChatSettingsForm: View {
    @Binding var settings: ChatSettings

    var body: some View {
        #if os(macOS)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                card("System prompt", footer: "Sent at the start of every chat. Changes apply to the next message.") { promptEditor }
                card("Thinking") { thinkingToggle }
                card("Sampling") { samplingSliders }
                card("Length") { lengthSlider }
                resetButton.frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(16)
        }
        #else
        Form {
            Section {
                promptEditor
            } header: { Text("System prompt") } footer: { Text("Sent at the start of every chat. Changes apply to the next message.") }
            Section { thinkingToggle }
            Section { samplingSliders } header: { Text("Sampling") }
            Section { lengthSlider } header: { Text("Length") }
            Section { resetButton }
        }
        #endif
    }

    #if os(macOS)
    private func card<C: View>(_ title: String, footer: String? = nil, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            VStack(alignment: .leading, spacing: 14) { content() }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator.opacity(0.5)))
            if let footer { Text(footer).font(.caption).foregroundStyle(.secondary) }
        }
    }
    #endif

    private var promptEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            FlowChips(presets: PromptPreset.all, selected: settings.systemPrompt) { settings.systemPrompt = $0.prompt }
            TextField("Instructions the model follows in every chat", text: $settings.systemPrompt, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(4...12)
                .padding(10)
                .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator.opacity(0.6)))
        }
    }

    private var thinkingToggle: some View {
        Toggle(isOn: $settings.thinking) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Think before answering")
                Text("For models with a thinking mode (Qwen3 and similar). Off is faster.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.switch)
    }

    @ViewBuilder private var samplingSliders: some View {
        ValueSlider(title: "Temperature", value: $settings.temperature, range: 0...2, step: 0.05, format: "%.2f",
                    hint: "Lower is focused and repeatable; higher is more varied.")
        ValueSlider(title: "Top P", value: $settings.topP, range: 0.05...1, step: 0.05, format: "%.2f",
                    hint: "Sample only from the likeliest tokens that add up to this share.")
        ValueSlider(title: "Min P", value: $settings.minP, range: 0...0.5, step: 0.01, format: "%.2f",
                    hint: "Drop tokens much less likely than the best one.")
        ValueSlider(title: "Top K", value: Binding(get: { Double(settings.topK) }, set: { settings.topK = Int($0) }),
                    range: 0...200, step: 5, format: "%.0f", hint: "0 turns it off.")
        ValueSlider(title: "Repeat penalty", value: $settings.repeatPenalty, range: 1...1.5, step: 0.01, format: "%.2f",
                    hint: "Above 1 discourages repeating the same words.")
    }

    private var lengthSlider: some View {
        ValueSlider(title: "Max reply length", value: Binding(get: { Double(settings.maxTokens) }, set: { settings.maxTokens = Int($0) }),
                    range: 128...8192, step: 128, format: "%.0f tokens",
                    hint: "Includes thinking tokens. Long replies on a cluster take a while: about 3–60 tokens per second depending on the model.")
    }

    private var resetButton: some View {
        Button("Reset to Defaults") {
            let prompt = settings.systemPrompt
            settings = .defaults
            settings.systemPrompt = prompt
        }
        .disabled(settings == {
            var d = ChatSettings.defaults; d.systemPrompt = settings.systemPrompt; return d
        }())
    }
}

/// Preset chips that wrap onto new lines.
private struct FlowChips: View {
    let presets: [PromptPreset]
    let selected: String
    let pick: (PromptPreset) -> Void

    var body: some View {
        Flow(spacing: 6) {
            ForEach(presets) { p in
                let on = selected == p.prompt
                Button { pick(p) } label: {
                    Text(p.name)
                        .font(.callout.weight(.medium))
                        .padding(.vertical, 5)
                        .padding(.horizontal, 10)
                        .background(on ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.quaternary.opacity(0.6)), in: Capsule())
                        .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Minimal wrapping layout.
private struct Flow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > width, x > 0 { x = 0; y += row + spacing; row = 0 }
            x += s.width + spacing
            row = max(row, s.height)
        }
        return CGSize(width: width, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += row + spacing; row = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            row = max(row, s.height)
        }
    }
}

private struct ValueSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: String
    var hint: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: format, value))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, step: step) { EmptyView() }
                .labelsHidden()
                .frame(maxWidth: .infinity)
            if let hint {
                Text(hint).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

enum Clipboard {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}
