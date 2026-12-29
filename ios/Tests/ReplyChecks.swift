import Foundation
import SwiftData

@main
struct ReplyChecks {
    @MainActor static func main() throws {
        let first = ReplySnapshot("أول رد", thinking: nil, speed: 4, partial: false)
        let second = ReplySnapshot("Teilentwurf", thinking: nil, speed: nil, partial: true)
        let archive = try second.appended(to: first.appended(to: nil))
        let decoded = try ReplySnapshot.read(archive)
        precondition(decoded.map(\.id) == [first.id, second.id])
        precondition(decoded[1].partial && decoded[0].text == "أول رد")
        precondition((try? first.appended(to: Data([1,2]))) == nil)
        let schema = Schema([ChatConversation.self, ChatMessageItem.self, SavedVideoItem.self,
                             DeckProject.self, DeckEntry.self])
        let store = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        let writer = ModelContext(store)
        let chat = ChatConversation()
        writer.insert(chat)
        let project = DeckProject(name: "A", instructions: "included")
        let other = DeckProject(name: "B", instructions: "excluded")
        chat.projectID = project.id
        let items = [chat.id, project.id, other.id, UUID()].map { id in
            DeckEntry(scope: id, title: id.uuidString, body: "doc", isFile: true)
        }
        items.forEach { $0.enabled = true }
        let global = DeckEntry(scope: nil, title: "global", body: "general", isFile: false)
        global.enabled = true
        let refs = items + [global]
        let allowed = DeckContext.references(refs, for: chat)
        precondition(allowed.map(\.id) == [items[0].id, items[1].id, global.id])
        let prompt = DeckContext.build(chat: chat, project: other, entries: refs, query: "")
        precondition(!prompt.contains("excluded") && !prompt.contains(items[2].title))
        chat.ignoreGlobalMemory = true
        precondition(DeckContext.references(refs, for: chat).map(\.id) == [items[0].id, items[1].id])
        chat.ignoreReferences = true
        precondition(DeckContext.build(chat: chat, project: project, entries: refs, query: "").isEmpty)
        precondition(DeckContext.references(refs, for: chat).isEmpty)
        let question = ChatMessageItem(role: "user", content: "Hello")
        writer.insert(question)
        question.conversation = chat
        question.replyHistory = archive
        question.interruptedAnswer = "Part"
        try writer.save()
        let reader = ModelContext(store)
        let chats = try reader.fetch(FetchDescriptor<ChatConversation>())
        precondition(chats.count == 1 && chats[0].messages.count == 1)
        let saved = chats[0].messages[0]
        precondition(saved.interruptedAnswer == "Part" && saved.replyHistory == archive)
        reader.delete(chats[0])
        try reader.save()
        let count = try reader.fetchCount(FetchDescriptor<ChatMessageItem>())
        precondition(count == 0)
        print("Reply archive and SwiftData checks passed")
    }
}
