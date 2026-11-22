import SwiftUI

@main
struct OrchardMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var app = AppModel.shared

    var body: some Scene {
        Window("Orchard", id: "main") {
            MainWindow()
                .environmentObject(app)
                .environmentObject(app.cluster)
                .environmentObject(app.server)
                .environmentObject(app.library)
                .environmentObject(app.pairing)
                .environmentObject(app.downloads)
                .frame(minWidth: 860, minHeight: 600)
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(replacing: .newItem) {}
        }

        MenuBarExtra {
            MenuBarContent()
                .environmentObject(app)
                .environmentObject(app.cluster)
                .environmentObject(app.server)
                .environmentObject(app.library)
        } label: {
            Image(systemName: app.server.isRunning ? "square.stack.3d.up.fill" : "square.stack.3d.up")
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var app: AppModel?
    private var sigterm: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Discovery, pairing and USB-C auto-connect run even when only the
        // menu-bar item is open (no window).
        MainActor.assumeIsolated {
            app = AppModel.shared
            AppModel.shared.start()
        }
        // `kill`/logout send SIGTERM: quit normally so the server stops too.
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        src.setEventHandler { NSApp.terminate(nil) }
        src.resume()
        sigterm = src
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { app?.server.stopAndWait() }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// Ties the pieces together and computes the live plan.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let cluster = ClusterStore()
    let server = ServerController()
    let library = ModelLibrary()
    let pairing = PairingServer()
    let downloads = DownloadManager()
    lazy var chat = ChatModel(baseURL: { [weak self] in
        self?.server.isRunning == true ? self?.server.baseURL : nil
    })

    @Published var section: Section = .cluster
    @Published var showAddDevice = false
    @Published private(set) var macBudget: Int64 = MacInfo.budget()
    private var started = false
    private var timer: Timer?

    enum Section: Hashable { case cluster, models, chat }

    /// Rough fit of a model of this size on the devices online now: how
    /// many devices it needs (1 = Mac alone), or nil if it doesn't fit.
    func devicesNeeded(forBytes bytes: Int64) -> Int? {
        // Weights + ~6% for the output copy, cache and buffers on the Mac.
        var need = Int64(Double(bytes) * 1.06) + (600 << 20)
        need -= macBudget
        if need <= 0 { return 1 }
        var n = 1
        for w in cluster.planDevices.sorted(by: { $0.budgetBytes > $1.budgetBytes }) {
            need -= w.budgetBytes - Planner.workerOverhead
            n += 1
            if need <= 0 { return n }
        }
        return nil
    }

    var totalBudget: Int64 {
        macBudget + cluster.planDevices.reduce(0) { $0 + $1.budgetBytes }
    }

    let macName = Host.current().localizedName ?? "This Mac"
    let chip = MacInfo.chipName

    var macDevice: PlanDevice {
        PlanDevice(id: "mac", name: macName, kind: "Mac", link: .local, endpoint: nil,
                   budgetBytes: macBudget, bandwidthGBs: 100)
    }

    /// The split that Start would use now (or the one running).
    var plan: Plan? {
        if let p = server.plan, server.isRunning || server.isBusy { return p }
        guard let m = library.selected else { return nil }
        return Planner.plan(model: m, mac: macDevice, workers: cluster.planDevices,
                            context: server.options.context,
                            kvBytesPerElement: server.options.quantizedKV ? 1.0625 : 2)
    }

    func start() {
        guard !started else { return }
        started = true
        #if DEBUG
        DebugSnapshot.startIfRequested()
        if ProcessInfo.processInfo.environment["ORCHARD_SHOW_ADD"] != nil { showAddDevice = true }
        if ProcessInfo.processInfo.environment["ORCHARD_SHOW_CHAT"] != nil { section = .chat }
        if ProcessInfo.processInfo.environment["ORCHARD_SHOW_MODELS"] != nil { section = .models }
        if let spec = ProcessInfo.processInfo.environment["ORCHARD_TEST_DOWNLOAD"] {
            let parts = spec.components(separatedBy: "|")
            Task {
                if let m = (try? await HuggingFace.files(in: parts[0]))?.first(where: { $0.file == parts[1] }) {
                    downloads.start(m)
                }
            }
        }
        let env = ProcessInfo.processInfo.environment
        if env["ORCHARD_AUTO_ADD"] != nil || env["ORCHARD_AUTOSTART"] != nil {
            Task {
                try? await Task.sleep(for: .seconds(4))
                if env["ORCHARD_AUTO_ADD"] != nil {
                    for d in cluster.nearby { _ = await cluster.add(nearby: d) }
                    try? await Task.sleep(for: .seconds(4))
                }
                if env["ORCHARD_AUTOSTART"] != nil { run() }
            }
        }
        #endif
        cluster.start()
        pairing.start(cluster: cluster)
        library.refresh()
        downloads.destination = { [weak self] in self?.library.downloadFolder ?? ModelLibrary.defaultFolder }
        downloads.onFinished = { [weak self] in self?.library.refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.server.isRunning, !self.server.isBusy else { return }
                self.macBudget = MacInfo.budget()
            }
        }
    }

    func run() {
        guard library.selected != nil, !server.isBusy, !server.isRunning else { return }
        Task {
            // Fresh links first: a re-plugged cable has a new USB-C address.
            await cluster.refreshLinks()
            guard let m = library.selected, let p = plan, p.fits else { return }
            chat.clear()
            server.start(model: m, plan: p)
        }
    }
}

// MARK: - Palette

enum Palette {
    static let orchard = Color(red: 0.20, green: 0.70, blue: 0.42)
    static let workers: [Color] = [.blue, .purple, .orange, .pink, .teal, .indigo]

    static func color(for id: String, in devices: [SavedDevice]) -> Color {
        if id == "mac" { return orchard }
        let i = devices.firstIndex { $0.id == id } ?? 0
        return workers[i % workers.count]
    }

    static func symbol(for kind: String) -> String {
        switch kind {
        case "Mac": return "laptopcomputer"
        case "iPad": return "ipad.landscape"
        default: return "iphone"
        }
    }
}

func formatBytes(_ b: Int64) -> String {
    let gb = Double(b) / 1_073_741_824
    return gb >= 1 ? String(format: "%.1f GB", gb) : String(format: "%.0f MB", Double(b) / 1_048_576)
}
