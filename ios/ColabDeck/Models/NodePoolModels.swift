import Foundation

enum NodeTaskKind: String, CaseIterable, Identifiable, Codable, Hashable {
    case any = "any"
    case chat = "chat"
    case agent = "agent"
    case video = "video"
    case install = "install"

    var id: String { rawValue }

    var arabicTitle: String {
        switch self {
        case .any: return "الكل"
        case .chat: return "محادثة"
        case .agent: return "وكلاء"
        case .video: return "فيديو"
        case .install: return "تثبيت"
        }
    }

    var systemImage: String {
        switch self {
        case .any: return "square.grid.2x2"
        case .chat: return "bubble.left.and.bubble.right"
        case .agent: return "sparkles.rectangle.stack"
        case .video: return "film"
        case .install: return "arrow.down.circle"
        }
    }
}

enum NodeSchedulingPolicy: String, CaseIterable, Identifiable, Codable {
    case dedicatedRoles = "dedicated_roles"
    case mostFreeVRAM = "most_free_vram"
    case leastLoaded = "least_loaded"
    case primaryFailover = "primary_failover"

    var id: String { rawValue }

    var arabicTitle: String {
        switch self {
        case .dedicatedRoles: return "توزيع حسب الدور"
        case .mostFreeVRAM: return "الأعلى VRAM حر"
        case .leastLoaded: return "الأقل ضغطًا"
        case .primaryFailover: return "رئيسي + بديل"
        }
    }

    var subtitle: String {
        switch self {
        case .dedicatedRoles:
            return "يوجه كل نوع مهمة (محادثة / وكلاء / فيديو) للخادم المخصّص له مع التحويل التلقائي عند الانقطاع."
        case .mostFreeVRAM:
            return "يختار الخادم المتصل الذي يملك أكبر ذاكرة VRAM حرة حاليًا."
        case .leastLoaded:
            return "يوزع المهام المستقلة على الخادم الأقل في عدد المهام الجارية."
        case .primaryFailover:
            return "يستخدم الخادم الرئيسي أولًا وينتقل تلقائيًا للثانوي إذا فُقد الاتصال."
        }
    }
}

struct GPUNodeConfig: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var backend: BackendPreset
    var baseURL: String
    var notebookURL: String
    var assignedRoles: [NodeTaskKind]
    var isEnabled: Bool
    var webProfileUUID: UUID
    var rpcEndpoint: String?

    init(
        id: UUID = UUID(),
        name: String,
        backend: BackendPreset = .colab,
        baseURL: String,
        notebookURL: String = "",
        assignedRoles: [NodeTaskKind] = [.any],
        isEnabled: Bool = true,
        webProfileUUID: UUID = UUID(),
        rpcEndpoint: String? = nil
    ) {
        self.id = id
        self.name = name
        self.backend = backend
        self.baseURL = baseURL
        self.notebookURL = notebookURL
        self.assignedRoles = assignedRoles.isEmpty ? [.any] : assignedRoles
        self.isEnabled = isEnabled
        self.webProfileUUID = webProfileUUID
        let cleaned = rpcEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.rpcEndpoint = (cleaned?.isEmpty == false) ? cleaned : nil
    }
}

enum NodeConnectionStatus: Equatable {
    case disconnected
    case connecting
    case connected
    case error(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var arabicText: String {
        switch self {
        case .disconnected: return "غير متصل"
        case .connecting: return "جارٍ الاتصال..."
        case .connected: return "متصل"
        case .error(let msg): return "خطأ: \(msg)"
        }
    }
}

struct GPUNodeRuntimeState: Identifiable {
    let id: UUID
    var status: NodeConnectionStatus = .disconnected
    var health: HealthResponse?
    var installedLLMModels: [String] = []
    var activeJobsCount: Int = 0
    var latencyMS: Int?
    var lastCheckedAt: Date?

    var freeVRAMGB: Double {
        guard let gpu = health?.gpu, gpu.available else { return 0 }
        if let devices = gpu.devices, !devices.isEmpty {
            return devices.reduce(0.0) { $0 + ($1.free ?? max(0, $1.total - $1.used)) }
        }
        return gpu.vramFreeGB
    }

    var totalVRAMGB: Double {
        guard let gpu = health?.gpu, gpu.available else { return 0 }
        if let devices = gpu.devices, !devices.isEmpty {
            return devices.reduce(0.0) { $0 + $1.total }
        }
        return gpu.vramTotalGB
    }

    var gpuSummary: String {
        guard let gpu = health?.gpu else { return "لم يتم القياس بعد" }
        guard gpu.available else { return "CPU فقط" }
        let count = max(gpu.gpuCount ?? gpu.devices?.count ?? 1, 1)
        if count > 1 {
            return String(format: "%@ ×%d • حر %.1f / %.1f GB", gpu.name, count, freeVRAMGB, totalVRAMGB)
        }
        return String(format: "%@ • حر %.1f / %.1f GB", gpu.name, freeVRAMGB, totalVRAMGB)
    }
}

struct NodeDispatchDecision: Identifiable, Hashable {
    let id: UUID
    let timestamp: Date
    let taskKind: NodeTaskKind
    let nodeID: UUID?
    let nodeName: String
    let reason: String

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        taskKind: NodeTaskKind,
        nodeID: UUID?,
        nodeName: String,
        reason: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.taskKind = taskKind
        self.nodeID = nodeID
        self.nodeName = nodeName
        self.reason = reason
    }
}

