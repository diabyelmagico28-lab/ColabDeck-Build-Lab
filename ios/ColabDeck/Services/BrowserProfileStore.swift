import Foundation
import WebKit

struct BrowserProfile: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var icon: String
    let createdAt: Date

    init(id: UUID = UUID(), name: String, icon: String = "person.crop.circle", createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.icon = icon
        self.createdAt = createdAt
    }
}

struct BrowserStepRecord: Identifiable, Codable, Hashable {
    let id: UUID
    let timestamp: Date
    let action: String
    let targetLabel: String
    let valuePreview: String?
    let urlBefore: String
    let urlAfter: String
    let verifiedChange: Bool
    let note: String

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        action: String,
        targetLabel: String,
        valuePreview: String? = nil,
        urlBefore: String,
        urlAfter: String,
        verifiedChange: Bool,
        note: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.action = action
        self.targetLabel = targetLabel
        self.valuePreview = valuePreview
        self.urlBefore = urlBefore
        self.urlAfter = urlAfter
        self.verifiedChange = verifiedChange
        self.note = note
    }
}

struct BrowserTaskRecord: Identifiable, Codable, Hashable {
    let id: UUID
    var profileID: UUID?
    var goal: String
    var currentURL: String
    var status: String
    var steps: [BrowserStepRecord]
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        profileID: UUID?,
        goal: String,
        currentURL: String,
        status: String = "active",
        steps: [BrowserStepRecord] = [],
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.profileID = profileID
        self.goal = goal
        self.currentURL = currentURL
        self.status = status
        self.steps = steps
        self.updatedAt = updatedAt
    }
}

@MainActor
final class BrowserProfileStore: ObservableObject {
    @Published private(set) var profiles: [BrowserProfile] = []
    @Published private(set) var tasks: [BrowserTaskRecord] = []

    @Published private(set) var storageError: String?
    private let baseDir: URL
    private let profilesURL: URL
    private let tasksURL: URL

