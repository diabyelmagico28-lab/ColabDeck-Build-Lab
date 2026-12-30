import GoogleSignIn
import SwiftData
import SwiftUI

@main
struct ColabDeckApp: App {
    @UIApplicationDelegateAdaptor(DeckPushDelegate.self) private var pushDelegate
    @StateObject private var sessionManager = SessionManager()
    private let modelContainer: ModelContainer
    @State private var temporaryStore: Bool
    private let storeErrorDetail: String

    init() {
        let schema = Schema([
            ChatConversation.self,
            ChatMessageItem.self,
            SavedVideoItem.self,
            DeckProject.self,
            DeckEntry.self
        ])
        let persistentConfig = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        do {
            self.modelContainer = try ModelContainer(for: schema, configurations: [persistentConfig])
            self.storeErrorDetail = ""
            _temporaryStore = State(initialValue: false)
        } catch {
            // Back up store files before falling back so nothing is silently overwritten.
            self.storeErrorDetail = error.localizedDescription
            let fm = FileManager.default
            if let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                let backup = support.appendingPathComponent("Backups/corrupt_\(Int(Date().timeIntervalSince1970))", isDirectory: true)
                try? fm.createDirectory(at: backup, withIntermediateDirectories: true)
                for name in ["default.store", "default.store-wal", "default.store-shm"] {
                    let src = support.appendingPathComponent(name)
                    if fm.fileExists(atPath: src.path) {
                        try? fm.copyItem(at: src, to: backup.appendingPathComponent(name))
                    }
                }
            }
            _temporaryStore = State(initialValue: true)
            let memoryConfig = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            do {
                self.modelContainer = try ModelContainer(for: schema, configurations: [memoryConfig])
            } catch {
                preconditionFailure("Unable to create in-memory ModelContainer: \(error)")
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(sessionManager)
                .environment(\.layoutDirection, sessionManager.appLanguage.layoutDirection)
                .environment(\.locale, Locale(identifier: sessionManager.appLanguage.rawValue))
                .preferredColorScheme(sessionManager.appearance.colorScheme)
                .alert("التخزين المؤقت", isPresented: $temporaryStore) {
                    Button("فهمت") {}
                } message: {
                    Text("تعذّر فتح قاعدة البيانات (\(storeErrorDetail)). حُفظت نسخة احتياطية داخل Application Support/Backups، والتغييرات في هذه الجلسة مؤقتة.")
                }
                .onOpenURL { url in
                    if url.scheme == "colabdeck" { sessionManager.handleDeepLink(url) }
                    else if url.scheme?.hasPrefix("com.googleusercontent.apps.") == true {
                        _ = GIDSignIn.sharedInstance.handle(url)
                    } else { sessionManager.handleDeepLink(url) }
                }
        }
        .modelContainer(modelContainer)
    }
}
