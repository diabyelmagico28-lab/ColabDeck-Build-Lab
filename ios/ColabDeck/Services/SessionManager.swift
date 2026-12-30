import Foundation
import SwiftUI
import UIKit

enum ConnectionState: Equatable {
    case disconnected
    case connecting
    case connected
    case error(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var statusText: String {
        switch self {
        case .disconnected: return "غير متصل"
        case .connecting: return "جارٍ الاتصال..."
        case .connected: return "متصل بالجلسة"
        case .error(let msg): return "خطأ: \(msg)"
        }
    }

    var color: Color {
        switch self {
        case .disconnected: return .secondary
        case .connecting: return .orange
        case .connected: return .green
        case .error: return .red
        }
    }
}

@MainActor
final class SessionManager: ObservableObject {
    static let defaultNotebookURL = githubNotebookURL
    static let githubNotebookURL = "https://colab.research.google.com/github/diabyelmagico28-lab/ColabDeck-Build-Lab/blob/lab-phase-4/colab/ColabDeck_Launcher.ipynb"
    static let defaultKaggleNotebookURL = "https://www.kaggle.com/code"

    private enum Keys {
        static let baseURL = "colabdeck.baseURL"
        static let legacyToken = "colabdeck.token"
        static let keychainToken = "session_token"
        static let keychainGitHubToken = "github_token"
        static let notebookURL = "colabdeck.notebookURL"
        static let kaggleNotebookURL = "colabdeck.kaggleNotebookURL"
        static let appearance = "colabdeck.appearance"
        static let appLanguage = "colabdeck.appLanguage"
        static let lastActiveModel = "colabdeck.lastActiveModel"
        static let backend = "colabdeck.backend"
        static let keepAlive = "colabdeck.keepAlive"
        static let notifications = "colabdeck.notifications"
        static let savedProfiles = "colabdeck.savedProfiles"
        static let poolNodes = "colabdeck.poolNodes"
        static let schedulingPolicy = "colabdeck.schedulingPolicy"
    }

    static func nodeTokenAccount(_ id: UUID) -> String {
        "node_token_\(id.uuidString)"
    }

    let backgroundService = BackgroundKeepAliveService()
    let notifications = NotificationManager()

