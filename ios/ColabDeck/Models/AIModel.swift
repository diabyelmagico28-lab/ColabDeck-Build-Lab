import Foundation
import SwiftUI

enum ModelCategory: String, Codable, CaseIterable, Identifiable {
    case llm = "llm"
    case video25d = "video25d"
    case videoGen = "video_gen"
    case imageGen = "image_gen"
    case speechToText = "speech_to_text"

    var id: String { rawValue }

    var arabicTitle: String {
        switch self {
        case .llm: return "محادثة LLM"
        case .video25d: return "فيديو 2.5D"
        case .videoGen: return "توليد فيديو"
        case .imageGen: return "صور"
        case .speechToText: return "تفريغ الصوت"
        }
    }

    var systemImage: String {
        switch self {
        case .llm: return "bubble.left.and.text.bubble.right.fill"
        case .video25d: return "cube.transparent.fill"
        case .videoGen: return "film.stack.fill"
        case .imageGen: return "photo"
        case .speechToText: return "waveform"
        }
    }
}

enum CompatibilityLevel: String, Codable {
    case optimal
    case quantized
    case incompatible
    case unknown

    var arabicBadge: String {
        switch self {
        case .optimal: return "ملائم تقديريًا"
        case .quantized: return "مضغوط / Offload"
        case .incompatible: return "يحتاج GPU أكبر"
        case .unknown: return "غير محدد"
        }
    }

    var color: Color {
        switch self {
        case .optimal: return .green
        case .quantized: return .orange
        case .incompatible: return .red
        case .unknown: return .secondary
        }
    }

    var iconName: String {
        switch self {
        case .optimal: return "checkmark.circle.fill"
        case .quantized: return "exclamationmark.triangle.fill"
        case .incompatible: return "xmark.octagon.fill"
        case .unknown: return "questionmark.circle"
        }
    }
}

