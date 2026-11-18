import Foundation

/// Reads what the planner needs from a GGUF file's header: architecture,
/// layer count, attention shape and the byte size of every tensor.
struct GGUFInfo: Hashable {
    var url: URL
    var name: String
    var architecture: String
    var fileBytes: Int64
    var layerCount: Int
    /// Bytes of each repeating block (blk.N.*).
    var layerBytes: [Int64]
    /// Bytes of the output projection (or the tied token embedding, which
    /// llama.cpp duplicates onto the output device).
    var outputBytes: Int64
    var vocabSize: Int
    var embeddingLength: Int
    var headCountKV: Int
    var keyLength: Int
    var valueLength: Int
    var contextLength: Int
    var slidingWindow: Int?
    var quantization: String

    var averageLayerBytes: Int64 { layerBytes.isEmpty ? 0 : layerBytes.reduce(0, +) / Int64(layerBytes.count) }

    /// KV cache bytes for one layer at `context` tokens (f16, both K and V).
    func kvBytesPerLayer(context: Int, bytesPerElement: Double = 2) -> Int64 {
        var ctx = context
        // Gemma 2/3 style: most layers only attend to a sliding window.
        if let w = slidingWindow, w > 0, w < context {
            let globalEvery = architecture.hasPrefix("gemma3") ? 6 : 2
            ctx = (context + w * (globalEvery - 1)) / globalEvery
        }
        return Int64(Double(headCountKV * (keyLength + valueLength) * ctx) * bytesPerElement)
    }
}

enum GGUFError: LocalizedError {
    case notGGUF, truncated, unsupported(UInt32)
    var errorDescription: String? {
        switch self {
        case .notGGUF: return "Not a GGUF model file"
        case .truncated: return "The model file is incomplete"
        case .unsupported(let v): return "Unsupported GGUF version \(v)"
        }
    }
}

enum GGUFReader {
    static func read(_ url: URL) throws -> GGUFInfo {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        var r = Cursor(data: data)
        guard try r.u32() == 0x4655_4747 else { throw GGUFError.notGGUF }  // "GGUF"
        let version = try r.u32()
        guard version >= 2 else { throw GGUFError.unsupported(version) }
        let tensorCount = Int(try r.u64())
        let kvCount = Int(try r.u64())

        var meta: [String: Any] = [:]
        for _ in 0..<kvCount {
            let key = try r.string()
            let type = try r.u32()
            // Skip big arrays (tokenizer) cheaply; keep only their length.
            meta[key] = try r.value(type: type, keepArrays: false)
        }

        var tensors: [(name: String, offset: UInt64, elements: Int64, type: UInt32)] = []
        tensors.reserveCapacity(tensorCount)
        for _ in 0..<tensorCount {
            let name = try r.string()
            let nDims = Int(try r.u32())
            var elements: Int64 = 1
            for _ in 0..<nDims { elements *= Int64(try r.u64()) }
            let type = try r.u32()
            let offset = try r.u64()
            tensors.append((name, offset, elements, type))
        }
        let alignment = (meta["general.alignment"] as? Int) ?? 32
        let dataStart = Int64((r.pos + alignment - 1) / alignment * alignment)
        let fileBytes = Int64(data.count)

        // Tensor sizes from the gaps between offsets (includes ≤32 B padding).
        let sorted = tensors.sorted { $0.offset < $1.offset }
        // A download still in progress has its header but not all the data.
        if let last = sorted.last, dataStart + Int64(last.offset) >= fileBytes { throw GGUFError.truncated }
        var size: [String: Int64] = [:]
        for (i, t) in sorted.enumerated() {
            let end = i + 1 < sorted.count ? Int64(sorted[i + 1].offset) : fileBytes - dataStart
            size[t.name] = end - Int64(t.offset)
        }

        let arch = (meta["general.architecture"] as? String) ?? "llama"
        func int(_ k: String) -> Int? { meta["\(arch).\(k)"] as? Int }
        let layers = int("block_count") ?? 0
        var layerBytes = [Int64](repeating: 0, count: layers)
        for t in tensors where t.name.hasPrefix("blk.") {
            let parts = t.name.split(separator: ".")
            if parts.count > 1, let i = Int(parts[1]), i < layers { layerBytes[i] += size[t.name] ?? 0 }
        }
        let output = size["output.weight"] ?? size["token_embd.weight"] ?? 0
        let embd = int("embedding_length") ?? 0
        let heads = int("attention.head_count") ?? 1
        let headDim = embd / max(1, heads)
        let vocab = (meta["\(arch).vocab_size"] as? Int)
            ?? (meta["tokenizer.ggml.tokens"] as? Int)
            ?? 32000
        let fileType = (meta["general.file_type"] as? Int) ?? -1

        return GGUFInfo(
            url: url,
            name: (meta["general.name"] as? String) ?? url.deletingPathExtension().lastPathComponent,
            architecture: arch,
            fileBytes: fileBytes,
            layerCount: layers,
            layerBytes: layerBytes,
            outputBytes: output,
            vocabSize: vocab,
            embeddingLength: embd,
            headCountKV: int("attention.head_count_kv") ?? heads,
            keyLength: int("attention.key_length") ?? headDim,
            valueLength: int("attention.value_length") ?? headDim,
            contextLength: int("context_length") ?? 4096,
            slidingWindow: int("attention.sliding_window"),
            quantization: quantName(fileType, fallback: url.lastPathComponent)
        )
    }

