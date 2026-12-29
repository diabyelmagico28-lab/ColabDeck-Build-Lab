import Foundation

struct GPUDeviceMetrics: Codable, Identifiable, Hashable {
    let index: Int
    let name: String
    let total: Double
    let used: Double
    let free: Double
    let utilization: Double?
    let temperature: Double?

    var id: Int { index }
}

struct CPUMetrics: Codable, Hashable {
    let cores: Int
    let load1m: Double?
    let utilizationPct: Double?

    enum CodingKeys: String, CodingKey {
        case cores
        case load1m = "load_1m"
        case utilizationPct = "utilization_pct"
    }
}

struct RAMMetrics: Codable, Hashable {
    let usedGB: Double
    let totalGB: Double

    enum CodingKeys: String, CodingKey {
        case usedGB = "used_gb"
        case totalGB = "total_gb"
    }
}

struct LoadedModelMetric: Codable, Identifiable, Hashable {
    let name: String
    let sizeGB: Double
    let vramGB: Double
    let cpuOffloadPct: Double
    let contextLength: Int?

    var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name
        case sizeGB = "size_gb"
        case vramGB = "vram_gb"
        case cpuOffloadPct = "cpu_offload_pct"
        case contextLength = "context_length"
    }
}

struct OrchestratorTaskItem: Codable, Identifiable, Hashable {
    let jobID: String
    let kind: String?
    let modelID: String
    let status: String
    let progress: Int
    let stage: String
    let etaSeconds: Int?
    let placementPlan: String?

    var id: String { jobID }

    enum CodingKeys: String, CodingKey {
        case jobID = "job_id"
        case kind
        case modelID = "model_id"
        case status
        case progress
        case stage
        case etaSeconds = "eta_seconds"
        case placementPlan = "placement_plan"
    }
}

struct PlannedVsVerified: Codable, Hashable {
    let plannedModelID: String?
    let plannedStrategy: String?
    let plannedSummary: String?
    let plannedGPUIDs: [Int]?
    let verifiedOnHardware: Bool
    let verifiedGPUIDs: [Int]
    let verifiedOllamaShared: Bool?
    let verificationNote: String

    enum CodingKeys: String, CodingKey {
        case plannedModelID = "planned_model_id"
        case plannedStrategy = "planned_strategy"
        case plannedSummary = "planned_summary"
        case plannedGPUIDs = "planned_gpu_ids"
        case verifiedOnHardware = "verified_on_hardware"
        case verifiedGPUIDs = "verified_gpu_ids"
        case verifiedOllamaShared = "verified_ollama_shared"
        case verificationNote = "verification_note"
    }
}

struct OrchestratorDecisionLog: Codable, Identifiable, Hashable {
    let id: String
    let timestamp: Double
    let event: String
    let modelID: String?
    let strategy: String?
    let verified: Bool
    let reason: String

    enum CodingKeys: String, CodingKey {
        case id
        case timestamp
        case event
        case modelID = "model_id"
        case strategy
        case verified
        case reason
    }
}

struct GPUOrchestratorResponse: Codable {
    let gpuAvailable: Bool
    let gpuCount: Int
    let gpuName: String
    let gpus: [GPUDeviceMetrics]
    let cpu: CPUMetrics
    let ram: RAMMetrics
    let diskFreeGB: Double
    let tokensPerSec: Double?
    let tokensPerSecModel: String?
    let loadedModels: [LoadedModelMetric]
    let activeVideoPipeline: String?
    let activeVideoGPUIDs: [Int]
    let activeTasks: [OrchestratorTaskItem]
    let pendingTasks: [OrchestratorTaskItem]
    let plannedVsVerified: PlannedVsVerified
    let decisionLogs: [OrchestratorDecisionLog]

    enum CodingKeys: String, CodingKey {
        case gpuAvailable = "gpu_available"
        case gpuCount = "gpu_count"
        case gpuName = "gpu_name"
        case gpus
        case cpu
        case ram
        case diskFreeGB = "disk_free_gb"
        case tokensPerSec = "tokens_per_sec"
        case tokensPerSecModel = "tokens_per_sec_model"
        case loadedModels = "loaded_models"
        case activeVideoPipeline = "active_video_pipeline"
        case activeVideoGPUIDs = "active_video_gpu_ids"
        case activeTasks = "active_tasks"
        case pendingTasks = "pending_tasks"
        case plannedVsVerified = "planned_vs_verified"
        case decisionLogs = "decision_logs"
    }
}

struct QuantizationOptionInfo: Codable, Identifiable, Hashable {
    let preset: String
    let bits: Int
    let estimatedVRAMGB: Double
    let qualityLabel: String
    let speedLabel: String
    let fitVerdict: String
    let engineHint: String

