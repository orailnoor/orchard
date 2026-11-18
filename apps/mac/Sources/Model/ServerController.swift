import AppKit
import Darwin
import Foundation

/// Runs the bundled llama-server: the Mac's GPU plus the workers' RPC
/// servers, serving the OpenAI API on the network.
@MainActor
final class ServerController: ObservableObject {
    enum State: Equatable {
        case stopped
        case starting(String)
        case running
        case failed(String)
    }

    struct Options: Equatable, Codable {
        var context = 4096
        /// n-gram speculation: big speed-ups when output repeats the input
        /// (code edits, rewrites), no cost otherwise.
        var speculative = true
        /// q8_0 KV cache: half the memory of f16.
        var quantizedKV = true
    }

    @Published private(set) var state: State = .stopped
    @Published private(set) var model: GGUFInfo?
    @Published private(set) var plan: Plan?
    @Published private(set) var startedAt: Date?
    @Published private(set) var log: [String] = []
    @Published var options: Options {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(options), forKey: "orchard.options") }
    }

    let port = Orchard.apiPort
    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }
    var isRunning: Bool { state == .running }
    var isBusy: Bool { if case .starting = state { return true }; return false }

    private var process: Process?
    private var service: NetService?
    private var stopping = false

    /// PID of the server we started, so a crashed or force-quit app can
    /// clean it up on the next launch (workers serve one master at a time).
    private static var pidFile: URL {
        ModelLibrary.defaultFolder.deletingLastPathComponent().appendingPathComponent("server.pid")
    }

    static func killOrphan() {
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
        // Only kill it if it's still our bundled llama-server.
        var buf = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(pid, &buf, UInt32(buf.count)) > 0, String(cString: buf).hasSuffix("/llama-server") {
            kill(pid, SIGTERM)
        }
        try? FileManager.default.removeItem(at: pidFile)
    }

    init() {
        Self.killOrphan()
        if let data = UserDefaults.standard.data(forKey: "orchard.options"),
           let o = try? JSONDecoder().decode(Options.self, from: data) {
            options = o
        } else {
            options = Options()
        }
    }

    static var binaryURL: URL? {
        if let url = Bundle.main.url(forAuxiliaryExecutable: "llama-server") { return url }
        if let path = ProcessInfo.processInfo.environment["ORCHARD_LLAMA_SERVER"] { return URL(fileURLWithPath: path) }
        return nil
    }

    func start(model: GGUFInfo, plan: Plan) {
        guard process == nil else { return }
        guard let bin = Self.binaryURL else {
            state = .failed("llama-server isn't bundled with this build.")
            return
        }
        var args = ["-m", model.url.path,
                    "-ngl", "999",
                    "-lm", "none",            // see README: mmap + Metal ran out of memory on 8 GB
                    "-c", String(options.context),
                    "-np", "1",
                    "-ub", "256",
                    "-fa", "on",
                    "--jinja",
                    "--host", "0.0.0.0",
                    "--port", String(port)]
        if options.quantizedKV { args += ["-ctk", "q8_0", "-ctv", "q8_0"] }
        if options.speculative { args += ["--spec-type", "ngram-simple", "--spec-draft-n-max", "16"] }
        args += plan.serverArguments

        let p = Process()
        p.executableURL = bin
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in self?.ingest(text) }
        }
        p.terminationHandler = { [weak self] proc in
            Task { @MainActor in self?.terminated(code: proc.terminationStatus) }
        }
        log = ["$ llama-server " + args.joined(separator: " ")]
        self.model = model
        self.plan = plan
        stopping = false
        state = .starting(plan.workers.isEmpty ? "Loading on this Mac…" : "Sending layers to \(plan.workers.count) device\(plan.workers.count == 1 ? "" : "s")…")
        do {
            try p.run()
            process = p
            try? String(p.processIdentifier).write(to: Self.pidFile, atomically: true, encoding: .utf8)
            startedAt = Date()
            Task { await waitUntilReady() }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func stop() {
        guard let p = process else { state = .stopped; return }
        stopping = true
        p.terminate()
    }

    func stopAndWait() {
        process?.terminate()
        process?.waitUntilExit()
    }

    private func waitUntilReady() async {
        var req = URLRequest(url: baseURL.appendingPathComponent("health"))
        req.timeoutInterval = 2
        while process != nil, case .starting = state {
            if let (_, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200 {
                state = .running
                advertise()
                return
            }
            try? await Task.sleep(for: .milliseconds(700))
        }
    }

    private func ingest(_ text: String) {
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            log.append(String(line))
            if case .starting = state, let stage = Self.stage(for: String(line)) {
                state = .starting(stage)
            }
        }
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }

    private static func stage(for line: String) -> String? {
        if line.contains("loading model") { return "Reading the model…" }
        if line.contains("llama threadpool init") || line.contains("load_tensors") { return "Placing layers on each device…" }
        if line.contains("initializing, n_slots") { return "Warming up…" }
        return nil
    }

    private func terminated(code: Int32) {
        process = nil
        try? FileManager.default.removeItem(at: Self.pidFile)
        service?.stop()
        service = nil
        startedAt = nil
        if stopping {
            state = .stopped
        } else {
            state = .failed(Self.explain(log))
        }
    }

    /// Turns llama-server's last error lines into a readable reason.
    private static func explain(_ log: [String]) -> String {
        let text = log.suffix(80).joined(separator: "\n")
        if text.contains("Insufficient Memory") || text.contains("OutOfMemory") || text.contains("failed to allocate") {
            return "A device ran out of memory. Close other apps, add a device, or pick a smaller model."
        }
        if text.contains("Failed to connect") || text.contains("recv failed") || text.contains("Remote RPC server crashed") {
            return "Lost the connection to a device. Keep Orchard open on it and try again."
        }
        if text.contains("address already in use") || text.contains("couldn't bind") {
            return "Port \(Orchard.apiPort) is in use by another app."
        }
        if let e = log.last(where: { $0.contains(" E ") || $0.lowercased().contains("error") }) {
            return e.trimmingCharacters(in: .whitespaces)
        }
        return "llama-server stopped unexpectedly."
    }

    /// Lets iPhones and iPads find this Mac's API to chat.
    private func advertise() {
        let name = Host.current().localizedName ?? "Mac"
        let s = NetService(domain: "local.", type: "\(Orchard.apiService).", name: name, port: Int32(port))
        var txt: [String: Data] = ["path": Data("/v1".utf8)]
        if let m = model { txt["model"] = Data(m.name.utf8) }
        s.setTXTRecord(NetService.data(fromTXTRecord: txt))
        s.publish()
        service = s
    }
}

