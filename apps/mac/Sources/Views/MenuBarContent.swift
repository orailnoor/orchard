import SwiftUI

struct MenuBarContent: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var cluster: ClusterStore
    @EnvironmentObject var server: ServerController
    @EnvironmentObject var library: ModelLibrary
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                StatusDot(state: server.state)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Orchard").font(.headline)
                    Text(stateText).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
            }

            if let m = server.model ?? library.selected {
                VStack(alignment: .leading, spacing: 6) {
                    Text(m.name).font(.callout.weight(.semibold))
                    if let plan = app.plan {
                        HStack(spacing: 6) {
                            ForEach(plan.shares.filter { $0.layers > 0 }) { s in
                                Label("\(s.layers)", systemImage: Palette.symbol(for: s.device.kind))
                                    .font(.caption)
                                    .foregroundStyle(Palette.color(for: s.id, in: cluster.devices))
                            }
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(cluster.devices) { d in
                    let st = cluster.states[d.id]
                    HStack {
                        Image(systemName: Palette.symbol(for: d.kind)).frame(width: 18)
                        Text(d.name).lineLimit(1)
                        Spacer()
                        Image(systemName: st?.link == .usb ? "cable.connector" : st?.link == .wifi ? "wifi" : "wifi.slash")
                            .foregroundStyle(st?.isOnline == true ? .primary : .secondary)
                    }
                    .font(.callout)
                }
            }

            Divider()

            HStack {
                if server.isRunning || server.isBusy {
                    Button("Stop") { server.stop() }
                } else {
                    Button("Start") { app.run() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!(app.plan?.fits ?? false))
                }
                Spacer()
                Button("Open Orchard") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Image(systemName: "power")
                }
                .help("Quit Orchard")
            }
        }
        .padding(14)
        .frame(width: 300)
        .tint(Palette.orchard)
    }

    private var stateText: String {
        switch server.state {
        case .stopped: return "Not running"
        case .starting(let s): return s
        case .running: return "Serving on port \(server.port)"
        case .failed(let e): return e
        }
    }
}
