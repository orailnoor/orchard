#if DEBUG
import AppKit

/// Debug builds only: with ORCHARD_SNAPSHOT_DIR set, saves a PNG of each
/// window every few seconds, so the UI can be checked without screen
/// recording permission.
enum DebugSnapshot {
    static func startIfRequested() {
        guard let dir = ProcessInfo.processInfo.environment["ORCHARD_SNAPSHOT_DIR"] else { return }
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            for (i, w) in NSApp.windows.enumerated() where w.isVisible {
                guard let view = w.contentView?.superview ?? w.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                w.effectiveAppearance.performAsCurrentDrawingAppearance {
                    view.cacheDisplay(in: view.bounds, to: rep)
                }
                let name = w.title.isEmpty ? "window\(i)" : w.title
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
            }
        }
    }
}
#endif
