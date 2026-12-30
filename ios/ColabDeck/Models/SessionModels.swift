import Foundation
import SwiftUI

enum AppAppearance: String, CaseIterable, Identifiable, Codable {
    case dark = "dark"
    case light = "light"
    case system = "system"

    var id: String { rawValue }

    var arabicTitle: String {
        switch self {
        case .dark: return "داكن"
        case .light: return "فاتح"
        case .system: return "تلقائي"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
}

enum AppLanguage: String, CaseIterable, Identifiable, Codable {
    case ar = "ar"
    case en = "en"
    case de = "de"

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .ar: return "العربية"
        case .en: return "English"
        case .de: return "Deutsch"
        }
    }

    var layoutDirection: LayoutDirection {
        self == .ar ? .rightToLeft : .leftToRight
    }
}

enum BackendPreset: String, CaseIterable, Identifiable, Codable {
    case colab = "colab"
    case kaggle = "kaggle"
    case cloudGPU = "cloud_gpu"
    case local = "local"

    var id: String { rawValue }

    var arabicTitle: String {
        switch self {
        case .colab: return "Colab"
        case .kaggle: return "Kaggle"
        case .cloudGPU: return "سحابة GPU"
        case .local: return "محلي"
        }
    }

    var subtitle: String {
        switch self {
        case .colab: return "مجاني T4 15GB • ضغطة تشغيل واحدة داخل التطبيق"
        case .kaggle: return "T4 × 2 (30GB VRAM) • حتى 12 ساعة للجلسة"
        case .cloudGPU: return "RunPod / Modal / Vast.ai • تشغيل 24/7 بلا حدود"
        case .local: return "كمبيوتر منزلي أو سيرفر خاص عبر start_server.py"
        }
    }

    var systemImage: String {
        switch self {
        case .colab: return "cloud.bolt.fill"
        case .kaggle: return "server.rack"
        case .cloudGPU: return "cpu.fill"
        case .local: return "desktopcomputer"
        }
    }
}

struct GPUInfo: Codable, Hashable {
    let available: Bool
    struct Device: Codable, Hashable {
        let index: Int?
        let name: String
        let total: Double
        let used: Double
        let free: Double?
        let utilization: Double?
        let temperature: Double?
    }
    let devices: [Device]?
    let ollamaShared: Bool?
    let videoGPUIds: [Int]?
    let gpuCount: Int?
    let name: String
    let vramTotalGB: Double
    let vramUsedGB: Double
    let vramFreeGB: Double
    let utilizationPct: Double

    enum CodingKeys: String, CodingKey {
        case available
        case devices
        case ollamaShared = "ollama_shared"
        case videoGPUIds = "video_gpu_ids"
        case gpuCount = "gpu_count"
        case name
        case vramTotalGB = "vram_total_gb"
        case vramUsedGB = "vram_used_gb"
        case vramFreeGB = "vram_free_gb"
        case utilizationPct = "utilization_pct"
    }

    var shortSummary: String {
        if available {
            return String(format: "%@ • %.1f GB VRAM", name, vramTotalGB)
        }
        return "وضع CPU (لا يوجد GPU)"
    }
}

struct HealthResponse: Codable {
    let storageWarning: String?
    let catalogVersion: String?
    let status: String
    let workspaceID: String?
    var tunnelOrigins: [String]? = nil
    let activeAgentRuns: Int?
    let backend: String
    let uptimeSeconds: Double
    let gpu: GPUInfo
    let ramUsedGB: Double
    let ramTotalGB: Double
    let diskFreeGB: Double
    let ollamaReachable: Bool
    let activeLLM: String?
    let activeVideoModel: String?
    let installedModels: [String]