struct LauncherWebSlot: Identifiable, Codable, Hashable {
    let id: UUID
    var title: String
    var backend: BackendPreset
    var urlString: String
    var usesDefaultStore: Bool
    var targetNodeID: UUID?

    init(
        id: UUID = UUID(),
        title: String,
        backend: BackendPreset,
        urlString: String,
        usesDefaultStore: Bool,
        targetNodeID: UUID? = nil
    ) {
        self.id = id
        self.title = title
        self.backend = backend
        self.urlString = urlString
        self.usesDefaultStore = usesDefaultStore
        self.targetNodeID = targetNodeID
    }
}

struct DistributedNodeSpec: Codable, Hashable {
    let name: String
    let vramFreeGB: Double
    let ramFreeGB: Double
    let latencyMS: Int
    let isSameHost: Bool
    let rpcEndpoint: String?

    enum CodingKeys: String, CodingKey {
        case name
        case vramFreeGB = "vram_free_gb"
        case ramFreeGB = "ram_free_gb"
        case latencyMS = "latency_ms"
        case isSameHost = "is_same_host"
        case rpcEndpoint = "rpc_endpoint"
    }
}

struct DistributedNodeAllocation: Codable, Identifiable, Hashable {
    let name: String
    let role: String
    let usableVRAMGB: Double
    let allocatedGB: Double
    let sharePct: Double
    let latencyMS: Int
    let isSameHost: Bool
    let rpcEndpoint: String?

    var id: String { "\(role)-\(name)" }

    enum CodingKeys: String, CodingKey {
        case name
        case role
        case usableVRAMGB = "usable_vram_gb"
        case allocatedGB = "allocated_gb"
        case sharePct = "share_pct"
        case latencyMS = "latency_ms"
        case isSameHost = "is_same_host"
        case rpcEndpoint = "rpc_endpoint"
    }
}

struct DistributedPlanResponse: Codable {
    let modelID: String
    let quantization: String
    let numCtx: Int
    let weightGB: Double
    let kvCacheGB: Double
    let totalRequiredGB: Double
    let totalUsableVRAMGB: Double
    let cpuSpillGB: Double
    let gpuLayerPct: Double
    let coveragePct: Double
    let strategy: String
    let strategyArabicLabel: String
    let estimatedTPSRange: String
    let tensorSplit: String?
    let allocations: [DistributedNodeAllocation]
    let workerCommand: String
    let sshTunnelCommand: String
    let coordinatorCommand: String
    let warning: String?
    let securityNoteAR: String
    let honestyNoteAR: String
    let verifiedActive: Bool

    enum CodingKeys: String, CodingKey {
        case modelID = "model_id"
        case quantization
        case numCtx = "num_ctx"
        case weightGB = "weight_gb"
        case kvCacheGB = "kv_cache_gb"
        case totalRequiredGB = "total_required_gb"
        case totalUsableVRAMGB = "total_usable_vram_gb"
        case cpuSpillGB = "cpu_spill_gb"
        case gpuLayerPct = "gpu_layer_pct"
        case coveragePct = "coverage_pct"
        case strategy
        case strategyArabicLabel = "strategy_arabic_label"
        case estimatedTPSRange = "estimated_tps_range"
        case tensorSplit = "tensor_split"
        case allocations
        case workerCommand = "worker_command"
        case sshTunnelCommand = "ssh_tunnel_command"
        case coordinatorCommand = "coordinator_command"
        case warning
        case securityNoteAR = "security_note_ar"
        case honestyNoteAR = "honesty_note_ar"
        case verifiedActive = "verified_active"
    }
}

struct LocalGGUFFile: Codable, Identifiable, Hashable {
    let name: String
    let path: String
    let sizeGB: Double

    var id: String { path }

    enum CodingKeys: String, CodingKey {
        case name
        case path
        case sizeGB = "size_gb"
    }
}

struct DistributedStatusResponse: Codable {
    let rpcBinaryAvailable: Bool
    let llamaServerAvailable: Bool
    let workerRunning: Bool
    let workerEndpoint: String?
    let coordinatorRunning: Bool
    let coordinatorAlias: String?
    let coordinatorModelID: String?
    let coordinatorPort: Int?
    let coordinatorModelPath: String?
    let coordinatorPeers: [String]
    let coordinatorTensorSplit: String?
    let verifiedActive: Bool
    let localGGUFFiles: [LocalGGUFFile]
    let installHint: String

    enum CodingKeys: String, CodingKey {
        case rpcBinaryAvailable = "rpc_binary_available"
        case llamaServerAvailable = "llama_server_available"
        case workerRunning = "worker_running"
        case workerEndpoint = "worker_endpoint"
        case coordinatorRunning = "coordinator_running"
        case coordinatorAlias = "coordinator_alias"
        case coordinatorModelID = "coordinator_model_id"
        case coordinatorPort = "coordinator_port"
        case coordinatorModelPath = "coordinator_model_path"
        case coordinatorPeers = "coordinator_peers"
        case coordinatorTensorSplit = "coordinator_tensor_split"
        case verifiedActive = "verified_active"
        case localGGUFFiles = "local_gguf_files"
        case installHint = "install_hint"
    }
}
