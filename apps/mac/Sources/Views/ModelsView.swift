import SwiftUI

struct ModelsView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var library: ModelLibrary
    @EnvironmentObject var downloads: DownloadManager
    @EnvironmentObject var cluster: ClusterStore

    enum Tab: String, CaseIterable { case mine = "My Models", browse = "Browse", hub = "Hugging Face" }
    @State private var tab: Tab = .mine

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if !downloads.items.isEmpty { DownloadsCard() }
                switch tab {
                case .mine: MyModels()
                case .browse: BrowseGrid(models: Catalog.models)
                case .hub: HubSearch()
                }
            }
            .padding(24)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Models")
        .onAppear {
            if library.models.isEmpty { tab = .browse }
            #if DEBUG
            if let t = ProcessInfo.processInfo.environment["ORCHARD_MODELS_TAB"], let v = Tab.allCases.first(where: { "\($0)" == t }) { tab = v }
            #endif
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            Picker("", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 360)
            Spacer()
            let n = cluster.planDevices.count + 1
            Label("\(formatBytes(app.totalBudget)) free across \(n) device\(n == 1 ? "" : "s")", systemImage: "square.stack.3d.up")
                .font(.callout)
                .foregroundStyle(.secondary)
                .help("What the planner can fill on this Mac and the devices online now.")
        }
    }
}

// MARK: - Fit badge

struct FitBadge: View {
    @EnvironmentObject var app: AppModel
    let bytes: Int64

    var body: some View {
        let n = app.devicesNeeded(forBytes: bytes)
        Label(text(n), systemImage: symbol(n))
            .font(.caption.weight(.medium))
            .padding(.vertical, 3)
            .padding(.horizontal, 8)
            .foregroundStyle(color(n))
            .background(color(n).opacity(0.12), in: Capsule())
            .help("Estimate from the file size and the free memory on your devices now.")
    }

    private func text(_ n: Int?) -> String {
        switch n {
        case 1: return "Runs on this Mac"
        case let n?: return "Mac + \(n - 1) device\(n == 2 ? "" : "s")"
        case nil: return "Needs more devices"
        }
    }
    private func symbol(_ n: Int?) -> String {
        switch n {
        case 1: return "laptopcomputer"
        case .some: return "square.stack.3d.up"
        case nil: return "exclamationmark.circle"
        }
    }
    private func color(_ n: Int?) -> Color {
        switch n {
        case 1: return Palette.orchard
        case .some: return .blue
        case nil: return .orange
        }
    }
}

// MARK: - My models

private struct MyModels: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var library: ModelLibrary
    @EnvironmentObject var server: ServerController
    @State private var confirmDelete: GGUFInfo?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(library.models.count) model\(library.models.count == 1 ? "" : "s") in \(library.folders.map(\.lastPathComponent).joined(separator: ", "))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Add Folder…") { library.addFolder() }
                Button("Show in Finder") { library.reveal() }
            }
            if library.models.isEmpty {
                ContentUnavailableView("No models yet", systemImage: "shippingbox",
                                       description: Text("Download one from Browse or Hugging Face, or add a folder with GGUF files."))
                    .frame(minHeight: 260)
            }
            ForEach(library.models, id: \.url) { m in
                let running = server.model?.url == m.url && (server.isRunning || server.isBusy)
                HStack(spacing: 14) {
                    ModelIcon(name: m.name)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(m.name).font(.headline)
                            if running { Text("Running").font(.caption.weight(.semibold)).foregroundStyle(Palette.orchard) }
                        }
                        Text("\(m.quantization) · \(formatBytes(m.fileBytes)) · \(m.layerCount) layers · \(m.architecture) · \(m.url.lastPathComponent)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    FitBadge(bytes: m.fileBytes)
                    Button(library.selectedPath == m.url.path ? "Selected" : "Use") {
                        library.selectedPath = m.url.path
                        app.section = .cluster
                    }
                    .disabled(server.isRunning || server.isBusy)
                    Menu {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([m.url]) }
                        Divider()
                        Button("Move to Trash…", role: .destructive) { confirmDelete = m }
                            .disabled(running)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                .padding(14)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
        }
        .alert("Move \(confirmDelete?.name ?? "") to the Trash?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Move to Trash", role: .destructive) {
                if let m = confirmDelete {
                    do { try library.trash(m) } catch { self.error = error.localizedDescription }
                }
                confirmDelete = nil
            }
            Button("Cancel", role: .cancel) { confirmDelete = nil }
        } message: {
            Text("\(formatBytes(confirmDelete?.fileBytes ?? 0)) will be freed once you empty the Trash. You can put it back from the Trash until then.")
        }
    }
}

