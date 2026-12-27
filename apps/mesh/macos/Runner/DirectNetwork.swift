import Cocoa
import CoreWLAN
import FlutterMacOS

// macOS has no Wi-Fi Direct API, so a Mac joins a network that an Android or
// Windows device hosts. Joining manually from the Wi-Fi menu works equally well.
final class DirectNetwork {
  private let queue = DispatchQueue(label: "orchard.direct-network", qos: .userInitiated)
  private let channel: FlutterMethodChannel
  private var quit: NSObjectProtocol?
  private let power = NSLock()
  private var quitting = false  // Guarded by power.
  // Only touched on queue.
  private var joined = false
  private var address: String?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "orchard_mesh/direct_network", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self = self else { return reply(FlutterMethodNotImplemented) }
      switch call.method {
      case "join":
        guard let args = call.arguments as? [String: Any],
              let name = args["name"] as? String, let password = args["password"] as? String
        else { return reply(Self.failure("Enter the network name and password.")) }
        self.queue.async {
          let result = self.join(name, password)
          DispatchQueue.main.async { reply(result.map(Self.failure)) }
        }
      case "joined":
        // Dart learns the address once DHCP finishes.
        self.queue.async { self.address = call.arguments as? String }
        reply(nil)
      case "leave":
        self.queue.async {
          self.leave(call.arguments as? String)
          DispatchQueue.main.async { reply(nil) }
        }
      default: reply(FlutterMethodNotImplemented)
      }
    }
    // Flutter does not dispose its widgets on quit. Bound the wait, since a
    // scan may still be running, so quitting never hangs.
    quit = NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: nil
    ) { [weak self] _ in
      guard let self = self else { return }
      let done = DispatchSemaphore(value: 0)
      self.queue.async {
        self.leave(self.address)
        done.signal()
      }
      if done.wait(timeout: .now() + 3) == .timedOut {
        // Let a power cycle finish, but never start one this late.
        self.power.lock()
        self.quitting = true
        self.power.unlock()
      }
    }
  }

  deinit {
    if let quit = quit { NotificationCenter.default.removeObserver(quit) }
  }

  /// Returns an error message, or nil once the Mac is associated.
  private func join(_ name: String, _ password: String) -> String? {
    let manual = "Join \(name) from the Mac's Wi-Fi menu, then choose \"Already joined\"."
    guard let wifi = CWWiFiClient.shared().interface(), wifi.powerOn() else {
      return "Turn on Wi-Fi on this Mac first."
    }
    for _ in 0..<3 {
      // Names can be hidden without Location access, but the filter still applies.
      let found = (try? wifi.scanForNetworks(withName: name)) ?? []
      if let network = found.max(by: { $0.rssiValue < $1.rssiValue }) {
        do {
          try wifi.associate(to: network, password: password)
          joined = true
          address = nil
          return nil
        } catch {
          return "macOS could not join automatically. \(manual)"
        }
      }
      Thread.sleep(forTimeInterval: 1)
    }
    return "The network was not found. \(manual)"
  }

  private func leave(_ direct: String?) {
    guard joined, let wifi = CWWiFiClient.shared().interface() else { return }
    joined = false
    address = nil
    // The person may have picked another network since. Leave that one alone.
    let current = Self.addresses(wifi.interfaceName ?? "")
    if let direct = direct, !current.isEmpty, !current.contains(direct) { return }
    power.lock()
    defer { power.unlock() }
    if quitting { return }
    wifi.disassociate()
    // Cycling power makes macOS rejoin the person's usual network.
    try? wifi.setPower(false)
    try? wifi.setPower(true)
  }

  private static func addresses(_ interface: String) -> [String] {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let first = list else { return [] }
    defer { freeifaddrs(list) }
    return sequence(first: first, next: { $0.pointee.ifa_next }).compactMap { entry in
      guard String(cString: entry.pointee.ifa_name) == interface,
            let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET)
      else { return nil }
      var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                        nil, 0, NI_NUMERICHOST) == 0 else { return nil }
      let text = String(cString: host)
      return text.hasPrefix("169.254.") ? nil : text
    }
  }

  private static func failure(_ message: String) -> FlutterError {
    FlutterError(code: "direct_network", message: message, details: nil)
  }
}
