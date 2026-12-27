// Included from runtime.cpp so the probe uses the same backend as inference.
#include "ggml-alloc.h"
#include <chrono>

// Decode-like matrix-vector throughput. Express work in decimal GB of F16
// weights read per second. This is a ranking signal, not a tokens/s estimate.
EXPORT double orchard_benchmark(int threads) {
    try {
        auto device = local_device();
        if (!device || orchard_available_memory() < (128u << 20)) return 0;
        std::unique_ptr<ggml_backend, decltype(&ggml_backend_free)> backend(
            ggml_backend_dev_init(device, nullptr), ggml_backend_free);
        if (!backend) return 0;
        if (auto reg = ggml_backend_dev_backend_reg(device)) {
            auto set_threads = reinterpret_cast<ggml_backend_set_n_threads_t>(
                ggml_backend_reg_get_proc_address(reg, "ggml_backend_set_n_threads"));
            if (set_threads) set_threads(backend.get(), threads);
        }

        constexpr int cols = 4096, rows = 2048;
        const size_t overhead = 4 * ggml_tensor_overhead() + ggml_graph_overhead();
        std::unique_ptr<ggml_context, decltype(&ggml_free)> ctx(
            ggml_init({overhead, nullptr, true}), ggml_free);
        if (!ctx) return 0;
        auto weights = ggml_new_tensor_2d(ctx.get(), GGML_TYPE_F16, cols, rows);
        auto input = ggml_new_tensor_1d(ctx.get(), GGML_TYPE_F32, cols);
        auto output = ggml_mul_mat(ctx.get(), weights, input);
        if (!ggml_backend_supports_op(backend.get(), output)) return 0;
        auto graph = ggml_new_graph(ctx.get());
        ggml_build_forward_expand(graph, output);
        std::unique_ptr<ggml_backend_buffer, decltype(&ggml_backend_buffer_free)> buffer(
            ggml_backend_alloc_ctx_tensors(ctx.get(), backend.get()), ggml_backend_buffer_free);
        if (!buffer) return 0;
        // Bound scratch memory even on phones. Populate all 16 MiB of weights.
        const std::vector<ggml_fp16_t> chunk(cols * 128, ggml_fp32_to_fp16(1.0f / cols));
        const size_t chunk_bytes = chunk.size() * sizeof(ggml_fp16_t);
        for (size_t i = 0; i < ggml_nbytes(weights); i += chunk_bytes) {
            ggml_backend_tensor_set(weights, chunk.data(), i, chunk_bytes);
        }
        const std::vector<float> values(cols, 1.0f);
        ggml_backend_tensor_set(input, values.data(), 0, ggml_nbytes(input));
        // Exclude backend compilation and allocation. Check that real work ran.
        if (ggml_backend_graph_compute(backend.get(), graph) != GGML_STATUS_SUCCESS) return 0;
        float sample = 0;
        ggml_backend_tensor_get(output, &sample, 0, sizeof(sample));
        if (!(sample > 0.95f && sample < 1.05f)) return 0;

        using clock = std::chrono::steady_clock;
        const auto start = clock::now();
        int runs = 0;
        do {
            if (ggml_backend_graph_compute(backend.get(), graph) != GGML_STATUS_SUCCESS) return 0;
            ++runs;
        } while (runs < 64 && clock::now() - start < std::chrono::milliseconds(40));
        const double seconds = std::chrono::duration<double>(clock::now() - start).count();
        return seconds > 0 ? ggml_nbytes(weights) * runs / (seconds * 1e9) : 0;
    } catch (...) {
        return 0;
    }
}