// MARK: - Browse

private struct BrowseGrid: View {
    let models: [RemoteModel]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Picked for Apple devices: from small enough for this Mac alone to ones that need your iPhone and iPad too.")
                .font(.callout)
                .foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14)], spacing: 14) {
                ForEach(models) { RemoteCard(model: $0) }
            }
        }
    }
}

struct RemoteCard: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var library: ModelLibrary
    @EnvironmentObject var downloads: DownloadManager
    let model: RemoteModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                ModelIcon(name: model.title)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.title).font(.headline).lineLimit(2)
                    Text("\(model.quant) · \(formatBytes(model.bytes)) · \(model.repo.components(separatedBy: "/").first ?? "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            if !model.summary.isEmpty {
                Text(model.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                FitBadge(bytes: model.bytes)
                ForEach(model.tags, id: \.self) { t in
                    Text(t)
                        .font(.caption)
                        .padding(.vertical, 3)
                        .padding(.horizontal, 7)
                        .background(.quaternary.opacity(0.5), in: Capsule())
                }
            }
            Spacer(minLength: 0)
            action
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 190, alignment: .topLeading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.separator.opacity(0.5)))
    }

    @ViewBuilder private var action: some View {
        let name = (model.file as NSString).lastPathComponent
        if let item = downloads.item(for: model), item.phase != .done {
            DownloadProgress(item: item)
        } else if library.has(file: name) {
            HStack {
                Label("Downloaded", systemImage: "checkmark.circle.fill").foregroundStyle(Palette.orchard).font(.callout)
                Spacer()
                Button("Use") {
                    library.selectedPath = library.model(named: name)?.url.path
                    app.section = .cluster
                }
            }
        } else if model.tags.contains("Split") {
            Text("Split into parts: not supported yet").font(.caption).foregroundStyle(.secondary)
        } else {
            Button {
                downloads.start(model)
            } label: {
                Label("Download", systemImage: "arrow.down.circle.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }
}

struct DownloadProgress: View {
    @EnvironmentObject var downloads: DownloadManager
    let item: DownloadManager.Item

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch item.phase {
            case .failed(let e):
                HStack {
                    Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption).lineLimit(2)
                    Spacer()
                    Button("Retry") { downloads.start(item.model) }
                    Button("Dismiss") { downloads.dismiss(item.model) }
                }
            case .verifying:
                ProgressView().progressViewStyle(.linear)
                Text("Checking the file…").font(.caption).foregroundStyle(.secondary)
            default:
                ProgressView(value: item.fraction).progressViewStyle(.linear).tint(Palette.orchard)
                HStack {
                    Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    if item.phase == .paused {
                        Button { downloads.start(item.model) } label: { Image(systemName: "play.fill") }.help("Resume")
                    } else {
                        Button { downloads.pause(item.model) } label: { Image(systemName: "pause.fill") }.help("Pause")
                    }
                    Button { downloads.cancel(item.model) } label: { Image(systemName: "xmark") }.help("Cancel")
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private var detail: String {
        let done = "\(formatBytes(item.received)) of \(formatBytes(item.total))"
        if item.phase == .paused { return "Paused · " + done }
        guard item.bytesPerSecond > 0 else { return "Starting · " + done }
        let left = Double(item.total - item.received) / item.bytesPerSecond
        let eta = left > 3600 ? String(format: "%.1f h", left / 3600) : left > 60 ? String(format: "%.0f min", left / 60) : String(format: "%.0f s", left)
        return String(format: "%.1f MB/s · %@ left · %@", item.bytesPerSecond / 1_000_000, eta, done)
    }
}

private struct DownloadsCard: View {
    @EnvironmentObject var downloads: DownloadManager

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Downloads").font(.headline)
            ForEach(downloads.items) { item in
                HStack(alignment: .top, spacing: 12) {
                    ModelIcon(name: item.model.title, size: 32)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(item.model.title).font(.callout.weight(.medium))
                            Text(item.model.quant).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            if item.phase == .done {
                                Label("Ready", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(Palette.orchard)
                                Button { downloads.dismiss(item.model) } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                            }
                        }
                        if item.phase != .done { DownloadProgress(item: item) }
                    }
                }
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - Hugging Face

private struct HubSearch: View {
    @State private var query = ""
    @State private var repos: [HuggingFace.Repo] = []
    @State private var selected: HuggingFace.Repo?
    @State private var files: [RemoteModel] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search GGUF models on Hugging Face, e.g. qwen3 14b", text: $query)
                    .textFieldStyle(.plain)
                    .onSubmit(search)
                if loading { ProgressView().controlSize(.small) }
            }
            .padding(10)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if let error { Label(error, systemImage: "wifi.exclamationmark").foregroundStyle(.orange) }

            if let repo = selected {
                HStack {
                    Button { selected = nil; files = [] } label: { Label("Results", systemImage: "chevron.left") }
                        .buttonStyle(.borderless)
                    Text(repo.id).font(.headline)
                    Spacer()
                    Link("Open on Hugging Face", destination: URL(string: "https://huggingface.co/\(repo.id)")!)
                        .font(.callout)
                }
                if files.isEmpty && !loading {
                    Text("No GGUF files in this repo.").foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14)], spacing: 14) {
                    ForEach(files) { RemoteCard(model: $0) }
                }
            } else if repos.isEmpty {
                ContentUnavailableView("Search Hugging Face", systemImage: "globe",
                                       description: Text("Find any model published as GGUF. Smaller quants (Q3, IQ3, Q4) fit across fewer devices."))
                    .frame(minHeight: 260)
            } else {
                VStack(spacing: 0) {
                    ForEach(repos) { repo in
                        Button { open(repo) } label: {
                            HStack {
                                ModelIcon(name: repo.id.components(separatedBy: "/").last ?? repo.id, size: 30)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(repo.id.components(separatedBy: "/").last ?? repo.id).font(.callout.weight(.medium))
                                    Text(repo.id.components(separatedBy: "/").first ?? "").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Label("\(abbrev(repo.downloads ?? 0))", systemImage: "arrow.down.circle")
                                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                Label("\(abbrev(repo.likes ?? 0))", systemImage: "heart")
                                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 9)
                            .padding(.horizontal, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading, 54)
                    }
                }
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    private func search() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        loading = true; error = nil; selected = nil
        Task {
            do { repos = try await HuggingFace.search(q) } catch { self.error = "Couldn't reach Hugging Face." }
            loading = false
        }
    }

    private func open(_ repo: HuggingFace.Repo) {
        selected = repo
        loading = true; files = []
        Task {
            do { files = try await HuggingFace.files(in: repo.id) } catch { self.error = "Couldn't list files." }
            loading = false
        }
    }

    private func abbrev(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1e6) : n >= 1000 ? String(format: "%.0fk", Double(n) / 1e3) : "\(n)"
    }
}

/// A small coloured tile with the model family's initial.
struct ModelIcon: View {
    let name: String
    var size: CGFloat = 40

    var body: some View {
        let lower = name.lowercased()
        let (color, letter): (Color, String) = {
            if lower.contains("qwen") { return (.purple, "Q") }
            if lower.contains("gemma") { return (.blue, "G") }
            if lower.contains("llama") { return (.indigo, "L") }
            if lower.contains("mistral") { return (.orange, "M") }
            if lower.contains("gpt") { return (.teal, "O") }
            if lower.contains("phi") { return (.cyan, "P") }
            return (Palette.orchard, String(name.prefix(1)).uppercased())
        }()
        Text(letter)
            .font(.system(size: size * 0.45, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
    }
}