    private static func quantName(_ fileType: Int, fallback: String) -> String {
        let names = [0: "F32", 1: "F16", 2: "Q4_0", 3: "Q4_1", 7: "Q8_0", 8: "Q5_0", 9: "Q5_1",
                     10: "Q2_K", 11: "Q3_K_S", 12: "Q3_K_M", 13: "Q3_K_L", 14: "Q4_K_S", 15: "Q4_K_M",
                     16: "Q5_K_S", 17: "Q5_K_M", 18: "Q6_K", 19: "IQ2_XXS", 20: "IQ2_XS", 21: "Q2_K_S",
                     22: "IQ3_XS", 23: "IQ3_XXS", 24: "IQ1_S", 25: "IQ4_NL", 26: "IQ3_S", 27: "IQ3_M",
                     28: "IQ2_S", 29: "IQ2_M", 30: "IQ4_XS", 31: "IQ1_M", 32: "BF16", 38: "MXFP4"]
        if let n = names[fileType] { return n }
        let upper = fallback.uppercased()
        for n in names.values.sorted(by: { $0.count > $1.count }) where upper.contains(n) { return n }
        return "GGUF"
    }

    private struct Cursor {
        let data: Data
        var pos = 0

        mutating func bytes(_ n: Int) throws -> Data {
            guard pos + n <= data.count else { throw GGUFError.truncated }
            defer { pos += n }
            return data[data.startIndex + pos ..< data.startIndex + pos + n]
        }
        mutating func skip(_ n: Int) throws {
            guard pos + n <= data.count else { throw GGUFError.truncated }
            pos += n
        }
        mutating func int<T: FixedWidthInteger>(_: T.Type) throws -> T {
            let d = try bytes(MemoryLayout<T>.size)
            return d.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(as: T.self)) }
        }
        mutating func u32() throws -> UInt32 { try int(UInt32.self) }
        mutating func u64() throws -> UInt64 { try int(UInt64.self) }
        mutating func string() throws -> String {
            let n = Int(try u64())
            return String(decoding: try bytes(n), as: UTF8.self)
        }

        static let fixedSize: [UInt32: Int] = [0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 1, 10: 8, 11: 8, 12: 8]

        mutating func value(type: UInt32, keepArrays: Bool) throws -> Any {
            switch type {
            case 0: return Int(try int(UInt8.self))
            case 1: return Int(try int(Int8.self))
            case 2: return Int(try int(UInt16.self))
            case 3: return Int(try int(Int16.self))
            case 4: return Int(try int(UInt32.self))
            case 5: return Int(try int(Int32.self))
            case 6: return Double(Float(bitPattern: try u32()))
            case 7: return try int(UInt8.self) != 0
            case 8: return try string()
            case 9:
                let elemType = try u32()
                let n = Int(try u64())
                if let size = Self.fixedSize[elemType] {
                    try skip(size * n)
                } else {
                    for _ in 0..<n { _ = try value(type: elemType, keepArrays: false) }
                }
                return n  // arrays: just their length (e.g. vocab size)
            case 10: return Int(truncatingIfNeeded: try u64())
            case 11: return Int(try int(Int64.self))
            case 12: return Double(bitPattern: try u64())
            default: throw GGUFError.truncated
            }
        }
    }
}