    enum CodingKeys: String, CodingKey {
        case status
        case workspaceID = "workspace_id"
        case tunnelOrigins = "tunnel_origins"
        case activeAgentRuns = "active_agent_runs"
        case backend
        case storageWarning = "storage_warning"
        case catalogVersion = "catalog_version"
        case uptimeSeconds = "uptime_seconds"
        case gpu
        case ramUsedGB = "ram_used_gb"
        case ramTotalGB = "ram_total_gb"
        case diskFreeGB = "disk_free_gb"
        case ollamaReachable = "ollama_reachable"
        case activeLLM = "active_llm"
        case activeVideoModel = "active_video_model"
        case installedModels = "installed_models"
    }
}

enum ParallaxMotion: String, CaseIterable, Identifiable, Codable {
    case orbit = "orbit"
    case dollyZoom = "dolly_zoom"
    case pan = "pan"
    case circle = "circle"
    case zoomIn = "zoom_in"

    var id: String { rawValue }

    var arabicTitle: String {
        switch self {
        case .orbit: return "دوران Orbit"
        case .dollyZoom: return "زوم سينمائي"
        case .pan: return "تحريك أفقي"
        case .circle: return "حركة دائرية"
        case .zoomIn: return "تقريب ناعم"
        }
    }

    var iconName: String {
        switch self {
        case .orbit: return "view.3d"
        case .dollyZoom: return "camera.aperture"
        case .pan: return "arrow.left.and.right"
        case .circle: return "arrow.triangle.2.circlepath"
        case .zoomIn: return "plus.magnifyingglass"
        }
    }
}

enum VideoStylePreset: String, CaseIterable, Identifiable, Codable {
    case anime25d = "2.5d_anime"
    case cinematic25d = "2.5d_cinematic"
    case game25d = "2.5d_game"
    case realistic = "realistic"

    var id: String { rawValue }

    var arabicTitle: String {
        switch self {
        case .anime25d: return "أنمي 2.5D"
        case .cinematic25d: return "سينمائي 2.5D"
        case .game25d: return "ألعاب 2.5D"
        case .realistic: return "واقعي"
        }
    }
}

struct ParallaxResponse: Codable {
    let mediaID: String
    let mediaURL: String
    let mimeType: String
    let width: Int
    let height: Int
    let durationSec: Double
    let fps: Int
    let frames: Int
    let motion: String
    let engine: String

    enum CodingKeys: String, CodingKey {
        case mediaID = "media_id"
        case mediaURL = "media_url"
        case mimeType = "mime_type"
        case width
        case height
        case durationSec = "duration_sec"
        case fps
        case frames
        case motion
        case engine
    }
}

struct VideoJobResponse: Codable {
    let jobID: String
    let modelID: String
    let status: String
    let progress: Int
    let stage: String
    let mediaID: String?
    let mediaURL: String?
    let mimeType: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case jobID = "job_id"
        case modelID = "model_id"
        case status
        case progress
        case stage
        case mediaID = "media_id"
        case mediaURL = "media_url"
        case mimeType = "mime_type"
        case error
    }
}

struct UnloadResponse: Codable {
    let status: String
    let unloadedLLM: String?

    enum CodingKeys: String, CodingKey {
        case status
        case unloadedLLM = "unloaded_llm"
    }
}

struct DeleteModelResponse: Codable {
    let status: String
    let modelID: String
    let category: String?

    enum CodingKeys: String, CodingKey {
        case status
        case modelID = "model_id"
        case category
    }
}

struct ServerJobItem: Identifiable, Codable {
    let jobID: String
    let kind: String?
    let modelID: String
    let status: String
    let progress: Int
    let stage: String
    let mediaID: String?
    let mediaURL: String?
    let mimeType: String?
    let error: String?

    var id: String { jobID }

    enum CodingKeys: String, CodingKey {
        case jobID = "job_id"
        case kind
        case modelID = "model_id"
        case status
        case progress
        case stage
        case mediaID = "media_id"
        case mediaURL = "media_url"
        case mimeType = "mime_type"
        case error
    }
}

struct JobsListResponse: Codable {
    let jobs: [ServerJobItem]
}
