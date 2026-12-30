import AVFoundation
import PhotosUI
import SwiftData
import SwiftUI
import UIKit

struct ChatDetailView: View {
    @AppStorage("deck.autoECCGuardrails") private var autoECCGuardrails = true
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject var session: SessionManager
    @Bindable var conversation: ChatConversation

    @Binding var selectedTab: Int
    @Binding var drawer: Bool
    @Binding var isStreaming: Bool
    let startNew: () -> Void
    let openBranch: (ChatConversation) -> Void
    let more: Bool
    @AppStorage("deck.gemini.catalog") private var geminiCatalog = ""
    @AppStorage("deck.gemini.confirmEachSend") private var confirmEachGeminiSend = false
    @AppStorage("deck.supervisor.mode") private var supervisorModeRaw = ChatSupervisorMode.autoExecute.rawValue
    @AppStorage("deck.supervisor.plan") private var planOnly = false
    private var supervisorMode: ChatSupervisorMode {
        ChatSupervisorMode(rawValue: supervisorModeRaw) ?? .autoExecute
    }
    private var googleModels: [String] {
        geminiCatalog.split(separator: "\n").map(String.init).filter(GeminiClient.valid)
    }

    private func useAgent() {
        guard !isStreaming else { return }
        voice.stopAll()
        composing = false
        stageDraft()
        flushDraft()
        let model = conversation.geminiModel.map { "gemini:" + $0 } ?? conversation.modelID
        session.workDraft = SessionManager.WorkDraft(model: model, text: inputText)
        selectedTab = 3
    }

    @State private var showGemini = false
    @State private var choosingModel = false
    @State private var channelText = ""
    @State private var channelOpen = false
    @State private var webTask = false
    @State private var webTaskGoal = ""
    @State private var webTaskInitialURL: String? = nil
    @State private var webReference = false
    @State private var showGPUDashboardSheet = false
    @State private var showMemorySheet = false
    @State private var showPluginsSheet = false
    @State private var selectPhoto = false
    @FocusState private var composing: Bool
    @State private var confirmGoogle = false
    @State private var cloudAction: (() -> Void)?
    private var cloud: Bool { conversation.geminiModel != nil }
    private var connected: Bool { cloud || session.connectionState.isConnected || session.connectedNodeCount > 0 }
    private var chatModels: [String] {
        var list = session.connectionState.isConnected ? session.installedLLMModels : []
        for node in session.nodeStates.values where node.status.isConnected {
            for model in node.installedLLMModels where !model.hasPrefix("distributed:") && !list.contains(model) { list.append(model) }
        }
        return list
    }
    private var available: Bool { cloud || session.installedLLMModels.contains(conversation.modelID) || (!conversation.modelID.hasPrefix("distributed:") && session.nodeStates.values.contains { $0.status.isConnected && $0.installedLLMModels.contains(conversation.modelID) }) }
    private var providerTitle: String { conversation.geminiModel ?? (connected ? conversation.modelID : "ColabDeck") }

    private func route(_ action: @escaping () -> Void) {
        if cloud && confirmEachGeminiSend {
            cloudAction = action
            confirmGoogle = true
        } else { action() }
    }

    @State private var history: [ReplySnapshot] = []
    @State private var showHistory = false
    @State private var streamQuestion: ChatMessageItem?
    @Environment(\.scenePhase) private var phase
    @Query(sort: \DeckEntry.created, order: .reverse) private var entries: [DeckEntry]
    @Query private var projects: [DeckProject]
    @StateObject private var voice = DeckVoice()
    @State private var installedVoices: [AVSpeechSynthesisVoice] = []
    @AppStorage("deck.voice.locale") private var language = "ar-EG"
    @AppStorage("deck.voice.auto") private var autoSpeak = false
    @AppStorage("deck.voice.rate") private var speechRate = 1.0
    @AppStorage("deck.voice.identifier") private var voiceID = ""
    @State private var workspaceOpen = false
    @State private var seed = ""
    @State private var searching = false
    @State private var needle = ""
    @State private var matchIndex = 0
    @FocusState private var findFocus: Bool
    @State private var restored = false
    @State private var followReply = true
    @State private var saveDraftTask: Task<Void, Never>?
    @State private var showTube = false
    @State private var inputText = ""
    @State private var streamingText = ""
    @State private var streamingTask: Task<Void, Never>?
    @State private var activeStreamToken: UUID?
    @State private var activeChatClient: ColabAPIClient?
    @State private var currentRequestID: String?
    @State private var lastScrollTime: Date = .distantPast
    @State private var showSystemPromptSheet = false
    @State private var errorMessage: String?
    @State private var lastTokenUsage: String?
    @State private var pickedPhotoItem: PhotosPickerItem?
    @State private var attachedUIImage: UIImage?
    @State private var attachedImageData: Data?
    @State private var isProcessingImage = false
    @State private var cachedExportText = ""
    // Smart Chat Supervisor Agent state
    @State private var editProposal: BrowserProposal?
    @State private var selectedHost = "auto"
    @AppStorage("deck.localSupervisor") private var localSupervisor = true
    @AppStorage("deck.geminiSupervisor") private var geminiSupervisor = false
    @State private var supervisorDecision: ChatRouteDecision?
    @State private var supervisorRun: AgentRunResponse?
    @State private var supervisorRunClient: ColabAPIClient?
    @State private var supervisorRunNodeName: String?
    @State private var supervisorPollTask: Task<Void, Never>?
    @State private var startingSupervisor = false
    @State private var routingSupervisor = false
    @State private var supervisorApprovalBusy = false
    @State private var supervisorPromptText = ""
    @State private var showDevelopment = false
    @State private var developmentGoal = ""
    @State private var nextInstruction = ""
    @State private var startingDevelopment = false
    @State private var showInlineVideoStudio = false
    @State private var showInlineWhatIfStudio = false
    @State private var inlineWhatIfScript = ""
    @State private var showInlineAppFactory = false
    @State private var inlineVideoActive = false
    @State private var inlineVideoTitle = ""
    @State private var inlineVideoStage = ""
    @State private var inlineVideoProgress: Double = 0
    @State private var inlineVideoFileURL: URL?
    @State private var inlineVideoError: String?
    @State private var inlineVideoIsWhatIf = false
    @State private var inlineVideoTask: Task<Void, Never>?
    @State private var inlineVideoLastPrompt = ""
    @State private var inlineVideoLastFilmName: String?
    @State private var inlineVideoLastWasFilm = false
    @State private var inlineVideoVoiceProfile = "ar_male_narrator"
    @State private var inlineVideoSteps = 20
    @State private var inlineVideoHD = false
    private var developmentModel: String {
        conversation.geminiModel.map { "gemini:" + $0 } ?? conversation.modelID
    }
    private var hasPendingRun: Bool {
        if startingDevelopment { return true }
        guard let run = supervisorRun else { return false }
        return ["queued","running","awaiting_approval","paused"].contains(run.status)
    }

    private var sortedMessages: [ChatMessageItem] {
        conversation.messages.sorted { $0.createdAt < $1.createdAt }
    }

    private var selectedModelSupportsVision: Bool {
        if cloud { return true }
        if let entry = session.catalog.first(where: { $0.id == conversation.modelID || $0.repoOrTag == conversation.modelID }) {
            return entry.supportsVision
        }
        let lower = conversation.modelID.lowercased()
        return lower.contains("vision") || lower.contains("gemma3") || lower.contains("llava") || lower.contains("minicpm-v") || lower.contains("qwen2.5vl")
    }

    private var installedVisionModelID: String? {
        session.catalog.first(where: { $0.category == .llm && $0.installed && $0.supportsVision })?.id
    }

    private func buildMarkdownExportText() -> String {
        var lines: [String] = ["# \(conversation.title)", "Model: `\(conversation.geminiModel ?? conversation.modelID)`", ""]
        for msg in sortedMessages {
            let speaker = msg.role == "user" ? "### أنت" : "### المساعد"
            lines.append(speaker)
            if let th = msg.thinking, !th.isEmpty {
                lines.append("<details><summary>تفكير النموذج</summary>\n\n\(th)\n</details>\n")
            }
            lines.append(msg.content)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    private var conversationLayout: some View {
        VStack(spacing: 0) {
            if !conversation.messages.isEmpty && !connected {
                Button { selectedTab = 4 } label: {
                    Label("المحادثة محفوظة · اتصل لاستكمالها", systemImage: "bolt.horizontal.circle")
                        .font(.footnote).padding(10)
                }
            }
            if searching { searchBar }
            if conversation.messages.isEmpty {
                GeometryReader { bounds in
                    ScrollView {
                        welcome.padding(.horizontal, 30)
                            .frame(maxWidth: .infinity, minHeight: bounds.size.height)
                    }.scrollDismissesKeyboard(.interactively)
                }
            } else { transcript }
            if let notice = voice.notice {
                Button { voice.notice = nil } label: { Label(notice, systemImage: "xmark.circle").font(.footnote) }
            }
            supervisorStatusCard
                .onChange(of: supervisorRun?.status, initial: true) { _, status in
                    if let status {
                        UserDefaults.standard.set(status, forKey: "deck.runStatus." + conversation.id.uuidString)
                    }
                }
            inlineVideoCard
            attachmentPanel
            composer
                .onChange(of: inputText) { _, _ in stageDraft() }
                .onChange(of: attachedImageData) { _, _ in stageDraft() }
                .onChange(of: phase) { _, p in if p != .active { checkpoint(); flushDraft() }; if p == .background { voice.stopAll() } }
                .onDisappear {
                    voice.stopAll(); checkpoint(); flushDraft()
                    supervisorPollTask?.cancel(); supervisorPollTask = nil
                    inlineVideoTask?.cancel(); inlineVideoTask = nil
                }
                .onChange(of: pickedPhotoItem) { _, newItem in loadPhoto(newItem) }
        }
    }

    private var conversationPickers: some View {
        AnyView(conversationLayout)
            .onChange(of: more) { _, visible in
            if visible { voice.stopAll(); composing = false; flushDraft() }
        }
        .photosPicker(isPresented: $selectPhoto, selection: $pickedPhotoItem, matching: .images)
        .sheet(isPresented: $channelOpen) { ChannelEditor(draft: channelText) }
        .fullScreenCover(isPresented: $webTask, onDismiss: { webTaskGoal = ""; webTaskInitialURL = nil }) {
            WebTask(goal: webTaskGoal.isEmpty ? inputText : webTaskGoal, model: conversation.geminiModel ?? conversation.modelID, google: cloud, initialURL: webTaskInitialURL)
        }
        .sheet(isPresented: $showGPUDashboardSheet) {
            NavigationStack {
                GPUDashboardView().environmentObject(session)
                    .toolbar { Button("إغلاق") { showGPUDashboardSheet = false } }
            }
        }
        .sheet(isPresented: $webReference) { WebReference(draft: $inputText) }
        .background(toolsSheetsHost)
    }

    private var toolsSheetsHost: some View {
        Color.clear
            .sheet(isPresented: $showMemorySheet) {
                MemoryAndPluginsSheet(initialTab: .memory, projectID: conversation.projectID?.uuidString)
                    .environmentObject(session)
            }
            .sheet(isPresented: $showPluginsSheet) {
                MemoryAndPluginsSheet(initialTab: .plugins, projectID: conversation.projectID?.uuidString)
                    .environmentObject(session)
            }
            .sheet(isPresented: $showInlineWhatIfStudio, onDismiss: { inlineWhatIfScript = "" }) {
                WhatIfStudioSheet(initialScript: inlineWhatIfScript)
                    .environmentObject(session)
            }
            .sheet(isPresented: $showInlineVideoStudio) {
                VideoStudioView()
                    .environmentObject(session)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        HStack {
                            Spacer()
                            Button("إغلاق") { showInlineVideoStudio = false }
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                        }
                        .background(.bar)
                    }
            }
            .sheet(isPresented: $showInlineAppFactory) {
                AppFactoryGitHubSheet { goal, subdir, agents, tools in
                    showInlineAppFactory = false
                    let decision = ChatRouteDecision(
                        shouldDelegate: true,
                        confidence: 1.0,
                        intentCategory: "app_factory_ios_apk",
                        reasonAR: "تشغيل مهمة مصنع التطبيقات داخل الشات.",
                        primaryAgent: "coding_agent",
                        primaryAgentName: "مهندس البرمجة",
                        selectedAgents: agents,
                        recommendedTools: tools,
                        suggestedMode: "orchestrator",
                        suggestedAction: "agent_run",
                        extractedURL: nil,
                        refinedGoal: subdir.map { "[\($0)] \(goal)" } ?? goal,
                        classifierSource: "in_chat_factory"
                    )
                    let effectiveModel = conversation.geminiModel.map { "gemini:" + $0 } ?? conversation.modelID
                    if let node = session.client(for: .agent, preferredModel: effectiveModel) {
                        Task { @MainActor in
                            await startInlineSupervisorRun(decision: decision, prompt: goal, model: effectiveModel, api: node.client, nodeName: node.nodeName)
                        }
                    } else {
                        session.statusBanner = "وصّل خادم GPU لتشغيل مهمة مصنع التطبيقات."
                    }
                }
                .environmentObject(session)
            }
    }

    private var modelPresentation: some View {
        AnyView(conversationPickers)
            .sheet(isPresented: $choosingModel) {
            DeckModelPicker(local: chatModels,
                            google: googleModels,
                            selected: conversation.geminiModel.map { "gemini:" + $0 } ?? conversation.modelID,
                            select: choose, work: useAgent)
        }
        .sheet(isPresented: $showGemini) { GeminiSettings(chat: conversation) }
        .alert("إرسال إلى Google Gemini؟", isPresented: $confirmGoogle) {
            Button("إرسال") {
                let action = cloudAction
                cloudAction = nil
                if cloud && !isStreaming { action?() }
            }
            Button("إلغاء", role: .cancel) { cloudAction = nil }
        } message: {
            Text("سيُرسل السؤال وسياق المحادثة وتعليماتها والمراجع المفعّلة والصورة المرفقة إن وُجدت إلى Google. قد تُحسب رسوم على مشروعك.")
        }
    }

    private var conversationLifecycle: some View {
        AnyView(modelPresentation)
            .navigationTitle("")
        .tint(.primary)
        .onAppear {
            restoreDraft()
            updateModel()
            installedVoices = AVSpeechSynthesisVoice.speechVoices()
        }
        .onChange(of: language) { _, _ in voice.stopAll(); voiceID = "" }
        .onChange(of: session.installedLLMModels) { _, _ in updateModel() }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            cachedExportText = buildMarkdownExportText()
        }
        .onChange(of: conversation.updatedAt) { _, _ in
            if !isStreaming { cachedExportText = buildMarkdownExportText() }
        }
        .onChange(of: conversation.messages.count) { _, _ in
            cachedExportText = buildMarkdownExportText()
        }
    }

