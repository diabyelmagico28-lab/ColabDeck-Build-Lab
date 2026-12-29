import Foundation
import SwiftData

@Model
final class ChatConversation {
    var id: UUID
    var title: String
    var modelID: String
    var projectID: UUID?
    var ignoreReferences: Bool?
    var ignoreGlobalMemory: Bool?
    var draftText: String?
    var youtubeBaseline: Data?
    var geminiModel: String?
    @Attribute(.externalStorage) var draftPhoto: Data?
    var pinned: Bool?
    var archived: Bool?
    var systemPrompt: String
    // Optional for safe lightweight migration from v2.0 -> v3.1 on iOS 17.0-17.3.
    var temperature: Double? = 0.7
    var numCtx: Int? = 8192
    var createdAt: Date
    var updatedAt: Date

    @Relationship(deleteRule: .cascade, inverse: \ChatMessageItem.conversation)
    var messages: [ChatMessageItem]

    var effectiveTemperature: Double {
        temperature ?? 0.7
    }

    var effectiveNumCtx: Int {
        numCtx ?? 8192
    }

    init(
        id: UUID = UUID(),
        title: String = "محادثة جديدة",
        modelID: String = "qwen2.5:7b",
        systemPrompt: String = "أنت مساعد ذكي مفيد ودقيق، أجب باللغة العربية بوضوح وإيجاز ما لم يُطلب غير ذلك.",
        temperature: Double? = 0.7,
        numCtx: Int? = 8192,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        messages: [ChatMessageItem] = []
    ) {
        self.id = id
        self.title = title
        self.modelID = modelID
        self.systemPrompt = systemPrompt
        self.temperature = temperature
        self.numCtx = numCtx
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messages = messages
    }
}

@Model
final class ChatMessageItem {
    var id: UUID
    var role: String
    var content: String
    var thinking: String?
    // Optional for safe lightweight migration from v2.0 -> v3.1 on iOS 17.0-17.3.
    var hasImageAttachment: Bool? = false
    var localImageFileName: String?
    var createdAt: Date
    var tokensPerSec: Double?
    var interruptedAnswer: String?
    @Attribute(.externalStorage) var replyHistory: Data?
    var conversation: ChatConversation?

    var hasImage: Bool {
        hasImageAttachment ?? false
    }

    var localImageURL: URL? {
        guard let name = localImageFileName, !name.isEmpty else { return nil }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("ChatImages", isDirectory: true)
            .appendingPathComponent((name as NSString).lastPathComponent)
    }

    init(
        id: UUID = UUID(),
        role: String,
        content: String,
        thinking: String? = nil,
        hasImageAttachment: Bool? = false,
        localImageFileName: String? = nil,
        createdAt: Date = Date(),
        tokensPerSec: Double? = nil,
        conversation: ChatConversation? = nil
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.thinking = thinking
        self.hasImageAttachment = hasImageAttachment
        self.localImageFileName = localImageFileName
        self.createdAt = createdAt
        self.tokensPerSec = tokensPerSec
        self.conversation = conversation
    }
}

@Model
final class SavedVideoItem {
    var id: UUID
    var title: String
    var prompt: String
    var engine: String
    var motion: String
    var localFileName: String
    var createdAt: Date
    var durationSec: Double

    init(
        id: UUID = UUID(),
        title: String,
        prompt: String,
        engine: String,
        motion: String,
        localFileName: String,
        createdAt: Date = Date(),
        durationSec: Double = 3.0
    ) {
        self.id = id
        self.title = title
        self.prompt = prompt
        self.engine = engine
        self.motion = motion
        self.localFileName = localFileName
        self.createdAt = createdAt
        self.durationSec = durationSec
    }

    var localFileURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Videos", isDirectory: true)
            .appendingPathComponent((localFileName as NSString).lastPathComponent)
    }
}

@Model
final class DeckProject {
    var id: UUID
    var name: String
    var instructions: String
    var archived: Bool?
    var summary: String?
    var symbol: String?
    init(name: String, instructions: String = "") {
        self.id = UUID()
        self.name = name
        self.instructions = instructions
    }
}

@Model
final class DeckEntry {
    var id: UUID
    var scope: UUID?
    var title: String
    var body: String
    var isFile: Bool
    var enabled: Bool
    var created: Date
    init(scope: UUID?, title: String, body: String, isFile: Bool) {
        self.id = UUID()
        self.scope = scope
        self.title = title
        self.body = body
        self.isFile = isFile
        self.enabled = false
        self.created = Date()
    }
}
