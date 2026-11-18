import Foundation
import Metal

/// One device as the planner sees it.
struct PlanDevice: Identifiable, Hashable {
    enum Link: String { case local, usb, wifi }
    var id: String
    var name: String
    var kind: String          // "Mac", "iPhone", "iPad"
    var link: Link
    var endpoint: String?     // "host:port" for workers
    var budgetBytes: Int64
    var bandwidthGBs: Double
}

struct PlanShare: Identifiable, Hashable {
    var device: PlanDevice
    var layers: Int
    var bytes: Int64
    var id: String { device.id }
}

struct Plan: Hashable {
    var shares: [PlanShare]           // workers first (in --rpc order), Mac last
    var fits: Bool
    var shortfallBytes: Int64
    var missingLayers: Int = 0
    var context: Int

    var workers: [PlanShare] { shares.filter { $0.device.link != .local } }
    var totalBytes: Int64 { shares.reduce(0) { $0 + $1.bytes } }

    /// llama-server arguments for this split.
    var serverArguments: [String] {
        let used = shares.filter { $0.layers > 0 || $0.device.link == .local }
        let rpc = used.compactMap { $0.device.endpoint }
        guard !rpc.isEmpty else { return [] }
        // llama.cpp puts RPC devices first, then the Mac's Metal GPU.
        return ["--rpc", rpc.joined(separator: ","),
                "-ts", used.map { String($0.layers) }.joined(separator: ",")]
    }
}

enum Planner {
    /// Bytes the Mac's compute buffers need beyond the weights (the logits
    /// buffer grows with the vocabulary).
    static func macOverhead(_ m: GGUFInfo, ubatch: Int = 256) -> Int64 {
        Int64(m.vocabSize) * Int64(ubatch) * 4 + 350 << 20
    }
    static let workerOverhead: Int64 = 220 << 20

    /// Fills the Mac first (it keeps the output layer, so the logits never
    /// cross the network), then workers in order: USB-C before Wi-Fi, then
    /// fastest memory first. Every extra device costs a round trip per token,
    /// so devices that aren't needed stay out.
    static func plan(model m: GGUFInfo, mac: PlanDevice, workers: [PlanDevice], context: Int, kvBytesPerElement: Double) -> Plan {
        let kv = m.kvBytesPerLayer(context: context, bytesPerElement: kvBytesPerElement)
        let perLayer = m.averageLayerBytes + kv
        guard perLayer > 0, m.layerCount > 0 else {
            return Plan(shares: [PlanShare(device: mac, layers: 0, bytes: 0)], fits: false, shortfallBytes: m.fileBytes, context: context)
        }
        var remaining = m.layerCount

        let macFixed = m.outputBytes + macOverhead(m)
        let macLayers = max(0, min(remaining, Int((mac.budgetBytes - macFixed) / perLayer)))
        remaining -= macLayers

        let ordered = workers.sorted {
            if ($0.link == .usb) != ($1.link == .usb) { return $0.link == .usb }
            return $0.bandwidthGBs > $1.bandwidthGBs
        }
        var workerShares: [PlanShare] = []
        for w in ordered {
            guard remaining > 0 else { break }
            let cap = max(0, Int((w.budgetBytes - workerOverhead) / perLayer))
            let n = min(remaining, cap)
            guard n > 0 else { continue }
            remaining -= n
            workerShares.append(PlanShare(device: w, layers: n, bytes: Int64(n) * perLayer + workerOverhead))
        }
        let macShare = PlanShare(device: mac, layers: macLayers, bytes: Int64(macLayers) * perLayer + macFixed)
        return Plan(shares: workerShares + [macShare], fits: remaining == 0,
                    shortfallBytes: Int64(remaining) * perLayer, missingLayers: remaining, context: context)
    }
}

/// This Mac's GPU and memory.
enum MacInfo {
    static var chipName: String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
        return String(cString: buf)
    }

    static var physicalMemory: Int64 { Int64(ProcessInfo.processInfo.physicalMemory) }

    static var metalWorkingSet: Int64 {
        Int64(MTLCreateSystemDefaultDevice()?.recommendedMaxWorkingSetSize ?? 0)
    }

    /// Free + reclaimable (inactive, purgeable) memory right now.
    static var reclaimableMemory: Int64 {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        let page = Int64(vm_kernel_page_size)
        return (Int64(stats.free_count) + Int64(stats.inactive_count) + Int64(stats.purgeable_count)) * page
    }

    /// What the planner may fill on the Mac: ~78% of Metal's working set.
    /// Measured on an 8 GB M2: 28 of Qwen3-8B's 36 layers (~3.8 GB with
    /// cache) ran well; 32 layers was already slower (memory pressure).
    /// Free RAM isn't used: macOS compresses or pages out idle apps.
    static func budget() -> Int64 {
        Int64(Double(metalWorkingSet) * 0.78)
    }

    /// True when open apps leave less room than the budget: expect paging.
    static var underPressure: Bool { reclaimableMemory < budget() }
}