/// GGUF files in the user's model folders.
@MainActor
final class ModelLibrary: ObservableObject {
    @Published private(set) var models: [GGUFInfo] = []
    @Published private(set) var folders: [URL] = []
    @Published var selectedPath: String? {
        didSet { UserDefaults.standard.set(selectedPath, forKey: "orchard.model") }
    }

    var selected: GGUFInfo? { models.first { $0.url.path == selectedPath } }

    static var defaultFolder: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Orchard/Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    init() {
        let saved = (UserDefaults.standard.stringArray(forKey: "orchard.folders") ?? []).map { URL(fileURLWithPath: $0) }
        folders = saved.isEmpty ? [Self.defaultFolder] : saved
        selectedPath = UserDefaults.standard.string(forKey: "orchard.model")
    }

    func refresh() {
        let folders = self.folders
        Task.detached(priority: .userInitiated) {
            var found: [GGUFInfo] = []
            for folder in folders {
                let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
                for f in files where f.pathExtension.lowercased() == "gguf" && !f.lastPathComponent.lowercased().contains("mmproj") {
                    if let info = try? GGUFReader.read(f), info.layerCount > 0 { found.append(info) }
                }
            }
            found.sort { $0.fileBytes > $1.fileBytes }
            await MainActor.run {
                self.models = found
                if self.selected == nil { self.selectedPath = found.first?.url.path }
            }
        }
    }

    func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use Folder"
        panel.message = "Choose a folder with GGUF models"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if !folders.contains(url) { folders.append(url) }
        UserDefaults.standard.set(folders.map(\.path), forKey: "orchard.folders")
        refresh()
    }

    /// Moves a model file to the Trash (recoverable).
    func trash(_ model: GGUFInfo) throws {
        try FileManager.default.trashItem(at: model.url, resultingItemURL: nil)
        if selectedPath == model.url.path { selectedPath = nil }
        models.removeAll { $0.url == model.url }
        if selectedPath == nil { selectedPath = models.first?.url.path }
    }

    func has(file name: String) -> Bool { models.contains { $0.url.lastPathComponent == name } }

    func model(named name: String) -> GGUFInfo? { models.first { $0.url.lastPathComponent == name } }

    var downloadFolder: URL { folders.first ?? Self.defaultFolder }

    func reveal() {
        NSWorkspace.shared.activateFileViewerSelecting([selected?.url ?? folders[0]])
    }
}
