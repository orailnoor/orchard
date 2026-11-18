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
    lazy var chat = ChatModel(baseURL: { [weak self] in
        self?.server.isRunning == true ? self?.server.baseURL : nil
    })

    @Published var section: Section = .cluster
    @Published var showAddDevice = false
    @Published private(set) var macBudget: Int64 = MacInfo.budget()
    private var started = false
    private var timer: Timer?

    enum Section: Hashable { case cluster, chat }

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
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.server.isRunning, !self.server.isBusy else { return }
                self.macBudget = MacInfo.budget()
            }
        }
    }

    func run() {
        guard let m = library.selected, let p = plan, p.fits else { return }
        chat.clear()
        server.start(model: m, plan: p)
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
