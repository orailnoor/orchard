// Compiled into llama.cpp's pinned ggml-rpc translation unit.
static std::mutex mesh_bridge_mutex;
static std::unordered_map<std::string, std::string> mesh_bridge_tokens;

void mesh_set_bridge_token(const std::string & endpoint, const char * token) {
    std::lock_guard<std::mutex> lock(mesh_bridge_mutex);
    if (token) {
        mesh_bridge_tokens[endpoint] = token;
    } else {
        mesh_bridge_tokens.erase(endpoint);
    }
}

static bool mesh_authenticate_bridge(const std::string & endpoint, const socket_ptr & sock, bool & mesh, std::string & next) {
    std::lock_guard<std::mutex> lock(mesh_bridge_mutex);
    const auto token = mesh_bridge_tokens.find(endpoint);
    if (token == mesh_bridge_tokens.end()) {
        return false;
    }
    // Optional metadata after the key stays local to the native bridge.
    const auto split = token->second.find(':');
    mesh = split != std::string::npos;
    if (mesh) next = "127.0.0.1:" + token->second.substr(split + 1);
    auto key = token->second.substr(0, split);
    return sock->send_data(key.data(), key.size());
}

// Worker lanes carry only activation bytes. Both tensor descriptors come from
// each worker's authenticated host, never from the adjacent compute peer.
static thread_local socket_ptr mesh_in, mesh_out;
static constexpr size_t mesh_limit = 16 * 1024 * 1024;
static std::atomic<uint64_t> mesh_metrics[8]{};
static void mesh_record(int cmd, bool response, int64_t elapsed) {
    ++mesh_metrics[0];
    if (response) {
        ++mesh_metrics[1];
        mesh_metrics[2] += elapsed;
    }
    if (cmd == RPC_CMD_MESH_ALLOC) ++mesh_metrics[3];
    if (cmd == RPC_CMD_GRAPH_RECOMPUTE) ++mesh_metrics[4];
}

#if defined(_WIN32)
#define MESH_EXPORT extern "C" __declspec(dllexport)
#else
#define MESH_EXPORT extern "C" __attribute__((visibility("default")))
#endif
MESH_EXPORT uint64_t orchard_rpc_metric(int index) {
    return index >= 0 && index < 8 ? mesh_metrics[index].load() : 0;
}

bool rpc_server::mesh_allocate(const rpc_msg_alloc_buffer_req & req, mesh_alloc_rsp & rsp) {
    if (!alloc_buffer(req, rsp.alloc)) return false;
    if (!rsp.alloc.remote_ptr) return true;
    rpc_msg_buffer_get_base_rsp base{};
    if (!buffer_get_base({rsp.alloc.remote_ptr}, base)) return false;
    rsp.base = base.base_ptr;
    return true;
}

bool rpc_server::mesh_send(const rpc_msg_get_tensor_req & req, rpc_msg_copy_tensor_rsp & rsp) {
    if (!mesh_out || !req.size || req.size > mesh_limit) return true;
    std::vector<uint8_t> data;
    if (!get_tensor(req, data) || !mesh_out->send_data(&req.size, sizeof(req.size)) ||
        !mesh_out->send_data(data.data(), data.size()) || !mesh_out->flush()) {
        mesh_out.reset();
        return true;
    }
    rsp.result = 1;
    return true;
}

bool rpc_server::mesh_recv(const rpc_msg_get_tensor_req & req, rpc_msg_copy_tensor_rsp & rsp) {
    if (!mesh_in || !req.size || req.size > mesh_limit) return true;
    sync_all_backends();
    auto tensor = deserialize_tensor(request_ctx(), &req.tensor);
    if (!rpc_check_region(__func__, tensor, req.offset, req.size)) return false;
    std::vector<uint8_t> data(req.size);
    // The Dart relay uses this length to validate the frame and bound the wait.
    if (!mesh_in->send_data(&req.size, sizeof(req.size)) || !mesh_in->flush() ||
        !mesh_in->recv_data(data.data(), data.size())) {
        mesh_in.reset();
        return true;
    }
    ggml_backend_tensor_set(tensor, data.data(), req.offset, data.size());
    rsp.result = 1;
    return true;
}

static bool mesh_copy(rpc_dispatcher & a, rpc_dispatcher & b, const ggml_tensor * src, const ggml_tensor * dst) {
    const size_t n = ggml_nbytes(src);
    if (!a.mesh || !b.mesh || a.mesh_next != b.mesh_endpoint ||
        n == 0 || n > mesh_limit || n != ggml_nbytes(dst)) return false;
    rpc_msg_copy_tensor_rsp sent{};
    a.call_async<RPC_CMD_MESH_SEND>({serialize_tensor(src), 0, n}, &sent);
    auto received = b.call<RPC_CMD_MESH_RECV>({serialize_tensor(dst), 0, n});
    a.synchronize();
    if (!sent.result || !received.result) {
        ++mesh_metrics[7];
        a.mesh_next.clear();
        return false; // standard ggml host-mediated copy
    }
    ++mesh_metrics[5];
    mesh_metrics[6] += n;
    return true;
}

static socket_ptr mesh_local(int port, const std::string & key) {
    if (port <= 0 || port > 65535) return nullptr;
    auto sock = socket_t::connect("127.0.0.1", port);
    return sock && sock->send_data(key.data(), key.size()) ? sock : nullptr;
}

int mesh_serve_rpc(int port, const char * token, const char * cache, ggml_backend_dev_t device, int threads) {
    if (!rpc_transport_init()) {
        return 1;
    }
    std::string options(token);
    auto pos = options.find(':');
    auto key = options.substr(0, pos);
    auto socket = mesh_local(port, key);
    if (!socket) {
        return 2;
    }

    std::unique_ptr<ggml_backend, decltype(&ggml_backend_free)> backend(
        ggml_backend_dev_init(device, nullptr), ggml_backend_free);
    if (!backend) {
        return 3;
    }
    auto registry = ggml_backend_dev_backend_reg(device);
    if (registry) {
        auto set_threads = reinterpret_cast<ggml_backend_set_n_threads_t>(
            ggml_backend_reg_get_proc_address(registry, "ggml_backend_set_n_threads"));
        if (set_threads) {
            set_threads(backend.get(), threads);
        }
    }
    struct reset_links {
        ~reset_links() { mesh_in.reset(); mesh_out.reset(); }
    } reset;
    if (pos != std::string::npos) {
        auto next = options.find(':', pos + 1);
        mesh_in = mesh_local(std::stoi(options.substr(pos + 1, next - pos - 1)), key);
        mesh_out = mesh_local(std::stoi(options.substr(next + 1)), key);
    }
    rpc_serve_client({backend.get()}, cache, std::move(socket));
    return 0;
}

std::shared_ptr<void> mesh_pin_bridge(const std::string & endpoint) {
    return get_dispatcher(endpoint);
}
