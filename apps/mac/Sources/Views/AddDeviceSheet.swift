import SwiftUI

struct AddDeviceSheet: View {
    @EnvironmentObject var cluster: ClusterStore
    @Environment(\.dismiss) private var dismiss

    enum Mode: String, CaseIterable { case nearby = "Nearby", scan = "Scan Code", address = "Address" }
    @State private var mode: Mode = .nearby
    @State private var error: String?
    @State private var busyID: String?
    @State private var address = ""
    @State private var added: String?

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Text("Add a device").font(.title2.weight(.semibold))
                Text("Open Orchard on your iPhone or iPad. Keep it on this Mac's Wi-Fi, or plug it in with USB-C for the fastest link.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                Picker("", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 320)
                .padding(.top, 12)
            }
            .padding(.top, 26)
            .padding(.horizontal, 24)

            Group {
                switch mode {
                case .nearby: nearbyList
                case .scan: scanner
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
        .frame(width: 540)
        .animation(.smooth, value: error)
        .animation(.smooth, value: added)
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

    // MARK: Scan

    private var scanner: some View {
        VStack(spacing: 12) {
            QRScannerView { code in
                guard busyID == nil else { return }
                guard let c = WorkerCode(string: code) else {
                    error = "That code isn't from Orchard."
                    return
                }
                guard !cluster.isAdded(c.id) else {
                    report(nil, name: c.name)
                    return
                }
                busyID = c.id
                Task {
                    let err = await cluster.add(code: c)
                    busyID = nil
                    report(err, name: c.name)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(alignment: .center) {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(.white.opacity(0.9), lineWidth: 3)
                    .frame(width: 180, height: 180)
                    .shadow(radius: 6)
            }
            .overlay(alignment: .bottom) {
                if busyID != nil {
                    Label("Connecting…", systemImage: "antenna.radiowaves.left.and.right")
                        .padding(8)
                        .background(.regularMaterial, in: Capsule())
                        .padding(10)
                }
            }
            Text("Hold the code shown in Orchard on your iPhone or iPad up to the Mac's camera.")
                .font(.callout)
                .foregroundStyle(.secondary)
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
