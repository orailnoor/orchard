import CryptoKit
import Foundation
import SwiftUI

/// A GGUF file that can be downloaded from Hugging Face.
struct RemoteModel: Identifiable, Hashable {
    var repo: String
    var file: String
    var bytes: Int64
    var sha256: String?
    var title: String
    var summary: String = ""
    var tags: [String] = []

    var id: String { "\(repo)/\(file)" }
    var url: URL { URL(string: "https://huggingface.co/\(repo)/resolve/main/\(file)")! }
    var quant: String {
        let upper = file.uppercased()
        for q in ["UD-IQ2_XXS", "UD-IQ2_M", "IQ2_XXS", "IQ2_M", "IQ3_XXS", "IQ3_XS", "IQ3_M", "IQ4_XS", "Q2_K", "Q3_K_S", "Q3_K_M",
                  "Q3_K_L", "Q4_K_S", "Q4_K_M", "Q4_0", "Q5_K_S", "Q5_K_M", "Q6_K", "Q8_0", "MXFP4", "BF16", "F16"]
        where upper.contains(q) { return q }
        return "GGUF"
    }
}

/// Hand-picked models that run well on Apple devices, from small enough for
/// the Mac alone to ones that need the whole orchard. Sizes and hashes are
/// from Hugging Face.
enum Catalog {
    static let models: [RemoteModel] = [
        RemoteModel(repo: "unsloth/Qwen3-1.7B-GGUF", file: "Qwen3-1.7B-Q4_K_M.gguf", bytes: 1_107_409_472,
                    sha256: "b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897",
                    title: "Qwen3 1.7B", summary: "Tiny and quick. Good for trying Orchard.", tags: ["Fast", "Thinking"]),
        RemoteModel(repo: "bartowski/Llama-3.2-3B-Instruct-GGUF", file: "Llama-3.2-3B-Instruct-Q4_K_M.gguf", bytes: 2_019_377_696,
                    sha256: "6c1a2b41161032677be168d354123594c0e6e67d2b9227c84f296ad037c728ff",
                    title: "Llama 3.2 3B Instruct", summary: "Meta's small chat model.", tags: ["Fast"]),
        RemoteModel(repo: "unsloth/Qwen3-4B-Instruct-2507-GGUF", file: "Qwen3-4B-Instruct-2507-Q4_K_M.gguf", bytes: 2_497_281_120,
                    sha256: "3605803b982cb64aead44f6c1b2ae36e3acdb41d8e46c8a94c6533bc4c67e597",
                    title: "Qwen3 4B Instruct 2507", summary: "Strong for its size; answers without thinking.", tags: ["Fast"]),
        RemoteModel(repo: "unsloth/Qwen3-8B-GGUF", file: "Qwen3-8B-Q4_K_M.gguf", bytes: 5_027_784_512,
                    sha256: "120307ba529eb2439d6c430d94104dabd578497bc7bfe7e322b5d9933b449bd4",
                    title: "Qwen3 8B", summary: "All-rounder with a thinking mode.", tags: ["Thinking"]),
        RemoteModel(repo: "bartowski/google_gemma-3-12b-it-GGUF", file: "google_gemma-3-12b-it-Q4_K_M.gguf", bytes: 7_300_575_264,
                    sha256: "fc57f67efa46d711c346e587cbef7d049e95f3df8db2eb2271153343ef0acc7b",
                    title: "Gemma 3 12B", summary: "Google's mid-size model: good writing and languages.", tags: ["Writing"]),
        RemoteModel(repo: "unsloth/Qwen3-14B-GGUF", file: "Qwen3-14B-Q4_K_M.gguf", bytes: 9_001_753_984,
                    sha256: "5eaa0870bd81ed3b58a630a271234cfa604e43ffb3a19cd68e54a80dd9d52a66",
                    title: "Qwen3 14B", summary: "Best quality per GB at Q4 for a small cluster.", tags: ["Thinking", "Coding"]),
        RemoteModel(repo: "bartowski/mistralai_Mistral-Small-3.2-24B-Instruct-2506-GGUF",
                    file: "mistralai_Mistral-Small-3.2-24B-Instruct-2506-IQ3_XXS.gguf", bytes: 9_280_598_144,
                    sha256: "2e10702bc47538772f2d016d8288d5fd32b8f54f35b77892ce322124e66c013a",
                    title: "Mistral Small 3.2 24B", summary: "24B at 3-bit: big model, small footprint.", tags: ["Large"]),
        RemoteModel(repo: "unsloth/gemma-4-26B-A4B-it-GGUF", file: "gemma-4-26B-A4B-it-UD-IQ2_M.gguf", bytes: 10_014_755_296,
                    sha256: "3fe245f4436ab44c103291222e81c514e53ca382871b555df24fea11e36b3c3a",
                    title: "Gemma 4 26B-A4B", summary: "Mixture of experts, 4B active: fast for its size.", tags: ["Large", "MoE"]),
        RemoteModel(repo: "unsloth/Qwen3-30B-A3B-Instruct-2507-GGUF", file: "Qwen3-30B-A3B-Instruct-2507-UD-IQ2_XXS.gguf", bytes: 10_341_814_688,
                    sha256: "aa0b04ac05f71aa94b542b074500b3de956608365e74f0e1d97ae0d6a6380269",
                    title: "Qwen3 30B-A3B Instruct", summary: "Mixture of experts, 3B active, 2-bit.", tags: ["Large", "MoE"]),
        RemoteModel(repo: "bartowski/google_gemma-3-27b-it-GGUF", file: "google_gemma-3-27b-it-IQ3_XXS.gguf", bytes: 10_716_240_512,
                    sha256: "194f643e0d6acdd471f2a52f3eef2617aa84b39c23b596ac1619f8fa4fc71606",
                    title: "Gemma 3 27B", summary: "Tested on Mac + iPad + iPhone: 3.4 tok/s, 10 tok/s on edits.", tags: ["Large"]),
        RemoteModel(repo: "ggml-org/gpt-oss-20b-GGUF", file: "gpt-oss-20b-MXFP4.gguf", bytes: 12_109_566_624,
                    sha256: "27cd6c432c7672cb812a92f611cf3ba7bbc35928262bb1e1253ff4ee6ae35901",
                    title: "gpt-oss 20B", summary: "OpenAI's open-weight model, mixture of experts.", tags: ["Large", "MoE", "Thinking"]),
    ]
}

