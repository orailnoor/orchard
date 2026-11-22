import SwiftUI

struct ClusterView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var cluster: ClusterStore
    @EnvironmentObject var server: ServerController
    @EnvironmentObject var library: ModelLibrary

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ModelCard()
                if let plan = app.plan, library.selected != nil {
                    SplitCard(plan: plan)
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Devices").font(.title3.weight(.semibold))
                        Spacer()
                        Button {
                            app.showAddDevice = true
                        } label: {
                            Label("Add Device", systemImage: "plus")
                        }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 14)], spacing: 14) {
                        MacCard()
                        ForEach(cluster.devices) { d in
                            WorkerCard(device: d)
                        }
                        AddDeviceTile()
                    }
                }
                if case .failed = server.state { LogView() }
            }
            .padding(24)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Cluster")
    }
}

// MARK: - Model

private struct ModelCard: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var server: ServerController
    @EnvironmentObject var library: ModelLibrary

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(LinearGradient(colors: [Palette.orchard, .mint], startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: "brain.head.profile")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(.white)
                }
                .frame(width: 52, height: 52)

                VStack(alignment: .leading, spacing: 4) {
                    modelMenu
                    if let m = shownModel {
                        Text("\(m.quantization) · \(formatBytes(m.fileBytes)) · \(m.layerCount) layers · \(m.architecture)")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                runButton
            }

            if !server.isRunning && !server.isBusy {
                HStack(spacing: 18) {
                    Picker("Context", selection: $server.options.context) {
                        Text("2K").tag(2048)
                        Text("4K").tag(4096)
                        Text("8K").tag(8192)
                        Text("16K").tag(16384)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                    Toggle("Fast edits (n-gram)", isOn: $server.options.speculative)
                        .help("Speculative decoding: drafts tokens from text already in the chat. Big speed-ups for code edits and rewrites.")
                    Toggle("Compact cache", isOn: $server.options.quantizedKV)
                        .help("Stores the context cache in 8 bits, halving its memory.")
                    Spacer()
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .fixedSize()
            }

            statusLine
        }
        .padding(20)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.separator.opacity(0.5)))
    }

    private var shownModel: GGUFInfo? { (server.isRunning || server.isBusy) ? server.model : library.selected }

    private var modelMenu: some View {
        Menu {
            ForEach(library.models, id: \.url) { m in
                Button {
                    library.selectedPath = m.url.path
                } label: {
                    Text("\(m.name)  ·  \(m.quantization), \(formatBytes(m.fileBytes))")
                }
            }
            if !library.models.isEmpty { Divider() }
            Button("Add Model Folder…") { library.addFolder() }
            Button("Show in Finder") { library.reveal() }
            Button("Rescan") { library.refresh() }
        } label: {
            Text(shownModel?.name ?? "Choose a model")
                .font(.title2.weight(.semibold))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(server.isRunning || server.isBusy)
    }

    @ViewBuilder private var runButton: some View {
        switch server.state {
        case .running, .starting:
            Button(role: .destructive) { server.stop() } label: {
                Label("Stop", systemImage: "stop.fill").frame(minWidth: 90)
            }
            .controlSize(.large)
        default:
            Button { app.run() } label: {
                Label("Start", systemImage: "play.fill").frame(minWidth: 90)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!(app.plan?.fits ?? false))
            .keyboardShortcut("r", modifiers: .command)
        }
    }

    private var apiURL: String {
        let host = ProcessInfo.processInfo.hostName
        return "http://\(host.hasSuffix(".local") ? host : host + ".local"):\(server.port)/v1"
    }

    @ViewBuilder private var statusLine: some View {
        switch server.state {
        case .starting(let stage):
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(stage).foregroundStyle(.secondary)
                if let t = server.startedAt {
                    Text(t, style: .timer).monospacedDigit().foregroundStyle(.tertiary)
                }
            }
            .font(.callout)
        case .running:
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.orchard)
                Text(verbatim: "Serving the OpenAI API at \(apiURL)")
                    .textSelection(.enabled)
                Spacer()
                Button("Open Chat") { app.section = .chat }
            }
            .font(.callout)
        case .failed(let e):
            Label(e, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.callout)
        case .stopped:
            if library.models.isEmpty {
                Label("No GGUF models found. Add a folder with models from the menu above.", systemImage: "tray")
                    .foregroundStyle(.secondary).font(.callout)
            }
        }
    }
}