struct AIModelItem: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let arabicSummary: String
    let category: ModelCategory
    let engine: String
    let repoOrTag: String
    let sizeGB: Double
    let minVRAMGB: Double
    let recommendedVRAMGB: Double
    let supportsThinking: Bool
    let supportsVision: Bool
    let tags: [String]
    var compatibility: CompatibilityLevel
    var installed: Bool
    let license: String?
    let licenseURL: String?
    let uncensored: Bool
    let parametersB: Double?
    let quantTags: [String]
    let supportsArabic: Bool
    let supportsTools: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case arabicSummary = "arabic_summary"
        case category
        case engine
        case repoOrTag = "repo_or_tag"
        case sizeGB = "size_gb"
        case minVRAMGB = "min_vram_gb"
        case recommendedVRAMGB = "recommended_vram_gb"
        case supportsThinking = "supports_thinking"
        case supportsVision = "supports_vision"
        case tags
        case compatibility
        case installed
        case license
        case licenseURL = "license_url"
        case uncensored
        case parametersB = "parameters_b"
        case quantTags = "quant_tags"
        case supportsArabic = "supports_arabic"
        case supportsTools = "supports_tools"
    }

    init(
        id: String,
        name: String,
        arabicSummary: String,
        category: ModelCategory,
        engine: String,
        repoOrTag: String,
        sizeGB: Double,
        minVRAMGB: Double,
        recommendedVRAMGB: Double,
        supportsThinking: Bool = false,
        supportsVision: Bool = false,
        tags: [String] = [],
        compatibility: CompatibilityLevel = .unknown,
        installed: Bool = false,
        license: String? = nil,
        licenseURL: String? = nil,
        uncensored: Bool = false,
        parametersB: Double? = nil,
        quantTags: [String] = [],
        supportsArabic: Bool = false,
        supportsTools: Bool = false
    ) {
        self.id = id
        self.name = name
        self.arabicSummary = arabicSummary
        self.category = category
        self.engine = engine
        self.repoOrTag = repoOrTag
        self.sizeGB = sizeGB
        self.minVRAMGB = minVRAMGB
        self.recommendedVRAMGB = recommendedVRAMGB
        self.supportsThinking = supportsThinking
        self.supportsVision = supportsVision
        self.tags = tags
        self.compatibility = compatibility
        self.installed = installed
        self.license = license
        self.licenseURL = licenseURL
        self.uncensored = uncensored
        self.parametersB = parametersB
        self.quantTags = quantTags
        self.supportsArabic = supportsArabic
        self.supportsTools = supportsTools
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        arabicSummary = try c.decodeIfPresent(String.self, forKey: .arabicSummary) ?? ""
        category = try c.decodeIfPresent(ModelCategory.self, forKey: .category) ?? .llm
        engine = try c.decodeIfPresent(String.self, forKey: .engine) ?? "ollama"
        repoOrTag = try c.decodeIfPresent(String.self, forKey: .repoOrTag) ?? id
        sizeGB = try c.decodeIfPresent(Double.self, forKey: .sizeGB) ?? 0.0
        minVRAMGB = try c.decodeIfPresent(Double.self, forKey: .minVRAMGB) ?? 0.0
        recommendedVRAMGB = try c.decodeIfPresent(Double.self, forKey: .recommendedVRAMGB) ?? minVRAMGB
        supportsThinking = try c.decodeIfPresent(Bool.self, forKey: .supportsThinking) ?? false
        supportsVision = try c.decodeIfPresent(Bool.self, forKey: .supportsVision) ?? false
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        compatibility = try c.decodeIfPresent(CompatibilityLevel.self, forKey: .compatibility) ?? .unknown
        installed = try c.decodeIfPresent(Bool.self, forKey: .installed) ?? false
        license = try c.decodeIfPresent(String.self, forKey: .license)
        licenseURL = try c.decodeIfPresent(String.self, forKey: .licenseURL)
        uncensored = try c.decodeIfPresent(Bool.self, forKey: .uncensored) ?? false
        parametersB = try c.decodeIfPresent(Double.self, forKey: .parametersB)
        quantTags = try c.decodeIfPresent([String].self, forKey: .quantTags) ?? []
        supportsArabic = try c.decodeIfPresent(Bool.self, forKey: .supportsArabic) ?? false
        supportsTools = try c.decodeIfPresent(Bool.self, forKey: .supportsTools) ?? false
    }
}

struct CatalogResponse: Codable {
    let gpu: GPUInfo
    let models: [AIModelItem]
}

struct InstallProgressEvent: Codable {
    let status: String
    let percent: Double
    let completedBytes: Int64
    let totalBytes: Int64
    let done: Bool
    let error: String?

    enum CodingKeys: String, CodingKey {
        case status
        case percent
        case completedBytes = "completed_bytes"
        case totalBytes = "total_bytes"
        case done
        case error
    }

    init(
        status: String,
        percent: Double,
        completedBytes: Int64 = 0,
        totalBytes: Int64 = 0,
        done: Bool = false,
        error: String? = nil
    ) {
        self.status = status
        self.percent = percent
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
        self.done = done
        self.error = error
    }
}

struct ChatStreamEvent: Codable {
    let token: String
    let done: Bool
    let tokensPerSec: Double?
    let error: String?
    let promptTokens: Int?
    let completionTokens: Int?
    let totalTokens: Int?

    init(
        token: String,
        done: Bool,
        tokensPerSec: Double? = nil,
        error: String? = nil,
        promptTokens: Int? = nil,
        completionTokens: Int? = nil,
        totalTokens: Int? = nil
    ) {
        self.token = token
        self.done = done
        self.tokensPerSec = tokensPerSec
        self.error = error
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.totalTokens = totalTokens
    }

    enum CodingKeys: String, CodingKey {
        case token
        case done
        case tokensPerSec = "tokens_per_sec"
        case error
        case promptTokens = "prompt_tokens"
        case completionTokens = "completion_tokens"
        case totalTokens = "total_tokens"
    }
}

struct OutgoingChatMessage: Codable {
    let role: String
    let content: String
    let images: [String]?

    init(role: String, content: String, images: [String]? = nil) {
        self.role = role
        self.content = content
        self.images = images
    }
}