/// Searches Hugging Face for GGUF repos and lists their files.
enum HuggingFace {
    struct Repo: Identifiable, Hashable, Decodable {
        let id: String
        let downloads: Int?
        let likes: Int?
    }

    static func search(_ query: String) async throws -> [Repo] {
        var c = URLComponents(string: "https://huggingface.co/api/models")!
        c.queryItems = [
            URLQueryItem(name: "search", value: query),
            URLQueryItem(name: "filter", value: "gguf"),
            URLQueryItem(name: "sort", value: "downloads"),
            URLQueryItem(name: "limit", value: "30"),
        ]
        let (data, _) = try await URLSession.shared.data(from: c.url!)
        return try JSONDecoder().decode([Repo].self, from: data)
    }

    private struct Entry: Decodable {
        struct LFS: Decodable { let oid: String? }
        let type: String
        let path: String
        let size: Int64?
        let lfs: LFS?
    }

    /// GGUF files in a repo (folders one level deep, as some repos group by quant).
    static func files(in repo: String) async throws -> [RemoteModel] {
        func list(_ path: String) async throws -> [Entry] {
            let url = URL(string: "https://huggingface.co/api/models/\(repo)/tree/main\(path.isEmpty ? "" : "/" + path)")!
            let (data, _) = try await URLSession.shared.data(from: url)
            return try JSONDecoder().decode([Entry].self, from: data)
        }
        var entries = try await list("")
        for dir in entries where dir.type == "directory" {
            entries += (try? await list(dir.path)) ?? []
        }
        return entries
            .filter { $0.type == "file" && $0.path.lowercased().hasSuffix(".gguf") && !$0.path.lowercased().contains("mmproj") }
            .map { e in
                RemoteModel(repo: repo, file: e.path, bytes: e.size ?? 0, sha256: e.lfs?.oid,
                            title: (e.path as NSString).lastPathComponent, tags: e.path.contains("-of-0") ? ["Split"] : [])
            }
            .sorted { $0.bytes < $1.bytes }
    }
}

/// Downloads GGUFs into the models folder: resumable, retried on network
/// changes, and checked against Hugging Face's SHA-256 before use.
@MainActor
final class DownloadManager: NSObject, ObservableObject {
    struct Item: Identifiable, Equatable {
        enum Phase: Equatable { case downloading, paused, verifying, done, failed(String) }
        let model: RemoteModel
        var phase: Phase = .downloading
        var received: Int64 = 0
        var total: Int64
        var bytesPerSecond: Double = 0
        var id: String { model.id }
        var fraction: Double { total > 0 ? min(1, Double(received) / Double(total)) : 0 }
    }

    @Published private(set) var items: [Item] = []
    var active: [Item] { items.filter { $0.phase == .downloading || $0.phase == .verifying } }

    var destination: () -> URL = { ModelLibrary.defaultFolder }
    var onFinished: () -> Void = {}

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 60 * 60 * 24
        config.waitsForConnectivity = true
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var resumeData: [String: Data] = [:]
    private var retries: [String: Int] = [:]
    private var speedMark: [String: (Date, Int64)] = [:]

    func item(for model: RemoteModel) -> Item? { items.first { $0.id == model.id } }