// MARK: - Split

private struct SplitCard: View {
    @EnvironmentObject var cluster: ClusterStore
    let plan: Plan

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("How the model is split").font(.headline)
                Spacer()
                if plan.fits {
                    Text(summary).font(.callout).foregroundStyle(.secondary)
                } else {
                    Label("Needs \(formatBytes(plan.shortfallBytes)) more. Add a device or pick a smaller model.", systemImage: "exclamationmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            }
            GeometryReader { geo in
                HStack(spacing: 3) {
                    ForEach(used) { s in
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Palette.color(for: s.id, in: cluster.devices).gradient)
                            .frame(width: max(8, geo.size.width * CGFloat(s.layers) / CGFloat(totalLayers)))
                            .overlay(alignment: .leading) {
                                Text("\(s.layers)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.leading, 8)
                                    .opacity(geo.size.width * CGFloat(s.layers) / CGFloat(totalLayers) > 30 ? 1 : 0)
                            }
                    }
                    if plan.missingLayers > 0 {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                            .foregroundStyle(.orange)
                            .overlay(Text("\(plan.missingLayers) more").font(.caption.weight(.semibold)).foregroundStyle(.orange))
                            .frame(width: max(40, geo.size.width * CGFloat(plan.missingLayers) / CGFloat(totalLayers)))
                    }
                }
            }
            .frame(height: 28)
            .animation(.smooth, value: plan)

            HStack(spacing: 18) {
                ForEach(used) { s in
                    HStack(spacing: 6) {
                        Circle().fill(Palette.color(for: s.id, in: cluster.devices)).frame(width: 8, height: 8)
                        Text(s.device.name).lineLimit(1)
                        Text("\(s.layers) layers · \(formatBytes(s.bytes))").foregroundStyle(.secondary)
                        if s.device.link != .local {
                            Image(systemName: s.device.link == .usb ? "cable.connector" : "wifi").foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                }
            }
        }
        .padding(18)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var used: [PlanShare] { plan.shares.filter { $0.layers > 0 } }
    private var totalLayers: Int { max(1, plan.shares.reduce(0) { $0 + $1.layers } + plan.missingLayers) }

    private var summary: String {
        let n = used.count
        if n == 1 { return "Fits on this Mac alone: fastest" }
        let wifi = used.contains { $0.device.link == .wifi }
        return "\(n) devices · \(wifi ? "Wi-Fi" : "USB-C")\(wifi && used.contains { $0.device.link == .usb } ? " + USB-C" : "")"
    }
}

// MARK: - Device cards

private struct DeviceCardShell<Content: View>: View {
    var highlighted = false
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(highlighted ? AnyShapeStyle(Palette.orchard.opacity(0.6)) : AnyShapeStyle(.separator.opacity(0.5)), lineWidth: highlighted ? 1.5 : 1))
    }
}

private struct MacCard: View {
    @EnvironmentObject var app: AppModel
    // Observed so the card follows plan changes (devices, model, options).
    @EnvironmentObject var cluster: ClusterStore
    @EnvironmentObject var server: ServerController
    @EnvironmentObject var library: ModelLibrary

