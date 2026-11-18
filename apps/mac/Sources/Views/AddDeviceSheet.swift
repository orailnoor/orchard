import SwiftUI

struct AddDeviceSheet: View {
    @EnvironmentObject var cluster: ClusterStore
    @EnvironmentObject var pairing: PairingServer
    @Environment(\.dismiss) private var dismiss

    enum Mode: String, CaseIterable { case code = "Scan with Device", nearby = "Nearby", address = "Address" }
    @State private var mode: Mode = .code
    @State private var knownIDs: Set<String> = []
    @State private var error: String?
    @State private var busyID: String?
    @State private var address = ""
    @State private var added: String?

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Text("Add a device").font(.title2.weight(.semibold))
                Text("Plug an iPhone or iPad in with USB-C and it connects by itself. Over Wi-Fi, scan this Mac's code from Orchard on the device.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                Picker("", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 380)
                .padding(.top, 12)
            }
            .padding(.top, 26)
            .padding(.horizontal, 24)

            Group {
                switch mode {
                case .code: codeView
                case .nearby: nearbyList
                case .address: addressForm
                }
            }
            .frame(height: 330)
            .padding(.horizontal, 24)
            .padding(.top, 18)

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 24)
                    .transition(.opacity)
            }
            if let added {
                Label("\(added) added", systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Palette.orchard)
                    .transition(.opacity)
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 580)
        .animation(.smooth, value: error)
        .animation(.smooth, value: added)
        .onAppear { knownIDs = Set(cluster.devices.map(\.id)) }
        .onChange(of: cluster.devices.map(\.id)) { _, ids in
            // A device that just paired (scanned the code or plugged in).
            if let new = cluster.devices.first(where: { !knownIDs.contains($0.id) }) {
                report(nil, name: new.name)
            }
            knownIDs = Set(ids)
        }
    }

    // MARK: Nearby

    private var nearbyList: some View {
        VStack(spacing: 10) {
            if cluster.nearby.isEmpty {
                Spacer()
                ProgressView().controlSize(.regular)
                Text("Looking for devices running Orchard…")
                    .font(.headline)
                    .padding(.top, 8)
                Text("Found automatically over Wi-Fi and USB-C. If a device doesn't appear, scan its code instead.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(cluster.nearby) { d in
                            NearbyRow(device: d, busy: busyID == d.id) {
                                busyID = d.id
                                Task {
                                    let err = await cluster.add(nearby: d)
                                    busyID = nil
                                    report(err, name: d.name)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Code

    private var codeView: some View {
        HStack(spacing: 28) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(.white)
                    .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
                if let img = pairing.qrImage {
                    Image(nsImage: img)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .padding(16)
                } else {
                    ProgressView()
                }
            }
            .frame(width: 230, height: 230)

            VStack(alignment: .leading, spacing: 16) {
                Step(n: 1, text: "Open Orchard on your iPhone or iPad.")
                Step(n: 2, text: "Tap **Scan Mac's Code** and point the camera here.")
                Step(n: 3, text: "It appears in Devices. Over USB-C it connects without a code.")
                if let c = pairing.code {
                    Text(c.hosts.filter { !$0.hasPrefix("169.254.") }.joined(separator: " · "))
                        .font(.caption.monospaced())
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: 220, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { pairing.rotate() }
        .task {
            // Follow network changes while the code is on screen.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                pairing.refreshCode()
            }
        }
    }

    // MARK: Address

    private var addressForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Spacer()
            Text("IP address").font(.headline)
            HStack {
                TextField("192.168.1.42", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addAddress)
                Button("Add", action: addAddress)
                    .buttonStyle(.borderedProminent)
                    .disabled(address.isEmpty || busyID != nil)
            }
            Text("Shown in Orchard on the device under Wi-Fi or USB-C. Useful on hotspots and networks that block discovery.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: 380)
    }

    private func addAddress() {
        busyID = "address"
        Task {
            let err = await cluster.add(address: address)
            busyID = nil
            report(err, name: address)
            if err == nil { address = "" }
        }
    }

    private func report(_ err: String?, name: String) {
        error = err
        if err == nil {
            added = name
            Task {
                try? await Task.sleep(for: .seconds(2.5))
                if added == name { added = nil }
            }
        }
    }
}

private struct NearbyRow: View {
    let device: NearbyDevice
    let busy: Bool
    let add: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: Palette.symbol(for: device.kind))
                .font(.system(size: 22))
                .foregroundStyle(Palette.orchard)
                .frame(width: 44, height: 44)
                .background(Palette.orchard.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(device.name).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if busy {
                ProgressView().controlSize(.small)
            } else {
                Button("Add", action: add)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var detail: String {
        guard let s = device.status else { return device.kind }
        var parts = [s.model, String(format: "%.1f GB free", Double(s.budgetMB) / 1024)]
        if s.usbIP != nil { parts.append("USB-C") }
        if s.wifiIP != nil { parts.append("Wi-Fi") }
        return parts.joined(separator: " · ")
    }
}

private struct Step: View {
    let n: Int
    let text: LocalizedStringKey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Palette.orchard, in: Circle())
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
