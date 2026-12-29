import Foundation

/// Local-only history. Only the active assistant message enters normal prompts.
struct ReplySnapshot: Codable, Identifiable {
    let id: UUID
    let text: String
    let thinking: String?
    let speed: Double?
    let partial: Bool
    let date: Date

    init(_ text: String, thinking: String?, speed: Double?, partial: Bool) {
        self.id = UUID()
        self.date = Date()
        self.text = text
        self.thinking = thinking
        self.speed = speed
        self.partial = partial
    }

    static func read(_ data: Data?) throws -> [Self] {
        guard let data else { return [] }
        return try JSONDecoder().decode([Self].self, from: data)
    }

    func appended(to data: Data?) throws -> Data {
        var versions = try Self.read(data)
        versions.append(self)
        return try JSONEncoder().encode(versions)
    }
}