    var id: String { preset }

    enum CodingKeys: String, CodingKey {
        case preset
        case bits
        case estimatedVRAMGB = "estimated_vram_gb"
        case qualityLabel = "quality_label"
        case speedLabel = "speed_label"
        case fitVerdict = "fit_verdict"
        case engineHint = "engine_hint"
    }
}

struct GPUPlanResponse: Codable {
    let modelID: String
    let category: String
    let quantization: String
    let numCtx: Int
    let estimatedVRAMGB: Double
    let weightGB: Double
    let kvCacheGB: Double
    let plannedStrategy: String
    let strategyArabicLabel: String
    let plannedGPUIDs: [Int]
    let verificationState: String
    let verifiedOnHardware: Bool
    let verifiedDistribution: String
    let plannedDistribution: String
    let reason: String
    let warning: String?
    let oomRisk: String
    let quantizationOptions: [QuantizationOptionInfo]

    enum CodingKeys: String, CodingKey {
        case modelID = "model_id"
        case category
        case quantization
        case numCtx = "num_ctx"
        case estimatedVRAMGB = "estimated_vram_gb"
        case weightGB = "weight_gb"
        case kvCacheGB = "kv_cache_gb"
        case plannedStrategy = "planned_strategy"
        case strategyArabicLabel = "strategy_arabic_label"
        case plannedGPUIDs = "planned_gpu_ids"
        case verificationState = "verification_state"
        case verifiedOnHardware = "verified_on_hardware"
        case verifiedDistribution = "verified_distribution"
        case plannedDistribution = "planned_distribution"
        case reason
        case warning
        case oomRisk = "oom_risk"
        case quantizationOptions = "quantization_options"
    }
}

struct FilmCharacterItem: Codable, Identifiable, Hashable {
    let name: String
    let description: String
    let styleAnchor: String

    var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name
        case description
        case styleAnchor = "style_anchor"
    }
}

struct FilmSceneItem: Codable, Identifiable, Hashable {
    let index: Int
    var scriptText: String
    var prompt: String
    var cameraMove: String
    var lighting: String
    var durationSec: Double
    var seed: Int
    var status: String
    var gpuIndex: Int?
    var error: String?
    var clipPath: String?

    var id: Int { index }

    enum CodingKeys: String, CodingKey {
        case index
        case scriptText = "script_text"
        case prompt
        case cameraMove = "camera_move"
        case lighting
        case durationSec = "duration_sec"
        case seed
        case status
        case gpuIndex = "gpu_index"
        case error
        case clipPath = "clip_path"
    }
}

struct FilmProjectDetail: Codable, Identifiable, Hashable {
    let projectID: String
    let title: String
    let engine: String
    let engineLabel: String
    let isAIEngine: Bool
    let stylePreset: String
    let styleBible: String
    let hd: Bool
    let status: String
    let seconds: Int
    let totalScenes: Int
    let completedScenes: Int
    let failedScenes: Int
    let pendingScenes: Int
    let placementPlan: String?
    let verifiedGPUIDs: [Int]?
    let scenesPerGPU: [String: Int]?
    let characters: [FilmCharacterItem]
    let locations: [String]
    let subtitlesEnabled: Bool
    let voiceEnabled: Bool
    let voiceStatus: String?
    let finalMediaID: String?
    let finalMediaURL: String?
    let lastError: String?
    let createdAt: Double
    let updatedAt: Double
    let scenes: [FilmSceneItem]

    var id: String { projectID }

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case title
        case engine
        case engineLabel = "engine_label"
        case isAIEngine = "is_ai_engine"
        case stylePreset = "style_preset"
        case styleBible = "style_bible"
        case hd
        case status
        case seconds
        case totalScenes = "total_scenes"
        case completedScenes = "completed_scenes"
        case failedScenes = "failed_scenes"
        case pendingScenes = "pending_scenes"
        case placementPlan = "placement_plan"
        case verifiedGPUIDs = "verified_gpu_ids"
        case scenesPerGPU = "scenes_per_gpu"
        case characters
        case locations
        case subtitlesEnabled = "subtitles_enabled"
        case voiceEnabled = "voice_enabled"
        case voiceStatus = "voice_status"
        case finalMediaID = "final_media_id"
        case finalMediaURL = "final_media_url"
        case lastError = "last_error"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case scenes
    }
}

struct FilmProjectsListResponse: Codable {
    let projects: [FilmProjectDetail]
}

struct FilmSceneUpdateResponse: Codable {
    let scene: FilmSceneItem
}
