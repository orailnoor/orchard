import CoreImage.CIFilterBuiltins
import SwiftUI

struct RootView: View {
    @EnvironmentObject var worker: WorkerModel
    @EnvironmentObject var api: MacAPIFinder
    @StateObject private var chat = ChatModel(baseURL: { nil })

    var body: some View {
        TabView {
            ShareView()
                .tabItem { Label("Share", systemImage: "square.stack.3d.up.fill") }
            NavigationStack {
                ChatView(model: chat, isAvailable: api.available,
                         unavailableTitle: "Your Mac isn't serving yet",
                         unavailableMessage: "Start a model in Orchard on your Mac, then chat with it from here.",
                         subtitle: api.modelName.map { "\($0) · running across your devices" })
                    .navigationTitle(api.macName ?? "Chat")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        if !chat.messages.isEmpty {
                            Button { chat.clear() } label: { Image(systemName: "square.and.pencil") }
                        }
                    }
            }
            .tabItem { Label("Chat", systemImage: "bubble.left.and.text.bubble.right.fill") }
        }
        .tint(.orchard)
        .onAppear {
            chat.baseURL = { [weak api] in api?.available == true ? api?.baseURL : nil }
        }
    }
}

extension Color {
    /// Orchard's accent: a warm green.
    static let orchard = Color(red: 0.20, green: 0.70, blue: 0.42)
}

struct ShareView: View {
    @EnvironmentObject var worker: WorkerModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    HeroCard()
                    if worker.peer == nil {
                        PairCard()
                    }
                    StatsGrid()
                    Text("Keep Orchard open while your Mac uses this \(worker.kind). The screen stays on; iOS pauses apps in the background.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .padding(.top, 4)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background(Background())
            .navigationTitle("Orchard")
        }
    }
}

private struct Background: View {
    var body: some View {
        LinearGradient(colors: [Color.orchard.opacity(0.10), Color(.systemGroupedBackground)],
                       startPoint: .top, endPoint: .center)
            .ignoresSafeArea()
    }
}

private struct HeroCard: View {
    @EnvironmentObject var worker: WorkerModel

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                ShareRing(fraction: fraction, active: worker.peer != nil)
                    .frame(width: 168, height: 168)
                VStack(spacing: 2) {
                    Image(systemName: worker.kind == "iPad" ? "ipad" : "iphone")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 4)
                    Text(worker.peer != nil ? gb(worker.shareMB) : gb(budget))
                        .font(.system(size: 30, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text(worker.peer != nil ? "of the model here" : "ready to share")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .animation(.smooth, value: worker.shareMB)

            VStack(spacing: 8) {
                Text(worker.name)
                    .font(.title3.weight(.semibold))
                StatusPill()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    private var budget: Int { worker.status.budgetMB }
    private var fraction: Double {
        guard worker.peer != nil, budget > 0 else { return 0 }
        return min(1, Double(worker.shareMB) / Double(budget))
    }
}

private struct ShareRing: View {
    var fraction: Double
    var active: Bool
    @State private var spin = false

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 12)
            Circle()
                .trim(from: 0, to: max(0.001, fraction))
                .stroke(AngularGradient(colors: [.orchard.opacity(0.6), .orchard, .mint], center: .center),
                        style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if active && fraction == 0 {
                Circle()
                    .trim(from: 0, to: 0.18)
                    .stroke(Color.orchard, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(spin ? 360 : 0))
                    .animation(.linear(duration: 1.1).repeatForever(autoreverses: false), value: spin)
                    .onAppear { spin = true }
            }
        }
    }
}

private struct StatusPill: View {
    @EnvironmentObject var worker: WorkerModel

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .shadow(color: color.opacity(0.8), radius: worker.peer != nil ? 4 : 0)
            Text(text)
                .font(.subheadline.weight(.medium))
            if worker.peer != nil {
                LinkBadge(usb: isUSB)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
        .background(color.opacity(0.12), in: Capsule())
    }

    private var isUSB: Bool { worker.peer?.hasPrefix("169.254.") == true }
    private var color: Color {
        if worker.error != nil { return .red }
        if worker.peer != nil { return .orchard }
        return worker.running ? .orange : .gray
    }
    private var text: String {
        if let e = worker.error { return e }
        if worker.peer != nil { return "Working for your Mac" }
        return worker.running ? "Waiting for your Mac" : "Starting…"
    }
}

struct LinkBadge: View {
    var usb: Bool
    var body: some View {
        Label(usb ? "USB-C" : "Wi-Fi", systemImage: usb ? "cable.connector" : "wifi")
            .font(.caption.weight(.semibold))
            .padding(.vertical, 3)
            .padding(.horizontal, 8)
            .background(.thinMaterial, in: Capsule())
    }
}

private struct PairCard: View {
    @EnvironmentObject var worker: WorkerModel

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 4) {
                Text("Add to your Mac")
                    .font(.headline)
                Text("In Orchard on your Mac, choose Add Device. This \(worker.kind) shows up under Nearby, or scan this code with the Mac's camera.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if worker.wifiIP != nil || worker.usbIP != nil {
                QRCodeImage(text: worker.code.url.absoluteString)
                    .frame(width: 190, height: 190)
                    .padding(14)
                    .background(.white, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
            } else {
                Label("Join the same Wi-Fi as your Mac, or plug in with USB-C.", systemImage: "wifi.exclamationmark")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(22)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}

private struct StatsGrid: View {
    @EnvironmentObject var worker: WorkerModel

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            Stat(title: "Memory bandwidth", value: worker.bandwidthGBs > 0 ? String(format: "%.0f GB/s", worker.bandwidthGBs) : "Measuring…", symbol: "gauge.with.dots.needle.67percent")
            Stat(title: "Free for models", value: gb(worker.status.budgetMB), symbol: "memorychip")
            Stat(title: "Wi-Fi", value: worker.wifiIP ?? "Not connected", symbol: "wifi")
            Stat(title: "USB-C", value: worker.usbIP ?? "Not plugged in", symbol: "cable.connector")
            Stat(title: "GPU", value: worker.gpu.isEmpty ? "–" : worker.gpu, symbol: "cpu")
            Stat(title: "Model", value: worker.hardware, symbol: "info.circle")
        }
    }
}

private struct Stat: View {
    var title: String
    var value: String
    var symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct QRCodeImage: View {
    var text: String

    var body: some View {
        if let image = Self.make(text) {
            Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
        }
    }

    static func make(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let out = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

func gb(_ mb: Int) -> String {
    mb >= 1024 ? String(format: "%.1f GB", Double(mb) / 1024) : "\(mb) MB"
}
