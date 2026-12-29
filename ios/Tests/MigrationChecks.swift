import Foundation
import SwiftData

// Run as two separate processes with the same module name and a disposable store.
@main
struct MigrationChecks {
    @MainActor static func main() throws {
        let path = URL(fileURLWithPath: CommandLine.arguments[1])
        let schema = Schema([ChatConversation.self, ChatMessageItem.self, SavedVideoItem.self,
                             DeckProject.self, DeckEntry.self])
        let config = ModelConfiguration(schema: schema, url: path, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = ModelContext(container)
        #if LEGACY
        let project = DeckProject(name: "Test", instructions: "Deutsch")
        context.insert(project)
        let chat = ChatConversation(title: "اختبار")
        chat.projectID = project.id
        chat.draftText = "مسودة"
        chat.draftPhoto = Data(repeating: 42, count: 140000)
        chat.pinned = true
        context.insert(chat)
        let message = ChatMessageItem(role: "user", content: "hello")
        context.insert(message)
        message.conversation = chat
        context.insert(DeckEntry(scope: project.id, title: "ref", body: "المحتوى", isFile: true))
        try context.save()
        #else
        let chats = try context.fetch(FetchDescriptor<ChatConversation>())
        let projects = try context.fetch(FetchDescriptor<DeckProject>())
        let references = try context.fetch(FetchDescriptor<DeckEntry>())
        precondition(chats.count == 1 && projects.count == 1 && references.count == 1)
        let chat = chats[0]
        precondition(chat.title == "اختبار" && chat.pinned == true && chat.projectID == projects[0].id)
        precondition(chat.draftText == "مسودة" && chat.draftPhoto == Data(repeating: 42, count: 140000))
        precondition(projects[0].instructions == "Deutsch" && references[0].scope == chat.projectID)
        precondition(references[0].body == "المحتوى" && chat.youtubeBaseline == nil && chat.geminiModel == nil)
        precondition(chat.messages.count == 1 && chat.messages[0].content == "hello")
        precondition(chat.messages[0].replyHistory == nil && chat.messages[0].interruptedAnswer == nil)
        print("Legacy SwiftData store migrated successfully")
        #endif
    }
}
