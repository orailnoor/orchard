import Foundation
import Network
import SwiftUI

/// A worker the user added. Addresses are refreshed whenever the device is
/// seen again (new Wi-Fi, replugged USB-C).
struct SavedDevice: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var kind: String
    var wifiIP: String?
    var usbIP: String?
}

/// What we currently know about an added worker.
struct DeviceState: Hashable {
    var status: WorkerStatus?
    var link: PlanDevice.Link?      // nil = offline
    var host: String?
    var rttMs: Double?
    var lastSeen: Date?

    var isOnline: Bool { link != nil }
}

/// A worker found on the network that isn't added yet.
struct NearbyDevice: Identifiable, Hashable {
    var id: String
    var name: String
    var kind: String
    var status: WorkerStatus?
    var endpoint: NWEndpoint
}

@MainActor
final class ClusterStore: ObservableObject {
    @Published private(set) var devices: [SavedDevice] = []
    @Published private(set) var states: [String: DeviceState] = [:]
    @Published private(set) var nearby: [NearbyDevice] = []
    /// A short message for the UI, e.g. "iPhone 16 Pro connected over USB-C".
    @Published var announcement: String?
    private var ignored = Set(UserDefaults.standard.stringArray(forKey: "orchard.ignored") ?? [])

    private var browser: NWBrowser?
    private var pollTask: Task<Void, Never>?
    private let defaultsKey = "orchard.devices"