    private var supervisorPresentation: some View {
        AnyView(conversationLifecycle)
            .toolbar { chatToolbar }
        .sensoryFeedback(.selection, trigger: conversation.modelID)
        .sensoryFeedback(.selection, trigger: isStreaming)
        .sensoryFeedback(.selection, trigger: supervisorApprovalBusy)
        .sheet(item: $editProposal) { proposal in
            BrowserReview(proposal: proposal) {
                Task { await respondToSupervisorApproval(runID: proposal.runID, approved: true, expected: proposal.id) }
            }
        }
        .sheet(isPresented: $showDevelopment) {
            DevelopmentSheet(host: session.client?.baseURLString, model: developmentModel,
                             hasToken: !session.githubToken.isEmpty, previous: previousDevelopmentID, start: beginDevelopment, goal: $developmentGoal)
        }
        .task(id: supervisorConnectionKey) { await restoreSupervisor() }
        .onChange(of: selectedHost) { _, value in
            UserDefaults.standard.set(value, forKey: "deck.host." + conversation.id.uuidString)
        }
    }

    var body: some View {
        AnyView(supervisorPresentation)
            .onChange(of: drawer) { _, open in if open { voice.stopAll() } }
        .onChange(of: session.showColabOverlay) { _, open in if open { voice.stopAll() } }
        .sheet(isPresented: $workspaceOpen) {
            DeckWorkspace(chat: conversation, query: inputText, note: seed)
        }
        .sheet(isPresented: $showHistory) { ReplyHistory(versions: history) }
        .sheet(isPresented: $showTube) {
            TubeResearchSheet(draft: $inputText, chat: conversation)
        }
        .sheet(isPresented: $showSystemPromptSheet) { modelSettings }
    }

    private func restoreDraft() {
        guard !restored else { return }
        inputText = conversation.draftText ?? ""
        attachedImageData = conversation.draftPhoto
        if let photo = attachedImageData { attachedUIImage = UIImage(data: photo) }
        restored = true
    }

