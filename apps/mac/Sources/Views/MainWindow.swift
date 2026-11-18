import SwiftUI

struct MainWindow: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var cluster: ClusterStore
    @EnvironmentObject var server: ServerController

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 280)
        } detail: {
            switch app.section {
            case .cluster: ClusterView()
            case .models: ModelsView()
            case .chat: ChatScreen()
            }
        }
        .tint(Palette.orchard)
        .sheet(isPresented: $app.showAddDevice) {
            AddDeviceSheet()
                .environmentObject(cluster)
                .environmentObject(app.pairing)
                .tint(Palette.orchard)
        }
        .overlay(alignment: .top) {
            if let text = cluster.announcement {
                Label(text, systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .padding(.vertical, 10)
                    .padding(.horizontal, 16)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(.separator.opacity(0.5)))
                    .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
                    .foregroundStyle(Palette.orchard)
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }
}

private struct Sidebar: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var cluster: ClusterStore
    @EnvironmentObject var server: ServerController

    var body: some View {
        List(selection: Binding(get: { app.section }, set: { if let s = $0 { app.section = s } })) {
            Label("Cluster", systemImage: "square.stack.3d.up").tag(AppModel.Section.cluster)
            ModelsSidebarLabel().tag(AppModel.Section.models)
            Label("Chat", systemImage: "bubble.left.and.text.bubble.right").tag(AppModel.Section.chat)

            Section("Devices") {
                SidebarDevice(name: app.macName, kind: "Mac", color: Palette.orchard, detail: "This Mac", online: true)
                ForEach(cluster.devices) { d in
                    let st = cluster.states[d.id]
                    SidebarDevice(name: d.name, kind: d.kind,
                                  color: Palette.color(for: d.id, in: cluster.devices),
                                  detail: linkText(st), online: st?.isOnline == true)
                        .contextMenu {
                            Button("Remove \(d.name)", role: .destructive) { cluster.remove(d) }
                        }
                }
                Button {
                    app.showAddDevice = true
                } label: {
                    Label("Add Device…", systemImage: "plus.circle")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            ServerStatusCard(chat: app.chat)
                .padding(10)
        }
    }

    private func linkText(_ st: DeviceState?) -> String {
        guard let st, let link = st.link else { return "Offline" }
        let ms = st.rttMs.map { String(format: " · %.0f ms", $0) } ?? ""
        return (link == .usb ? "USB-C" : "Wi-Fi") + ms
    }
}

private struct SidebarDevice: View {
    var name: String
    var kind: String
    var color: Color
    var detail: String
    var online: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: Palette.symbol(for: kind))
                .foregroundStyle(online ? color : .secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .opacity(online ? 1 : 0.6)
    }
}

/// Compact server status at the bottom of the sidebar.
struct ServerStatusCard: View {
    @EnvironmentObject var server: ServerController
    @ObservedObject var chat: ChatModel

    var body: some View {
        HStack(spacing: 10) {
            StatusDot(state: server.state)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var title: String {
        switch server.state {
        case .stopped: return "Not running"
        case .starting: return "Starting…"
        case .running: return server.model?.name ?? "Running"
        case .failed: return "Stopped with an error"
        }
    }

    private var subtitle: String {
        switch server.state {
        case .running:
            if let t = chat.lastTokensPerSecond { return String(format: "%.1f tok/s · port %d", t, server.port) }
            return "API on port \(server.port)"
        case .starting(let s): return s
        case .failed(let e): return e
        case .stopped: return "Choose a model to start"
        }
    }
}

struct StatusDot: View {
    var state: ServerController.State
    @State private var pulse = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .overlay(Circle().stroke(color.opacity(0.5), lineWidth: 6).scaleEffect(pulse ? 1.8 : 1).opacity(pulse ? 0 : 0.6))
            .onAppear { pulse = animate }
            .onChange(of: animate) { _, v in pulse = v }
            .animation(animate ? .easeOut(duration: 1.2).repeatForever(autoreverses: false) : .default, value: pulse)
    }

    private var animate: Bool { if case .starting = state { return true }; return state == .running }

    private var color: Color {
        switch state {
        case .running: return Palette.orchard
        case .starting: return .orange
        case .failed: return .red
        case .stopped: return .secondary
        }
    }
}

struct ChatScreen: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var server: ServerController

    var body: some View {
        ChatScreenBody(chat: app.chat)
    }
}

private struct ChatScreenBody: View {
    @EnvironmentObject var server: ServerController
    @ObservedObject var chat: ChatModel
    @AppStorage("orchard.showChatSettings") private var showSettings = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ChatView(model: chat, isAvailable: server.isRunning,
                 unavailableTitle: "No model running",
                 unavailableMessage: "Start a model in Cluster. Your iPhone and iPad can chat with it too.",
                 subtitle: server.model.map { m in
                     let n = (server.plan?.workers.count ?? 0) + 1
                     return "\(m.name) on \(n) device\(n == 1 ? "" : "s"). Nothing leaves your network."
                 })
            .navigationTitle("Chat")
            .navigationSubtitle(chat.settings.systemPrompt.isEmpty ? "" : (PromptPreset.all.first { $0.prompt == chat.settings.systemPrompt }?.name ?? "Custom instructions"))
            .inspector(isPresented: $showSettings) {
                ChatSettingsForm(settings: $chat.settings)
                    .environment(\.colorScheme, scheme)
                    .inspectorColumnWidth(min: 300, ideal: 340, max: 420)
            }
            .toolbar {
                ToolbarItemGroup {
                    Button { chat.clear() } label: { Label("New Chat", systemImage: "square.and.pencil") }
                        .disabled(chat.messages.isEmpty)
                    Button { showSettings.toggle() } label: { Label("Chat Settings", systemImage: "slider.horizontal.3") }
                        .help("System prompt, temperature and more")
                }
            }
    }
}

private struct ModelsSidebarLabel: View {
    @EnvironmentObject var downloads: DownloadManager
    var body: some View {
        Label("Models", systemImage: "shippingbox")
            .badge(downloads.active.count)
    }
}