    init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let saved = try? JSONDecoder().decode([SavedDevice].self, from: data) {
            devices = saved
        }
    }

    func start() {
        WorkerStatus.askerName = Host.current().localizedName ?? "Mac"
        startBrowsing()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollAll()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    // MARK: Adding and removing

    /// Adds a device that scanned this Mac's code. Checks the Mac can reach
    /// it (USB-C first, then Wi-Fi) before saving. Returns an error, or nil.
    func add(paired status: WorkerStatus) async -> String? {
        for host in [status.usbIP, status.wifiIP].compactMap({ $0 }) {
            if let (fresh, _) = try? await WorkerStatus.fetch(host: host, timeout: 2), fresh.id == status.id {
                ignored.remove(fresh.id)
                UserDefaults.standard.set(Array(ignored), forKey: "orchard.ignored")
                save(from: fresh)
                announce("\(fresh.name) connected")
                return nil
            }
        }
        return "This Mac can't reach \(status.name). Put both on the same Wi-Fi, or plug it in with USB-C."
    }

    func add(nearby device: NearbyDevice) async -> String? {
        if let status = device.status {
            save(from: status)
            return nil
        }
        guard let (status, _) = try? await WorkerStatus.fetch(from: device.endpoint, timeout: 3) else {
            return "\(device.name) stopped answering."
        }
        save(from: status)
        return nil
    }

    /// Adds by IP address (e.g. a hotspot or another subnet where Bonjour
    /// doesn't reach).
    func add(address: String) async -> String? {
        let host = address.trimmingCharacters(in: .whitespaces).components(separatedBy: ":").first ?? ""
        guard !host.isEmpty else { return "Enter the IP address shown on the device." }
        guard let (status, _) = try? await WorkerStatus.fetch(host: host, timeout: 3) else {
            return "Nothing answered at \(host). Check the address and that Orchard is open on the device."
        }
        save(from: status)
        return nil
    }

    func remove(_ device: SavedDevice) {
        // Don't auto-connect it again over USB-C; scanning the code re-adds it.
        ignored.insert(device.id)
        UserDefaults.standard.set(Array(ignored), forKey: "orchard.ignored")
        devices.removeAll { $0.id == device.id }
        states[device.id] = nil
        persist()
        refreshNearby()
    }

    func isAdded(_ id: String) -> Bool { devices.contains { $0.id == id } }

    private func save(from s: WorkerStatus) {
        let device = SavedDevice(id: s.id, name: s.name, kind: s.kind, wifiIP: s.wifiIP, usbIP: s.usbIP)
        if let i = devices.firstIndex(where: { $0.id == s.id }) {
            devices[i] = device
        } else {
            withAnimation(.smooth) { devices.append(device) }
        }
        persist()
        refreshNearby()
        Task { await poll(device) }
    }

    func announce(_ text: String) {
        withAnimation(.smooth) { announcement = text }
        Task {
            try? await Task.sleep(for: .seconds(4))
            if announcement == text { withAnimation(.smooth) { announcement = nil } }
        }
    }

    private func persist() {
        UserDefaults.standard.set(try? JSONEncoder().encode(devices), forKey: defaultsKey)
    }

    // MARK: Live status

    /// Online workers as the planner sees them.
    var planDevices: [PlanDevice] {
        devices.compactMap { d in
            guard let st = states[d.id], let link = st.link, let host = st.host, let status = st.status else { return nil }
            // A worker already holding our layers counts them as available.
            return PlanDevice(id: d.id, name: d.name, kind: d.kind, link: link,
                              endpoint: "\(host):\(status.rpcPort)",
                              budgetBytes: Int64(status.budgetMB) << 20,
                              bandwidthGBs: status.bandwidthGBs)
        }
    }

    private func pollAll() async {
        await withTaskGroup(of: Void.self) { group in
            for d in devices { group.addTask { await self.poll(d) } }
            // Nearby devices too: one that gets plugged in connects itself.
            for n in nearby { group.addTask { await self.checkNearby(n) } }
        }
    }

    private func checkNearby(_ n: NearbyDevice) async {
        guard let (status, _) = try? await WorkerStatus.fetch(from: n.endpoint, timeout: 1.5) else { return }
        if let i = nearby.firstIndex(where: { $0.id == n.id }) { nearby[i].status = status }
        await autoConnectIfUSB(status)
    }

    /// USB-C first (about 1 ms away and much faster per token), then Wi-Fi.
    private func poll(_ d: SavedDevice) async {
        var candidates: [(String, PlanDevice.Link)] = []
        if let u = d.usbIP { candidates.append((u, .usb)) }
        if let w = d.wifiIP { candidates.append((w, .wifi)) }
        for (host, link) in candidates {
            guard let (status, res) = try? await WorkerStatus.fetch(host: host, timeout: link == .usb ? 0.8 : 1.5),
                  status.id == d.id else { continue }
            if status.wifiIP != d.wifiIP || status.usbIP != d.usbIP || status.name != d.name {
                updateAddresses(of: d.id, from: status)
            }
            // Reached over Wi-Fi but the device reports a different USB-C
            // address (re-plugged cables get a new 169.254.x.x): try it now
            // instead of a poll later, so Start doesn't pick Wi-Fi.
            if link == .wifi, let usb = status.usbIP, usb != d.usbIP,
               let (fresh, usbRes) = try? await WorkerStatus.fetch(host: usb, timeout: 0.8), fresh.id == d.id {
                record(d.id, status: fresh, link: .usb, host: usb, rtt: usbRes.rttMs)
                return
            }
            record(d.id, status: status, link: link, host: host, rtt: res.rttMs)
            return
        }
        var st = states[d.id] ?? DeviceState()
        st.link = nil
        st.rttMs = nil
        states[d.id] = st
    }

    private func record(_ id: String, status: WorkerStatus, link: PlanDevice.Link, host: String, rtt: Double) {
        var st = states[id] ?? DeviceState()
        st.status = status
        st.link = link
        st.host = host
        st.rttMs = rtt
        st.lastSeen = Date()
        states[id] = st
    }

    /// Checks every device's links right now (e.g. just before Start), so the
    /// plan uses USB-C wherever it's plugged in.
    func refreshLinks() async {
        await withTaskGroup(of: Void.self) { group in
            for d in devices { group.addTask { await self.poll(d) } }
        }
    }

    private func updateAddresses(of id: String, from s: WorkerStatus) {
        guard let i = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[i].name = s.name
        if let w = s.wifiIP { devices[i].wifiIP = w }
        devices[i].usbIP = s.usbIP
        persist()
    }

    // MARK: USB-C auto-connect

    /// A device plugged into this Mac with a cable is added without asking:
    /// plugging it in is the intent. Only if this Mac reaches it over the
    /// USB-C link itself, and the user hasn't removed it before.
    private func autoConnectIfUSB(_ status: WorkerStatus) async {
        guard !isAdded(status.id), !ignored.contains(status.id), let usb = status.usbIP,
              let (fresh, _) = try? await WorkerStatus.fetch(host: usb, timeout: 1), fresh.id == status.id else { return }
        save(from: fresh)
        announce("\(fresh.name) connected over USB-C")
    }

    // MARK: Bonjour

    private var lastResults: Set<NWBrowser.Result> = []

    private func startBrowsing() {
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: Orchard.workerService, domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in
                self?.lastResults = results
                self?.refreshNearby()
            }
        }
        b.start(queue: .main)
        browser = b
    }

    private func refreshNearby() {
        var seen: [String: NearbyDevice] = [:]
        for r in lastResults {
            guard case .service(let name, _, _, _) = r.endpoint else { continue }
            var id = name, kind = "iPhone"
            if case .bonjour(let txt) = r.metadata {
                id = txt["id"] ?? name
                kind = txt["kind"] ?? kind
            }
            // A device shows up once per interface (Wi-Fi, USB-C): keep one.
            if isAdded(id) || seen[id] != nil { continue }
            seen[id] = NearbyDevice(id: id, name: name, kind: kind, status: nearby.first { $0.id == id }?.status, endpoint: r.endpoint)
        }
        withAnimation(.smooth) {
            nearby = seen.values.sorted { $0.name < $1.name }
        }
        // Fetch details (addresses, memory) for the list.
        for d in nearby where d.status == nil {
            Task {
                guard let (status, _) = try? await WorkerStatus.fetch(from: d.endpoint, timeout: 3) else { return }
                if let i = self.nearby.firstIndex(where: { $0.id == d.id }) { self.nearby[i].status = status }
                await self.autoConnectIfUSB(status)
            }
        }
        // Re-find added devices that moved (new IP): their Bonjour record
        // still carries their id.
        for r in lastResults {
            if case .bonjour(let txt) = r.metadata, let id = txt["id"], isAdded(id), states[id]?.isOnline != true {
                Task {
                    if let (status, _) = try? await WorkerStatus.fetch(from: r.endpoint, timeout: 3) {
                        self.updateAddresses(of: id, from: status)
                    }
                }
            }
        }
    }
}