    private func stageDraft() {
        guard restored, !conversation.isDeleted else { return }
        let value: String? = inputText.isEmpty ? nil : inputText
        guard conversation.draftText != value || conversation.draftPhoto != attachedImageData else { return }
        if conversation.modelContext == nil {
            guard value != nil || attachedImageData != nil else { return }
            modelContext.insert(conversation)
        }
        conversation.draftText = value
        conversation.draftPhoto = attachedImageData
        conversation.updatedAt = Date()
        saveDraftTask?.cancel()
        saveDraftTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { flushDraft() }
        }
    }

    private func flushDraft() {
        saveDraftTask?.cancel()
        saveDraftTask = nil
        guard conversation.modelContext != nil, !conversation.isDeleted, modelContext.hasChanges else { return }
        do { try modelContext.save() }
        catch { session.statusBanner = "تعذّر حفظ المسودة. راجع مساحة الجهاز." }
    }

    private var project: DeckProject? { projects.first { $0.id == conversation.projectID } }
    private var matches: [UUID] {
        let term = needle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard searching, !term.isEmpty else { return [] }
        return sortedMessages.filter { $0.content.localizedCaseInsensitiveContains(term) }.map(\.id)
    }

    private var searchBar: some View {
        let count = matches.count
        return HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("بحث في المحادثة", text: $needle).focused($findFocus)
                .autocorrectionDisabled()
                .onChange(of: needle) { _, _ in matchIndex = 0 }
                .onSubmit { if count > 0 { matchIndex = (matchIndex + 1) % count } }
            Text(count == 0 ? "0" : "\(matchIndex + 1)/\(count)").font(.caption.monospacedDigit())
            Button { if count > 0 { matchIndex = (matchIndex + count - 1) % count } } label: {
                Image(systemName: "chevron.up")
            }.disabled(count == 0).accessibilityLabel("السابق")
            Button { if count > 0 { matchIndex = (matchIndex + 1) % count } } label: {
                Image(systemName: "chevron.down")
            }.disabled(count == 0).accessibilityLabel("التالي")
            Button { searching = false; needle = ""; matchIndex = 0 } label: { Image(systemName: "xmark") }
                .accessibilityLabel("إغلاق البحث")
        }.padding(12).background(Color(.secondarySystemBackground), in: Capsule())
            .padding(.horizontal).onAppear { findFocus = true }
    }

    private func openWorkspace(_ initial: String = "") {
        voice.stopAll()
        seed = initial
        workspaceOpen = true
    }

    @ViewBuilder private var chatTools: some View {
        Button("بحث في المحادثة", systemImage: "magnifyingglass") { searching = true }
        Button("الملفات والذاكرة", systemImage: "folder") { openWorkspace() }
        Menu("الصوت") {
            Picker("لغة الإملاء والقراءة", selection: $language) {
                Text("العربية المصرية").tag("ar-EG")
                Text("العربية").tag("ar-SA")
                Text("Deutsch").tag("de-DE")
                Text("English").tag("en-US")
            }
            Picker("سرعة القراءة", selection: $speechRate) {
                ForEach([0.75, 1.0, 1.25, 1.5], id: \.self) { speed in
                    Text(String(format: "%.3g×", speed)).tag(speed)
                }
            }
            Picker("صوت الجهاز", selection: $voiceID) {
                Text("تلقائي").tag("")
                ForEach(installedVoices.filter {
                    $0.language.prefix(2) == language.prefix(2)
                }, id: \.identifier) { choice in
                    Text(choice.name + " · " + choice.language).tag(choice.identifier)
                }
            }
            Toggle("قراءة الردود تلقائيًا", isOn: $autoSpeak)
        }
    }

    private var voiceButton: some View {
        Button {
            if voice.recording || voice.speaking || voice.authorizing { voice.stopAll() }
            else { voice.notice = nil; voice.dictate($inputText, language: language, session: session) }
        } label: {
            Image(systemName: voice.recording || voice.speaking ? "stop.fill" : (voice.authorizing ? "hourglass" : "mic"))
                .font(.title3).foregroundStyle(voice.recording ? Color.red : Color.primary)
                .frame(width: 38, height: 40)
        }.accessibilityLabel(voice.recording || voice.speaking ? "إيقاف الصوت" : "إملاء صوتي")
    }

    private var transcript: some View {
        let messages = sortedMessages
        let lastMessageID = messages.last?.id
        let latestQuestion = messages.last(where: { $0.role == "user" })?.id
        let found = matches
        let target: UUID? = found.indices.contains(matchIndex) ? found[matchIndex] : nil
        return ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 24) {
                        ForEach(messages) { msg in
                            chatRow(msg, isLastAssistant: msg.id == lastMessageID && msg.role == "assistant")
                                .background(target == msg.id ? Color.yellow.opacity(0.22) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 15))
                                .id(msg.id)
                            if msg.replyHistory != nil || msg.interruptedAnswer != nil {
                                recoveryRow(msg, latest: msg.id == latestQuestion)
                            }
                        }
                        if !isStreaming, messages.last?.role == "user", connected {
                            Button(action: regenerateLastReply) {
                                Label("إعادة المحاولة", systemImage: "arrow.clockwise")
                            }.buttonStyle(.bordered)
                        }
                        if isStreaming {
                            let parsed = Self.splitThinking(streamingText)
                            messageBubble(
                                role: "assistant",
                                content: parsed.answer.isEmpty && (parsed.thinking ?? "").isEmpty ? "جارٍ التفكير..." : parsed.answer,
                                thinking: parsed.thinking,
                                hasImage: false,
                                tokensPerSec: nil,
                                showRegenerate: false
                            )
                            .id("streaming-bubble")
                        }
                        Color.clear.frame(height: 1).id("end-of-chat")
                            .onAppear { followReply = true }
                    }
                    .frame(maxWidth: 760)
                    .padding()
                    .frame(maxWidth: .infinity)
                }
                .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { drag in
                    if drag.translation.height > 12 && drag.translation.height > abs(drag.translation.width) * 1.4 { followReply = false }
                })
                .overlay(alignment: .bottomTrailing) {
                    if !followReply && !messages.isEmpty && !composing {
                        Button {
                            followReply = true
                            withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo("end-of-chat", anchor: .bottom) }
                        } label: {
                            Image(systemName: "arrow.down").font(.subheadline.weight(.semibold))
                                .frame(width: 44, height: 44)
                                .background(.regularMaterial, in: Circle())
                                .overlay(Circle().stroke(Color.primary.opacity(0.08)))
                                .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                        }.accessibilityLabel("آخر رسالة").padding(.trailing, 14).padding(.bottom, 10)
                    }
                }
                .onAppear {
                    if !messages.isEmpty { proxy.scrollTo("end-of-chat", anchor: .bottom) }
                }
                .scrollDismissesKeyboard(.interactively)
                .task(id: composing) {
                    guard composing, followReply, !messages.isEmpty else { return }
                    do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                    guard followReply else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                        proxy.scrollTo("end-of-chat", anchor: .bottom)
                    }
                }
                .onChange(of: target) { _, id in
                    if let id { followReply = false; proxy.scrollTo(id, anchor: .center) }
                }
                .onChange(of: streamingText) { _, _ in
                    let now = Date()
                    if !searching && followReply && now.timeIntervalSince(lastScrollTime) >= 0.18 {
                        lastScrollTime = now
                        proxy.scrollTo("streaming-bubble", anchor: .bottom)
                    }
                }
                .onChange(of: conversation.messages.count) { _, _ in
                    if !searching && followReply, let last = sortedMessages.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
    }

    private func chatRow(_ msg: ChatMessageItem, isLastAssistant: Bool) -> some View {
    messageBubble(
        role: msg.role,
        content: msg.content,
        thinking: msg.thinking,
        hasImage: msg.hasImage,
        imageURL: msg.localImageURL,
        tokensPerSec: msg.tokensPerSec,
        showRegenerate: isLastAssistant && !isStreaming && connected
    )
    .contextMenu {
        if !isStreaming {
            Button("فرع جديد حتى هنا", systemImage: "arrow.triangle.branch") {
                branch(at: msg, editing: false)
            }
            if msg.role == "user" {
                Button("تعديل في فرع جديد", systemImage: "square.and.pencil") {
                    branch(at: msg, editing: true)
                }
            }
        }
        Button("استخدام كوصف قناة YouTube", systemImage: "play.rectangle") {
            channelText = msg.content
            channelOpen = true
        }.disabled(isStreaming)
        Button("حفظ في الذاكرة", systemImage: "brain") { openWorkspace(msg.content) }
        Button("قراءة بصوت عالٍ", systemImage: "speaker.wave.2") { voice.speak(msg.content, language: language, identifier: voiceID, speed: speechRate) }
        Button("نسخ", systemImage: "doc.on.doc") {
            UIPasteboard.general.string = msg.content
            session.statusBanner = "تم النسخ"
        }
        Button("اقتباس في المسودة", systemImage: "text.quote") {
            inputText += (inputText.isEmpty ? "" : "\n") + "> " + msg.content.replacingOccurrences(of: "\n", with: "\n> ") + "\n\n"
        }
        if msg.role == "user" {
            Button("إعادة استخدام النص", systemImage: "pencil") {
                inputText += (inputText.isEmpty ? "" : "\n") + msg.content
            }
        }
    }

    }

    @ViewBuilder private var attachmentPanel: some View {
            if !cloud && session.connectionState.isConnected && !conversation.messages.isEmpty && !chatModels.contains(conversation.modelID) {
                Button(session.installedLLMModels.isEmpty ? "تثبيت نموذج للمحادثة" : "اختيار نموذج متاح للجلسة") {
                    if let id = session.installedLLMModels.first {
                        conversation.modelID = id
                        session.selectActiveModel(id)
                    } else { selectedTab = 0 }
                }.buttonStyle(.bordered).disabled(isStreaming)
            }
            if let errorMessage = errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal)
                    .padding(.top, 4)
            }
            if let lastTokenUsage = lastTokenUsage, !isStreaming {
                Text(lastTokenUsage)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .padding(.top, 2)
            }

            if let thumb = attachedUIImage {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        Text(isProcessingImage ? "جارٍ تجهيز الصورة..." : "صورة مرفقة (مضغوطة للرفع السريع)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            attachedUIImage = nil
                            attachedImageData = nil
                            pickedPhotoItem = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityLabel("إزالة الصورة المرفقة")
                    }

                    if !selectedModelSupportsVision {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption2)
                            Text("النموذج الحالي (\(conversation.modelID)) قد لا يدعم قراءة الصور.")
                                .font(.caption2)
                            Spacer()
                            if let visionID = installedVisionModelID {
                                Button("تبديل إلى \(visionID)") {
                                    conversation.modelID = visionID
                                    session.selectActiveModel(visionID)
                                    do { try modelContext.save() } catch { session.statusBanner = "تعذّر حفظ التعديلات. \(error.localizedDescription)" }
                                }
                                .font(.caption2.weight(.bold))
                            }
                        }
                        .foregroundStyle(.orange)
                    }
                }
                .padding(.horizontal)
                .padding(.top, 8)
            }
    }

    private func loadPhoto(_ newItem: PhotosPickerItem?) {
                Task {
                    guard let newItem = newItem else { return }
                    isProcessingImage = true
                    defer {
                        if pickedPhotoItem == newItem || pickedPhotoItem == nil {
                            isProcessingImage = false
                        }
                    }
                    guard let data = try? await newItem.loadTransferable(type: Data.self),
                          let uiImg = UIImage(data: data) else {
                        return
                    }
                    guard pickedPhotoItem == newItem else { return }
                    attachedUIImage = uiImg
                    let compressed = await Task.detached(priority: .userInitiated) {
                        uiImg.resizedForUpload(maxDimension: 1280, compressionQuality: 0.78) ?? data
                    }.value
                    guard pickedPhotoItem == newItem else { return }
                    attachedImageData = compressed
                }
    }

    @ToolbarContentBuilder private var chatToolbar: some ToolbarContent {
            ToolbarItem(placement: .topBarLeading) {
                Button { drawer = true } label: { DeckMenuIcon() }
                    .accessibilityLabel("المحادثات والأدوات")
            }
            ToolbarItem(placement: .topBarTrailing) {
                if conversation.messages.isEmpty {
                    Button {
                        if voice.recording || voice.authorizing || voice.speaking { voice.stopAll() }
                        else { voice.dictate($inputText, language: language, session: session) }
                    } label: { Image(systemName: voice.recording ? "stop.fill" : "waveform") }
                        .accessibilityLabel("إملاء صوتي")
                } else {
                    Menu {
                        hostPicker
                        Button("محادثة جديدة", systemImage: "square.and.pencil", action: startNew).disabled(isStreaming)
                        conversationActions
                    } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                    .accessibilityLabel("خيارات المحادثة")
                }
            }
        if !conversation.messages.isEmpty {
            ToolbarItem(placement: .principal) { modelMenu }
        }
    }

    private func choose(_ name: String, _ remote: Bool) {
        guard !isStreaming else { return }
        let old = (conversation.modelID, conversation.geminiModel)
        if remote { conversation.geminiModel = name }
        else {
            conversation.geminiModel = nil
            conversation.modelID = name
        }
        do {
            if conversation.modelContext != nil { try modelContext.save() }
            if !remote { session.selectActiveModel(name) }
            cachedExportText = buildMarkdownExportText()
            errorMessage = nil
        } catch {
            conversation.modelID = old.0
            conversation.geminiModel = old.1
            errorMessage = "تعذّر حفظ النموذج المختار."
        }
    }

    private var modelMenu: some View {
        Button { choosingModel = true } label: {
            HStack(spacing: 5) {
                if cloud { Image(systemName: "sparkle").foregroundStyle(.indigo) }
                Text(connected ? providerTitle : "اختيار النموذج").font(.subheadline.weight(.medium)).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
            }.frame(minHeight: 34).contentShape(Rectangle())
        }.disabled(isStreaming).buttonStyle(.plain)
    }

    @ViewBuilder private var conversationActions: some View {
        chatTools
        Button("مكتبة النماذج", systemImage: "cube") { selectedTab = 0 }
        Button("إعدادات النموذج والنظام", systemImage: "slider.horizontal.3") { showSystemPromptSheet = true }
        if !conversation.messages.isEmpty {
            ShareLink(item: cachedExportText.isEmpty ? buildMarkdownExportText() : cachedExportText) {
                Label("تصدير المحادثة", systemImage: "square.and.arrow.up")
            }
        }
    }

    private var modelSettings: some View {
            NavigationStack {
                Form {
                    Section("توجيه النموذج (System Prompt)") {
                        TextEditor(text: $conversation.systemPrompt)
                            .frame(minHeight: 140)
                    }
                    if !cloud {
                    Section("معاملات التوليد والذاكرة (VRAM)") {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(format: "الإبداع (Temperature): %.2f", conversation.effectiveTemperature))
                                .font(.subheadline)
                            Slider(
                                value: Binding(
                                    get: { conversation.effectiveTemperature },
                                    set: { conversation.temperature = $0 }
                                ),
                                in: 0.0...1.5,
                                step: 0.05
                            )
                        }
                        Picker(
                            "حجم السياق (num_ctx)",
                            selection: Binding(
                                get: { conversation.effectiveNumCtx },
                                set: { conversation.numCtx = $0 }
                            )
                        ) {
                            Text("4K (سريع • أقل VRAM)").tag(4096)
                            Text("8K (متوازن)").tag(8192)
                            Text("16K (محادثات طويلة)").tag(16384)
                        }
                    }
                    }
                }
                .navigationTitle("إعدادات المحادثة")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("حفظ") {
                            do { try modelContext.save() } catch { session.statusBanner = "تعذّر حفظ التعديلات. \(error.localizedDescription)" }
                            showSystemPromptSheet = false
                        }
                    }
                }
            }
    }

    private func updateModel() {
        guard !cloud, !isStreaming,
              !chatModels.contains(conversation.modelID),
              let id = session.installedLLMModels.first else { return }
        if conversation.messages.isEmpty { conversation.modelID = id }
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            Text(Calendar.current.component(.hour, from: Date()) < 12 ? "صباح الخير 👋" : "مساء الخير 👋")
                .font(.body.weight(.medium))
            Text("تحب نشتغل على إيه النهارده؟").font(.body).foregroundStyle(.secondary).padding(.top, 4)
            Divider().padding(.vertical, 24)
            if !connected {
                shortcut(launchTitle, "bolt.fill") {
                    if session.isColabWebActive || session.selectedBackend == .colab { session.openColabLauncher() }
                    else { selectedTab = 4 }
                }
                if googleModels.isEmpty {
                    shortcut("توصيل Gemini API", "sparkle") { showGemini = true }
                } else {
                    shortcut("اختيار نموذج Gemini", "sparkle") { choosingModel = true }
                }
                shortcut("خيارات الاتصال", "slider.horizontal.3") { selectedTab = 4 }
            } else {
                if !available {
                    shortcut("اختيار نموذج للمحادثة", "square.grid.2x2") { selectedTab = 0 }
                }
                shortcut("ابحث عن أفكار على يوتيوب", "play.rectangle") { showTube = true }
                shortcut("خطّط لمحتوى أسبوع", "calendar") {
                    inputText = "ساعدني في إعداد خطة محتوى أسبوعية عن "
                    composing = true
                }
                shortcut("نفّذ مهمة على موقع", "safari") { webTask = true }
                shortcut("ابدأ مهمة مع الوكيل", "sparkles", action: useAgent)
            }
        }.frame(maxWidth: 480).padding(.vertical, 16)
    }

    private var launchTitle: String {
        if session.isColabWebActive { return "العودة إلى الدفتر" }
        if session.selectedBackend != .colab { return "فتح إعدادات الجلسة" }
        return session.usesDrive ? "فتح الدفتر من Google Drive" : "فتح دفتر Colab"
    }

    private func shortcut(_ name: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).frame(width: 22)
                    .foregroundStyle(icon == "calendar" ? Color.orange : icon == "play.rectangle" ? Color.red : Color.indigo)
                Text(name).font(.body).multilineTextAlignment(.leading)
                Spacer()
            }.padding(.vertical, 15).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var hostPicker: some View {
        if !cloud && !conversation.modelID.hasPrefix("distributed:") && !session.poolNodes.isEmpty {
            Picker("خادم المحادثة", selection: $selectedHost) {
                Text("تلقائي").tag("auto")
                Text("الرئيسي").tag("primary")
                ForEach(session.poolNodes.filter(\.isEnabled)) { node in
                    Text(node.name).tag(node.id.uuidString)
                }
            }.disabled(isStreaming)
        }
    }

    private var supervisorModeMenu: some View {
        Menu {
            Toggle("تصنيف بالنموذج المحلي", isOn: $localSupervisor)
            Toggle("تصنيف بـ Gemini (يستهلك حصة)", isOn: $geminiSupervisor)
            Toggle("المهام الجديدة للقراءة فقط", isOn: $planOnly)
                ForEach(ChatSupervisorMode.allCases) { m in
                Button {
                    supervisorModeRaw = m.rawValue
                    session.statusBanner = "المشرف الذكي: \(m.arabicTitle)"
                } label: {
                    Label(m.arabicTitle, systemImage: m.rawValue == supervisorModeRaw ? "checkmark" : m.systemImage)
                }
            }
        } label: {
            Label("المشرف الذكي: \(supervisorMode.arabicTitle)", systemImage: supervisorMode.systemImage)
        }
    }

    @ViewBuilder private var contextLine: some View {
        let count = DeckContext.references(entries, for: conversation).count
        if voice.recording {
            Label("جاري الإملاء · اضغط إيقاف ثم راجع النص", systemImage: "waveform")
                .font(.caption).foregroundStyle(.red)
        } else {
            HStack(spacing: 8) {
                Menu {
                    Toggle("تصنيف بالنموذج المحلي", isOn: $localSupervisor)
                    Toggle("تصنيف بـ Gemini (يستهلك حصة)", isOn: $geminiSupervisor)
                    Toggle("المهام الجديدة للقراءة فقط", isOn: $planOnly)
                ForEach(ChatSupervisorMode.allCases) { m in
                        Button {
                            supervisorModeRaw = m.rawValue
                        } label: {
                            Label(m.arabicTitle, systemImage: m.rawValue == supervisorModeRaw ? "checkmark" : m.systemImage)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: supervisorMode.systemImage)
                            .font(.caption2)
                        Text(planOnly ? "المشرف: فحص فقط" : "المشرف: \(supervisorMode.arabicTitle)")
                            .font(.caption2.weight(.semibold))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(supervisorMode == .off ? Color(.secondarySystemBackground) : Color.cyan.opacity(0.14), in: Capsule())
                    .foregroundStyle(supervisorMode == .off ? Color.secondary : Color.cyan)
                }
                .buttonStyle(.plain)

                if project != nil || count > 0 || conversation.ignoreReferences == true {
                    Button { openWorkspace() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "folder")
                            Text(project?.name ?? "المحادثة").lineLimit(1)
                            Spacer()
                            Text(conversation.ignoreReferences == true ? "السياق متوقف" : "\(count) مراجع")
                            Image(systemName: "chevron.forward")
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Spacer()
                }
            }.padding(.horizontal, 8)
        }
    }

    private var attachmentsMenu: some View {
        Menu {
            supervisorModeMenu
            Button("تطوير ColabDeck", systemImage: "hammer") {
                developmentGoal = inputText
                showDevelopment = true
            }.disabled(isStreaming || hasPendingRun)
            Button("وكيل المتصفح", systemImage: "safari") {
                voice.stopAll()
                composing = false
                webTaskGoal = inputText
                webTaskInitialURL = nil
                webTask = true
            }.disabled(isStreaming)
            Button("قراءة صفحة ويب", systemImage: "globe") { webReference = true }.disabled(isStreaming)
            Button("إرفاق صورة", systemImage: "photo") { selectPhoto = true }
            conversationActions
            Button("توليد فيديو (AI) بالاستوديو", systemImage: "film.stack") {
                sendDraftToVideoStudio(filmMode: false)
            }.disabled(isStreaming)
            Button("تحويل النص لفيلم 3D (AI)", systemImage: "cube.transparent") {
                sendDraftToVideoStudio(filmMode: true)
            }.disabled(isStreaming)
            Button("الذاكرة وRAG", systemImage: "brain.head.profile") { showMemorySheet = true }
                .disabled(isStreaming)
            Button("الإضافات وMCP", systemImage: "puzzlepiece.extension") { showPluginsSheet = true }
                .disabled(isStreaming)
            Button("أبحاث يوتيوب", systemImage: "play.rectangle") { showTube = true }
                .disabled(isStreaming || voice.recording)
            Button("Gemini API", systemImage: "sparkle") { showGemini = true }.disabled(isStreaming)
            Button("محادثة جديدة", systemImage: "square.and.pencil", action: startNew).disabled(isStreaming)
            Button("وضع العمل · الوكيل", systemImage: "sparkles", action: useAgent).disabled(isStreaming)
        } label: { Image(systemName: "plus").font(.title3).frame(width: 40, height: 44) }
        .accessibilityLabel("المرفقات والأدوات")
    }

    private var composer: some View {
        let expanded = composing || !inputText.isEmpty || attachedUIImage != nil || isStreaming
        return VStack(spacing: 4) {
            contextLine
            if !expanded && conversation.messages.isEmpty && (cloud || !googleModels.isEmpty) {
                modelMenu.font(.caption)
            }
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    if !expanded { attachmentsMenu }
                    TextField("اسأل عن أي شيء", text: $inputText, axis: .vertical)
                        .focused($composing).disabled(voice.recording || voice.authorizing)
                        .multilineTextAlignment(expanded ? .leading : .center)
                        .lineLimit(1...6).padding(.horizontal, expanded ? 14 : 0)
                        .padding(.top, expanded ? 12 : 0)
                    if !expanded { voiceButton }
                }.frame(minHeight: 44)
                if expanded {
                    HStack(spacing: 4) {
                        attachmentsMenu
                        if conversation.messages.isEmpty {
                            modelMenu
                        }
                        Spacer(minLength: 0)
                        voiceButton
                        if isStreaming {
                            Button(action: stopStreaming) {
                                Image(systemName: "stop.circle.fill").font(.largeTitle).frame(minWidth: 44, minHeight: 44)
                            }.accessibilityLabel("إيقاف الرد")
                        } else if !connected || !available {
                            Button { selectedTab = connected ? 0 : 4 } label: {
                                Image(systemName: "bolt.circle.fill").font(.largeTitle).frame(minWidth: 44, minHeight: 44)
                            }.accessibilityLabel("الاتصال واختيار نموذج")
                        } else {
                            Button { route { sendMessage() } } label: {
                                Image(systemName: "arrow.up.circle.fill").font(.largeTitle).frame(minWidth: 44, minHeight: 44)
                            }.disabled(!canSend).accessibilityLabel("إرسال")
                        }
                    }.padding(.bottom, 3)
                }
            }
            .buttonStyle(.plain).padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 26))
            .overlay(RoundedRectangle(cornerRadius: 26).stroke(Color.primary.opacity(0.10)))
            .shadow(color: .black.opacity(0.09), radius: 10, y: 3)
        }.frame(maxWidth: 760).padding(.horizontal, 14).padding(.vertical, 6)
    }

    private var canSend: Bool {
        let hasText = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasImg = attachedImageData != nil
        return !routingSupervisor && !voice.recording && !voice.authorizing && available && (hasText || hasImg) && !isProcessingImage && connected && !isStreaming
    }

    private func checkpoint() {
        guard let question = streamQuestion, !question.isDeleted, activeStreamToken != nil else { return }
        let answer = Self.splitThinking(streamingText).answer
        guard !answer.isEmpty, answer != question.interruptedAnswer else { return }
        question.interruptedAnswer = answer
        do { try modelContext.save() }
        catch { session.statusBanner = "تعذّر حفظ الرد الجزئي على الجهاز. انسخ النص قبل المغادرة." }
    }

    @ViewBuilder private func recoveryRow(_ question: ChatMessageItem, latest: Bool) -> some View {
        if !latest || !isStreaming {
            VStack(alignment: .leading, spacing: 10) {
                if let answer = question.interruptedAnswer {
                    Label("رد غير مكتمل", systemImage: "pause.circle").font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: answer).textSelection(.enabled)
                    if latest && connected {
                        Button("متابعة التوليد", systemImage: "play.fill") {
                            route { generate(continuing: answer) }
                        }.buttonStyle(.bordered)
                    }
                }
                if question.replyHistory != nil {
                    Button("سجل الردود", systemImage: "clock.arrow.circlepath") {
                        do {
                            history = try ReplySnapshot.read(question.replyHistory)
                            showHistory = true
                        } catch { errorMessage = "تعذّر فتح سجل الردود." }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func stopStreaming() {
        checkpoint()
        streamQuestion = nil
        activeStreamToken = nil
        streamingText = ""
        streamingTask?.cancel()
        streamingTask = nil
        if let reqID = currentRequestID, let api = activeChatClient ?? session.client {
            Task { await api.cancelChat(requestID: reqID) }
        }
        activeChatClient = nil
        currentRequestID = nil
        isStreaming = false
    }

    private func branch(at target: ChatMessageItem, editing: Bool) {
        guard !isStreaming, !conversation.isDeleted else { return }
        stageDraft()
        flushDraft()
        let fork = ChatConversation(title: "فرع · " + conversation.title,
                                    modelID: conversation.modelID,
                                    systemPrompt: conversation.systemPrompt,
                                    temperature: conversation.temperature,
                                    numCtx: conversation.numCtx)
        fork.geminiModel = conversation.geminiModel
        fork.projectID = conversation.projectID
        fork.ignoreReferences = conversation.ignoreReferences
        fork.ignoreGlobalMemory = conversation.ignoreGlobalMemory
        var copies: [URL] = []
        modelContext.insert(fork)
        do {
            for source in sortedMessages {
                if editing && source.id == target.id {
                    fork.draftText = source.content
                    if source.hasImage {
                        guard let url = source.localImageURL else { throw CocoaError(.fileNoSuchFile) }
                        fork.draftPhoto = try Data(contentsOf: url)
                    }
                    break
                }
                var name: String?
                if source.hasImage {
                    guard let url = source.localImageURL,
                          let file = saveLocalChatImage(try Data(contentsOf: url)) else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    name = file
                    copies.append(url.deletingLastPathComponent().appendingPathComponent(file))
                }
                let copy = ChatMessageItem(role: source.role, content: source.content,
                                           thinking: source.thinking, hasImageAttachment: source.hasImage,
                                           localImageFileName: name, createdAt: source.createdAt,
                                           tokensPerSec: source.tokensPerSec)
                modelContext.insert(copy)
                copy.conversation = fork
                if source.id == target.id { break }
            }
            try modelContext.save()
            openBranch(fork)
        } catch {
            modelContext.delete(fork)
            for url in copies { try? FileManager.default.removeItem(at: url) }
            errorMessage = "تعذّر نسخ المحادثة. راجع مساحة الجهاز والمرفقات الأصلية."
        }
    }

    private func saveLocalChatImage(_ data: Data) -> String? {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var dir = docs.appendingPathComponent("ChatImages", isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
            let name = "img_\(UUID().uuidString.prefix(12)).jpg"
            var fileURL = dir.appendingPathComponent(name)
            try data.write(to: fileURL, options: .atomic)
            try? fileURL.setResourceValues(values)
            return name
        } catch {
            return nil
        }
    }

    static func cleanupOrphanedChatImages(referencedFileNames: Set<String>) {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("ChatImages", isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { return }
        let cutoff = Date().addingTimeInterval(-3600)
        for url in entries {
            let name = url.lastPathComponent
            if referencedFileNames.contains(name) { continue }
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if mtime < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }

    private func regenerateLastReply() { route { generate(continuing: nil) } }

    private func generate(continuing prefix: String?) {
        guard !isStreaming, let last = sortedMessages.last else { return }
        guard available else {
            errorMessage = "اختر نموذجًا متاحًا من القائمة أعلى المحادثة."
            return
        }
        let replacement = last.role == "assistant" ? last : nil
        guard let user = sortedMessages.last(where: { $0.role == "user" }) else { return }
        var images: [String]?
        if user.hasImage {
            guard selectedModelSupportsVision else {
                errorMessage = "اختر نموذجًا يدعم الصور لإعادة إرسال المرفق."
                return
            }
            guard let url = user.localImageURL, let data = try? Data(contentsOf: url) else {
                errorMessage = "تعذّر العثور على الصورة الأصلية. أرفقها من جديد."
                return
            }
            images = [data.base64EncodedString()]
        }
        startStreamingResponse(imagesToSend: images, replacing: replacement, prefix: prefix)
    }

    private func sendMessage() {
        guard canSend else { return }
        let rawPrompt = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        let imgData = attachedImageData
        let hasImg = imgData != nil
        let hasAnyClient = session.routedClient(for: .chat, preferredModel: conversation.modelID) != nil || session.client != nil
        guard (!rawPrompt.isEmpty || hasImg), cloud || hasAnyClient else { return }
        if hasImg && !selectedModelSupportsVision {
            errorMessage = "اختار نموذج بيدعم الصور عشان تقدر تبعتها."
            return
        }
        let prompt = rawPrompt.isEmpty ? "صف هذه الصورة بالتفصيل." : rawPrompt

        errorMessage = nil

        var localFileName: String?
        var imagesToSend: [String]?
        if let data = imgData {
            guard let name = saveLocalChatImage(data) else { errorMessage = "تعذّر حفظ الصورة محليًا."; return }
            localFileName = name
            imagesToSend = [data.base64EncodedString()]
        }
        if conversation.messages.isEmpty && conversation.title == "محادثة جديدة" {
            conversation.title = String(prompt.prefix(34))
        }

        let userItem = ChatMessageItem(
            role: "user",
            content: prompt,
            hasImageAttachment: hasImg,
            localImageFileName: localFileName
        )
        if conversation.modelContext == nil { modelContext.insert(conversation) }
        modelContext.insert(userItem)
        userItem.conversation = conversation
        conversation.updatedAt = Date()
        conversation.draftText = nil
        conversation.draftPhoto = nil
        do { try modelContext.save() }
        catch {
            modelContext.delete(userItem)
            if let url = localFileName {
                let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                try? FileManager.default.removeItem(at: docs.appendingPathComponent("ChatImages").appendingPathComponent(url))
            }
            stageDraft()
            errorMessage = "تعذّر حفظ الرسالة. مسودتك ما زالت موجودة."
            return
        }
        inputText = ""
        attachedUIImage = nil
        attachedImageData = nil
        pickedPhotoItem = nil
        if supervisorMode != .off {
            routingSupervisor = true
            Task { @MainActor in
                defer { routingSupervisor = false }
                await evaluateAndDispatch(prompt: prompt, imagesToSend: imagesToSend)
            }
        } else {
            startStreamingResponse(imagesToSend: imagesToSend)
        }
    }

    private func trimmedOutgoingMessages(numCtx: Int, excluding: UUID?, context: String) -> [OutgoingChatMessage] {
        let budgetChars = max(1600, Int(Double(numCtx) * 0.75 * 3.5))
        var chosen: [OutgoingChatMessage] = []
        var usedChars = conversation.systemPrompt.count
        for msg in sortedMessages.reversed() where msg.id != excluding {
            let cost = msg.content.count + 32
            if !chosen.isEmpty && (usedChars + cost) > budgetChars {
                break
            }
            let include = chosen.isEmpty && msg.role == "user" && !context.isEmpty
            let content = include ? context + "\n\nسؤال المستخدم\n" + msg.content : msg.content
            if include { usedChars += context.count + 30 }
            chosen.append(OutgoingChatMessage(role: msg.role, content: content))
            usedChars += cost
        }
        return chosen.reversed()
    }

    private func startStreamingResponse(imagesToSend: [String]?, replacing: ChatMessageItem? = nil, prefix: String? = nil) {
        let remote = conversation.geminiModel
        let routedChat = remote == nil ? session.client(for: .chat, preferredModel: conversation.modelID) : nil
        var chosenAPI = remote == nil ? (routedChat?.client ?? session.client) : nil
        if remote == nil && selectedHost != "auto" && !conversation.modelID.hasPrefix("distributed:") {
            if selectedHost == "primary" {
                chosenAPI = session.connectionState.isConnected && session.installedLLMModels.contains(conversation.modelID) ? session.client : nil
            } else if let node = session.poolNodes.first(where: { $0.isEnabled && $0.id.uuidString == selectedHost }),
                      let state = session.nodeStates[node.id], state.status.isConnected,
                      state.installedLLMModels.contains(conversation.modelID) {
                chosenAPI = session.nodeClient(for: node)
            } else { chosenAPI = nil }
            guard chosenAPI != nil else { errorMessage = "النموذج غير متاح على الخادم المحدد. راجع خادم المحادثة."; return }
        }
        let api = chosenAPI
        let key = remote == nil ? nil : KeychainHelper.load(account: GeminiClient.account)
        if remote != nil && key == nil {
            errorMessage = "أعد توصيل مفتاح Gemini من قائمة المزيد ثم أعد المحاولة."
            return
        }
        guard !isStreaming, (remote != nil || api != nil),
              let user = sortedMessages.last(where: { $0.role == "user" }) else { return }
        activeChatClient = api
        if prefix == nil, let old = user.interruptedAnswer {
            let previous = user.replyHistory
            do {
                user.replyHistory = try ReplySnapshot(old, thinking: nil, speed: nil, partial: true).appended(to: previous)
                user.interruptedAnswer = nil
                try modelContext.save()
            } catch {
                user.interruptedAnswer = old
                user.replyHistory = previous
                errorMessage = "تعذّر أرشفة الرد الجزئي."
                return
            }
        }
        streamQuestion = user
        let temp = conversation.effectiveTemperature
        let ctx = conversation.effectiveNumCtx
        voice.stopAll()
        let question = sortedMessages.last(where: { $0.role == "user" })?.content ?? ""
        let extra = DeckContext.build(chat: conversation, project: project, entries: entries, query: question)
        var outgoing = trimmedOutgoingMessages(numCtx: ctx, excluding: replacing?.id, context: extra)
        var attachments = imagesToSend
        if let prefix {
            if let images = attachments, let last = outgoing.popLast() {
                outgoing.append(OutgoingChatMessage(role: last.role, content: last.content, images: images))
                attachments = nil
            }
            outgoing.append(OutgoingChatMessage(role: "assistant", content: prefix))
            outgoing.append(OutgoingChatMessage(role: "user", content: "أكمل الرد السابق من حيث توقفت بنفس لغته دون تكراره."))
        }
        let modelID = conversation.modelID
        let chatGuard = "ملاحظة تنفيذية إلزامية: أنت الآن في وضع المحادثة العادية فقط ولا تملك أدوات تنفيذ ملفات أو أوامر أو توليد فيديو. ممنوع أن تدّعي أنك ستبدأ التنفيذ أو تعديل الكود أو العمل بصمت. إذا طلب المستخدم تنفيذ مهمة أو إنتاج فيديو، وجّهه بوضوح في جملة قصيرة لاستخدام بطاقة الوكيل أو خيار «توليد فيديو (AI)» من زر (+)."
        let sysPrompt = conversation.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? chatGuard
            : conversation.systemPrompt + "\n\n" + chatGuard
        let reqID = "chat_\(UUID().uuidString.prefix(12))"
        let runToken = UUID()

        followReply = true
        errorMessage = nil
        lastTokenUsage = nil
        activeStreamToken = runToken
        currentRequestID = remote == nil ? reqID : nil
        isStreaming = true
        let lead = prefix.map { $0 + "\n" } ?? ""
        streamingText = lead

        streamingTask = Task { @MainActor in
            var lastSave = Date.distantPast
            var accumulated = ""
            var finalTPS: Double?
            var finalUsage: (prompt: Int?, candidates: Int?, total: Int?) = (nil, nil, nil)
            var completed = false
            do {
                let stream: AsyncThrowingStream<ChatStreamEvent, Error>
                if let remote, let key {
                    stream = GeminiClient(key: key).stream(model: remote, messages: outgoing, prompt: sysPrompt, images: attachments)
                } else if let api {
                    stream = api.streamChat(model: modelID, messages: outgoing, systemPrompt: sysPrompt,
                                            temperature: temp, numCtx: ctx, requestID: reqID, images: attachments,
                                            projectID: conversation.projectID?.uuidString, useMemory: true)
                } else { throw GeminiClient.Failure("تعذّر الوصول إلى مزوّد المحادثة.") }
                for try await event in stream {
                    if Task.isCancelled || activeStreamToken != runToken { break }
                    if let err = event.error, !err.isEmpty {
                        errorMessage = err
                    }
                    if event.done { completed = true }
                    accumulated += event.token
                    streamingText = lead + accumulated
                    if Date().timeIntervalSince(lastSave) >= 3 {
                        checkpoint()
                        lastSave = Date()
                    }
                    if let tps = event.tokensPerSec {
                        finalTPS = tps
                    }
                    if event.totalTokens != nil || event.promptTokens != nil || event.completionTokens != nil {
                        finalUsage = (event.promptTokens, event.completionTokens, event.totalTokens)
                    }
                }
            } catch {
                if !Task.isCancelled && activeStreamToken == runToken {
                    errorMessage = error.localizedDescription
                }
            }
            if let total = finalUsage.total {
                if let p = finalUsage.prompt, let c = finalUsage.candidates {
                    lastTokenUsage = "استهلاك Gemini: \(total) توكن (\(p) إدخال • \(c) إخراج)"
                } else {
                    lastTokenUsage = "استهلاك Gemini: \(total) توكن"
                }
            }

            guard !Task.isCancelled, activeStreamToken == runToken else { return }
            checkpoint()
            let parsed = Self.splitThinking(accumulated)
            if errorMessage == nil && (!completed || parsed.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                errorMessage = "الرد لم يكتمل. يمكنك إعادة المحاولة."
            }
            if !conversation.isDeleted && errorMessage == nil {
                let response = replacing ?? ChatMessageItem(role: "assistant", content: parsed.answer)
                let previous = (response.content, response.thinking, response.tokensPerSec)
                if replacing == nil {
                    modelContext.insert(response)
                    response.conversation = conversation
                }
                response.content = lead + parsed.answer
                response.thinking = parsed.thinking
                response.tokensPerSec = finalTPS
                conversation.updatedAt = Date()
                let previousHistory = user.replyHistory
                let partial = user.interruptedAnswer
                do {
                    if replacing != nil {
                        user.replyHistory = try ReplySnapshot(previous.0, thinking: previous.1, speed: previous.2, partial: false).appended(to: previousHistory)
                    }
                    user.interruptedAnswer = nil
                    try modelContext.save()
                    cachedExportText = buildMarkdownExportText()
                    if autoSpeak && !more && phase == .active && selectedTab == 1 && !drawer && !voice.recording && !session.showColabOverlay {
                        voice.speak(parsed.answer, language: language, identifier: voiceID, speed: speechRate)
                    }
                } catch {
                    user.replyHistory = previousHistory
                    user.interruptedAnswer = partial
                    if replacing == nil { modelContext.delete(response) }
                    else {
                        response.content = previous.0
                        response.thinking = previous.1
                        response.tokensPerSec = previous.2
                    }
                    errorMessage = "تعذّر حفظ الرد. أعد المحاولة."
                }
            }
            if activeStreamToken == runToken {
                streamingText = ""
                activeChatClient = nil
                currentRequestID = nil
                streamQuestion = nil
                activeStreamToken = nil
                isStreaming = false
            }
        }
    }

    @State private var showingActivity = false
    // MARK: - Smart Chat Supervisor Agent

    @ViewBuilder
    private var supervisorStatusCard: some View {
        if supervisorRun != nil || supervisorDecision != nil {
            VStack(alignment: .leading, spacing: 8) {
                if let run = supervisorRun {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles.rectangle.stack.fill")
                            .foregroundStyle(.cyan)
                        Text("المشرف الذكي يشغّل فريق الوكلاء")
                            .font(.caption.weight(.bold))
                        if let node = supervisorRunNodeName, session.connectedNodeCount > 1 {
                            Text("· \(node)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(supervisorStatusLabel(run.status))
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.cyan.opacity(0.18), in: Capsule())
                    }

                    if let agents = run.selectedAgents, !agents.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                ForEach(agents, id: \.self) { aid in
                                    let label = SpecialistAgentItem.fallbackRoster.first(where: { $0.id == aid })?.name ?? aid
                                    Text(label)
                                        .font(.caption2)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
                                }
                            }
                        }
                    }

                    if run.mode == "develop" {
                        DevelopmentProgress(run: run, client: supervisorRunClient, instruction: $nextInstruction)
                            .id(run.runID)
                    }
                    Button { showingActivity = true } label: {
                        Label("سجل المهمة (\(run.steps.count))", systemImage: "list.bullet.rectangle")
                            .font(.caption.weight(.medium))
                    }
                    .sheet(isPresented: $showingActivity) {
                        RunActivitySheet(run: run, client: supervisorRunClient)
                            .id(run.runID)
                    }
                    if let client = supervisorRunClient {
                        DeckTerminalButton(run: run, client: client)
                    }
                    AgentRunProgressView(run: run)
                    if let usage = run.contextUsage { AgentContextUsageView(usage: usage) }
                    if let budget = run.tokenBudget, let used = run.tokensUsed {
                        Text("التوكنز: \(used) / \(budget)").font(.caption.monospacedDigit())
                        ProgressView(value: Double(min(used, budget)), total: Double(max(1, budget)))
                        if (run.tokenEstimatedCalls ?? 0) > 0 { Text("يتضمن حجوزات تقديرية.").font(.caption2) }
                        if run.status == "paused", budget < 1000000 {
                            Button("زيادة الميزانية واستكمال (+32k بحد أقصى)") {
                                Task { await changeSupervisor(run, addTokens: min(32000, 1000000 - budget)) }
                            }.buttonStyle(.bordered).disabled(supervisorApprovalBusy)
                        }
                    }
                    if let lastStep = run.steps.last {
                        Text("\(lastStep.arabicRole): \(lastStep.message)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    if run.status == "awaiting_approval", let pending = run.pendingAction {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("موافقة مطلوبة قبل: \(pending.tool) — \(pending.summary)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.orange)
                            if let args = pending.args {
                                ScrollView {
                                    Text(verbatim: args.keys.sorted().map { "\($0) = \(args[$0] ?? "")" }.joined(separator: "\n"))
                                        .font(.footnote.monospaced()).textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }.frame(maxHeight: 180).environment(\.layoutDirection, .leftToRight)
                            }
                            HStack(spacing: 8) {
                                Button(pending.tool == "browser_edit" ? "مراجعة التعديل" : "موافقة") {
                                    if pending.tool == "browser_edit" {
                                        editProposal = BrowserProposal(runID: run.runID, pending: pending)
                                        if editProposal == nil { errorMessage = "راجع رابط التعديل." }
                                    } else {
                                        Task { await respondToSupervisorApproval(runID: run.runID, approved: true, expected: pending.actionID) }
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.green)
                                .controlSize(.mini)
                                .disabled(supervisorApprovalBusy)

                                Button("رفض", role: .destructive) {
                                    Task { await respondToSupervisorApproval(runID: run.runID, approved: false, expected: pending.actionID) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .disabled(supervisorApprovalBusy)
                            }
                        }
                        .padding(8)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }

                    HStack(spacing: 8) {
                        if let api = supervisorRunClient {
                            Button("فتح في مساحة الوكلاء") {
                                let handoff = AgentRunHandoff(runID: run.runID, workspaceID: run.workspaceID, host: api.baseURLString)
                                if let data = try? JSONEncoder().encode(handoff), let value = String(data: data, encoding: .utf8) {
                                    UserDefaults.standard.set(value, forKey: AgentRunHandoff.storageKey)
                                    selectedTab = 3
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        if ["running", "paused", "failed", "cancelled"].contains(run.status) {
                            Button(run.status == "running" ? "تعليق" : (run.status == "paused" ? "استكمال من آخر نقطة" : "إعادة")) {
                                Task { await changeSupervisor(run) }
                            }.buttonStyle(.bordered).disabled(supervisorApprovalBusy)
                        }
                        if run.status == "queued" || run.status == "running" || run.status == "awaiting_approval" {
                            Button("إيقاف", role: .destructive) {
                                Task { await cancelSupervisorRun() }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        } else {
                            Button("إخفاء") {
                                supervisorRun = nil
                                UserDefaults.standard.removeObject(forKey: runStorageKey)
                                supervisorDecision = nil
                                supervisorRunClient = nil
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                } else if let decision = supervisorDecision {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(.cyan)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("توجيه المشرف: \(decision.primaryAgentName)")
                                .font(.caption.weight(.bold))
                            Text(decision.reasonAR)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        Button {
                            supervisorDecision = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("إخفاء توجيه المشرف")
                    }

                    HStack(spacing: 8) {
                        if decision.suggestedAction == "browser_task" {
                            Button("فتح وكيل المتصفح") {
                                webTaskGoal = supervisorPromptText.isEmpty ? decision.refinedGoal : supervisorPromptText
                                webTaskInitialURL = decision.extractedURL
                                webTask = true
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                        } else if decision.suggestedAction == "video_studio" {
                            Button("توليد الفيديو هنا") {
                                let text = supervisorPromptText.isEmpty ? decision.refinedGoal : supervisorPromptText
                                sendDraftToVideoStudio(text: text, filmMode: text.count > 180 || text.contains("فيلم") || text.contains("مشاهد"))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                            Button("كفيلم 3D") {
                                let text = supervisorPromptText.isEmpty ? decision.refinedGoal : supervisorPromptText
                                inlineWhatIfScript = text
                                showInlineWhatIfStudio = true
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        } else if decision.suggestedAction == "gpu_dashboard" {
                            Button("فتح لوحة GPU") {
                                showGPUDashboardSheet = true
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                        } else {
                            if session.connectedNodeCount == 0 {
                                Button("توصيل جلسة GPU") {
                                    selectedTab = 4
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.orange)
                                .controlSize(.mini)
                            } else {
                                Button("تشغيل الفريق") {
                                    let effectiveModel = conversation.geminiModel.map { "gemini:" + $0 } ?? conversation.modelID
                                    if let node = session.client(for: .agent, preferredModel: effectiveModel) {
                                        let prompt = supervisorPromptText.isEmpty ? decision.refinedGoal : supervisorPromptText
                                        Task { @MainActor in
                                            await startInlineSupervisorRun(decision: decision, prompt: prompt, model: effectiveModel, api: node.client, nodeName: node.nodeName)
                                        }
                                    } else {
                                        handoffSupervisorToWorkspace(decision: decision, autoStart: true)
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.mini)
                            }
                            if decision.intentCategory == "app_factory_ios_apk" {
                                Button("مصنع التطبيقات") {
                                    showInlineAppFactory = true
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }

                        if !isStreaming {
                            Button("رد شات عادي") {
                                supervisorDecision = nil
                                startStreamingResponse(imagesToSend: nil)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }
            }
            .padding(10)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.cyan.opacity(0.35)))
            .padding(.horizontal, 14)
            .padding(.top, 4)
        }
    }

    private func supervisorStatusLabel(_ status: String) -> String {
        switch status {
        case "queued": return "انتظار"
        case "running": return "يعمل"
        case "awaiting_approval": return "موافقة"
        case "paused": return "متوقف"
        case "completed": return "مكتمل"
        case "cancelled": return "ملغي"
        case "failed": return "فشل"
        default: return status
        }
    }

    private var previousDevelopmentID: String? {
        guard let run = supervisorRun, run.mode == "develop", run.status == "completed",
              supervisorRunClient?.baseURLString == session.client?.baseURLString else { return nil }
        return run.runID
    }

    private func beginDevelopment(_ goal: String, _ steps: Int, _ sendToken: Bool, _ log: String?, _ prior: String?, _ tokenBudget: Int, _ executionMode: AgentExecutionMode, _ timeBudgetSeconds: Int) {
        guard let api = session.client, !hasPendingRun, !startingSupervisor else { return }
        if (sendToken || log != nil) && !api.permitsDevelopmentToken {
            errorMessage = "اتصل بخادم HTTPS قبل إرسال سجل أو مفتاح GitHub."
            return
        }
        guard !planOnly else { errorMessage = "وضع الفحص لا يسمح بالتعديل."; return }
        startingDevelopment = true
        composing = false
        let decision = ChatRouteDecision(
            shouldDelegate: true, confidence: 1, intentCategory: "development",
            reasonAR: "تطوير نسخة مستقلة للمراجعة", primaryAgent: "coding_agent",
            primaryAgentName: "تطوير ColabDeck", selectedAgents: ["project_manager","coding_agent","qa_agent"],
            recommendedTools: [], suggestedMode: "develop", suggestedAction: "agent_run",
            extractedURL: nil, refinedGoal: goal, classifierSource: "user")
        let model = developmentModel
        let token = sendToken ? session.githubToken : nil
        supervisorPollTask?.cancel()
        supervisorRunClient = api
        supervisorRunNodeName = api.baseURLString
        nextInstruction = ""
        supervisorPollTask = Task { @MainActor in
            do {
                let run = try await api.startAgentRun(requestScope: runStorageKey + session.startScope(for: api), goal: goal, model: model, mode: .orchestrator,
                    enabledSkills: [], enabledTools: [], requireApproval: true, githubToken: token,
                    maxSteps: steps, development: true, autoECCGuardrails: autoECCGuardrails,
                    buildLog: log, priorRunID: prior, tokenBudget: tokenBudget,
                    executionMode: executionMode, timeBudgetSeconds: timeBudgetSeconds,
                    onReceipt: { rememberRun($0, decision: decision, api: api) })
                startingDevelopment = false
                supervisorDecision = decision
                supervisorRun = run
                await pollSupervisorRun(runID: run.runID, api: api, decision: decision)
            } catch { startingDevelopment = false; errorMessage = error.localizedDescription }
        }
    }

    private func routingHistory() -> [[String: String]] {
        var entries = sortedMessages.filter { $0.role == "user" }.suffix(65).map { item in
            var row = ["role": "user", "content": String(item.content.prefix(32001))]
            if item.hasImage { row["attachment"] = "image" }
            return row
        }
        if let report = sortedMessages.last(where: { $0.role == "assistant" }) {
            entries.append(["role": "assistant", "content": String(report.content.prefix(1500))])
        }
        return entries
    }

    private func evaluateAndDispatch(prompt: String, imagesToSend: [String]?) async {
        supervisorPromptText = prompt
        // Images and pasted conversations are data. Keep the original pixels on the chat path.
        if imagesToSend != nil || ChatSupervisorRouter.isTranscript(prompt) {
            startStreamingResponse(imagesToSend: imagesToSend)
            return
        }
        if ChatSupervisorRouter.stopsBuildTracking(prompt) {
            guard let run = supervisorRun, hasPendingRun,
                  supervisorDecision?.refinedGoal.hasPrefix("github_ci_status ") == true,
                  supervisorDecision?.recommendedTools == ["github_inspect"] else {
                appendAssistantNote("مفيش متابعة بناء نشطة في المحادثة دي.")
                return
            }
            supervisorPollTask?.cancel()
            UserDefaults.standard.set(run.runID, forKey: runStorageKey + ".trackingStopped")
            appendAssistantNote("وقفت متابعة البناء هنا. البناء نفسه مستمر. اكتب «كمل» للمتابعة.")
            return
        }
        let contextual = ChatSupervisorRouter.needsConversation(prompt)
        if ChatSupervisorRouter.asksBeforeExecution(prompt) || (!contextual && prompt.count > 4000) {
            startStreamingResponse(imagesToSend: imagesToSend)
            return
        }
        if ChatSupervisorRouter.requestsResume(prompt) {
            let stopped = runStorageKey + ".trackingStopped"
            if let run = supervisorRun, UserDefaults.standard.string(forKey: stopped) == run.runID {
                UserDefaults.standard.removeObject(forKey: stopped)
                await restoreSupervisor()
                return
            }
            if supervisorRun == nil && UserDefaults.standard.data(forKey: runStorageKey) != nil {
                appendAssistantNote("استنى استعادة حالة المهمة من الخادم، وبعدها اطلب الاستكمال.")
                return
            }
            if let run = supervisorRun, hasPendingRun {
                if run.status == "paused", run.canResume == true, supervisorMode == .autoExecute,
                   run.progress?.recoveryRequired != true, nextInstruction.isEmpty {
                    await changeSupervisor(run)
                } else {
                    appendAssistantNote("المهمة الحالية: " + supervisorStatusLabel(run.status) + ". تابعها من بطاقة المهمة.")
                }
                return
            }
        }
        let safeHistory = sortedMessages.filter { !$0.hasImage && !ChatSupervisorRouter.isTranscript($0.content) }
        let userHistory = safeHistory.filter { $0.role == "user" }.suffix(32)
        let localOnly = ChatSupervisorRouter.restrictRelease(userHistory.map(\.content))
        let followup = contextual || ChatSupervisorRouter.projectFollowup(prompt, history: userHistory.map(\.content))
        let command = prompt.lowercased()
        if !hasPendingRun && (command.hasPrefix("طور نفسك") || command.hasPrefix("طوّر نفسك")
            || command.hasPrefix("طور colabdeck") || command.hasPrefix("طوّر colabdeck")
            || command.hasPrefix("develop colabdeck")) {
            developmentGoal = prompt
            showDevelopment = true
            return
        }
        if !followup && (startingDevelopment || (hasPendingRun && supervisorRun?.mode == "develop")) {
            nextInstruction = prompt
            session.statusBanner = "علّق المهمة ثم استكملها لإضافة التوجيه."
            return
        }
        if !followup && handleInlineVideoControl(prompt: prompt) {
            return
        }
        let sequence = followup || ChatSupervisorRouter.requestsTask(prompt)
        let history = sequence ? safeHistory.filter { $0.role == "user" } : safeHistory
        let recent = history.suffix(sequence ? 32 : 8).map { (role: $0.role, content: $0.content) }
        let receipts = followup ? taskReceipts : []
        let workspace = receipts.last?["workspace"]
        let routedForHint = workspace.flatMap { session.client(forWorkspaceID: $0) }
            ?? session.routedClient(for: .agent, preferredModel: conversation.modelID) ?? session.client
        let ids = receipts.compactMap { entry -> String? in
            guard let id = entry["workspace"], let api = routedForHint,
                  session.client(forWorkspaceID: id)?.baseURLString == api.baseURLString else { return nil }
            return entry["id"]
        }
        var decision: ChatRouteDecision
        if contextual {
            guard let api = routedForHint,
                  let routed = try? await api.routeChatMessage(message: prompt, recentMessages: routingHistory(),
                                                               localOnly: true, useLLM: false),
                  routed.classifierSource == "conversation_context" else {
                appendAssistantNote("تعذّر تحليل سياق المحادثة. تأكد من اتصال السيرفر وتحديثه. لم يتم تشغيل أدوات.")
                return
            }
            decision = routed
        } else {
            decision = await ChatSupervisorRouter.route(
                message: prompt,
                recentMessages: recent,
                model: cloud ? nil : conversation.modelID,
                installedModels: session.installedLLMModels,
                api: routedForHint,
                taskRunIDs: ids,
                localOnly: localOnly,
                useLLM: localSupervisor && !cloud && !conversation.modelID.hasPrefix("distributed:")
            )
        }
        if !localOnly && geminiSupervisor && cloud && decision.confidence < 0.85,
           let gModel = conversation.geminiModel, GeminiClient.valid(gModel),
           let key = KeychainHelper.load(account: GeminiClient.account) {
            decision = await refineDecisionWithGemini(
                base: decision,
                prompt: prompt,
                recent: recent,
                model: gModel,
                apiKey: key
            )
        }

        if ["task_status", "review_build", "review_push", "replay_report"].contains(decision.suggestedAction) {
            appendAssistantNote(decision.reasonAR)
            return
        }
        if decision.suggestedAction == "resume_run" {
            appendAssistantNote("مفيش مهمة متوقفة أقدر أستكملها. حدد المهمة المطلوبة.")
            return
        }
        if decision.suggestedAction == "ask_task" {
            appendAssistantNote(decision.reasonAR)
            return
        }
        if decision.suggestedAction == "ask_repository" {
            errorMessage = decision.reasonAR
            return
        }
        guard decision.shouldDelegate else {
            startStreamingResponse(imagesToSend: imagesToSend)
            return
        }

        guard !hasPendingRun, !startingSupervisor else {
            appendAssistantNote("تابع المهمة الحالية قبل بدء مهمة جديدة.")
            return
        }
        supervisorDecision = decision

        if supervisorMode == .suggest {
            if decision.intentCategory == "github_inspection" || decision.classifierSource == "task_sequence" { return }
            // Unobtrusive suggestion: reply normally in chat right away without blocking.
            startStreamingResponse(imagesToSend: imagesToSend)
            return
        }

        // Auto-execute mode: launch inline orchestrator run directly when agent_run and a GPU node is connected.
        if decision.suggestedAction == "agent_run" {
            let effectiveModel = conversation.geminiModel.map { "gemini:" + $0 } ?? conversation.modelID
            if let routedNode = session.client(for: .agent, preferredModel: effectiveModel) {
                await startInlineSupervisorRun(
                    decision: decision,
                    prompt: prompt,
                    model: effectiveModel,
                    api: routedNode.client,
                    nodeName: routedNode.nodeName
                )
                return
            }
        }
        // Auto-execute mode: launch directly over/inside the main chat without tab switching.
        if decision.suggestedAction == "browser_task" {
            let text = decision.refinedGoal.isEmpty ? prompt : decision.refinedGoal
            webTaskGoal = text
            webTaskInitialURL = decision.extractedURL
            webTask = true
            return
        }
        if decision.suggestedAction == "gpu_dashboard" {
            showGPUDashboardSheet = true
            return
        }
        if decision.suggestedAction == "video_studio" {
            let text = decision.refinedGoal.isEmpty ? prompt : decision.refinedGoal
            let lower = text.lowercased()
            let wantsWhatIf = lower.contains("what-if") || lower.contains("what if") || text.contains("ماذا لو")
                || text.contains("فصول") || text.contains("سيناريو")
            let wantsFilm = wantsWhatIf || text.count > 180 || text.contains("فيلم") || text.contains("مشاهد") || lower.contains("3d")
            session.videoDraft = SessionManager.VideoDraft(prompt: text, targetFilmMode: wantsFilm, preferredModelID: "wan21-1.3b")
            startInlineVideoJob(prompt: text, wantsWhatIf: wantsWhatIf, wantsFilm: wantsFilm)
            return
        }
        if decision.suggestedAction == "agent_run" && session.connectedNodeCount == 0 {
            session.statusBanner = "لا يوجد خادم GPU متصل لتنفيذ الأدوات الآن. وصّل الجلسة من تبويب الجلسة."
        }
    }

    @ViewBuilder
    private var inlineVideoCard: some View {
        if inlineVideoActive || inlineVideoFileURL != nil || inlineVideoError != nil || (!inlineVideoStage.isEmpty && inlineVideoIsWhatIf) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: inlineVideoFileURL != nil ? "checkmark.circle.fill" : (inlineVideoError != nil ? "exclamationmark.triangle.fill" : "film.stack"))
                        .foregroundStyle(inlineVideoFileURL != nil ? .green : (inlineVideoError != nil ? .red : .cyan))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(inlineVideoTitle.isEmpty ? "توليد الفيديو داخل الشات" : inlineVideoTitle)
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                        Text(inlineVideoError ?? inlineVideoStage)
                            .font(.caption2)
                            .foregroundStyle(inlineVideoError != nil ? Color.red : Color.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    Button {
                        inlineVideoTask?.cancel()
                        inlineVideoTask = nil
                        inlineVideoActive = false
                        inlineVideoFileURL = nil
                        inlineVideoError = nil
                        inlineVideoStage = ""
                        inlineVideoIsWhatIf = false
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("إغلاق بطاقة الفيديو")
                }

                if inlineVideoActive && !inlineVideoIsWhatIf {
                    ProgressView(value: min(max(inlineVideoProgress, 4), 100), total: 100)
                        .tint(.cyan)
                }

                if let url = inlineVideoFileURL, url.pathExtension.lowercased() == "mp4" {
                    VideoPlayerCard(
                        title: inlineVideoTitle.isEmpty ? "فيديو الشات" : inlineVideoTitle,
                        subtitle: inlineVideoStage,
                        fileURL: url
                    )
                    .frame(maxHeight: 220)
                }

                HStack(spacing: 8) {
                    if let url = inlineVideoFileURL {
                        ShareLink(item: url) {
                            Label("حفظ / مشاركة", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                    }
                    if inlineVideoIsWhatIf {
                        Button("فتح تفاصيل What-If") {
                            showInlineWhatIfStudio = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    } else if inlineVideoFileURL != nil || inlineVideoError != nil {
                        Button("فتح الاستوديو") {
                            showInlineVideoStudio = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            }
            .padding(10)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.cyan.opacity(0.35)))
            .padding(.horizontal, 14)
            .padding(.top, 4)
        }
    }

    private func handleInlineVideoControl(prompt: String) -> Bool {
        let norm = prompt.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !norm.isEmpty, norm.count <= 48 else { return false }
        let hasContext = inlineVideoActive || !inlineVideoLastPrompt.isEmpty || inlineVideoLastFilmName != nil
        guard hasContext else { return false }

        let stopWords = ["وقف الفيديو", "وقّف الفيديو", "الغي الفيديو", "ألغي الفيديو", "الغيه", "ألغيه", "stop video", "cancel video", "وقف الرندر"]
        if stopWords.contains(where: { norm.contains($0) }) || (inlineVideoActive && (norm == "وقف" || norm == "وقّف" || norm == "الغي" || norm == "cancel" || norm == "stop")) {
            inlineVideoTask?.cancel()
            inlineVideoTask = nil
            inlineVideoActive = false
            inlineVideoError = nil
            inlineVideoStage = "تم إيقاف مهمة الفيديو."
            appendAssistantNote("تم إيقاف مهمة الفيديو الحالية.")
            return true
        }

        if let filmName = inlineVideoLastFilmName,
           (norm.contains("رندر") || norm.contains("ابدأ الرندر") || norm.contains("ابدا الرندر") || norm == "render") {
            startWhatIfExecutePoll(filmName: filmName)
            return true
        }

        guard !inlineVideoLastPrompt.isEmpty else { return false }

        if norm.contains("اسرع") || norm.contains("أسرع") || norm.contains("faster") {
            inlineVideoSteps = 12
            inlineVideoHD = false
            startInlineVideoJob(prompt: inlineVideoLastPrompt, wantsWhatIf: inlineVideoIsWhatIf, wantsFilm: inlineVideoLastWasFilm)
            return true
        }
        if norm.contains("hd") || norm.contains("جودة اعلى") || norm.contains("جوده اعلي") || norm.contains("اعلى جودة") {
            inlineVideoSteps = 28
            inlineVideoHD = true
            startInlineVideoJob(prompt: inlineVideoLastPrompt, wantsWhatIf: inlineVideoIsWhatIf, wantsFilm: inlineVideoLastWasFilm)
            return true
        }
        if norm.contains("غير الصوت") || norm.contains("غيّر الصوت") || norm.contains("صوت تاني") || norm.contains("صوت بنت") || norm.contains("حماسي") || norm.contains("هادئ") {
            if norm.contains("بنت") || norm.contains("انثى") || norm.contains("أنثى") {
                inlineVideoVoiceProfile = "ar_female_narrator"
            } else if norm.contains("حماسي") {
                inlineVideoVoiceProfile = "ar_energetic"
            } else if norm.contains("هادئ") {
                inlineVideoVoiceProfile = "ar_calm"
            } else {
                let cycle = ["ar_male_narrator", "ar_female_narrator", "ar_energetic", "ar_calm"]
                let idx = cycle.firstIndex(of: inlineVideoVoiceProfile) ?? 0
                inlineVideoVoiceProfile = cycle[(idx + 1) % cycle.count]
            }
            startInlineVideoJob(prompt: inlineVideoLastPrompt, wantsWhatIf: inlineVideoIsWhatIf, wantsFilm: inlineVideoLastWasFilm)
            return true
        }
        if norm.contains("اعمله تاني") || norm.contains("عيده") || norm.contains("واحد تاني") || norm.contains("retry video") {
            startInlineVideoJob(prompt: inlineVideoLastPrompt, wantsWhatIf: inlineVideoIsWhatIf, wantsFilm: inlineVideoLastWasFilm)
            return true
        }
        return false
    }

    private func appendAssistantNote(_ text: String) {
        guard !conversation.isDeleted else { return }
        let msg = ChatMessageItem(role: "assistant", content: text)
        modelContext.insert(msg)
        msg.conversation = conversation
        conversation.updatedAt = Date()
        do { try modelContext.save() } catch { session.statusBanner = "تعذّر حفظ رسالة الحالة." }
        cachedExportText = buildMarkdownExportText()
    }

    private func persistInlineVideo(from sourceURL: URL, title: String, prompt: String, engine: String, preferredExt: String, durationSec: Double) -> URL {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let videosDir = docs.appendingPathComponent("Videos", isDirectory: true)
        try? fm.createDirectory(at: videosDir, withIntermediateDirectories: true)
        let ext = preferredExt.isEmpty ? "mp4" : preferredExt
        let fileName = "chat_\(UUID().uuidString.prefix(12)).\(ext)"
        let dest = videosDir.appendingPathComponent(fileName)
        if sourceURL.standardizedFileURL != dest.standardizedFileURL {
            try? fm.removeItem(at: dest)
            try? fm.copyItem(at: sourceURL, to: dest)
        }
        let finalURL = fm.fileExists(atPath: dest.path) ? dest : sourceURL
        let savedItem = SavedVideoItem(
            title: title.isEmpty ? "فيديو الشات" : title,
            prompt: prompt,
            engine: engine,
            motion: "in_chat",
            localFileName: finalURL.lastPathComponent,
            durationSec: max(1.0, durationSec)
        )
        modelContext.insert(savedItem)
        do { try modelContext.save() } catch { session.statusBanner = "تم تنزيل الفيديو لكن تعذّر حفظه في المكتبة." }
        return finalURL
    }

    private func startWhatIfExecutePoll(filmName: String) {
        let chosenClient = session.client(for: .video, preferredModel: "wan21-1.3b")?.client ?? session.client
        guard let api = chosenClient else {
            inlineVideoError = "لا يوجد خادم GPU متصل لبدء الرندر."
            return
        }
        inlineVideoTask?.cancel()
        inlineVideoActive = true
        inlineVideoError = nil
        inlineVideoIsWhatIf = true
        inlineVideoStage = "جاري بدء رندر الفصول تلقائيًا..."
        inlineVideoTask = Task { @MainActor in
            do {
                var st = try await api.executeWhatIfRun(filmName: filmName)
                while st.state != "completed" && st.state != "failed" {
                    try Task.checkCancellation()
                    let done = st.completed_chapters ?? 0
                    let total = max(1, st.total_chapters ?? 1)
                    inlineVideoProgress = (Double(done) / Double(total)) * 90.0
                    inlineVideoStage = st.state == "merging"
                        ? "جاري دمج الفصول تلقائيًا..."
                        : "جاري رندر الفصل \(st.current_chapter ?? (done + 1)) من \(total)..."
                    try await Task.sleep(nanoseconds: 3_000_000_000)
                    st = try await api.fetchWhatIfStatus(filmName: filmName)
                }
                guard st.ready else {
                    inlineVideoActive = false
                    inlineVideoError = st.error ?? "تعذّر إكمال رندر What-If."
                    return
                }
                inlineVideoStage = "جاري تنزيل الفيديو النهائي..."
                inlineVideoProgress = 95
                let data = try await api.downloadWhatIfVideo(filmName: filmName)
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("\(filmName).mp4")
                try data.write(to: tmp, options: .atomic)
                let saved = persistInlineVideo(from: tmp, title: inlineVideoTitle, prompt: inlineVideoLastPrompt, engine: "whatif_kit", preferredExt: "mp4", durationSec: st.total_duration_sec ?? 60.0)
                inlineVideoFileURL = saved
                inlineVideoProgress = 100
                inlineVideoStage = "الفيديو الكامل جاهز وحُفظ في مكتبة الفيديوهات."
                inlineVideoActive = false
                appendAssistantNote("🎬 جاهز: تم رندر ودمج وحفظ فيديو **\(inlineVideoTitle)** داخل مكتبة الفيديوهات.")
            } catch is CancellationError {
                inlineVideoActive = false
            } catch {
                inlineVideoActive = false
                inlineVideoError = error.localizedDescription
            }
        }
    }

    private func startInlineVideoJob(prompt: String, wantsWhatIf: Bool, wantsFilm: Bool) {
        let chosenClient = session.client(for: .video, preferredModel: "wan21-1.3b")?.client ?? session.client
        guard let api = chosenClient else {
            inlineVideoTask?.cancel()
            inlineVideoActive = false
            inlineVideoFileURL = nil
            inlineVideoIsWhatIf = wantsWhatIf
            inlineVideoTitle = "توليد الفيديو"
            inlineVideoStage = ""
            inlineVideoError = "لا يوجد خادم GPU متصل لتوليد الفيديو الآن — وصّل الجلسة ثم أعد الطلب."
            return
        }
        inlineVideoTask?.cancel()
        inlineVideoFileURL = nil
        inlineVideoError = nil
        inlineVideoIsWhatIf = wantsWhatIf
        inlineVideoLastPrompt = prompt
        inlineVideoLastWasFilm = wantsFilm
        inlineVideoTitle = String(prompt.prefix(48))
        inlineVideoProgress = 5
        inlineVideoActive = true
        inlineVideoStage = wantsWhatIf ? "جاري تقسيم النص وتجهيز الفصول تلقائيًا..." : "جاري بدء توليد الفيديو على الخادم..."
        if wantsWhatIf { inlineWhatIfScript = prompt }

        inlineVideoTask = Task { @MainActor in
            do {
                if wantsWhatIf {
                    let safeName = "chat_whatif_\(Int(Date().timeIntervalSince1970))"
                    inlineVideoLastFilmName = safeName
                    let res = try await api.startWhatIfRun(
                        filmName: safeName,
                        scriptText: prompt,
                        width: 1280,
                        height: 720,
                        fps: 27,
                        targetChapterSec: 75.0,
                        voiceProfile: inlineVideoVoiceProfile,
                        preferGPU: true
                    )
                    let kit = try? await api.fetchWhatIfKitStatus()
                    if kit?.installed == true {
                        inlineVideoStage = "تم تجهيز \(res.status.total_chapters) فصول — جاري بدء الرندر التلقائي..."
                        startWhatIfExecutePoll(filmName: safeName)
                        return
                    }
                    inlineVideoActive = false
                    inlineVideoProgress = 100
                    inlineVideoStage = "تم تجهيز \(res.status.total_chapters) فصول / \(res.status.total_shots) لقطة (NVENC: \(res.has_nvenc == true ? "متاح" : "CPU")). ارفع what-if-kit من التفاصيل لبدء الرندر."
                    appendAssistantNote("🎬 تم تجهيز خطة **\(res.status.total_chapters)** فصول و**\(res.status.total_shots)** لقطة (\(inlineVideoVoiceProfile)). ارفع `what-if-kit` ثم قلّي «ابدأ الرندر».")
                    return
                }

                var job: VideoJobResponse
                let engineLabel: String
                if wantsFilm {
                    engineLabel = "long3d_geometry"
                    job = try await api.startFilm(script: prompt, minutes: 1, hd: inlineVideoHD, engine: "geometry")
                } else {
                    engineLabel = "wan21-1.3b"
                    job = try await api.startVideoGeneration(
                        modelID: "wan21-1.3b",
                        prompt: prompt,
                        stylePreset: .cinematic25d,
                        numFrames: 25,
                        width: inlineVideoHD ? 720 : 512,
                        height: inlineVideoHD ? 480 : 320,
                        steps: inlineVideoSteps
                    )
                }

                var retries = 0
                while job.status != "completed" && job.status != "failed" && job.status != "cancelled" {
                    try Task.checkCancellation()
                    inlineVideoStage = job.stage.isEmpty ? "جاري المعالجة..." : job.stage
                    inlineVideoProgress = Double(job.progress)
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    do {
                        job = try await api.pollJob(jobID: job.jobID)
                        retries = 0
                    } catch {
                        retries += 1
                        if retries >= 5 { throw error }
                    }
                }
                guard job.status == "completed", let mediaURL = job.mediaURL else {
                    inlineVideoActive = false
                    inlineVideoError = job.error ?? "تعذّر إكمال توليد الفيديو."
                    return
                }
                inlineVideoStage = "جاري تنزيل الفيديو إلى الآيفون..."
                inlineVideoProgress = 92
                let ext = (job.mimeType ?? "").contains("gif") ? "gif" : "mp4"
                let fileName = "chat_\(job.mediaID ?? job.jobID).\(ext)"
                let downloaded = try await api.downloadMedia(mediaPath: mediaURL, fileName: fileName)
                let saved = persistInlineVideo(
                    from: downloaded,
                    title: inlineVideoTitle,
                    prompt: prompt,
                    engine: engineLabel,
                    preferredExt: ext,
                    durationSec: wantsFilm ? 60.0 : 3.0
                )
                inlineVideoFileURL = saved
                inlineVideoProgress = 100
                inlineVideoStage = "الفيديو جاهز وحُفظ في مكتبة الفيديوهات."
                inlineVideoActive = false
                appendAssistantNote("🎬 جاهز: تم توليد وحفظ فيديو **\(inlineVideoTitle)** داخل الشات ومكتبة الفيديوهات.")
            } catch is CancellationError {
                inlineVideoActive = false
            } catch {
                inlineVideoActive = false
                inlineVideoError = error.localizedDescription
            }
        }
    }

    private func sendDraftToVideoStudio(text: String? = nil, filmMode: Bool) {
        let candidate = (text ?? inputText).trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = sortedMessages.reversed().first(where: { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })?.content ?? ""
        let chosen = candidate.isEmpty ? String(fallback.prefix(2000)) : candidate
        session.videoDraft = SessionManager.VideoDraft(
            prompt: chosen,
            title: String(chosen.prefix(40)),
            targetFilmMode: filmMode,
            preferredModelID: "wan21-1.3b"
        )
        startInlineVideoJob(prompt: chosen, wantsWhatIf: false, wantsFilm: filmMode)
    }

    private func startInlineSupervisorRun(
        decision: ChatRouteDecision,
        prompt: String,
        model: String,
        api: ColabAPIClient,
        nodeName: String
    ) async {
        guard !hasPendingRun, !startingSupervisor else {
            errorMessage = "توجد مهمة قيد التنفيذ. تابعها قبل بدء مهمة أخرى."
            return
        }
        startingSupervisor = true
        defer { startingSupervisor = false }
        supervisorPollTask?.cancel()
        supervisorRunClient = api
        supervisorRunNodeName = nodeName
        let proposedTools = decision.recommendedTools.isEmpty
            ? ["list_files", "search_files", "read_file", "patch_file", "write_file", "verify_app_project", "git_status_diff", "fetch_url"]
            : decision.recommendedTools
        let readTools = ["read_file", "list_files", "search_files", "git_status_diff", "github_inspect"]
        let tools = planOnly ? proposedTools.filter { readTools.contains($0) } : proposedTools
        guard !tools.isEmpty else { errorMessage = "المهمة تحتاج صلاحيات خارج وضع الفحص."; return }
        let needsGH = !["local_only", "task_sequence", "conversation_context"].contains(decision.classifierSource)
            && (tools.contains("git_push") || tools.contains("git_clone") || tools.contains("github_api"))
        do {
            let started = try await api.startAgentRun(
                requestScope: runStorageKey + session.startScope(for: api),
                planOnly: planOnly,
                goal: decision.refinedGoal.isEmpty ? prompt : decision.refinedGoal,
                model: model,
                mode: .orchestrator,
                enabledSkills: ["coder", "director_25d", "researcher", "github_publisher"] + session.skills.filter { !$0.builtin && decision.selectedAgents.contains($0.id) }.map(\.id),
                enabledTools: tools,
                requireApproval: true,
                githubToken: needsGH ? session.githubToken : nil,
                maxSteps: 6,
                selectedAgents: decision.selectedAgents,
                autoECCGuardrails: autoECCGuardrails,
                onReceipt: { rememberRun($0, decision: decision, api: api) }
            )
            supervisorRun = started
            supervisorPollTask = Task { @MainActor in
                await pollSupervisorRun(runID: started.runID, api: api, decision: decision)
            }
        } catch {
            errorMessage = "تعذّر تشغيل المشرف الذكي تلقائيًا: \(error.localizedDescription)"
        }
    }

    private struct RunBookmark: Codable {
        let id: String
        let host: String
        let workspaceID: String?
        let decision: ChatRouteDecision
    }

    private var runStorageKey: String { "deck.supervisor." + conversation.id.uuidString }

    private var taskReceipts: [[String: String]] {
        UserDefaults.standard.array(forKey: runStorageKey + ".tasks") as? [[String: String]] ?? []
    }

    private func rememberRun(_ run: AgentRunResponse, decision: ChatRouteDecision, api: ColabAPIClient) {
        if decision.classifierSource == "task_sequence", let workspace = run.workspaceID {
            var entries = taskReceipts.filter { $0["id"] != run.runID || $0["workspace"] != workspace }
            entries.append(["id": run.runID, "workspace": workspace])
            UserDefaults.standard.set(Array(entries.suffix(64)), forKey: runStorageKey + ".tasks")
        }
        let bookmark = RunBookmark(id: run.runID, host: api.baseURLString, workspaceID: run.workspaceID, decision: decision)
        do { UserDefaults.standard.set(try JSONEncoder().encode(bookmark), forKey: runStorageKey) }
        catch { errorMessage = error.localizedDescription }
    }

    // A replacement node can have the same pool count as the disconnected node.
    private var supervisorConnectionKey: [String] {
        var ids = [conversation.id.uuidString, session.baseURL, session.health?.workspaceID ?? "",
                   String(session.connectionState.isConnected)]
        for node in session.poolNodes where node.isEnabled {
            let state = session.nodeStates[node.id]
            ids.append(node.baseURL)
            ids.append(state?.health?.workspaceID ?? "")
            ids.append(String(state?.status.isConnected == true))
        }
        return ids
    }

    @MainActor private func restoreSupervisor() async {
        selectedHost = UserDefaults.standard.string(forKey: "deck.host." + conversation.id.uuidString) ?? "auto"
        guard let data = UserDefaults.standard.data(forKey: runStorageKey) else { return }
        let saved: RunBookmark
        do {
            saved = try JSONDecoder().decode(RunBookmark.self, from: data)
        } catch {
            print("[ColabDeck] Failed to decode RunBookmark: \(error.localizedDescription)")
            UserDefaults.standard.removeObject(forKey: runStorageKey)
            return
        }
        let api: ColabAPIClient?
        if let workspaceID = saved.workspaceID {
            api = session.client(forWorkspaceID: workspaceID)
        } else {
            api = session.client?.baseURLString == saved.host ? session.client :
                session.poolNodes.first(where: { $0.isEnabled && ColabAPIClient.normalizeBaseURL($0.baseURL) == saved.host })
                    .flatMap { session.nodeClient(for: $0) }
        }
        guard let api else {
            supervisorPollTask?.cancel()
            supervisorRunClient = nil
            session.statusBanner = session.workspaceNotice(saved.workspaceID)
            return
        }
        do {
            let restored = try await restoreSnapshot(saved, api: api, bookmark: data)
            guard !Task.isCancelled, !startingSupervisor,
                  UserDefaults.standard.data(forKey: runStorageKey) == data,
                  restored.runID == saved.id else { return }
            guard saved.workspaceID == nil || restored.workspaceID == saved.workspaceID else { throw URLError(.cannotParseResponse) }
            supervisorPollTask?.cancel()
            supervisorDecision = saved.decision
            supervisorRunClient = api
            supervisorRun = restored
            if UserDefaults.standard.string(forKey: runStorageKey + ".trackingStopped") == saved.id { return }
            if restored.status == "completed" {
                deliverSupervisorAnswer(restored, decision: saved.decision)
                return
            }
            if ["failed", "cancelled", "paused"].contains(restored.status) {
                return
            }
            supervisorPollTask = Task { @MainActor in
                await pollSupervisorRun(runID: saved.id, api: api, decision: saved.decision)
            }
        } catch ColabAPIError.serverError(404, _) {
            guard !Task.isCancelled, UserDefaults.standard.data(forKey: runStorageKey) == data else { return }
            UserDefaults.standard.removeObject(forKey: runStorageKey)
            supervisorRunClient = nil
            supervisorDecision = nil
            supervisorRun = nil
        } catch {
            guard !Task.isCancelled, UserDefaults.standard.data(forKey: runStorageKey) == data else { return }
            // Do not expose a fresh launch button when the saved run may still be active.
            session.statusBanner = "تعذر استرجاع حالة المهمة. افتح المحادثة بعد عودة الاتصال."
        }
    }

    @MainActor private func restoreSnapshot(_ saved: RunBookmark, api: ColabAPIClient,
                                            bookmark: Data) async throws -> AgentRunResponse {
        var delay: UInt64 = 1
        while !Task.isCancelled, UserDefaults.standard.data(forKey: runStorageKey) == bookmark {
            do { return try await api.pollAgentRun(runID: saved.id) }
            catch let error as URLError where [.timedOut, .networkConnectionLost, .notConnectedToInternet,
                                               .cannotConnectToHost, .cannotFindHost].contains(error.code) {
                try await Task.sleep(nanoseconds: delay * 1_000_000_000)
                delay = min(15, delay * 2)
            }
        }
        throw CancellationError()
    }

    @MainActor private func changeSupervisor(_ run: AgentRunResponse, addTokens: Int = 0) async {
        guard let api = session.ownerClient(run.workspaceID, legacy: supervisorRunClient),
              let decision = supervisorDecision, !supervisorApprovalBusy else { return }
        supervisorApprovalBusy = true
        defer { supervisorApprovalBusy = false }
        do {
            let checked = try await api.pollAgentRun(runID: run.runID)
            guard supervisorRun?.runID == run.runID, checked.runID == run.runID,
                  checked.status == run.status,
                  run.workspaceID == nil || checked.workspaceID == run.workspaceID else { throw URLError(.cannotParseResponse) }
            supervisorRunClient = api
            if run.status == "running" {
                try await api.pauseAgentRun(runID: run.runID)
                return
            }
            let next: AgentRunResponse
            if run.status == "paused" {
                next = try await api.resumeAgentRun(runID: run.runID, instruction: run.mode == "develop" ? nextInstruction : nil, addTokens: addTokens)
                nextInstruction = ""
            }
            else { next = try await api.retryAgentRun(runID: run.runID) }
            supervisorPollTask?.cancel()
            rememberRun(next, decision: decision, api: api)
            supervisorRun = next
            supervisorPollTask = Task { @MainActor in
                await pollSupervisorRun(runID: next.runID, api: api, decision: decision)
            }
        } catch { errorMessage = error.localizedDescription }
    }

    private func pollSupervisorRun(runID: String, api: ColabAPIClient, decision: ChatRouteDecision) async {
        var errors = 0
        while !Task.isCancelled {
            do {
                let updated = try await api.pollAgentRun(runID: runID, previous: supervisorRun)
                guard !Task.isCancelled, supervisorRun?.runID == runID, updated.runID == runID else { return }
                if let identity = supervisorRun?.workspaceID, updated.workspaceID != identity { throw URLError(.cannotParseResponse) }
                errors = 0
                supervisorRun = updated
                if ["completed", "failed", "cancelled", "paused"].contains(updated.status) {
                    if updated.status == "completed" {
                        deliverSupervisorAnswer(updated, decision: decision)
                    } else if updated.status == "failed" {
                        errorMessage = updated.error ?? "فشلت مهمة المشرف الذكي."
                    }
                    return
                }
            } catch ColabAPIError.serverError(404, _) {
                guard !Task.isCancelled, supervisorRun?.runID == runID else { return }
                UserDefaults.standard.removeObject(forKey: runStorageKey)
                supervisorRunClient = nil
                supervisorDecision = nil
                supervisorRun = nil
                session.statusBanner = "انتهت مهمة المشرف السابقة على الخادم وتم مسح مرجعها."
                return
            } catch {
                guard !Task.isCancelled, supervisorRun?.runID == runID else { return }
                errors += 1
                if errors >= 10 {
                    if errors == 10 { session.statusBanner = "انقطعت المتابعة. بنحاول استعادة نفس المهمة." }
                    try? await Task.sleep(nanoseconds: 10_000_000_000)
                }
            }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
        }
    }

    // Recover a completion that occurred while chat was closed, without inserting
    // another message when the same run is viewed again.
    private func deliverSupervisorAnswer(_ run: AgentRunResponse, decision: ChatRouteDecision) {
        guard let answer = run.finalAnswer, !answer.isEmpty, !conversation.isDeleted else { return }
        let defaults = UserDefaults.standard
        let deliveredKey = runStorageKey + ".delivered"
        let pendingKey = runStorageKey + ".deliveryPending"
        guard defaults.string(forKey: deliveredKey) != run.runID else {
            if run.mode != "develop" { defaults.removeObject(forKey: runStorageKey) }
            return
        }
        let content = "🤖 **\(decision.primaryAgentName)**\n\n" + answer
        // A new user turn can arrive between the SwiftData save and receipt recovery.
        let messageKey = pendingKey + "." + run.runID
        let savedID = defaults.string(forKey: messageKey).flatMap { UUID(uuidString: $0) }
        let messageID = savedID ?? UUID()
        let legacyPending = savedID == nil && defaults.string(forKey: pendingKey) == run.runID
        let alreadySaved = conversation.messages.contains { $0.id == messageID } ||
            (legacyPending && sortedMessages.last?.content == content)
        if !alreadySaved {
            defaults.set(messageID.uuidString, forKey: messageKey)
            defaults.set(run.runID, forKey: pendingKey)
            let item = ChatMessageItem(id: messageID, role: "assistant", content: content)
            modelContext.insert(item)
            item.conversation = conversation
            conversation.updatedAt = Date()
            do { try modelContext.save() }
            catch {
                modelContext.delete(item)
                errorMessage = error.localizedDescription
                return
            }
            cachedExportText = buildMarkdownExportText()
        }
        defaults.set(run.runID, forKey: deliveredKey)
        defaults.removeObject(forKey: messageKey)
        defaults.removeObject(forKey: pendingKey)
        if run.status == "completed", decision.intentCategory == "context_repair",
           let request = decision.refinedGoal.components(separatedBy: "\nسياق للتشخيص").first,
           ChatSupervisorRouter.requestsReplay(request), let api = supervisorRunClient {
            let history = routingHistory()
            Task { @MainActor in
                guard let report = try? await api.routeChatMessage(message: "جرب نفس المحادثه " + request,
                    recentMessages: history, localOnly: true, useLLM: false),
                    report.suggestedAction == "replay_report" else {
                    appendAssistantNote("تعذّر اختبار التوجيه بعد الإصلاح.")
                    return
                }
                appendAssistantNote(report.reasonAR)
            }
        }
        if run.mode != "develop" { defaults.removeObject(forKey: runStorageKey) }
    }

    private func respondToSupervisorApproval(runID: String, approved: Bool, expected: String?) async {
        guard let api = session.ownerClient(supervisorRun?.workspaceID, legacy: supervisorRunClient), !supervisorApprovalBusy,
              let run = supervisorRun, run.runID == runID,
              let pending = run.pendingAction, pending.actionID == expected else { return }
        supervisorApprovalBusy = true
        defer { supervisorApprovalBusy = false }
        var note = ""
        var usageTokens: Int?
        do {
            if approved && pending.tool == "gemini_request" {
                guard expected != nil, let name = pending.args?["model"],
                      [run.model, run.fallbackModel ?? ""].contains("gemini:" + name),
                      let key = KeychainHelper.load(account: GeminiClient.account),
                      let payload = pending.args?["messages"] else {
                    throw GeminiClient.Failure("راجع إعدادات Gemini قبل الإرسال.")
                }
                let cap = (pending.args?["max_output_tokens"]).flatMap { Int($0) }
                guard run.tokenBudget == nil || cap.map({ (1...4096).contains($0) }) == true else {
                    throw GeminiClient.Failure("لم يتم تأكيد حد التوليد.")
                }
                if cap != nil, let actionID = expected {
                    try await api.claimGeminiAction(runID: runID, actionID: actionID)
                }
                let reply = try await GeminiClient(key: key).agentReplyWithUsage(model: name, payload: payload, maxOutputTokens: cap)
                note = reply.text
                usageTokens = reply.totalTokens
            }
            try await api.approveAgentAction(runID: runID, approved: approved, note: note, actionID: expected, usageTokens: usageTokens)
            if let cur = supervisorRun, cur.runID == runID {
                supervisorRun = cur.clearingPendingAction()
            }
            session.statusBanner = approved ? "تمت الموافقة والمتابعة." : "تم رفض الإجراء."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func cancelSupervisorRun() async {
        guard let runID = supervisorRun?.runID, let api = session.ownerClient(supervisorRun?.workspaceID, legacy: supervisorRunClient) else { return }
        supervisorPollTask?.cancel()
        supervisorPollTask = nil
        try? await api.cancelAgentRun(runID: runID)
        supervisorRun = try? await api.pollAgentRun(runID: runID)
        session.statusBanner = "تم إيقاف مهمة المشرف الذكي."
    }

    private func handoffSupervisorToWorkspace(decision: ChatRouteDecision, autoStart: Bool) {
        let model = conversation.geminiModel.map { "gemini:" + $0 } ?? conversation.modelID
        let goalText = decision.refinedGoal.isEmpty ? supervisorPromptText : decision.refinedGoal
        session.workDraft = SessionManager.WorkDraft(
            model: model,
            text: goalText,
            mode: .orchestrator,
            selectedAgents: decision.selectedAgents,
            enabledTools: decision.recommendedTools,
            autoStart: autoStart
        )
        selectedTab = 3
    }

    private func messageBubble(
        role: String,
        content: String,
        thinking: String?,
        hasImage: Bool,
        imageURL: URL? = nil,
        tokensPerSec: Double?,
        showRegenerate: Bool
    ) -> some View {
        let isUser = role == "user"
        let segments = isUser ? [MessageSegment(id: 0, kind: .text, language: nil, text: content)] : Self.parseMessageSegments(content)
        return HStack {

            VStack(alignment: .leading, spacing: 8) {
                if let imageURL {
                    ChatPhotoPreview(url: imageURL)
                } else if hasImage {
                    Label("صورة مرفقة", systemImage: "photo.fill")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.22), in: Capsule())
                }

                if let thinking = thinking, !thinking.isEmpty {
                    DisclosureGroup("تفكير النموذج") {
                        Text(thinking)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                    }
                    .font(.caption.weight(.semibold))
                    .tint(.cyan)
                    .padding(8)
                    .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                }

                ForEach(segments) { seg in
                    switch seg.kind {
                    case .code:
                        codeBlockCard(code: seg.text, language: seg.language)
                    case .table:
                        markdownTableCard(rows: seg.rows)
                    case .text:
                        if !seg.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            if isUser {
                                Text(seg.text)
                                    .textSelection(.enabled)
                                    .multilineTextAlignment(.leading)
                            } else {
                                formattedTextBlock(seg.text)
                            }
                        }
                    }
                }

                if !isUser && !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    HStack(spacing: 12) {
                        if let tps = tokensPerSec, tps > 0 {
                            Text(String(format: "%.1f tok/s", tps))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { voice.speak(content, language: language, identifier: voiceID, speed: speechRate) } label: {
                            Image(systemName: "speaker.wave.2").font(.footnote)
                        }.buttonStyle(.plain).accessibilityLabel("قراءة الرد")
                        Button {
                            UIPasteboard.general.string = content
                            session.statusBanner = "تم نسخ الرد!"
                        } label: {
                            Label("نسخ", systemImage: "doc.on.doc")
                                .font(.caption2.weight(.semibold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)

                        if showRegenerate {
                            Button {
                                regenerateLastReply()
                            } label: {
                                Label("إعادة توليد", systemImage: "arrow.clockwise")
                                    .font(.caption2.weight(.semibold))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.cyan)
                        }
                    }
                }
            }
            .lineSpacing(4)
            .padding(.horizontal, isUser ? 16 : 2)
            .padding(.vertical, isUser ? 11 : 0)
            .background(isUser ? Color(.secondarySystemBackground) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 21, style: .continuous))
            .foregroundStyle(Color.primary)
            if isUser { Spacer(minLength: 42) }
        }
    }


}

private struct ChatPhotoPreview: View {
    let url: URL
    @State private var photo: UIImage?
    @State private var expanded = false

    var body: some View {
        Group {
            if let photo {
                Button { expanded = true } label: {
                    Image(uiImage: photo).resizable().scaledToFit()
                        .frame(maxWidth: 210, maxHeight: 180)
                        .clipShape(RoundedRectangle(cornerRadius: 15))
                }.buttonStyle(.plain).accessibilityLabel("عرض الصورة المرفقة")
                    .sheet(isPresented: $expanded) {
                        NavigationStack {
                            Image(uiImage: photo).resizable().scaledToFit()
                                .toolbar { Button("إغلاق") { expanded = false } }
                        }
                    }
            } else {
                Label("صورة مرفقة", systemImage: "photo").font(.caption)
            }
        }
        .task(id: url) {
            let bytes = await Task.detached(priority: .utility) { [url] in try? Data(contentsOf: url) }.value
            if !Task.isCancelled, let bytes { photo = UIImage(data: bytes) }
        }
    }
}

private extension ChatDetailView {
    func refineDecisionWithGemini(
        base: ChatRouteDecision,
        prompt: String,
        recent: [(role: String, content: String)],
        model: String,
        apiKey: String
    ) async -> ChatRouteDecision {
        struct Parsed: Decodable {
            let should_delegate: Bool
            let intent_category: String?
            let primary_agent: String?
            let selected_agents: [String]?
            let suggested_action: String?
            let confidence: Double?
            let reason_ar: String?
            let refined_goal: String?
        }
        let history = recent.suffix(6).map { "\($0.role): \(String($0.content.prefix(350)))" }.joined(separator: "\n")
        let validActions = Set(["chat", "agent_run", "browser_task", "video_studio", "gpu_dashboard"])
        let system = "Reply ONLY with JSON: {\"should_delegate\":bool,\"intent_category\":str,\"primary_agent\":str,\"selected_agents\":[str],\"suggested_action\":\"chat\"|\"agent_run\"|\"browser_task\"|\"video_studio\"|\"gpu_dashboard\",\"confidence\":0-1,\"reason_ar\":str,\"refined_goal\":str}. Resolve Egyptian Arabic/MSA/English follow-ups from conversation context. Keep casual greetings as should_delegate=false."
        let userMsg = "Recent conversation:\n\(history)\n\nLatest user message:\n\(String(prompt.prefix(1200)))"
        let client = GeminiClient(key: apiKey)
        do {
            var buf = ""
            for try await ev in client.stream(
                model: model,
                messages: [OutgoingChatMessage(role: "user", content: userMsg)],
                prompt: system,
                images: nil
            ) {
                if ev.error != nil { return base }
                buf += ev.token
                if buf.utf8.count > 8192 { return base }
                if ev.done { break }
            }
            guard let start = buf.firstIndex(of: "{"), let end = buf.lastIndex(of: "}") else { return base }
            let slice = String(buf[start...end])
            let p = try JSONDecoder().decode(Parsed.self, from: Data(slice.utf8))
            let action = (p.suggested_action.flatMap { validActions.contains($0) ? $0 : nil }) ?? base.suggestedAction
            let prim = (p.primary_agent?.isEmpty == false) ? p.primary_agent! : base.primaryAgent
            let nameMap = Dictionary(uniqueKeysWithValues: SpecialistAgentItem.fallbackRoster.map { ($0.id, $0.name) })
            let goal = (p.refined_goal?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? String(p.refined_goal!.prefix(1200))
                : base.refinedGoal
            return ChatRouteDecision(
                shouldDelegate: p.should_delegate,
                confidence: min(0.99, max(0.0, p.confidence ?? base.confidence)),
                intentCategory: String((p.intent_category ?? base.intentCategory).prefix(48)),
                reasonAR: String((p.reason_ar ?? base.reasonAR).prefix(240)),
                primaryAgent: prim,
                primaryAgentName: nameMap[prim] ?? base.primaryAgentName,
                selectedAgents: (p.selected_agents?.isEmpty == false) ? Array(p.selected_agents!.prefix(6)) : base.selectedAgents,
                recommendedTools: base.recommendedTools,
                suggestedMode: p.should_delegate ? "orchestrator" : "single",
                suggestedAction: p.should_delegate ? action : "chat",
                extractedURL: base.extractedURL,
                refinedGoal: goal,
                classifierSource: "gemini_llm"
            )
        } catch {
            return base
        }
    }
}

private struct RunActivitySheet: View {
    let run: AgentRunResponse
    let client: ColabAPIClient?
    @Environment(\.dismiss) private var dismiss
    @State private var feed: ACPActivity?
    @State private var unavailable = false

    var body: some View {
        NavigationStack {
            List {
                Section("المهمة") {
                    Text(run.goal).lineLimit(5)
                    Text(run.model).font(.caption.monospaced())
                    if let pending = run.pendingAction {
                        Label("في انتظار موافقتك في المحادثة · " + pending.tool, systemImage: "hand.raised")
                            .foregroundStyle(.orange)
                    }
                }
                Section("خطوات التنفيذ") {
                    ForEach(run.steps) { step in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(step.agentName ?? step.arabicRole).font(.caption.bold())
                            Text(step.message).textSelection(.enabled)
                            if let tool = step.tool { Text(tool).font(.caption.monospaced()) }
                        }
                    }
                }
                Section("ACP") {
                    if let feed {
                        ForEach(Array(feed.messages.indices), id: \.self) { index in
                            let params = feed.messages[index].params
                            if let title = params.update?.title {
                                LabeledContent(title, value: params.update?.status ?? "—")
                            } else if let title = params.toolCall?.title {
                                Label(title, systemImage: "hand.raised")
                            } else if params.update?.content != nil {
                                Label("الرد النهائي محفوظ في المحادثة", systemImage: "checkmark")
                            }
                        }
                        if feed.messages.isEmpty { Text("لا توجد أحداث أدوات بعد") }
                    } else if unavailable {
                        Text("سجل الخطوات متاح محليًا. تعذّر جلب أحداث ACP.")
                    } else { ProgressView() }
                }
            }
            .navigationTitle("سجل المهمة")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("تم") { dismiss() } }
            .task(id: run.eventCursor) {
                guard let client else { unavailable = true; return }
                do {
                    let result = try await client.agentActivity(run, after: feed?.cursor)
                    guard !Task.isCancelled else { return }
                    feed = result.merged(with: feed, pendingID: run.pendingAction?.actionID)
                    unavailable = false
                } catch {
                    if !Task.isCancelled { feed = nil; unavailable = true }
                }
            }
        }
    }
}