    @Published var baseURL: String {
        didSet {
            UserDefaults.standard.set(baseURL, forKey: Keys.baseURL)
            invalidateCachedClientIfNeeded()
        }
    }
    @Published var token: String {
        didSet {
            scheduleTokenPersist()
            invalidateCachedClientIfNeeded()
        }
    }
    @Published var githubToken: String {
        didSet {
            scheduleGitHubTokenPersist()
        }
    }
    @Published var colabNotebookURL: String {
        didSet { UserDefaults.standard.set(colabNotebookURL, forKey: Keys.notebookURL) }
    }
    @Published var kaggleNotebookURL: String {
        didSet { UserDefaults.standard.set(kaggleNotebookURL, forKey: Keys.kaggleNotebookURL) }
    }
    @Published var appearance: AppAppearance {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: Keys.appearance) }
    }
    @Published var appLanguage: AppLanguage {
        didSet { UserDefaults.standard.set(appLanguage.rawValue, forKey: Keys.appLanguage) }
    }
    @Published var selectedBackend: BackendPreset {
        didSet { UserDefaults.standard.set(selectedBackend.rawValue, forKey: Keys.backend) }
    }
    @Published var lastActiveModelID: String? {
        didSet { UserDefaults.standard.set(lastActiveModelID, forKey: Keys.lastActiveModel) }
    }
    @Published var savedProfiles: [ServerProfile] = [] {
        didSet { persistProfiles() }
    }
    @Published var poolNodes: [GPUNodeConfig] = [] {
        didSet { persistPoolNodes() }
    }
    @Published var nodeStates: [UUID: GPUNodeRuntimeState] = [:]
    @Published var schedulingPolicy: NodeSchedulingPolicy {
        didSet { UserDefaults.standard.set(schedulingPolicy.rawValue, forKey: Keys.schedulingPolicy) }
    }
    @Published var recentDispatchLogs: [NodeDispatchDecision] = []
    @Published var launcherSlots: [LauncherWebSlot] = []
    @Published var activeLauncherSlotID: UUID?
    @Published var keepAliveEnabled: Bool {
        didSet {
            UserDefaults.standard.set(keepAliveEnabled, forKey: Keys.keepAlive)
            if keepAliveEnabled {
                backgroundService.start()
            } else {
                backgroundService.stop()
            }
        }
    }
    @Published var remotePush = UserDefaults.standard.bool(forKey: "deck.remotePush") {
        didSet {
            UserDefaults.standard.set(remotePush, forKey: "deck.remotePush")
            Task { await configurePush() }
        }
    }
    @Published private(set) var pushStatus = ""
    private var pushHosts = Set<String>()

    func hasPush(_ api: ColabAPIClient) -> Bool {
        remotePush && notificationsEnabled && pushHosts.contains(api.baseURLString)
    }

    func configurePush() async {
        if remotePush && notificationsEnabled {
            await notifications.requestIfNotDetermined()
            guard notifications.isAuthorized else { pushStatus = "اسمح بالإشعارات من إعدادات الجهاز."; return }
            UIApplication.shared.registerForRemoteNotifications()
        } else {
            await syncPush()
        }
    }

    func syncPush() async {
        let enabled = remotePush && notificationsEnabled
        guard let device = DeckPushDelegate.device else {
            if enabled { pushStatus = "تعذر تسجيل الجهاز. تحقق من توقيع التطبيق وإعدادات APNs." }
            return
        }
        for source in historySources {
            do {
                try await source.client.setPushDevice(device, enabled: enabled)
                if enabled { pushHosts.insert(source.client.baseURLString) }
                else { pushHosts.remove(source.client.baseURLString) }
                pushStatus = enabled ? "تم تسجيل الجهاز لدى " + source.name : ""
            } catch {
                pushHosts.remove(source.client.baseURLString)
                pushStatus = "تعذر تحديث الإشعارات على " + source.name
            }
        }
    }

    @Published var notificationsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(notificationsEnabled, forKey: Keys.notifications)
            if notificationsEnabled {
                Task { await notifications.requestAuthorization(); if remotePush { await configurePush() } }
            } else if remotePush {
                remotePush = false
            }
        }
    }

    @Published var connectionState: ConnectionState = .disconnected
    @Published var health: HealthResponse?
    @Published var catalog: [AIModelItem] = []
    @Published var skills: [SkillItem] = []
    struct WorkDraft: Identifiable {
        let id = UUID()
        let model: String
        let text: String
        var mode: AgentModeType = .orchestrator
        var selectedAgents: [String] = []
        var enabledTools: [String] = []
        var autoStart: Bool = false
    }
    struct VideoDraft: Identifiable {
        let id = UUID()
        let prompt: String
        var title: String = ""
        var targetFilmMode: Bool = false
        var preferredModelID: String = "wan21-1.3b"
    }
    @Published var workDraft: WorkDraft?
    @Published var videoDraft: VideoDraft?
    @Published var clusterChatRequest: String?
    @Published var activeModelID: String?
    @Published var installProgress: [String: InstallProgressEvent] = [:]
    @Published var activeServerJobs: [ServerJobItem] = []
    @Published var statusBanner: String?
    @Published var isColabWebActive: Bool = false
    @Published var showColabOverlay: Bool = false

    private var cachedClient: ColabAPIClient?
    private var cachedClientKey: String = ""
    private var cachedNodeClients: [UUID: (key: String, client: ColabAPIClient)] = [:]
    private var refreshTask: Task<Void, Never>?
    private var polledInstallJobs: Set<String> = []
    private var tokenPersistTask: Task<Void, Never>?
    private var githubTokenPersistTask: Task<Void, Never>?

    init() {
        let defaults = UserDefaults.standard
        self.baseURL = defaults.string(forKey: Keys.baseURL) ?? ""

        // Migrate legacy UserDefaults token into Keychain automatically.
        if let kcToken = KeychainHelper.load(account: Keys.keychainToken), !kcToken.isEmpty {
            self.token = kcToken
        } else if let oldToken = defaults.string(forKey: Keys.legacyToken), !oldToken.isEmpty {
            self.token = oldToken
            KeychainHelper.save(value: oldToken, account: Keys.keychainToken)
            defaults.removeObject(forKey: Keys.legacyToken)
        } else {
            self.token = ""
        }

        self.githubToken = KeychainHelper.load(account: Keys.keychainGitHubToken) ?? ""
        let savedURL = defaults.string(forKey: Keys.notebookURL) ?? ""
        let migrate = !defaults.bool(forKey: "deck.driveMigrated") && savedURL == Self.githubNotebookURL
        self.colabNotebookURL = savedURL.isEmpty || migrate ? Self.defaultNotebookURL : savedURL
        if migrate { defaults.set(Self.defaultNotebookURL, forKey: Keys.notebookURL) }
        defaults.set(true, forKey: "deck.driveMigrated")
        self.kaggleNotebookURL = defaults.string(forKey: Keys.kaggleNotebookURL) ?? Self.defaultKaggleNotebookURL
        let appearanceRaw = defaults.string(forKey: Keys.appearance) ?? AppAppearance.dark.rawValue
        self.appearance = AppAppearance(rawValue: appearanceRaw) ?? .dark
        let langRaw = defaults.string(forKey: Keys.appLanguage) ?? AppLanguage.ar.rawValue
        self.appLanguage = AppLanguage(rawValue: langRaw) ?? .ar
        let backendRaw = defaults.string(forKey: Keys.backend) ?? BackendPreset.colab.rawValue
        self.selectedBackend = BackendPreset(rawValue: backendRaw) ?? .colab
        let policyRaw = defaults.string(forKey: Keys.schedulingPolicy) ?? NodeSchedulingPolicy.dedicatedRoles.rawValue
        self.schedulingPolicy = NodeSchedulingPolicy(rawValue: policyRaw) ?? .dedicatedRoles
        self.lastActiveModelID = defaults.string(forKey: Keys.lastActiveModel)
        self.keepAliveEnabled = defaults.bool(forKey: Keys.keepAlive)
        self.notificationsEnabled = defaults.object(forKey: Keys.notifications) as? Bool ?? true

        if let rawProfiles = defaults.data(forKey: Keys.savedProfiles) {
            do {
                self.savedProfiles = try JSONDecoder().decode([ServerProfile].self, from: rawProfiles)
            } catch {
                print("[ColabDeck] Failed to decode savedProfiles: \(error.localizedDescription)")
            }
        }
        if let rawNodes = defaults.data(forKey: Keys.poolNodes) {
            do {
                self.poolNodes = try JSONDecoder().decode([GPUNodeConfig].self, from: rawNodes)
            } catch {
                print("[ColabDeck] Failed to decode poolNodes: \(error.localizedDescription)")
            }
        }

        backgroundService.onStateChanged = { [weak self] in
            self?.objectWillChange.send()
        }

        if self.keepAliveEnabled {
            backgroundService.start()
        }

        Task {
            if self.notificationsEnabled {
                await notifications.requestIfNotDetermined()
                if remotePush { await configurePush() }
            } else {
                await notifications.refreshStatus()
            }
        }
    }

    private func scheduleTokenPersist() {
        tokenPersistTask?.cancel()
        let val = token
        tokenPersistTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            KeychainHelper.save(value: val, account: Keys.keychainToken)
        }
    }

    private func scheduleGitHubTokenPersist() {
        githubTokenPersistTask?.cancel()
        let val = githubToken
        githubTokenPersistTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            KeychainHelper.save(value: val, account: Keys.keychainGitHubToken)
        }
    }

    func flushKeychain() {
        tokenPersistTask?.cancel()
        tokenPersistTask = nil
        githubTokenPersistTask?.cancel()
        githubTokenPersistTask = nil
        KeychainHelper.save(value: token, account: Keys.keychainToken)
        KeychainHelper.save(value: githubToken, account: Keys.keychainGitHubToken)
    }

    private func persistProfiles() {
        if let data = try? JSONEncoder().encode(savedProfiles) {
            UserDefaults.standard.set(data, forKey: Keys.savedProfiles)
            UserDefaults.standard.set(1, forKey: Keys.savedProfiles + ".schemaVersion")
        }
    }

    private func persistPoolNodes() {
        if let data = try? JSONEncoder().encode(poolNodes) {
            UserDefaults.standard.set(data, forKey: Keys.poolNodes)
            UserDefaults.standard.set(1, forKey: Keys.poolNodes + ".schemaVersion")
        }
    }

    private func invalidateCachedClientIfNeeded() {
        let key = "\(ColabAPIClient.normalizeBaseURL(baseURL))|\(token.trimmingCharacters(in: .whitespacesAndNewlines))"
        if key != cachedClientKey {
            cachedClient?.invalidate()
            cachedClient = nil
            cachedClientKey = ""
        }
    }

    var openAIBaseURL: String {
        let clean = ColabAPIClient.normalizeBaseURL(baseURL)
        return clean.isEmpty ? "" : "\(clean)/v1"
    }

    var activeWebLauncherURL: String {
        selectedBackend == .kaggle ? kaggleNotebookURL : colabNotebookURL
    }

    var client: ColabAPIClient? {
        let cleanURL = ColabAPIClient.normalizeBaseURL(baseURL)
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanURL.isEmpty, !cleanToken.isEmpty else { return nil }
        let key = "\(cleanURL)|\(cleanToken)"
        if let existing = cachedClient, cachedClientKey == key {
            return existing
        }
        cachedClient?.invalidate()
        let created = ColabAPIClient(baseURL: cleanURL, token: cleanToken)
        cachedClient = created
        cachedClientKey = key
        return created
    }

    private func normalizedTag(_ tag: String) -> String {
        let t = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        return (t.isEmpty || t.contains(":")) ? t : "\(t):latest"
    }

    var needsQuickRestore: Bool {
        guard connectionState.isConnected,
              let lastID = lastActiveModelID,
              !lastID.isEmpty else {
            return false
        }
        let normLast = normalizedTag(lastID)
        if let installed = health?.installedModels {
            if installed.contains(lastID) || installed.contains(where: { normalizedTag($0) == normLast }) {
                return false
            }
        }
        if let match = catalog.first(where: {
            $0.id == lastID || $0.repoOrTag == lastID || normalizedTag($0.repoOrTag) == normLast
        }) {
            return !match.installed
        }
        return true
    }

    func isKnownVideoModel(_ id: String) -> Bool {
        let videoIDs = Set(catalog.filter { $0.category != .llm }.flatMap { [$0.id, $0.repoOrTag] })
        let knownVideoPrefixes = ["depth-anything", "animatediff", "wan21", "wan22", "cogvideox", "ltx-", "hunyuanvideo", "Wan-AI/", "THUDM/", "Lightricks/", "Lykon/"]
        return videoIDs.contains(id) || knownVideoPrefixes.contains(where: { id.hasPrefix($0) })
    }

    var installedLLMModels: [String] {
        let catalogLLMs = catalog.filter { $0.category == .llm && $0.installed }.map(\.id)
        let healthList = health?.installedModels ?? []
        let filteredHealth = healthList.filter { !isKnownVideoModel($0) }
        var seen = Set<String>()
        var result: [String] = []
        for tag in catalogLLMs + filteredHealth {
            let key = normalizedTag(tag)
            if !seen.contains(key) {
                seen.insert(key)
                result.append(tag)
            }
        }
        result.sort()
        if let active = activeModelID, let idx = result.firstIndex(of: active) {
            let item = result.remove(at: idx)
            result.insert(item, at: 0)
        }
        return result
    }

    func saveCurrentProfile(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanURL = ColabAPIClient.normalizeBaseURL(baseURL)
        guard !trimmed.isEmpty, !cleanURL.isEmpty else { return }
        flushKeychain()

        let activeNB = selectedBackend == .kaggle ? kaggleNotebookURL : colabNotebookURL
        let existingMatches = savedProfiles.filter { $0.name == trimmed }
        for old in existingMatches {
            KeychainHelper.delete(account: "profile_\(old.id.uuidString)")
        }
        savedProfiles.removeAll { $0.name == trimmed }

        let profile = ServerProfile(
            name: trimmed,
            backend: selectedBackend,
            baseURL: cleanURL,
            notebookURL: activeNB
        )
        savedProfiles.insert(profile, at: 0)
        if !token.isEmpty {
            KeychainHelper.save(value: token, account: "profile_\(profile.id.uuidString)")
        }
        statusBanner = "تم حفظ ملف الخادم: \(trimmed)"
    }

    func applyProfile(_ profile: ServerProfile) {
        if connectionState != .disconnected {
            disconnect()
        }
        catalog = []
        skills = []
        activeModelID = nil
        selectedBackend = profile.backend
        baseURL = profile.baseURL
        if !profile.notebookURL.isEmpty {
            if profile.backend == .kaggle {
                kaggleNotebookURL = profile.notebookURL
            } else {
                colabNotebookURL = profile.notebookURL
            }
        }
        // Reset token when profile has no saved Keychain entry to prevent cross-server leakage.
        token = KeychainHelper.load(account: "profile_\(profile.id.uuidString)") ?? ""
        flushKeychain()
        statusBanner = "تم تحميل ملف الخادم: \(profile.name)"
    }

    func deleteProfile(_ profile: ServerProfile) {
        KeychainHelper.delete(account: "profile_\(profile.id.uuidString)")
        savedProfiles.removeAll { $0.id == profile.id }
    }

    var usesDrive: Bool {
        colabNotebookURL.hasPrefix("https://colab.research.google.com/drive/")
    }

    func openDriveNotebook() {
        selectedBackend = .colab
        if !usesDrive { colabNotebookURL = Self.defaultNotebookURL }
        openColabLauncher()
    }

    func openColabLauncher() {
        let targetURL = activeWebLauncherURL
        if let firstIdx = launcherSlots.firstIndex(where: { $0.usesDefaultStore }) {
            launcherSlots[firstIdx].backend = selectedBackend
            launcherSlots[firstIdx].urlString = targetURL
            launcherSlots[firstIdx].title = selectedBackend == .kaggle ? "Kaggle · 1" : "Colab · 1"
            activeLauncherSlotID = launcherSlots[firstIdx].id
        } else {
            let slot = LauncherWebSlot(
                title: selectedBackend == .kaggle ? "Kaggle · 1" : "Colab · 1",
                backend: selectedBackend,
                urlString: targetURL,
                usesDefaultStore: true,
                targetNodeID: nil
            )
            launcherSlots.insert(slot, at: 0)
            activeLauncherSlotID = slot.id
        }
        isColabWebActive = true
        showColabOverlay = true
    }

    func openIsolatedLauncherSlot(backend: BackendPreset = .colab, targetNodeID: UUID? = nil) {
        if let targetNodeID, let existing = launcherSlots.first(where: { $0.targetNodeID == targetNodeID }) {
            activeLauncherSlotID = existing.id
            isColabWebActive = true
            showColabOverlay = true
            return
        }
        guard launcherSlots.count < 3 else {
            statusBanner = "الحد الأقصى 3 جلسات متصفح مفتوحة في نفس الوقت لحماية ذاكرة الآيفون."
            showColabOverlay = true
            return
        }
        if launcherSlots.isEmpty {
            openColabLauncher()
            if targetNodeID == nil && launcherSlots.count >= 3 { return }
        }
        let num = launcherSlots.count + 1
        let node = targetNodeID.flatMap { id in poolNodes.first(where: { $0.id == id }) }
        let urlStr: String = {
            if let custom = node?.notebookURL, !custom.isEmpty { return custom }
            return backend == .kaggle ? kaggleNotebookURL : Self.defaultNotebookURL
        }()
        let label = node?.name ?? (backend == .kaggle ? "Kaggle · \(num) (معزولة)" : "Colab · \(num) (معزولة)")
        let slot = LauncherWebSlot(
            id: node?.webProfileUUID ?? UUID(),
            title: label,
            backend: backend,
            urlString: urlStr,
            usesDefaultStore: false,
            targetNodeID: targetNodeID
        )
        launcherSlots.append(slot)
        activeLauncherSlotID = slot.id
        isColabWebActive = true
        showColabOverlay = true
    }

    func closeLauncherSlot(_ id: UUID) {
        launcherSlots.removeAll { $0.id == id }
        if launcherSlots.isEmpty {
            closeColabWebTab()
            return
        }
        if activeLauncherSlotID == id {
            activeLauncherSlotID = launcherSlots.first?.id
        }
    }

    func minimizeColabLauncher() {
        showColabOverlay = false
    }

    func closeColabWebTab() {
        showColabOverlay = false
        isColabWebActive = false
        launcherSlots = []
        activeLauncherSlotID = nil
    }

    // MARK: - Multi-Node GPU Pool (Authorized Independent Servers Only)

    func nodeToken(for id: UUID) -> String {
        KeychainHelper.load(account: Self.nodeTokenAccount(id)) ?? ""
    }

    func nodeClient(for node: GPUNodeConfig) -> ColabAPIClient? {
        let cleanURL = ColabAPIClient.normalizeBaseURL(node.baseURL)
        let cleanToken = nodeToken(for: node.id).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanURL.isEmpty, !cleanToken.isEmpty else { return nil }
        let key = "\(cleanURL)|\(cleanToken)"
        if let existing = cachedNodeClients[node.id], existing.key == key {
            return existing.client
        }
        cachedNodeClients[node.id]?.client.invalidate()
        let created = ColabAPIClient(baseURL: cleanURL, token: cleanToken)
        cachedNodeClients[node.id] = (key, created)
        return created
    }

    @discardableResult
    func addOrUpdatePoolNode(
        id: UUID? = nil,
        name: String,
        backend: BackendPreset,
        baseURL: String,
        token: String,
        notebookURL: String = "",
        roles: [NodeTaskKind] = [.any],
        rpcEndpoint: String? = nil
    ) -> GPUNodeConfig? {
        let normalized = ColabAPIClient.normalizeBaseURL(baseURL)
        guard let parsed = URL(string: normalized),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              parsed.user == nil, parsed.password == nil,
              let host = parsed.host, !host.isEmpty else {
            statusBanner = "تم رفض رابط خادم ثانوي غير صالح."
            return nil
        }
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = cleanName.isEmpty ? "خادم ثانوي (\(host.prefix(16)))" : String(cleanName.prefix(36))
        let finalRoles = roles.isEmpty ? [.any] : roles
        let cleanRPC = rpcEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalRPC = (cleanRPC?.isEmpty == false) ? cleanRPC : nil

        if let targetID = id, let idx = poolNodes.firstIndex(where: { $0.id == targetID }) {
            disconnectPoolNode(targetID)
            poolNodes[idx].name = finalName
            poolNodes[idx].backend = backend
            poolNodes[idx].baseURL = normalized
            poolNodes[idx].notebookURL = notebookURL
            poolNodes[idx].assignedRoles = finalRoles
            poolNodes[idx].isEnabled = true
            poolNodes[idx].rpcEndpoint = finalRPC
            if !cleanToken.isEmpty {
                KeychainHelper.save(value: cleanToken, account: Self.nodeTokenAccount(targetID))
            }
            cachedNodeClients[targetID]?.client.invalidate()
            cachedNodeClients.removeValue(forKey: targetID)
            return poolNodes[idx]
        }

        let created = GPUNodeConfig(
            name: finalName,
            backend: backend,
            baseURL: normalized,
            notebookURL: notebookURL,
            assignedRoles: finalRoles,
            isEnabled: true,
            rpcEndpoint: finalRPC
        )
        poolNodes.append(created)
        if !cleanToken.isEmpty {
            KeychainHelper.save(value: cleanToken, account: Self.nodeTokenAccount(created.id))
        }
        nodeStates[created.id] = GPUNodeRuntimeState(id: created.id)
        return created
    }

    private var nodeAttempt: [UUID: UUID] = [:]
    private var nodeTasks: [UUID: Task<Void, Never>] = [:]
    private var primaryTask: Task<Void, Never>?

    func beginConnection() {
        primaryTask?.cancel()
        primaryTask = Task { [weak self] in await self?.connect() }
    }

    func beginNodeConnection(_ id: UUID) {
        nodeTasks[id]?.cancel()
        nodeTasks[id] = Task { [weak self] in await self?.connectPoolNode(id) }
    }

    private func invalidateAttempt(_ id: UUID) {
        nodeTasks.removeValue(forKey: id)?.cancel()
        nodeAttempt.removeValue(forKey: id)
    }

    func removePoolNode(_ id: UUID) {
        invalidateAttempt(id)
        cachedNodeClients[id]?.client.invalidate()
        cachedNodeClients.removeValue(forKey: id)
        KeychainHelper.delete(account: Self.nodeTokenAccount(id))
        poolNodes.removeAll { $0.id == id }
        nodeStates.removeValue(forKey: id)
        if let idx = launcherSlots.firstIndex(where: { $0.targetNodeID == id }) {
            launcherSlots[idx].targetNodeID = nil
        }
    }

    func updateNodeRoles(_ id: UUID, roles: [NodeTaskKind]) {
        guard let idx = poolNodes.firstIndex(where: { $0.id == id }) else { return }
        poolNodes[idx].assignedRoles = roles.isEmpty ? [.any] : roles
    }

    func setNodeEnabled(_ id: UUID, enabled: Bool) {
        guard let idx = poolNodes.firstIndex(where: { $0.id == id }) else { return }
        poolNodes[idx].isEnabled = enabled
        if !enabled {
            disconnectPoolNode(id)
        }
    }

    func disconnectPoolNode(_ id: UUID) {
        invalidateAttempt(id)
        cachedNodeClients[id]?.client.invalidate()
        cachedNodeClients.removeValue(forKey: id)
        var state = nodeStates[id] ?? GPUNodeRuntimeState(id: id)
        state.status = .disconnected
        state.health = nil
        state.installedLLMModels = []
        state.activeJobsCount = 0
        state.latencyMS = nil
        nodeStates[id] = state
    }

    func connectPoolNode(_ id: UUID) async {
        guard !Task.isCancelled else { return }
        let attempt = UUID()
        nodeAttempt[id] = attempt
        guard let node = poolNodes.first(where: { $0.id == id }), node.isEnabled else { return }
        guard let api = nodeClient(for: node) else {
            var st = nodeStates[id] ?? GPUNodeRuntimeState(id: id)
            st.status = .error("الرمز أو الرابط مفقود")
            nodeStates[id] = st
            return
        }
        var connectingState = nodeStates[id] ?? GPUNodeRuntimeState(id: id)
        connectingState.status = .connecting
        nodeStates[id] = connectingState

        let started = Date()
        do {
            async let hReq = api.fetchHealth()
            async let jReq = try? api.fetchJobs()
            async let cReq = try? api.fetchCatalog()
            let h = try await hReq
            let jobs = (await jReq) ?? []
            let catModels = (await cReq)?.models ?? []
            guard nodeAttempt[id] == attempt, !Task.isCancelled else { return }
            let latency = max(1, Int(Date().timeIntervalSince(started) * 1000))
            let activeJobs = jobs.filter { $0.status == "queued" || $0.status == "running" }.count + (h.activeAgentRuns ?? 0)
            let catLLMs = catModels.filter { $0.category == .llm && $0.installed }.map(\.id)
            let healthLLMs = h.installedModels.filter { !isKnownVideoModel($0) }
            var seen = Set<String>()
            var merged: [String] = []
            for tag in catLLMs + healthLLMs {
                let norm = normalizedTag(tag)
                if !seen.contains(norm) {
                    seen.insert(norm)
                    merged.append(tag)
                }
            }
            api.rememberRoutes(h)
            nodeStates[id] = GPUNodeRuntimeState(
                id: id,
                status: .connected,
                health: h,
                installedLLMModels: merged,
                activeJobsCount: activeJobs,
                latencyMS: latency,
                lastCheckedAt: Date()
            )
            if remotePush && notificationsEnabled && !hasPush(api) { Task { await syncPush() } }
        } catch {
            guard nodeAttempt[id] == attempt, !Task.isCancelled else { return }
            if let (origin, h) = await alternative(for: api, includingCurrent: false),
               nodeAttempt[id] == attempt, !Task.isCancelled, autoTunnelRecovery,
               let idx = poolNodes.firstIndex(where: { $0.id == id && $0.isEnabled }),
               nodeClient(for: poolNodes[idx]) === api {
                poolNodes[idx].baseURL = origin
                nodeClient(for: poolNodes[idx])?.rememberRoutes(h)
                var restored = connectingState
                restored.health = h
                restored.status = .connected
                restored.lastCheckedAt = Date()
                nodeStates[id] = restored
                routeChange = UUID()
                statusBanner = "استُعيد اتصال " + node.name
                return
            }
            guard nodeAttempt[id] == attempt, !Task.isCancelled else { return }
            var st = nodeStates[id] ?? GPUNodeRuntimeState(id: id)
            st.status = .error(error.localizedDescription)
            st.latencyMS = nil
            st.lastCheckedAt = Date()
            nodeStates[id] = st
        }
    }

    func refreshAllPoolNodes() async {
        let targets = poolNodes.filter { $0.isEnabled && !nodeToken(for: $0.id).isEmpty }.map(\.id)
        guard !targets.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            for id in targets {
                group.addTask { [weak self] in
                    await self?.connectPoolNode(id)
                }
            }
        }
    }

    func connectAllEnabledPoolNodes() async {
        await refreshAllPoolNodes()
        statusBanner = "تم فحص \(connectedNodeCount) خادم متصل."
    }

    private var pairingAttempts: [String: UUID] = [:]
    private var pendingCodes = Set<String>()

    private func redeem(_ url: URL, slot: String, deliver: @escaping (URL) -> Void) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = parts.queryItems, items.contains(where: { $0.name == "code" }) else {
            pairingAttempts.removeValue(forKey: slot)
            return false
        }
        guard url.host == "connect", items.count == 2,
              let address = items.first(where: { $0.name == "url" })?.value,
              let code = items.first(where: { $0.name == "code" })?.value,
              pendingCodes.insert(code).inserted else { return true }
        let attempt = UUID()
        pairingAttempts[slot] = attempt
        Task { @MainActor in
            defer { pendingCodes.remove(code) }
            do {
                let api = ColabAPIClient(baseURL: address, token: "")
                defer { api.invalidate() }
                let secret = try await api.exchangePairing(code)
                guard pairingAttempts[slot] == attempt else { return }
                var local = parts
                local.queryItems = [URLQueryItem(name: "url", value: address), URLQueryItem(name: "token", value: secret)]
                if let resolved = local.url { deliver(resolved) }
            } catch {
                if pairingAttempts[slot] == attempt { statusBanner = "تعذر الربط. تحقق من الاتصال أو اطلب رمزًا جديدًا." }
            }
        }
        return true
    }

    func handleNodePairingDeepLink(_ url: URL, forNodeID: UUID?, slotTitle: String) {
        guard url.scheme?.lowercased() == "colabdeck" else { return }
        if redeem(url, slot: forNodeID?.uuidString ?? slotTitle, deliver: { self.handleNodePairingDeepLink($0, forNodeID: forNodeID, slotTitle: slotTitle) }) { return }
        guard url.scheme?.lowercased() == "colabdeck",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let items = components.queryItems ?? []
        let urlParam = items.first(where: { $0.name == "url" })?.value
        let tokenParam = items.first(where: { $0.name == "token" })?.value
        guard let rawURL = urlParam,
              let newToken = tokenParam?.trimmingCharacters(in: .whitespacesAndNewlines),
              !newToken.isEmpty,
              !rawURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            statusBanner = "بيانات ربط الخادم الثانوي ناقصة."
            return
        }
        let normalized = ColabAPIClient.normalizeBaseURL(rawURL)
        // If user accidentally paired the exact same server URL as primary, update primary instead of duplicating.
        let primaryNorm = ColabAPIClient.normalizeBaseURL(baseURL)
        if !primaryNorm.isEmpty && normalized == primaryNorm && forNodeID == nil {
            handleDeepLink(url)
            return
        }
        let targetID = forNodeID ?? poolNodes.first(where: { ColabAPIClient.normalizeBaseURL($0.baseURL) == normalized })?.id
        let slotNB = launcherSlots.first(where: { $0.targetNodeID == forNodeID && !$0.usesDefaultStore })?.urlString ?? ""
        let defaultRoles: [NodeTaskKind] = [.video, .agent]
        let existingRoles = targetID.flatMap { id in poolNodes.first(where: { $0.id == id })?.assignedRoles }
        guard let node = addOrUpdatePoolNode(
            id: targetID,
            name: slotTitle,
            backend: selectedBackend,
            baseURL: normalized,
            token: newToken,
            notebookURL: slotNB,
            roles: existingRoles ?? defaultRoles
        ) else { return }

        if let slotID = activeLauncherSlotID,
           let slotIdx = launcherSlots.firstIndex(where: { $0.id == slotID && !$0.usesDefaultStore }) {
            launcherSlots[slotIdx].targetNodeID = node.id
            launcherSlots[slotIdx].title = node.name
        }
        showColabOverlay = false
        statusBanner = "جارٍ التحقق من الخادم الثانوي (\(node.name))…"
        Task { await connectPoolNode(node.id) }
    }

    // MARK: - NodeTaskScheduler (Independent Parallel Tasks Only — Never Merges VRAM)

    private struct CandidateNode {
        let id: UUID?
        let name: String
        let normalizedURL: String
        let client: ColabAPIClient
        let roles: [NodeTaskKind]
        let freeVRAM: Double
        let totalVRAM: Double
        let activeJobs: Int
        let installedModels: [String]
        let isPrimary: Bool
    }

    private func activeCandidateNodes() -> [CandidateNode] {
        var list: [CandidateNode] = []
        var seenURLs = Set<String>()

        if connectionState.isConnected, let api = client {
            let norm = ColabAPIClient.normalizeBaseURL(baseURL)
            let pFree: Double = {
                guard let gpu = health?.gpu, gpu.available else { return 0 }
                if let devs = gpu.devices, !devs.isEmpty {
                    return devs.reduce(0.0) { $0 + ($1.free ?? max(0, $1.total - $1.used)) }
                }
                return gpu.vramFreeGB
            }()
            let pTotal: Double = {
                guard let gpu = health?.gpu, gpu.available else { return 0 }
                if let devs = gpu.devices, !devs.isEmpty {
                    return devs.reduce(0.0) { $0 + $1.total }
                }
                return gpu.vramTotalGB
            }()
            let pActive = activeServerJobs.filter { $0.status == "queued" || $0.status == "running" }.count + (health?.activeAgentRuns ?? 0)
            list.append(CandidateNode(
                id: nil,
                name: "الخادم الرئيسي",
                normalizedURL: norm,
                client: api,
                roles: [.any, .chat],
                freeVRAM: pFree,
                totalVRAM: pTotal,
                activeJobs: pActive,
                installedModels: installedLLMModels,
                isPrimary: true
            ))
            seenURLs.insert(norm)
        }

        for node in poolNodes where node.isEnabled {
            let norm = ColabAPIClient.normalizeBaseURL(node.baseURL)
            guard !seenURLs.contains(norm),
                  let state = nodeStates[node.id],
                  state.status.isConnected,
                  let api = nodeClient(for: node) else { continue }
            list.append(CandidateNode(
                id: node.id,
                name: node.name,
                normalizedURL: norm,
                client: api,
                roles: node.assignedRoles,
                freeVRAM: state.freeVRAMGB,
                totalVRAM: state.totalVRAMGB,
                activeJobs: state.activeJobsCount,
                installedModels: state.installedLLMModels,
                isPrimary: false
            ))
            seenURLs.insert(norm)
        }
        return list
    }

    var connectedNodeCount: Int {
        activeCandidateNodes().count
    }

    var totalPoolFreeVRAMGB: Double {
        activeCandidateNodes().reduce(0.0) { $0 + $1.freeVRAM }
    }

    var totalPoolVRAMGB: Double {
        activeCandidateNodes().reduce(0.0) { $0 + $1.totalVRAM }
    }

    func client(for taskKind: NodeTaskKind, preferredModel: String? = nil, recordLog: Bool = true) -> (client: ColabAPIClient, nodeName: String, nodeID: UUID?)? {
        var candidates = activeCandidateNodes()
        if preferredModel?.hasPrefix("distributed:") == true {
            guard let main = candidates.first(where: { $0.isPrimary }) else { return nil }
            return (main.client, main.name, main.id)
        }
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 {
            let only = candidates[0]
            return (only.client, only.name, only.id)
        }

        let normPreferred = preferredModel.flatMap { raw -> String? in
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty || clean.hasPrefix("gemini:") { return nil }
            return normalizedTag(clean)
        }

        func hasModel(_ c: CandidateNode) -> Bool {
            guard let target = normPreferred else { return false }
            return c.installedModels.contains { normalizedTag($0) == target }
        }

        if normPreferred != nil && (taskKind == .agent || taskKind == .chat) {
            let matching = candidates.filter(hasModel)
            if !matching.isEmpty { candidates = matching }
        }
        let chosen: CandidateNode
        let reason: String

        switch schedulingPolicy {
        case .primaryFailover:
            if let prim = candidates.first(where: { $0.isPrimary }) {
                chosen = prim
                reason = "سياسة الرئيسي أولًا (Primary متاح)."
            } else {
                chosen = candidates[0]
                reason = "تم التحويل التلقائي (Failover) لخادم ثانوي بعد انقطاع الرئيسي."
            }
        case .mostFreeVRAM:
            chosen = candidates.max { a, b in
                let aScore = a.freeVRAM + (hasModel(a) ? 1.5 : 0.0)
                let bScore = b.freeVRAM + (hasModel(b) ? 1.5 : 0.0)
                return aScore < bScore
            } ?? candidates[0]
            reason = String(format: "الأعلى VRAM حر (%.1f GB) لتشغيل %@.", chosen.freeVRAM, taskKind.arabicTitle)
        case .leastLoaded:
            chosen = candidates.min { a, b in
                if a.activeJobs != b.activeJobs { return a.activeJobs < b.activeJobs }
                return a.freeVRAM > b.freeVRAM
            } ?? candidates[0]
            reason = "الأقل ضغطًا (\(chosen.activeJobs) مهام جارية) لمهمة \(taskKind.arabicTitle)."
        case .dedicatedRoles:
            let exactMatch = candidates.filter { !$0.isPrimary && $0.roles.contains(taskKind) }
            if let bestDedicated = exactMatch.min(by: { a, b in
                if a.activeJobs != b.activeJobs { return a.activeJobs < b.activeJobs }
                return a.freeVRAM > b.freeVRAM
            }) {
                chosen = bestDedicated
                reason = "خادم مخصّص لدور «\(taskKind.arabicTitle)»."
            } else if taskKind == .chat, let prim = candidates.first(where: { $0.isPrimary }) {
                chosen = prim
                reason = "الخادم الرئيسي مفضّل للمحادثات السريعة."
            } else if let modelMatch = candidates.first(where: { hasModel($0) }) {
                chosen = modelMatch
                reason = "النموذج المطلوب مثبّت بالفعل على هذا الخادم."
            } else {
                chosen = candidates.min { a, b in
                    if a.activeJobs != b.activeJobs { return a.activeJobs < b.activeJobs }
                    return a.freeVRAM > b.freeVRAM
                } ?? candidates[0]
                reason = "توزيع متوازن لمهمة \(taskKind.arabicTitle) على الخادم الأقل ضغطًا."
            }
        }

        if recordLog {
            let now = Date()
            let isDuplicate = recentDispatchLogs.first.map {
                $0.taskKind == taskKind && $0.nodeID == chosen.id && now.timeIntervalSince($0.timestamp) < 2.0
            } ?? false
            if !isDuplicate {
                recentDispatchLogs.insert(
                    NodeDispatchDecision(taskKind: taskKind, nodeID: chosen.id, nodeName: chosen.name, reason: reason),
                    at: 0
                )
                if recentDispatchLogs.count > 40 {
                    recentDispatchLogs.removeLast(recentDispatchLogs.count - 40)
                }
            }
        }
        return (chosen.client, chosen.name, chosen.id)
    }

    func startScope(for api: ColabAPIClient) -> String {
        for candidate in activeCandidateNodes() where candidate.client.baseURLString == api.baseURLString {
            if candidate.isPrimary, let id = health?.workspaceID { return id }
            if let node = candidate.id, let id = nodeStates[node]?.health?.workspaceID { return id }
        }
        return api.baseURLString
    }

    var historySources: [(name: String, client: ColabAPIClient, workspace: String?)] {
        activeCandidateNodes().map { candidate in
            let workspace = candidate.isPrimary ? health?.workspaceID :
                candidate.id.flatMap { nodeStates[$0]?.health?.workspaceID }
            return (candidate.name, candidate.client, workspace)
        }
    }

    func ownerClient(_ workspace: String?, legacy: ColabAPIClient?) -> ColabAPIClient? {
        guard let workspace else { return legacy }
        return client(forWorkspaceID: workspace)
    }

    func workspaceNotice(_ workspace: String?) -> String {
        if let workspace {
            let names = historySources.filter { $0.workspace == workspace }.map { $0.name }
            if names.count > 1 { return "أكثر من سيرفر لنفس مساحة العمل. افصل الاتصال المكرر: " + names.joined(separator: "، ") }
        }
        return "سيرفر هذه المهمة غير متصل. سيتم استرجاعها عند عودته."
    }

    func client(forWorkspaceID workspaceID: String) -> ColabAPIClient? {
        let matches = activeCandidateNodes().filter { candidate in
            if candidate.isPrimary { return health?.workspaceID == workspaceID }
            guard let id = candidate.id else { return false }
            return nodeStates[id]?.health?.workspaceID == workspaceID
        }
        // Never choose between two processes claiming one persisted workspace.
        return matches.count == 1 ? matches[0].client : nil
    }

    func routedClient(for taskKind: NodeTaskKind, preferredModel: String? = nil, recordLog: Bool = true) -> ColabAPIClient? {
        client(for: taskKind, preferredModel: preferredModel, recordLog: recordLog)?.client
    }

    func handleDeepLink(_ url: URL) {
        guard url.scheme?.lowercased() == "colabdeck" else { return }
        if redeem(url, slot: "primary", deliver: { self.handleDeepLink($0) }) { return }
        guard url.scheme?.lowercased() == "colabdeck" else { return }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let items = components.queryItems ?? []
        let urlParam = items.first(where: { $0.name == "url" })?.value
        let tokenParam = items.first(where: { $0.name == "token" })?.value

        guard let newURL = urlParam, let newToken = tokenParam?.trimmingCharacters(in: .whitespacesAndNewlines),
              !newToken.isEmpty, !newURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            statusBanner = "بيانات الربط ناقصة. شغّل الخلية ثم استخدم رابط الربط الجديد."
            return
        }
        let normalized = ColabAPIClient.normalizeBaseURL(newURL)
        guard let parsed = URL(string: normalized), let scheme = parsed.scheme?.lowercased(),
              ["https", "http"].contains(scheme), parsed.user == nil, parsed.password == nil,
              let host = parsed.host, !host.isEmpty else {
            statusBanner = "تم رفض رابط ربط غير صالح."
            return
        }
        if connectionState == .connecting && normalized == baseURL && newToken == token { return }
        disconnect()
        baseURL = normalized
        token = newToken
        flushKeychain()
        showColabOverlay = false
        statusBanner = "جارٍ التحقق من الجلسة وتحميل النماذج…"
        Task { await connect() }
    }

    private var connectionAttempt = UUID()
    @Published var autoTunnelRecovery = UserDefaults.standard.object(forKey: "deck.autoTunnel") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoTunnelRecovery, forKey: "deck.autoTunnel") }
    }
    @Published private(set) var tunnelNotice = ""
    @Published private(set) var routeChange = UUID()

    private func alternative(for api: ColabAPIClient, includingCurrent: Bool) async -> (String, HealthResponse)? {
        guard autoTunnelRecovery, let binding = api.tunnelBinding else { return nil }
        var origins = binding.origins.filter { $0 != api.baseURLString }
        if includingCurrent { origins.append(api.baseURLString) }
        for origin in origins {
            guard !Task.isCancelled, autoTunnelRecovery else { return nil }
            let candidate = ColabAPIClient(baseURL: origin, token: api.token)
            defer { candidate.invalidate() }
            do {
                try await candidate.verifyTunnel()
                try Task.checkCancellation()
                let h = try await candidate.fetchHealth()
                guard h.workspaceID == binding.workspace else { continue }
                if includingCurrent { _ = try await candidate.fetchCatalog() }
                return (origin,h)
            } catch { continue }
        }
        return nil
    }

    private func recoverPrimary(_ api: ColabAPIClient) {
        guard autoTunnelRecovery, cachedClient === api, let binding = api.tunnelBinding else { return }
        let attempt = connectionAttempt
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            for delay in [0, 3, 6, 12, 24, 45] {
                if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000) }
                guard let self, !Task.isCancelled, self.autoTunnelRecovery,
                      self.connectionAttempt == attempt, self.cachedClient === api else { return }
                self.tunnelNotice = "جاري التحقق من مسارات الاتصال بنفس مساحة العمل…"
                if let (origin,h) = await self.alternative(for: api, includingCurrent: true) {
                    guard !Task.isCancelled, self.autoTunnelRecovery, self.connectionAttempt == attempt,
                          self.cachedClient === api, h.workspaceID == binding.workspace else { return }
                    self.baseURL = origin
                    self.client?.rememberRoutes(h)
                    self.health = h
                    self.tunnelNotice = "استُعيد الاتصال بنفس مساحة العمل عبر " + origin
                    self.routeChange = UUID()
                    self.beginConnection()
                    return
                }
            }
            self?.tunnelNotice = "تعذر الوصول للعناوين المعروفة. لو اتغيّر رابط النفق امسح رمز الربط الجديد."
        }
    }

    private static func isTransientTunnelError(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotFindHost, .dnsLookupFailed, .timedOut, .networkConnectionLost, .cannotConnectToHost:
                return true
            default:
                return false
            }
        }
        if case let ColabAPIError.serverError(code, _) = error {
            return code == 502 || code == 503 || code == 504
        }
        return false
    }

    private static func pairingFailureSummary(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotFindHost, .dnsLookupFailed:
                return "تعذّر الوصول لاسم نطاق النفق (DNS). انتظر قليلًا أو جرّب إعادة تشغيل الخلية / 4G."
            case .timedOut:
                return "انتهت مهلة الاتصال بالنفق. تأكد أن خلية Colab ما زالت تعمل ثم أعد المحاولة."
            default:
                break
            }
        }
        if case let ColabAPIError.serverError(code, _) = error {
            if code == 401 || code == 403 {
                return "رمز الجلسة غير مطابق (HTTP \(code)). استخدم رابط الربط الجديد من الخلية."
            }
            if code == 502 || code == 503 || code == 504 {
                return "النفق لا يرد حاليًا (HTTP \(code)). تحقق من تشغيل الخادم داخل Colab."
            }
        }
        return "تعذّر الاتصال. افتح الجلسة لمراجعة الرابط والرمز."
    }

    func connect() async {
        guard connectionState != .connecting else { return }
        flushKeychain()
        guard let api = client else {
            connectionState = .error("يرجى إدخال رابط الخادم ورمز الجلسة.")
            return
        }
        let attempt = UUID()
        connectionAttempt = attempt
        refreshTask?.cancel()
        connectionState = .connecting
        let maxAttempts = 5
        var lastError: Error?
        for tryIndex in 1...maxAttempts {
            do {
                let h = try await api.fetchHealth()
                guard connectionAttempt == attempt else { return }
                let cat = try await api.fetchCatalog()
                guard connectionAttempt == attempt else { return }
                guard cachedClient === api else { connectionState = .disconnected; return }
                api.rememberRoutes(h)
                health = h
                catalog = cat.models
                activeModelID = h.activeLLM ?? catalog.first(where: { $0.category == .llm && $0.installed })?.id
                connectionState = .connected
                if remotePush && notificationsEnabled { Task { await syncPush() } }
                statusBanner = installedLLMModels.isEmpty ? "تم الاتصال. اختر نموذج محادثة من المكتبة." : "الجلسة جاهزة للمحادثة."
                await refreshSkills()
                guard connectionAttempt == attempt, connectionState.isConnected else { return }
                startAutoRefresh()
                return
            } catch {
                guard connectionAttempt == attempt, !Task.isCancelled else { return }
                lastError = error
                if tryIndex < maxAttempts && Self.isTransientTunnelError(error) {
                    statusBanner = "جارٍ انتظار جاهزية نفق الاتصال (محاولة \(tryIndex + 1)/\(maxAttempts))…"
                    let delayNs = UInt64(tryIndex * 2) * 1_000_000_000
                    try? await Task.sleep(nanoseconds: delayNs)
                    guard connectionAttempt == attempt, !Task.isCancelled else { return }
                    continue
                }
                break
            }
        }
        guard connectionAttempt == attempt else { return }
        let finalError = lastError ?? URLError(.cannotConnectToHost)
        connectionState = .error(finalError.localizedDescription)
        statusBanner = Self.pairingFailureSummary(finalError)
        if cachedClient === api, !Task.isCancelled { recoverPrimary(api) }
    }

    func disconnect() {
        primaryTask?.cancel()
        primaryTask = nil
        connectionAttempt = UUID()
        tunnelNotice = ""
        refreshTask?.cancel()
        refreshTask = nil
        connectionState = .disconnected
        catalog = []
        skills = []
        activeModelID = nil
        health = nil
        activeServerJobs = []
        installProgress = [:]
        polledInstallJobs = []
        statusBanner = "تم قطع الاتصال بالجلسة (المحادثات محفوظة محلياً)."
    }

    func clearCredentials(includeGitHub: Bool = false) {
        client?.forgetRoutes()
        disconnect()
        baseURL = ""
        token = ""
        if includeGitHub {
            githubToken = ""
        }
        flushKeychain()
        catalog = []
        skills = []
        activeModelID = nil
        statusBanner = includeGitHub ? "تم مسح جميع بيانات الاتصال وGitHub Token." : "تم مسح بيانات الجلسة."
    }

    func handleAppBecameActive() async {
        if client != nil {
            if connectionState.isConnected {
                await refreshStatus()
                await syncRunningJobs()
            } else if !baseURL.isEmpty && !token.isEmpty {
                await connect()
                if connectionState.isConnected {
                    await syncRunningJobs()
                }
            }
        }
        await refreshAllPoolNodes()
    }

    func buildDistributedNodeSpecs() -> [DistributedNodeSpec] {
        var specs: [DistributedNodeSpec] = []
        var seenURLs = Set<String>()
        if connectionState.isConnected {
            let norm = ColabAPIClient.normalizeBaseURL(baseURL)
            let ramFree = max(0.0, (health?.ramTotalGB ?? 0.0) - (health?.ramUsedGB ?? 0.0))
            if let devs = health?.gpu.devices, !devs.isEmpty {
                for (idx, dev) in devs.enumerated() {
                    let free = dev.free ?? max(0.0, dev.total - dev.used)
                    specs.append(
                        DistributedNodeSpec(
                            name: "الرئيسي · GPU \(idx + 1) (\(dev.name))",
                            vramFreeGB: max(0.0, free),
                            ramFreeGB: idx == 0 ? ramFree : 0.0,
                            latencyMS: idx == 0 ? 0 : 1,
                            isSameHost: true,
                            rpcEndpoint: nil
                        )
                    )
                }
            } else {
                specs.append(
                    DistributedNodeSpec(
                        name: "الخادم الرئيسي",
                        vramFreeGB: health?.gpu.vramFreeGB ?? 0.0,
                        ramFreeGB: ramFree,
                        latencyMS: 0,
                        isSameHost: true,
                        rpcEndpoint: nil
                    )
                )
            }
            seenURLs.insert(norm)
        }
        for node in poolNodes where node.isEnabled {
            let norm = ColabAPIClient.normalizeBaseURL(node.baseURL)
            guard !seenURLs.contains(norm),
                  let st = nodeStates[node.id],
                  st.status.isConnected else { continue }
            let ramFree = max(0.0, (st.health?.ramTotalGB ?? 0.0) - (st.health?.ramUsedGB ?? 0.0))
            let ep = node.rpcEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines)
            specs.append(
                DistributedNodeSpec(
                    name: node.name,
                    vramFreeGB: st.freeVRAMGB,
                    ramFreeGB: ramFree,
                    latencyMS: st.latencyMS ?? 35,
                    isSameHost: false,
                    rpcEndpoint: (ep?.isEmpty == false) ? ep : nil
                )
            )
            seenURLs.insert(norm)
        }
        return specs
    }

    func syncRunningJobs() async {
        guard let api = client, connectionState.isConnected else { return }
        guard let jobs = try? await api.fetchJobs() else { return }
        activeServerJobs = jobs
        for job in jobs where job.kind == "install" && (job.status == "queued" || job.status == "running") {
            if !polledInstallJobs.contains(job.jobID) {
                let matched = catalog.first(where: { $0.id == job.modelID || $0.repoOrTag == job.modelID })
                Task {
                    await self.pollInstallJob(
                        jobID: job.jobID,
                        modelID: job.modelID,
                        category: matched?.category
                    )
                }
            }
        }
    }

    func refreshStatus() async {
        guard let api = client, connectionState.isConnected else { return }
        var lastError: Error?
        for attempt in 0..<2 {
            do {
                let h = try await api.fetchHealth()
                let cat = try await api.fetchCatalog()
                guard !Task.isCancelled, cachedClient === api, connectionState.isConnected else { return }
                health = h
                catalog = cat.models
                return
            } catch {
                lastError = error
                if attempt == 0 {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        }
        let msg = "انقطع الاتصال بالجلسة: \(lastError?.localizedDescription ?? "خطأ غير معروف")"
        guard !Task.isCancelled, cachedClient === api, connectionState.isConnected else { return }
        connectionState = .error(msg)
        refreshTask?.cancel()
        refreshTask = nil
        recoverPrimary(api)
        if notificationsEnabled {
            notifications.notify(title: "⚠️ انقطع الاتصال بالجلسة", body: "اضغط للعودة وإعادة الربط بـ ColabDeck.")
        }
    }

    func refreshSkills() async {
        guard let api = client, connectionState.isConnected else { return }
        if let fetched = try? await api.fetchSkills() {
            skills = fetched
        }
    }

    func cleanupServerMedia() async {
        guard let api = client else { return }
        do {
            let deleted = try await api.cleanupServerMedia()
            statusBanner = "تم تنظيف \(deleted) ملف مؤقت من الخادم."
            await refreshStatus()
        } catch {
            statusBanner = "تعذر التنظيف: \(error.localizedDescription)"
        }
    }

    func cleanupOrphanedLocalVideos(keeping fileNames: Set<String>) {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let videosDir = docs.appendingPathComponent("Videos", isDirectory: true)
        guard let items = try? fm.contentsOfDirectory(at: videosDir, includingPropertiesForKeys: nil) else {
            return
        }
        for url in items where !fileNames.contains(url.lastPathComponent) {
            try? fm.removeItem(at: url)
        }
    }

    private func startAutoRefresh() {
        refreshTask?.cancel()
        refreshTask = Task {
            var consecutiveFailures = 0
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if Task.isCancelled || !connectionState.isConnected { break }
                guard let api = client else { break }
                tick += 1
                do {
                    let h = try await api.fetchHealth()
                    guard !Task.isCancelled, cachedClient === api else { break }
                    health = h
                    consecutiveFailures = 0
                } catch {
                    guard !Task.isCancelled, cachedClient === api else { break }
                    consecutiveFailures += 1
                    // Allow 2 transient misses (e.g. Wi-Fi <-> 4G/5G handoff) before disconnecting.
                    if consecutiveFailures >= 2 {
                        connectionState = .error("انقطع الاتصال بالجلسة")
                        recoverPrimary(api)
                        if notificationsEnabled {
                            notifications.notify(
                                title: "⚠️ انقطع الاتصال بجلسة GPU",
                                body: "يمكنك استئناف آخر نموذج تلقائياً عند فتح جلسة جديدة."
                            )
                        }
                        break
                    }
                }
                if tick % 2 == 0 && !poolNodes.isEmpty {
                    await refreshAllPoolNodes()
                }
            }
        }
    }

    func installModel(_ modelID: String, category: ModelCategory? = nil) async {
        guard installProgress[modelID] == nil else {
            statusBanner = "تثبيت \(modelID) جارٍ بالفعل."
            return
        }
        guard let api = client else {
            statusBanner = "اتصل بجلسة GPU أولاً لتثبيت النماذج."
            return
        }
        installProgress[modelID] = InstallProgressEvent(status: "إرسال مهمة التثبيت إلى الخادم...", percent: 2)
        do {
            let job = try await api.startInstallJob(modelID: modelID, category: category?.rawValue)
            await pollInstallJob(jobID: job.jobID, modelID: modelID, category: category)
        } catch {
            installProgress.removeValue(forKey: modelID)
            statusBanner = "خطأ أثناء التثبيت: \(error.localizedDescription)"
        }
    }

    private func pollInstallJob(jobID: String, modelID: String, category: ModelCategory?) async {
        guard let api = client, !polledInstallJobs.contains(jobID) else { return }
        polledInstallJobs.insert(jobID)
        let bgID = backgroundService.beginTemporaryTask(name: "install-\(modelID)")
        defer {
            polledInstallJobs.remove(jobID)
            backgroundService.endTemporaryTask(bgID)
        }

        var consecutiveErrors = 0
        while !Task.isCancelled {
            do {
                let job = try await api.pollJob(jobID: jobID)
                consecutiveErrors = 0
                installProgress[modelID] = InstallProgressEvent(
                    status: job.stage,
                    percent: Double(job.progress),
                    done: job.status == "completed" || job.status == "failed",
                    error: job.error
                )
                if job.status == "completed" {
                    if category == .llm || (category == nil && !isKnownVideoModel(modelID)) {
                        activeModelID = modelID
                        lastActiveModelID = modelID
                    }
                    await refreshStatus()
                    if notificationsEnabled {
                        notifications.notify(title: "✅ اكتمل تثبيت النموذج", body: "\(modelID) جاهز للاستخدام الآن.")
                    }
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    installProgress.removeValue(forKey: modelID)
                    return
                }
                if job.status == "failed" {
                    statusBanner = "فشل تثبيت \(modelID): \(job.error ?? "خطأ غير معروف")"
                    if notificationsEnabled {
                        notifications.notify(title: "❌ فشل تثبيت النموذج", body: modelID)
                    }
                    installProgress.removeValue(forKey: modelID)
                    return
                }
            } catch {
                consecutiveErrors += 1
                if consecutiveErrors >= 10 {
                    installProgress.removeValue(forKey: modelID)
                    statusBanner = "توقفت متابعة تثبيت \(modelID) بسبب انقطاع الاتصال."
                    return
                }
            }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
        }
    }

    func selectActiveModel(_ modelID: String) {
        activeModelID = modelID
        lastActiveModelID = modelID
        statusBanner = "تم تفعيل النموذج: \(modelID)"
    }

    func quickRestoreLastModel() async {
        guard let modelID = lastActiveModelID else { return }
        let matched = catalog.first(where: { $0.id == modelID || $0.repoOrTag == modelID })
        await installModel(modelID, category: matched?.category ?? .llm)
    }

    func unloadAllModels() async {
        guard let api = client else { return }
        do {
            _ = try await api.unloadModels()
            statusBanner = "تم تفريغ ذاكرة GPU (VRAM) بنجاح."
            await refreshStatus()
        } catch {
            statusBanner = "تعذر تفريغ الذاكرة: \(error.localizedDescription)"
        }
    }

    func deleteModel(_ modelID: String) async {
        guard let api = client else { return }
        do {
            _ = try await api.deleteModel(modelID: modelID)
            if activeModelID == modelID {
                activeModelID = nil
            }
            statusBanner = "تم حذف النموذج: \(modelID)"
            await refreshStatus()
        } catch {
            statusBanner = "تعذر حذف النموذج: \(error.localizedDescription)"
        }
    }
}
