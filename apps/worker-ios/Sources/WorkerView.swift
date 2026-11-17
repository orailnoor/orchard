import SwiftUI

struct WorkerView: View {
    @EnvironmentObject var model: WorkerModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Circle()
                            .fill(model.peer != nil ? Color.green : (model.running ? Color.orange : Color.red))
                            .frame(width: 10, height: 10)
                        Text(status)
                    }
                    if let error = model.error {
                        Text(error).foregroundStyle(.red)
                    }
                }
                Section("This device") {
                    row("Compute", model.device)
                    row("Port", String(WorkerModel.port))
                    ForEach(model.addresses, id: \.self) { Text($0).monospaced() }
                    row("Memory bandwidth", model.bandwidthGBs > 0 ? String(format: "%.1f GB/s", model.bandwidthGBs) : "measuring…")
                }
                Section("Share of the model") {
                    row("Held here", "\(model.footprintMb) MB")
                    row("Still available", "\(model.availableMb) MB")
                }
                Section {
                    Text("On the Mac: llama-server --rpc <ip>:\(WorkerModel.port) …\nKeep this screen open; the worker stops if the app goes to the background.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Orchard worker")
        }
    }

    private var status: String {
        if let peer = model.peer { return "Serving \(peer)" }
        return model.running ? "Waiting for the Mac" : "Stopped"
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}
