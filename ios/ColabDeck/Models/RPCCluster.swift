import Foundation

struct RPCClusterSnapshot: Decodable {
    struct GPU: Decodable {
        let name: String?
        let vram_total_gb: Double?
        let vram_free_gb: Double?
    }
    struct Worker: Decodable, Identifiable {
        let worker_id, name, gpu_name, rpc_addr: String
        let online: Bool
        let heartbeat_age_seconds: Int?
        let vram_total_gb, vram_free_gb: Double
        var id: String { worker_id }
    }
    let status: String
    let coordinator_gpu: GPU
    let total_pooled_vram_gb: Double
    let remote_free_gb: Double?
    let online_worker_count: Int
    let active_model, tensor_split, last_error: String?
    let workers: [Worker]
    let worker_ids: [String]
    let llama_available: Bool
    var active: Bool { ["running", "degraded", "starting"].contains(status) }
}

struct RPCClusterLaunch: Encodable {
    let name: String
    let worker_ids: [String]
    let gguf_path, hf_repo, hf_filename: String?
    let ctx_size, n_gpu_layers: Int
    let tensor_split: String?
}
