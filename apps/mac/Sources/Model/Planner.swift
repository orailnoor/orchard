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

    /// Picks the fewest devices that can hold the model: the Mac alone if it
    /// fits (fastest: no network in the loop), else the Mac plus workers in
    /// order (USB-C before Wi-Fi, then faster memory), because every extra
    /// device costs a round trip per token. The Mac always keeps the output
    /// layer, so the logits never cross the network.
    ///
    /// Within that set, every device fills the same fraction of its budget.
    /// Measured (8B, Mac + iPad over USB-C): the ratio barely changes speed,
    /// 10.2–12 tok/s from 9/27 to 27/9, while filling the 8 GB Mac to the
    /// brim risks paging; so headroom is shared instead.
    static func plan(model m: GGUFInfo, mac: PlanDevice, workers: [PlanDevice], context: Int, kvBytesPerElement: Double) -> Plan {
        let kv = m.kvBytesPerLayer(context: context, bytesPerElement: kvBytesPerElement)
        let perLayer = m.averageLayerBytes + kv
        let total = m.layerCount
        guard perLayer > 0, total > 0 else {
            return Plan(shares: [PlanShare(device: mac, layers: 0, bytes: 0)], fits: false,
                        shortfallBytes: m.fileBytes, missingLayers: 0, context: context)
        }
        let macFixed = m.outputBytes + macOverhead(m)
        let macCap = max(0, min(total, Int((mac.budgetBytes - macFixed) / perLayer)))

        let ordered = workers.sorted {
            if ($0.link == .usb) != ($1.link == .usb) { return $0.link == .usb }
            return $0.bandwidthGBs > $1.bandwidthGBs
        }
        var chosen: [(PlanDevice, Int)] = []
        var capacity = macCap
        for w in ordered where capacity < total {
            let cap = max(0, Int((w.budgetBytes - workerOverhead) / perLayer))
            guard cap > 0 else { continue }
            chosen.append((w, cap))
            capacity += cap
        }

        // Same fill fraction everywhere; hand out rounding leftovers to the
        // devices with the most room.
        let need = min(total, capacity)
        let fraction = capacity > 0 ? Double(need) / Double(capacity) : 0
        var counts = chosen.map { Int(Double($0.1) * fraction) }
        var macLayers = Int(Double(macCap) * fraction)
        var left = need - macLayers - counts.reduce(0, +)
        while left > 0 {
            var best = -1
            var bestRoom = macCap - macLayers
            for (i, c) in chosen.enumerated() where c.1 - counts[i] > bestRoom {
                best = i; bestRoom = c.1 - counts[i]
            }
            if bestRoom <= 0 { break }
            if best < 0 { macLayers += 1 } else { counts[best] += 1 }
            left -= 1
        }

        let workerShares = zip(chosen, counts).compactMap { (c, n) -> PlanShare? in
            n > 0 ? PlanShare(device: c.0, layers: n, bytes: Int64(n) * perLayer + workerOverhead) : nil
        }
        let macShare = PlanShare(device: mac, layers: macLayers, bytes: Int64(macLayers) * perLayer + macFixed)
        let missing = total - need
        return Plan(shares: workerShares + [macShare], fits: missing == 0,
                    shortfallBytes: Int64(missing) * perLayer, missingLayers: missing, context: context)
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