    var body: some View {
        DeviceCardShell(highlighted: true) {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(symbol: "laptopcomputer", color: Palette.orchard, title: app.macName, subtitle: "Master · \(app.chip)")
                Label("This Mac", systemImage: "checkmark.seal.fill")
                    .font(.caption.weight(.medium))
                    .padding(.vertical, 4)
                    .padding(.horizontal, 8)
                    .background(.quaternary.opacity(0.6), in: Capsule())
                Spacer(minLength: 0)
                MemoryBar(used: share?.bytes ?? 0, total: app.macBudget, color: Palette.orchard)
                HStack {
                    Text(share.map { "\($0.layers) layers + output" } ?? "Holds the output layer")
                    Spacer()
                    Text("\(formatBytes(app.macBudget)) free")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var share: PlanShare? { app.plan?.shares.first { $0.device.link == .local } }
}

private struct WorkerCard: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var cluster: ClusterStore
    @EnvironmentObject var server: ServerController
    @EnvironmentObject var library: ModelLibrary
    let device: SavedDevice

    var body: some View {
        let st = cluster.states[device.id]
        let color = Palette.color(for: device.id, in: cluster.devices)
        DeviceCardShell(highlighted: share != nil && server.isRunning) {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(symbol: Palette.symbol(for: device.kind), color: st?.isOnline == true ? color : .secondary,
                           title: device.name, subtitle: st?.status.map { String(format: "%.0f GB/s memory", $0.bandwidthGBs) } ?? device.kind)
                LinkPill(state: st)
                Spacer(minLength: 0)
                if let status = st?.status, st?.isOnline == true {
                    MemoryBar(used: usedBytes(status), total: Int64(status.budgetMB) << 20, color: color)
                    if let note = linkNote(st) {
                        Label(note, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    HStack {
                        Text(caption(status))
                        Spacer()
                        Text("\(formatBytes(Int64(status.budgetMB) << 20)) free")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else {
                    Text("Open Orchard on \(device.name) and keep it on the same Wi-Fi, or plug it in with USB-C.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .contextMenu {
            Button("Remove \(device.name)", role: .destructive) { cluster.remove(device) }
        }
    }

    private var share: PlanShare? { app.plan?.shares.first { $0.device.id == device.id && $0.layers > 0 } }

    private func usedBytes(_ s: WorkerStatus) -> Int64 {
        if s.peer != nil { return Int64(max(0, s.footprintMB - 150)) << 20 }
        return share?.bytes ?? 0
    }

    /// The running server keeps the link it started with; say so when a
    /// faster one has appeared since.
    private func linkNote(_ st: DeviceState?) -> String? {
        guard server.isRunning || server.isBusy, let running = share?.device.link,
              running == .wifi, st?.link == .usb else { return nil }
        return "Running over Wi-Fi. Stop and Start to use USB-C."
    }

    private func caption(_ s: WorkerStatus) -> String {
        if s.peer != nil {
            let via = share?.device.link == .usb ? " over USB-C" : share?.device.link == .wifi ? " over Wi-Fi" : ""
            return "Running \(share?.layers ?? 0) layers\(via)"
        }
        if let share { return "Will hold \(share.layers) layers" }
        return "Not needed"
    }
}

private struct CardHeader: View {
    var symbol: String
    var color: Color
    var title: String
    var subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(color)
                .frame(width: 40, height: 40)
                .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

private struct LinkPill: View {
    var state: DeviceState?

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            Text(text)
        }
        .font(.caption.weight(.medium))
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .foregroundStyle(state?.isOnline == true ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        .background(.quaternary.opacity(0.6), in: Capsule())
    }

    private var symbol: String {
        switch state?.link {
        case .usb: return "cable.connector"
        case .wifi: return "wifi"
        default: return "wifi.slash"
        }
    }

    private var text: String {
        guard let s = state, let link = s.link else { return "Offline" }
        let ms = s.rttMs.map { String(format: "%.0f ms", $0) } ?? ""
        return (link == .usb ? "USB-C " : "Wi-Fi ") + ms
    }
}

private struct MemoryBar: View {
    var used: Int64
    var total: Int64
    var color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(color.gradient)
                    .frame(width: total > 0 ? geo.size.width * min(1, CGFloat(used) / CGFloat(total)) : 0)
            }
        }
        .frame(height: 8)
        .animation(.smooth, value: used)
    }
}

private struct AddDeviceTile: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var cluster: ClusterStore
    @State private var hover = false

    var body: some View {
        Button {
            app.showAddDevice = true
        } label: {
            VStack(spacing: 10) {
                Image(systemName: "plus")
                    .font(.system(size: 22, weight: .medium))
                    .frame(width: 44, height: 44)
                    .background(.quaternary.opacity(0.6), in: Circle())
                Text("Add iPhone or iPad").font(.headline)
                Text(cluster.nearby.isEmpty ? "Wi-Fi or USB-C" : "\(cluster.nearby.count) nearby")
                    .font(.caption)
                    .contentTransition(.identity)
                    .animation(nil, value: cluster.nearby.count)
                    .foregroundStyle(cluster.nearby.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(Palette.orchard))
            }
            .frame(maxWidth: .infinity, minHeight: 150)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .foregroundStyle(hover ? AnyShapeStyle(Palette.orchard) : AnyShapeStyle(.separator)))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

private struct LogView: View {
    @EnvironmentObject var server: ServerController

    var body: some View {
        DisclosureGroup("Server log") {
            ScrollView {
                Text(server.log.suffix(120).joined(separator: "\n"))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 220)
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