    init() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        baseDir = support.appendingPathComponent("ColabDeckBrowser", isDirectory: true)
        profilesURL = baseDir.appendingPathComponent("profiles.json")
        tasksURL = baseDir.appendingPathComponent("tasks.json")
        do { try fm.createDirectory(at: baseDir, withIntermediateDirectories: true) } catch { storageError = error.localizedDescription }
        load()
        if profiles.isEmpty && storageError == nil {
            profiles = [
                BrowserProfile(id: UUID(uuidString: "11111111-1111-4111-8111-111111111101")!, name: "حساب العمل", icon: "briefcase.fill"),
                BrowserProfile(id: UUID(uuidString: "11111111-1111-4111-8111-111111111102")!, name: "يوتيوب", icon: "play.rectangle.fill"),
                BrowserProfile(id: UUID(uuidString: "11111111-1111-4111-8111-111111111103")!, name: "GitHub", icon: "chevron.left.forwardslash.chevron.right")
            ]
            saveProfiles()
        }
    }

    func storageKey(for profileID: UUID?) -> String {
        profileID?.uuidString ?? "ephemeral"
    }

    func displayName(for profileID: UUID?) -> String {
        guard let id = profileID, let found = profiles.first(where: { $0.id == id }) else {
            return "مؤقت (بدون حفظ)"
        }
        return found.name
    }

    func dataStore(for profileID: UUID?) -> WKWebsiteDataStore {
        guard let id = profileID else { return .nonPersistent() }
        return WKWebsiteDataStore(forIdentifier: id)
    }

    @discardableResult
    func createProfile(name: String, icon: String = "person.crop.circle") -> BrowserProfile? {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let profile = BrowserProfile(name: String(cleaned.prefix(40)), icon: icon)
        profiles.append(profile)
        saveProfiles()
        return profile
    }

    func clearData(for profileID: UUID) async {
        let store = WKWebsiteDataStore(forIdentifier: profileID)
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    private let hostProfilesKey = "colabdeck.browser.hostProfiles"

    var defaultWorkProfileID: UUID? {
        profiles.first(where: { $0.id == UUID(uuidString: "11111111-1111-4111-8111-111111111101") })?.id ?? profiles.first?.id
    }

    func preferredProfileID(forHost host: String?) -> UUID? {
        guard let clean = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !clean.isEmpty,
              let map = UserDefaults.standard.dictionary(forKey: hostProfilesKey) as? [String: String],
              let raw = map[clean],
              let id = UUID(uuidString: raw),
              profiles.contains(where: { $0.id == id }) else {
            return nil
        }
        return id
    }

    func rememberProfile(_ profileID: UUID?, forHost host: String?) {
        guard let clean = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !clean.isEmpty else { return }
        var map = (UserDefaults.standard.dictionary(forKey: hostProfilesKey) as? [String: String]) ?? [:]
        if let profileID {
            map[clean] = profileID.uuidString
        } else {
            map.removeValue(forKey: clean)
        }
        UserDefaults.standard.set(map, forKey: hostProfilesKey)
    }

    func deleteProfile(_ id: UUID) async {
        try? await WKWebsiteDataStore.remove(forIdentifier: id)
        profiles.removeAll { $0.id == id }
        for idx in tasks.indices where tasks[idx].profileID == id {
            tasks[idx].profileID = nil
        }
        if var map = UserDefaults.standard.dictionary(forKey: hostProfilesKey) as? [String: String] {
            let deadKeys = map.filter { $0.value == id.uuidString }.map(\.key)
            for k in deadKeys { map.removeValue(forKey: k) }
            UserDefaults.standard.set(map, forKey: hostProfilesKey)
        }
        saveProfiles()
        saveTasks()
    }

    @discardableResult
    func upsertTask(
        id: UUID? = nil,
        profileID: UUID?,
        goal: String,
        currentURL: String,
        status: String = "active",
        newStep: BrowserStepRecord? = nil
    ) -> BrowserTaskRecord {
        let cleanGoal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        if let targetID = id, let idx = tasks.firstIndex(where: { $0.id == targetID }) {
            tasks[idx].profileID = profileID
            if !cleanGoal.isEmpty { tasks[idx].goal = cleanGoal }
            if !currentURL.isEmpty { tasks[idx].currentURL = currentURL }
            tasks[idx].status = status
            if let step = newStep {
                tasks[idx].steps.append(step)
                if tasks[idx].steps.count > 40 {
                    tasks[idx].steps.removeFirst(tasks[idx].steps.count - 40)
                }
            }
            tasks[idx].updatedAt = Date()
            let updated = tasks[idx]
            sortAndTrimTasks()
            saveTasks()
            return updated
        }
        let created = BrowserTaskRecord(
            id: id ?? UUID(),
            profileID: profileID,
            goal: cleanGoal.isEmpty ? "مهمة متصفح" : cleanGoal,
            currentURL: currentURL,
            status: status,
            steps: newStep.map { [$0] } ?? [],
            updatedAt: Date()
        )
        tasks.insert(created, at: 0)
        sortAndTrimTasks()
        saveTasks()
        return created
    }

    func setTaskStatus(_ id: UUID, status: String, currentURL: String? = nil) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[idx].status = status
        if let currentURL, !currentURL.isEmpty {
            tasks[idx].currentURL = currentURL
        }
        tasks[idx].updatedAt = Date()
        sortAndTrimTasks()
        saveTasks()
    }

    func deleteTask(_ id: UUID) {
        tasks.removeAll { $0.id == id }
        saveTasks()
    }

    private func sortAndTrimTasks() {
        tasks.sort { $0.updatedAt > $1.updatedAt }
        if tasks.count > 40 {
            tasks = Array(tasks.prefix(40))
        }
    }

    private func load() {
        if FileManager.default.fileExists(atPath: profilesURL.path) {
            do { profiles = try JSONDecoder().decode([BrowserProfile].self, from: Data(contentsOf: profilesURL)) }
            catch { storageError = error.localizedDescription }
        }
        if FileManager.default.fileExists(atPath: tasksURL.path) {
            do { tasks = try JSONDecoder().decode([BrowserTaskRecord].self, from: Data(contentsOf: tasksURL)).sorted { $0.updatedAt > $1.updatedAt } }
            catch { storageError = error.localizedDescription }
        }
    }

    private func saveProfiles() {
        do { try JSONEncoder().encode(profiles).write(to: profilesURL, options: .atomic) }
        catch { storageError = error.localizedDescription }
    }

    private func saveTasks() {
        do { try JSONEncoder().encode(tasks).write(to: tasksURL, options: .atomic) }
        catch { storageError = error.localizedDescription }
    }
}