    func start(_ model: RemoteModel) {
        let free = (try? destination().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? .max
        if free < model.bytes + (1 << 30) {
            let need = ByteCountFormatter.string(fromByteCount: model.bytes + (1 << 30), countStyle: .file)
            let have = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
            items.removeAll { $0.id == model.id }
            items.append(Item(model: model, phase: .failed("Not enough disk space: needs \(need), \(have) free."), total: model.bytes))
            return
        }
        if let i = items.firstIndex(where: { $0.id == model.id }) {
            items[i].phase = .downloading
        } else {
            items.append(Item(model: model, total: model.bytes))
        }
        retries[model.id] = 0
        launch(model)
    }

    func pause(_ model: RemoteModel) {
        tasks[model.id]?.cancel { [weak self] data in
            Task { @MainActor in self?.resumeData[model.id] = data }
        }
        tasks[model.id] = nil
        set(model.id) { $0.phase = .paused; $0.bytesPerSecond = 0 }
    }

    func cancel(_ model: RemoteModel) {
        tasks[model.id]?.cancel()
        tasks[model.id] = nil
        resumeData[model.id] = nil
        items.removeAll { $0.id == model.id }
    }

    func dismiss(_ model: RemoteModel) { items.removeAll { $0.id == model.id } }

    private func launch(_ model: RemoteModel) {
        let task: URLSessionDownloadTask
        if let data = resumeData.removeValue(forKey: model.id) {
            task = session.downloadTask(withResumeData: data)
        } else {
            task = session.downloadTask(with: model.url)
        }
        task.taskDescription = model.id
        tasks[model.id] = task
        speedMark[model.id] = (Date(), item(for: model)?.received ?? 0)
        task.resume()
    }

    private func set(_ id: String, _ change: (inout Item) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
    }

    fileprivate func progress(_ id: String, received: Int64, total: Int64) {
        set(id) { item in
            item.received = received
            if total > 0 { item.total = total }
            if let (t0, b0) = speedMark[id] {
                let dt = Date().timeIntervalSince(t0)
                if dt > 1.5 {
                    item.bytesPerSecond = Double(received - b0) / dt
                    speedMark[id] = (Date(), received)
                }
            }
        }
    }

    fileprivate func finished(_ id: String, file: URL) {
        tasks[id] = nil
        guard let model = items.first(where: { $0.id == id })?.model else { return }
        set(id) { $0.phase = .verifying; $0.bytesPerSecond = 0 }
        let dest = destination().appendingPathComponent((model.file as NSString).lastPathComponent)
        Task.detached(priority: .utility) {
            let result: String? = {
                if let expected = model.sha256, expected.count == 64 {
                    guard let digest = Self.sha256(of: file) else { return "Couldn't read the download." }
                    if digest != expected { return "The download was corrupted (checksum mismatch). Try again." }
                }
                do {
                    try? FileManager.default.removeItem(at: dest)
                    try FileManager.default.moveItem(at: file, to: dest)
                    try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dest.path)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }()
            await MainActor.run {
                self.set(id) { $0.phase = result.map { .failed($0) } ?? .done }
                if result == nil { self.onFinished() }
            }
        }
    }

    fileprivate func failed(_ id: String, error: Error) {
        tasks[id] = nil
        let ns = error as NSError
        if ns.code == NSURLErrorCancelled { return }
        if let data = ns.userInfo[NSURLSessionDownloadTaskResumeData] as? Data { resumeData[id] = data }
        let n = (retries[id] ?? 0) + 1
        retries[id] = n
        guard let model = items.first(where: { $0.id == id })?.model else { return }
        if n <= 20 {
            // Network switch, sleep, flaky Wi-Fi: resume where it stopped.
            Task {
                try? await Task.sleep(for: .seconds(min(30, 2 * n)))
                if self.items.first(where: { $0.id == id })?.phase == .downloading { self.launch(model) }
            }
        } else {
            set(id) { $0.phase = .failed(error.localizedDescription) }
        }
    }

    /// Streams the file through SHA-256 in 8 MB chunks.
    nonisolated static func sha256(of url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try? h.read(upToCount: 8 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = downloadTask.taskDescription else { return }
        Task { @MainActor in self.progress(id, received: totalBytesWritten, total: totalBytesExpectedToWrite) }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            Task { @MainActor in self.failed(id, error: URLError(.badServerResponse)) }
            return
        }
        // The temp file is deleted when this returns: move it somewhere safe first.
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gguf")
        do {
            try FileManager.default.moveItem(at: location, to: keep)
        } catch {
            Task { @MainActor in self.failed(id, error: error) }
            return
        }
        Task { @MainActor in self.finished(id, file: keep) }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let id = task.taskDescription else { return }
        Task { @MainActor in self.failed(id, error: error) }
    }
}
