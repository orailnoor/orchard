# Extend only the pinned RPC translation unit. Fail closed on upstream drift.
macro(mesh_replace anchor replacement)
    string(FIND "${RPC_SOURCE}" "${anchor}" anchor_index)
    if(anchor_index EQUAL -1)
        message(FATAL_ERROR "Missing llama.cpp RPC anchor: ${anchor}")
    endif()
    string(REPLACE "${anchor}" "${replacement}" RPC_SOURCE "${RPC_SOURCE}")
endmacro()

mesh_replace("    RPC_CMD_COUNT," "    RPC_CMD_MESH_ALLOC, RPC_CMD_MESH_SEND, RPC_CMD_MESH_RECV,
    RPC_CMD_COUNT,")
mesh_replace("struct rpc_msg_get_alignment_req {" "struct mesh_alloc_rsp { rpc_msg_alloc_buffer_rsp alloc; uint64_t base; };
struct rpc_msg_get_alignment_req {")
mesh_replace("RPC_MSG_TYPES(RPC_CMD_ALLOC_BUFFER," "RPC_MSG_TYPES(RPC_CMD_MESH_ALLOC, rpc_msg_alloc_buffer_req, mesh_alloc_rsp);
RPC_MSG_TYPES(RPC_CMD_MESH_SEND, rpc_msg_get_tensor_req, rpc_msg_copy_tensor_rsp);
RPC_MSG_TYPES(RPC_CMD_MESH_RECV, rpc_msg_get_tensor_req, rpc_msg_copy_tensor_rsp);
RPC_MSG_TYPES(RPC_CMD_ALLOC_BUFFER,")
mesh_replace("    bool start(const std::string & endpoint);" "    bool mesh = false;
    std::string mesh_endpoint, mesh_next;
    bool start(const std::string & endpoint);")
mesh_replace("    if (!mesh_authenticate_bridge(endpoint, sock))" "    mesh_endpoint = endpoint;
    if (!mesh_authenticate_bridge(endpoint, sock, mesh, mesh_next))")
mesh_replace("    const auto response = dispatcher->call<RPC_CMD_ALLOC_BUFFER>({ buft_ctx->device, size });"
"    mesh_alloc_rsp allocation = {};
    if (dispatcher->mesh) {
        allocation = dispatcher->call<RPC_CMD_MESH_ALLOC>({ buft_ctx->device, size });
    } else {
        allocation.alloc = dispatcher->call<RPC_CMD_ALLOC_BUFFER>({ buft_ctx->device, size });
    }
    const auto & response = allocation.alloc;")
mesh_replace("buffer_context{dispatcher, nullptr, response.remote_ptr}" "buffer_context{dispatcher, reinterpret_cast<void *>(allocation.base), response.remote_ptr}")
mesh_replace("    bool copy_tensor(const rpc_msg_copy_tensor_req" "    bool mesh_allocate(const rpc_msg_alloc_buffer_req &, mesh_alloc_rsp &);
    bool mesh_send(const rpc_msg_get_tensor_req &, rpc_msg_copy_tensor_rsp &);
    bool mesh_recv(const rpc_msg_get_tensor_req &, rpc_msg_copy_tensor_rsp &);
    bool copy_tensor(const rpc_msg_copy_tensor_req")
mesh_replace("                case RPC_CMD_COPY_TENSOR:" "                case RPC_CMD_MESH_ALLOC: ok = rpc_serve<RPC_CMD_MESH_ALLOC>(sock, server, &rpc_server::mesh_allocate); break;
                case RPC_CMD_MESH_SEND: ok = rpc_serve<RPC_CMD_MESH_SEND>(sock, server, &rpc_server::mesh_send); break;
                case RPC_CMD_MESH_RECV: ok = rpc_serve<RPC_CMD_MESH_RECV>(sock, server, &rpc_server::mesh_recv); break;
                case RPC_CMD_COPY_TENSOR:")
mesh_replace("static bool ggml_backend_rpc_buffer_cpy_tensor(" "static bool mesh_copy(rpc_dispatcher &, rpc_dispatcher &, const ggml_tensor *, const ggml_tensor *);
static bool ggml_backend_rpc_buffer_cpy_tensor(")
mesh_replace("if (src_ctx->dispatcher != dst_ctx->dispatcher) {" "if (src_ctx->dispatcher != dst_ctx->dispatcher) {
            if (mesh_copy(*src_ctx->dispatcher, *dst_ctx->dispatcher, src, dst)) return true;")
mesh_replace("            if (trace) {" "            mesh_record(msg_ptr->cmd, msg_ptr->output != nullptr, std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now() - t0).count());
            if (trace) {")
# FREE_BUFFER has no response. An idle peer may already have gone away during unload.
mesh_replace("                RPC_STATUS_ASSERT(status);" "                if (msg_ptr->cmd != RPC_CMD_FREE_BUFFER) { RPC_STATUS_ASSERT(status); }")
