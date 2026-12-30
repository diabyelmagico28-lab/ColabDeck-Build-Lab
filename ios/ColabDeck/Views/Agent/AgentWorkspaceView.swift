import SwiftData
import SwiftUI
import UIKit

struct AgentWorkspaceView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var session: SessionManager

    @AppStorage("deck.gemini.catalog") private var geminiCatalog = ""
    @State private var channelOpen = false
    @State private var editProposal: BrowserProposal?
    @State private var incoming: SessionManager.WorkDraft?
    private func acceptDraft(_ item: SessionManager.WorkDraft) {
        selectedModel = item.model
        mode = item.mode
        isolatedDevelopment = false
        if !item.selectedAgents.isEmpty {
            selectedAgentIDs = item.selectedAgents
        }
        if !item.enabledTools.isEmpty {
            enabledToolIDs.formUnion(item.enabledTools)
        }
        if availableModels.contains(item.model) { errorMessage = nil }
        else { errorMessage = "النموذج الذي اخترته غير متاح حاليًا. راجع الاختيار قبل التشغيل." }
        if !item.text.isEmpty { goal = item.text }
        let shouldAutoStart = item.autoStart
        session.workDraft = nil
        incoming = nil
        if shouldAutoStart, !isRunning, session.routedClient(for: .agent, preferredModel: effectiveModel) != nil, !effectiveModel.isEmpty {
            Task { await startAgentRun() }
        }
    }

    private func receiveDraft() {
        guard let item = session.workDraft, !isRunning else { return }
        if !goal.isEmpty && !item.text.isEmpty && goal != item.text { incoming = item }
        else { acceptDraft(item) }
    }

    @State private var mode: AgentModeType = .orchestrator
    @State private var isolatedDevelopment = false
    @State private var nextDevelopmentInstruction = ""
    @State private var handoffBusy = false
    @AppStorage(AgentRunHandoff.storageKey) private var runHandoff = ""
    @State private var selectedModel: String = ""
    @State private var specialists: [SpecialistAgentItem] = SpecialistAgentItem.fallbackRoster
    @State private var selectedAgentIDs: [String] = ["project_manager", "coding_agent", "qa_agent"]
    @State private var specialistFilter: String = "all"
    @State private var repoSubdir: String = ""
    @State private var recentRuns: [AgentRunResponse] = []

    @State private var showTube = false
    @State private var showAppFactory = false
    @State private var showWebTask = false
    @State private var showSpecialistsSheet = false
    @State private var showRunsHistorySheet = false

    @State private var goal: String = ""
    @State private var maxSteps: Int = 6
    @State private var executionMode: AgentExecutionMode = .custom
    @State private var timeBudgetMinutes = 30
    @State private var tokenBudget = 128000
    @State private var fallbackModel = ""
    @State private var autoContinueBatches: Int = 0
    @State private var enabledSkillIDs: Set<String> = ["coder", "director_25d", "github_publisher"]
    @State private var enabledToolIDs: Set<String> = [
        "list_files", "search_files", "read_file", "patch_file", "write_file",
        "run_command", "scaffold_app", "verify_app_project", "git_status_diff",
        "fetch_url", "generate_video_25d"
    ]
    @AppStorage("deck.autoECCGuardrails") private var autoECCGuardrails = true
    @State private var requireApproval: Bool = true
    @State private var sandboxAutoApprove: Bool = false
    @State private var showSkillsSheet: Bool = false
    @State private var showWorkspaceFiles: Bool = false

    @State private var isRunning: Bool = false
    @State private var approvalBusy: Bool = false
    @State private var approvalNote: String = ""
    @State private var currentRun: AgentRunResponse?
    @State private var activeRunClient: ColabAPIClient?
    @State private var activeRunNodeName: String?
    @State private var runMediaURL: URL?
    @State private var errorMessage: String?
    @State private var expandedSteps: Set<String> = []
    @State private var notifiedApprovalKey: String?
    @State private var pollTask: Task<Void, Never>?

    private var availableModels: [String] {
        let google = geminiCatalog.split(separator: "\n").map(String.init)
            .filter(GeminiClient.valid).map { "gemini:" + $0 }
        let poolModels: [String] = session.poolNodes.filter(\.isEnabled).flatMap { node -> [String] in
            session.nodeStates[node.id]?.status.isConnected == true ? session.nodeStates[node.id]?.installedLLMModels ?? [] : []
        }
        var seen = Set<String>()
        return (session.installedLLMModels + poolModels + google).filter { seen.insert($0).inserted }
    }

    private var effectiveModel: String {
        if !selectedModel.isEmpty {
            return availableModels.contains(selectedModel) ? selectedModel : ""
        }
        if let active = session.activeModelID, availableModels.contains(active) {
            return active
        }
        return availableModels.first ?? ""
    }

    private var needsGitHubToken: Bool {
        isolatedDevelopment || enabledToolIDs.contains("git_push") || enabledToolIDs.contains("git_clone") || enabledToolIDs.contains("github_api")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if !session.connectionState.isConnected {
                        disconnectedNotice
                    }

                    goalInputCard

                    DisclosureGroup {
                        configurationCard.padding(.top, 8)
                    } label: {
                        Label("الوكلاء (16) والنموذج والمهارات والصلاحيات", systemImage: "slider.horizontal.3")
                            .font(.subheadline.weight(.medium))
                    }
                    .padding(14)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20))

                    if let errorMessage = errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                            Spacer()
                        }
                        .padding(12)
                        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    }

                    if let run = currentRun,
                       run.status == "awaiting_approval",
                       let pending = run.pendingAction {
                        approvalCard(runID: run.runID, pending: pending)
                    }

                    if let run = currentRun {
                        runTimelineCard(run)
                        if run.status == "completed", let answer = run.finalAnswer, !answer.isEmpty {
                            Button("مراجعة الرد كوصف قناة YouTube", systemImage: "play.rectangle") { channelOpen = true }
                        }
                    }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(.systemBackground))
            .navigationTitle("مساحة الوكلاء")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button {
                        showWorkspaceFiles = true
                    } label: {
                        Image(systemName: "folder.fill")
                    }
                    .disabled(!session.connectionState.isConnected)
                    .accessibilityLabel("ملفات مساحة العمل")

                    Button {
                        showAppFactory = true
                    } label: {
                        Image(systemName: "hammer.circle.fill")
                    }
                    .disabled(!session.connectionState.isConnected)
                    .accessibilityLabel("مصنع التطبيقات IPA/APK وGitHub")
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showWebTask = true } label: {
                        Image(systemName: "safari")
                    }
                    .accessibilityLabel("وكيل المتصفح")

                    Button { showTube = true } label: {
                        Image(systemName: "play.rectangle")
                    }
                    .disabled(isRunning)
                    .accessibilityLabel("أبحاث يوتيوب")

                    Button {
                        showRunsHistorySheet = true
                        Task { await loadRunsHistory() }
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .disabled(!session.connectionState.isConnected)
                    .accessibilityLabel("سجل المهام")

                    Button {
                        showSkillsSheet = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("إدارة المهارات")
                }
            }
            .onAppear { receiveDraft() }
            .onChange(of: session.workDraft?.id) { _, _ in receiveDraft() }
            .onChange(of: isRunning) { _, running in if !running { receiveDraft() } }
            .alert("استبدال مسودة الوكيل بنص المحادثة؟", isPresented: Binding(
                get: { incoming != nil }, set: { _ in }
            )) {
                Button("استبدال") { if let incoming { acceptDraft(incoming) } }
                Button("إلغاء", role: .cancel) { incoming = nil; session.workDraft = nil }
            }
            .sheet(isPresented: $channelOpen) { ChannelEditor(draft: currentRun?.finalAnswer ?? "") }
            .sheet(item: $editProposal) { proposal in
                BrowserReview(proposal: proposal) {
                    Task { await respondToApproval(runID: proposal.runID, approved: true, expected: proposal.id) }
                }
            }
            .sheet(isPresented: $showTube) {
                TubeResearchSheet(draft: $goal)
            }
            .sheet(isPresented: $showAppFactory) {
                AppFactoryGitHubSheet { handedGoal, handedSubdir, handedAgents, handedTools in
                    goal = handedGoal
                    repoSubdir = handedSubdir ?? ""
                    mode = .orchestrator
                    selectedAgentIDs = handedAgents
                    enabledToolIDs.formUnion(handedTools)
                    session.statusBanner = "تم تجهيز مهمة مصنع التطبيقات/GitHub لفريق المهندسين."
                }
                .environmentObject(session)
            }
            .fullScreenCover(isPresented: $showWebTask) {
                let modelClean = effectiveModel.hasPrefix("gemini:") ? String(effectiveModel.dropFirst(7)) : effectiveModel
                WebTask(goal: goal, model: modelClean, google: effectiveModel.hasPrefix("gemini:"))
                    .environmentObject(session)
            }
            .sheet(isPresented: $showSpecialistsSheet) { specialistsSheet }
            .sheet(isPresented: $showRunsHistorySheet) { runsHistorySheet }
            .sheet(isPresented: $showSkillsSheet) {
                SkillsManagerSheet(enabledSkillIDs: $enabledSkillIDs)
                    .environmentObject(session)
            }
            .sheet(isPresented: $showWorkspaceFiles) {
                WorkspaceFilesSheet()
                    .environmentObject(session)
            }
            .task {
                if session.connectionState.isConnected {
                    if session.skills.isEmpty {
                        await session.refreshSkills()
                    }
                    await loadSpecialists()
                    await resumeActiveAgentRunIfNeeded()
                }
            }
            .onChange(of: session.connectionState) { _, newState in
                if newState.isConnected {
                    if let workspace = currentRun?.workspaceID,
                       let next = session.client(forWorkspaceID: workspace), next !== activeRunClient {
                        pollTask?.cancel()
                        pollTask = nil
                    }
                    Task {
                        if session.skills.isEmpty {
                            await session.refreshSkills()
                        }
                        await loadSpecialists()
                        await resumeActiveAgentRunIfNeeded()
                    }
                }
            }
            .onChange(of: session.routeChange) { _, _ in
                if let run = currentRun, let workspace = run.workspaceID,
                   let next = session.client(forWorkspaceID: workspace), next !== activeRunClient {
                    pollTask?.cancel()
                    pollTask = nil
                    Task { await reconnectRun(run) }
                }
            }
            .onChange(of: runHandoff) { _, value in
                if !value.isEmpty { Task { await consumeRunHandoff() } }
            }
            .onDisappear {
                pollTask?.cancel()
                pollTask = nil
            }
        }
    }

    // MARK: - Networking helpers

    private func loadSpecialists() async {
        guard let api = session.client else { return }
        if let fetched = try? await api.fetchSpecialistAgents(), !fetched.isEmpty {
            specialists = fetched
        }
    }

    private struct HistoryItem: Identifiable {
        let source: String
        let client: ColabAPIClient
        let run: AgentRunResponse
        var id: String { client.baseURLString + "|" + run.runID }
    }
    @State private var historyItems: [HistoryItem] = []
    @State private var historyNotice = ""
    @State private var loadingHistory = false

    private func loadRunsHistory() async {
        guard !loadingHistory else { return }
        loadingHistory = true
        defer { loadingHistory = false }
        historyItems = []
        historyNotice = ""
        for source in session.historySources {
            guard !Task.isCancelled else { return }
            if let id = source.workspace, session.client(forWorkspaceID: id) == nil {
                historyNotice = session.workspaceNotice(id)
                continue
            }
            do {
                let runs = try await source.client.fetchAgentRuns()
                for run in runs {
                    guard run.workspaceID == source.workspace else { continue }
                    historyItems.append(HistoryItem(source: source.name, client: source.client, run: run))
                }
            } catch { historyNotice = "تعذر تحميل سجل " + source.name }
        }
    }

    private func resumeActiveAgentRunIfNeeded() async {
        if !runHandoff.isEmpty {
            await consumeRunHandoff()
            return
        }
        if let existing = currentRun {
            if (existing.status == "queued" || existing.status == "running" || existing.status == "awaiting_approval"),
               pollTask == nil {
                await reconnectRun(existing)
            }
            return
        }
        guard let api = session.client else { return }
        guard let runs = try? await api.fetchAgentRuns() else { return }
        recentRuns = runs
        guard let latest = runs.first else { return }
        currentRun = latest
        activeRunClient = api
        if latest.status == "queued" || latest.status == "running" || latest.status == "awaiting_approval" {
            isRunning = true
            pollTask?.cancel()
            pollTask = Task {
                await pollRunLoop(runID: latest.runID, api: api)
            }
        } else if let mediaPath = latest.mediaURL,
                  let mediaID = latest.mediaID,
                  runMediaURL == nil {
            if let localURL = await downloadAndPersistAgentMedia(run: latest, mediaPath: mediaPath, mediaID: mediaID, api: api) {
                runMediaURL = localURL
            }
        }
    }

    private func downloadAndPersistAgentMedia(
        run: AgentRunResponse,
        mediaPath: String,
        mediaID: String,
        api: ColabAPIClient
    ) async -> URL? {
        let ext = (run.mimeType == "video/mp4") ? "mp4" : "gif"
        let fileName = "\(mediaID).\(ext)"
        guard let localURL = try? await api.downloadMedia(mediaPath: mediaPath, fileName: fileName) else {
            return nil
        }
        let descriptor = FetchDescriptor<SavedVideoItem>(
            predicate: #Predicate { $0.localFileName == fileName }
        )
        let alreadySaved = ((try? modelContext.fetch(descriptor))?.isEmpty == false)
        if !alreadySaved {
            let saved = SavedVideoItem(
                title: "وكيل 2.5D: \(String(run.goal.prefix(24)))",
                prompt: run.goal,
                engine: run.model,
                motion: "agent-25d",
                localFileName: fileName,
                durationSec: 2.0
            )
            modelContext.insert(saved)
            do { try modelContext.save() } catch { session.statusBanner = "تعذّر حفظ التعديلات. \(error.localizedDescription)" }
        }
        return localURL
    }

    // MARK: - Cards

    private var disconnectedNotice: some View {
        HStack(spacing: 10) {
            Image(systemName: "bolt.slash.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("غير متصل بجلسة GPU")
                    .font(.subheadline.weight(.semibold))
                Text("اتصل من تبويب الجلسة لتشغيل فريق الوكلاء ومصنع التطبيقات وأدوات GitHub.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding()
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
    }

    private var configurationCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("إعداد الفريق والأدوات")
                .font(.headline)

            Picker("وضع التشغيل", selection: $mode) {
                ForEach(AgentModeType.allCases) { item in
                    Text(item.arabicTitle).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .disabled(isolatedDevelopment)

            Toggle("تطوير ColabDeck في نسخة معزولة", isOn: $isolatedDevelopment)
                .disabled(isRunning)
            if isolatedDevelopment {
                Text("يحتاج موافقات للتعديلات. لا Build أو رفع تلقائي.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if mode == .orchestrator && !isolatedDevelopment {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("الوكلاء المتخصصون (\(selectedAgentIDs.isEmpty ? "تلقائي" : "\(selectedAgentIDs.count)/16"))")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Button("اختيار") { showSpecialistsSheet = true }
                            .font(.caption.weight(.semibold))
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            presetTeamButton("IPA/APK + GitHub", agents: ["project_manager", "coding_agent", "qa_agent"], tools: ["list_files", "search_files", "read_file", "patch_file", "write_file", "repo_map", "scaffold_app", "verify_app_project", "inspect_mobile_artifact", "generate_app_icon", "build_ui_preview", "git_status_diff", "git_branch_commit", "git_clone", "git_push", "github_api"])
                            presetTeamButton("إنتاج فيديو 3D", agents: ["script_writer", "scene_planner", "character_designer", "video_director", "qa_agent"], tools: ["write_file", "read_file", "generate_video_25d"])
                            presetTeamButton("بحث + يوتيوب", agents: ["research_agent", "youtube_agent", "browser_agent", "qa_agent"], tools: ["wiki_search", "fetch_url", "browser_edit", "write_file"])
                            presetTeamButton("صور وصوت", agents: ["character_designer","audio_production_agent"], tools: ["generate_image","transcribe_audio","studio_result"])
                            presetTeamButton("مراجعة ملفات", agents: ["coding_agent","qa_agent"], tools: ["file_outline","compare_files","create_zip"])
                            presetTeamButton("تلقائي", agents: [], tools: nil)
                        }
                    }
                }
            }

            HStack {
                Text("النموذج")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker(
                    "النموذج",
                    selection: Binding(
                        get: { effectiveModel },
                        set: { selectedModel = $0 }
                    )
                ) {
                    if effectiveModel.isEmpty { Text("اختر نموذجًا").tag("") }
                    ForEach(availableModels, id: \.self) { model in
                        Text(model.replacingOccurrences(of: "gemini:", with: "Google · ")).tag(model)
                    }
                }
                .pickerStyle(.menu)
            }

            if effectiveModel.hasPrefix("gemini:") {
                Text("تُرسل المهمة إلى خادم الأدوات المتصل. تُراجع كل مرحلة قبل إرسالها إلى Google من الهاتف. قد تُحتسب رسوم لكل طلب. المفتاح لا يغادر الهاتف إلا إلى Google.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            TextField("مجلد المشروع / المستودع (اختياري)", text: $repoSubdir)
                .font(.caption)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .environment(\.layoutDirection, .leftToRight)
                .textFieldStyle(.roundedBorder)

            Stepper("ميزانية التوكنز: \(tokenBudget)", value: $tokenBudget, in: 8000...1000000, step: 8000)
                .font(.subheadline)
            if !effectiveModel.hasPrefix("gemini:") {
                Picker("Gemini اختياري عند تعذر المحلي", selection: $fallbackModel) {
                    Text("بدون تحويل").tag("")
                    ForEach(availableModels.filter { $0.hasPrefix("gemini:") }, id: \.self) { Text($0).tag($0) }
                }
                Text("كل طلب Gemini يحتاج موافقتك وقد يستهلك رصيدًا.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("نمط التنفيذ", selection: $executionMode) {
                ForEach(AgentExecutionMode.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .onChange(of: executionMode) { _, mode in
                if let steps = mode.steps { maxSteps = steps }
            }
            Stepper("الحد الأقصى للخطوات: \(maxSteps)", value: $maxSteps, in: 1...80)
                .font(.subheadline).disabled(executionMode != .custom)
            Stepper("ميزانية الوقت: \(timeBudgetMinutes) دقيقة", value: $timeBudgetMinutes, in: 5...120, step: 5)
                .font(.subheadline)

            Stepper("دفعات الاستكمال التلقائي: +\(autoContinueBatches) (المجموع \(maxSteps * (1 + autoContinueBatches)) خطوة)", value: $autoContinueBatches, in: 0...3)
                .font(.subheadline)

            Divider()

            HStack {
                Text("المهارات النشطة (\(enabledSkillIDs.count))")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("إدارة") {
                    showSkillsSheet = true
                }
                .font(.caption.weight(.semibold))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    let activeList = session.skills.filter { enabledSkillIDs.contains($0.id) }
                    if activeList.isEmpty {
                        ForEach(Array(enabledSkillIDs).sorted(), id: \.self) { id in
                            skillChip(title: id)
                        }
                        if enabledSkillIDs.isEmpty {
                            Text("بدون مهارات مفعّلة")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach(activeList) { skill in
                            skillChip(title: skill.name)
                        }
                    }
                }
            }

            Divider()

            Text("الأدوات المسموحة للوكيل (\(enabledToolIDs.count))")
                .font(.subheadline.weight(.semibold))

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(AgentToolOption.all) { tool in
                    let isOn = enabledToolIDs.contains(tool.id)
                    Button {
                        if isOn {
                            enabledToolIDs.remove(tool.id)
                        } else {
                            enabledToolIDs.insert(tool.id)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: tool.icon)
                                .font(.caption)
                            Text(tool.arabicTitle)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            if tool.requiresApproval {
                                Image(systemName: "shield.fill")
                                    .font(.caption2)
                                    .foregroundStyle(isOn ? .orange : .secondary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            isOn ? Color.cyan.opacity(0.18) : Color(.tertiarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(isOn ? Color.cyan.opacity(0.55) : Color.clear, lineWidth: 1)
                        )
                        .foregroundStyle(isOn ? .cyan : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if needsGitHubToken && session.githubToken.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "key.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text("لاستنساخ/رفع/فحص GitHub أضف GitHub Token من إعدادات تبويب الاتصال (Keychain).")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            Toggle("قواعد ECC التلقائية", isOn: $autoECCGuardrails)
            if mode == .team && autoECCGuardrails {
                Text("يلزم فحص الملفات والموافقة على التعديل والتحقق من النتيجة.").font(.caption).foregroundStyle(.secondary)
            }
            Toggle(isOn: Binding(get: { requireApproval || (mode == .team) || effectiveModel.hasPrefix("gemini:") || enabledToolIDs.contains("browser_edit") },
                                 set: { requireApproval = $0 })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("طلب موافقة قبل التنفيذ")
                        .font(.subheadline.weight(.medium))
                    Text("تتطلب طلبات الشبكة وGitHub والرفع موافقة دائمًا. في وضع Gemini تُراجع البيانات قبل كل طلب.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled((mode == .team) || effectiveModel.hasPrefix("gemini:") || enabledToolIDs.contains("browser_edit"))
            .tint(Color(red: 0.05, green: 0.52, blue: 0.45))

            Toggle(isOn: Binding(
                get: { sandboxAutoApprove && !effectiveModel.hasPrefix("gemini:") && !enabledToolIDs.contains("browser_edit") },
                set: { sandboxAutoApprove = $0 }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("تنفيذ تلقائي داخل مجلد المشروع (مع Snapshot)")
                        .font(.subheadline.weight(.medium))
                    Text("يسمح بتعديل الملفات وإنشاء الهياكل تلقائيًا مع حفظ نقطة رجوع قبل التعديل. يظل git push وrun_command وGitHub API وGemini يتطلبون موافقة دائمًا.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(effectiveModel.hasPrefix("gemini:") || enabledToolIDs.contains("browser_edit"))
            .tint(.cyan)
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func presetTeamButton(_ label: String, agents: [String], tools: [String]?) -> some View {
        let isSelected = selectedAgentIDs == agents
        return Button {
            selectedAgentIDs = agents
            if let tools {
                enabledToolIDs.formUnion(tools)
            }
        } label: {
            Text(label)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isSelected ? Color.cyan.opacity(0.24) : Color(.tertiarySystemGroupedBackground), in: Capsule())
                .foregroundStyle(isSelected ? .cyan : .primary)
        }
        .buttonStyle(.plain)
    }

    private func skillChip(title: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "sparkles")
                .font(.caption2)
            Text(title)
                .font(.caption.weight(.medium))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.purple.opacity(0.16), in: Capsule())
        .foregroundStyle(.purple)
    }

    private var goalInputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("إيه المهمة اللي نبدأ بيها؟")
                .font(.headline)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    starterChip(label: "بناء تطبيق IPA/APK", text: "أنشئ مشروع تطبيق iOS IPA وAndroid APK داخل مجلد mobile_app باستخدام scaffold_app ثم افحصه بـ verify_app_project وجهّز فرع Git محلي.")
                    starterChip(label: "تعديل مشروع GitHub", text: "افحص ملفات المشروع عبر search_files وgit_status_diff، ثم نفّذ التعديل المطلوب بدقة عبر patch_file وتحقّق بـ verify_app_project قبل عمل Commit.")
                    starterChip(label: "مشهد 2.5D سينمائي", text: "حوّل فكرة واحة صحراوية وقت الغروب إلى مشهد فيديو 2.5D سينمائي")
                    starterChip(label: "تلخيص صفحة ويب", text: "ابحث ولخّص أبرز النقاط بالعربية من صفحة https://example.com")
                }
            }

            ZStack(alignment: .topLeading) {
                if goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("اكتب هدفاً واضحاً لفريق الوكلاء...")
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 12)
                }
                TextEditor(text: $goal)
                    .frame(minHeight: 96)
                    .scrollContentBackground(.hidden)
                    .padding(4)
            }
            .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))

            HStack(spacing: 8) {
                Button {
                    Task { await startAgentRun() }
                } label: {
                    HStack {
                        if isRunning {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                            Text("جارٍ التنفيذ...")
                        } else {
                            Image(systemName: "play.fill")
                            Text("تشغيل الوكيل")
                        }
                    }
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.05, green: 0.52, blue: 0.45))
                .disabled(effectiveModel.isEmpty || isRunning || session.connectedNodeCount == 0 || goal.trimmingCharacters(in: .whitespacesAndNewlines).count < 2)

                if isRunning {
                    Button {
                        Task { await pauseActiveRun() }
                    } label: {
                        Image(systemName: "pause.fill")
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                    .accessibilityLabel("إيقاف مؤقت")

                    Button {
                        Task { await cancelActiveRun() }
                    } label: {
                        Image(systemName: "stop.fill")
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .accessibilityLabel("إلغاء الوكيل")
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func starterChip(label: String, text: String) -> some View {
        Button {
            goal = text
        } label: {
            Text(label)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func approvalCard(runID: String, pending: AgentPendingAction) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill")
                    .foregroundStyle(.orange)
                Text("بانتظار موافقتك قبل التنفيذ")
                    .font(.headline)
                    .foregroundStyle(.orange)
                Spacer()
                Text(pending.tool)
                    .font(.caption2.monospaced().weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.2), in: Capsule())
                    .foregroundStyle(.orange)
            }

            Text(pending.summary)
                .font(.subheadline)

            if let args = pending.args, !args.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(args.keys.sorted(), id: \.self) { key in
                        Text("\(key): \(args[key] ?? "")")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
            }

            TextField("ملاحظة اختيارية للوكيل (مثلاً: سبب الرفض)", text: $approvalNote)
                .font(.caption)
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 10) {
                Button {
                    if pending.tool == "browser_edit" {
                        editProposal = BrowserProposal(runID: runID, pending: pending)
                        if editProposal == nil { errorMessage = "رابط التعديل غير صالح." }
                    } else {
                        Task { await respondToApproval(runID: runID, approved: true, expected: pending.actionID) }
                    }
                } label: {
                    Label(pending.tool == "gemini_request" ? "إرسال إلى Google" : pending.tool == "browser_edit" ? "مراجعة الصفحة" : "موافقة وتنفيذ", systemImage: "checkmark.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .disabled(approvalBusy)

                Button(role: .destructive) {
                    Task { await respondToApproval(runID: runID, approved: false, expected: pending.actionID) }
                } label: {
                    Label("رفض", systemImage: "xmark.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .disabled(approvalBusy)
            }
        }
        .padding()
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.orange.opacity(0.6), lineWidth: 1.5)
        )
    }

    private func runTimelineCard(_ run: AgentRunResponse) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("سير العمل (\(run.steps.count) خطوات)")
                        .font(.headline)
                    if let active = run.activeAgent,
                       let spec = specialists.first(where: { $0.id == active }),
                       run.status == "running" {
                        Text("الوكيل النشط: \(spec.name)")
                            .font(.caption2)
                            .foregroundStyle(.cyan)
                    }
                    if let nodeName = activeRunNodeName, session.connectedNodeCount > 1 {
                        Text("يعمل على: \(nodeName)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                statusBadge(run.status)
            }

            if let client = activeRunClient {
                DeckTerminalButton(run: run, client: client)
            }
            AgentRunProgressView(run: run)
            if run.mode == "develop" {
                DevelopmentProgress(run: run, client: activeRunClient, instruction: $nextDevelopmentInstruction)
                    .id(run.runID)
            }
            if let usage = run.contextUsage { AgentContextUsageView(usage: usage) }
            if let budget = run.tokenBudget, let used = run.tokensUsed {
                VStack(alignment: .leading, spacing: 4) {
                    Text("التوكنز: \(used) / \(budget)").font(.caption.monospacedDigit())
                    ProgressView(value: Double(min(used, budget)), total: Double(max(1, budget)))
                    if (run.tokenEstimatedCalls ?? 0) > 0 {
                        Text("يشمل حجوزات تقديرية لطلبات بدون قياس مؤكد.").font(.caption2).foregroundStyle(.secondary)
                    }
                    if let model = run.lastInferenceModel { Text(model).font(.caption2).textSelection(.enabled) }
                }
            }
            if !isRunning && ["queued", "running", "awaiting_approval"].contains(run.status) {
                Button("إعادة الاتصال بالمهمة") { Task { await reconnectRun(run) } }
                    .buttonStyle(.bordered)
            }
            if run.status == "paused" && (run.canResume ?? true) {
                Button {
                    Task { await resumeRun(run.runID) }
                } label: {
                    Label("استكمال التنفيذ (Resume)", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
                if let budget = run.tokenBudget, budget < 1000000 {
                    Button("زيادة الميزانية واستكمال (+32k بحد أقصى)") {
                        Task { await resumeRun(run.runID, addTokens: min(32000, 1000000 - budget)) }
                    }.buttonStyle(.bordered).disabled(isRunning)
                }
            } else if (run.status == "failed" || run.status == "cancelled") && (run.canRetry ?? true) {
                Button {
                    Task { await retryRun(run.runID) }
                } label: {
                    Label("إعادة المحاولة (Retry)", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.orange)
            }

            ForEach(run.steps) { step in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: step.roleIcon)
                            .foregroundStyle(roleColor(step.role))
                        Text(step.arabicRole)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(roleColor(step.role))
                        if let tool = step.tool {
                            Text(tool)
                                .font(.caption2.monospaced())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.cyan.opacity(0.16), in: Capsule())
                                .foregroundStyle(.cyan)
                        }
                        Spacer()
                        if let ms = step.durationMS, ms > 0 {
                            Text("\(ms)ms")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text(step.message)
                        .font(.footnote)
                        .textSelection(.enabled)

                    if let output = step.output, !output.isEmpty {
                        DisclosureGroup(
                            isExpanded: Binding(
                                get: { expandedSteps.contains(step.id) },
                                set: { isOpen in
                                    if isOpen { expandedSteps.insert(step.id) } else { expandedSteps.remove(step.id) }
                                }
                            )
                        ) {
                            Text(output)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                                .textSelection(.enabled)
                                .environment(\.layoutDirection, .leftToRight)
                        } label: {
                            Text("مخرجات الأداة")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(10)
                .background(Color(.tertiarySystemGroupedBackground).opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
            }

            if let finalAnswer = run.finalAnswer, !finalAnswer.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("النتيجة النهائية", systemImage: "checkmark.seal.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.green)
                    Text(finalAnswer)
                        .font(.footnote)
                        .textSelection(.enabled)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            }

            if let mediaURL = runMediaURL {
                VideoPlayerCard(
                    title: "فيديو 2.5D من الوكيل",
                    subtitle: run.model,
                    fileURL: mediaURL,
                    autoPlay: true
                )
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    // MARK: - Sheets

    private var specialistsSheet: some View {
        NavigationStack {
            List {
                Picker("التصنيف", selection: $specialistFilter) {
                    Text("الكل (16)").tag("all")
                    Text("أساسي").tag("core")
                    Text("هندسة").tag("engineering")
                    Text("فيديو").tag("video")
                    Text("ويب").tag("web")
                }
                .pickerStyle(.segmented)

                ForEach(specialists.filter { specialistFilter == "all" || $0.category == specialistFilter }) { spec in
                    let isOn = selectedAgentIDs.contains(spec.id)
                    Button {
                        if isOn {
                            selectedAgentIDs.removeAll { $0 == spec.id }
                        } else {
                            selectedAgentIDs.append(spec.id)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: spec.icon)
                                .foregroundStyle(isOn ? .cyan : .secondary)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(spec.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(spec.description)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if isOn {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.cyan)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("فريق الوكلاء المتخصصين")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("تلقائي") { selectedAgentIDs = [] }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("تم") { showSpecialistsSheet = false }
                }
            }
        }
    }

    private var runsHistorySheet: some View {
        NavigationStack {
            List {
                if loadingHistory { ProgressView() }
                if !historyNotice.isEmpty { Text(historyNotice).foregroundStyle(.orange) }
                if historyItems.isEmpty && !loadingHistory {
                    Text("لا توجد مهام سابقة بعد.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(historyItems) { item in
                        Button {
                            guard let api = session.ownerClient(item.run.workspaceID, legacy: item.client) else {
                                historyNotice = session.workspaceNotice(item.run.workspaceID)
                                return
                            }
                            pollTask?.cancel()
                            pollTask = nil
                            currentRun = item.run
                            activeRunClient = api
                            activeRunNodeName = item.source
                            isRunning = false
                            showRunsHistorySheet = false
                            Task { await reconnectRun(item.run) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.source).font(.caption.bold()).foregroundStyle(.secondary)
                                    Text(item.run.goal)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text("\(item.run.steps.count) خطوات • \(item.run.mode)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                statusBadge(item.run.status)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("سجل مهام الوكلاء")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("إغلاق") { showRunsHistorySheet = false }
                }
            }
        }
    }

    private func roleColor(_ role: String) -> Color {
        switch role {
        case "planner", "project_manager": return .purple
        case "reviewer", "qa_agent": return .green
        case "coding_agent": return .blue
        default: return .cyan
        }
    }

    private func statusBadge(_ status: String) -> some View {
        let info: (String, Color) = {
            switch status {
            case "queued": return ("في الانتظار", .secondary)
            case "running": return ("يعمل", .cyan)
            case "awaiting_approval": return ("ينتظر موافقة", .orange)
            case "paused": return ("متوقف مؤقتًا", .orange)
            case "completed": return ("مكتمل", .green)
            case "cancelled": return ("ملغي", .orange)
            case "failed": return ("فشل", .red)
            default: return (status, .secondary)
            }
        }()
        return Text(info.0)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(info.1.opacity(0.18), in: Capsule())
            .foregroundStyle(info.1)
    }

    // MARK: - Lifecycle Actions

    private func startAgentRun() async {
        let modelToUse = effectiveModel
        let routed = session.client(for: .agent, preferredModel: modelToUse)
        guard let api = routed?.client ?? session.client else {
            errorMessage = "اتصل بجلسة GPU أولاً."
            return
        }
        if isolatedDevelopment && (!api.permitsDevelopmentToken || session.githubToken.isEmpty) {
            errorMessage = "يلزم اتصال آمن ومفتاح GitHub لتطوير المستودع."
            return
        }
        activeRunClient = api
        activeRunNodeName = routed?.nodeName
        pollTask?.cancel()
        errorMessage = nil
        runMediaURL = nil
        approvalNote = ""
        notifiedApprovalKey = nil
        isRunning = true

        let cleanGoal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !modelToUse.isEmpty else { isRunning = false; return }
        do {
            let started = try await api.startAgentRun(
                requestScope: "agent." + session.startScope(for: api),
                goal: cleanGoal,
                model: modelToUse,
                mode: mode,
                enabledSkills: Array(enabledSkillIDs).sorted(),
                enabledTools: Array(enabledToolIDs).sorted(),
                requireApproval: isolatedDevelopment || requireApproval,
                githubToken: needsGitHubToken ? session.githubToken : nil,
                maxSteps: maxSteps,
                selectedAgents: mode == .orchestrator ? selectedAgentIDs : [],
                repoSubdir: isolatedDevelopment ? nil : repoSubdir.trimmingCharacters(in: .whitespacesAndNewlines),
                development: isolatedDevelopment,
                autoECCGuardrails: autoECCGuardrails,
                autoContinueBatches: autoContinueBatches,
                sandboxAutoApprove: !isolatedDevelopment && sandboxAutoApprove && !modelToUse.hasPrefix("gemini:") && !enabledToolIDs.contains("browser_edit"),
                tokenBudget: tokenBudget,
                fallbackModel: !modelToUse.hasPrefix("gemini:") && availableModels.contains(fallbackModel) ? fallbackModel : nil,
                executionMode: executionMode, timeBudgetSeconds: timeBudgetMinutes * 60
            )
            currentRun = started
            pollTask = Task {
                await pollRunLoop(runID: started.runID, api: api)
            }
        } catch {
            isRunning = false
            errorMessage = error.localizedDescription
        }
    }

    private func pauseActiveRun() async {
        guard let runID = currentRun?.runID, let api = session.ownerClient(currentRun?.workspaceID, legacy: activeRunClient) else { return }
        do { try await api.pauseAgentRun(runID: runID) }
        catch { errorMessage = error.localizedDescription; return }
        session.statusBanner = "تم طلب الإيقاف المؤقت — سيتم حفظ نقطة الاستكمال."
        if let refreshed = try? await api.pollAgentRun(runID: runID) {
            currentRun = refreshed
            if refreshed.status == "paused" {
                pollTask?.cancel()
                pollTask = nil
                isRunning = false
            }
        }
    }

    private func consumeRunHandoff() async {
        guard !handoffBusy, !runHandoff.isEmpty else { return }
        handoffBusy = true
        defer { handoffBusy = false }
        let raw = runHandoff
        guard let data = raw.data(using: .utf8),
              let handoff = try? JSONDecoder().decode(AgentRunHandoff.self, from: data) else {
            runHandoff = ""
            return
        }
        let api = session.ownerClient(handoff.workspaceID, legacy: session.client?.baseURLString == handoff.host ? session.client :
                session.poolNodes.first(where: { $0.isEnabled && ColabAPIClient.normalizeBaseURL($0.baseURL) == handoff.host })
                    .flatMap { session.nodeClient(for: $0) })
        guard let api else {
            errorMessage = "أعد الاتصال بالخادم الأصلي لفتح المهمة."
            return
        }
        do {
            let run = try await api.pollAgentRun(runID: handoff.runID)
            guard runHandoff == raw, run.runID == handoff.runID,
                  handoff.workspaceID == nil || handoff.workspaceID == run.workspaceID else { return }
            pollTask?.cancel()
            pollTask = nil
            activeRunClient = api
            activeRunNodeName = api.baseURLString
            currentRun = run
            runMediaURL = nil
            nextDevelopmentInstruction = ""
            errorMessage = nil
            isRunning = ["queued", "running", "awaiting_approval"].contains(run.status)
            runHandoff = ""
            if isRunning { pollTask = Task { await pollRunLoop(runID: run.runID, api: api) } }
        } catch { errorMessage = error.localizedDescription }
    }

    private func reconnectRun(_ run: AgentRunResponse) async {
        let api = session.ownerClient(run.workspaceID, legacy: activeRunClient)
        guard let api else { errorMessage = "اتصل بمساحة العمل الأصلية أولًا."; return }
        do {
            let refreshed = try await api.pollAgentRun(runID: run.runID)
            guard currentRun?.runID == run.runID, currentRun?.workspaceID == run.workspaceID else { return }
            guard run.workspaceID == nil || refreshed.workspaceID == run.workspaceID else {
                throw URLError(.cannotParseResponse)
            }
            activeRunClient = api
            currentRun = refreshed
            errorMessage = nil
            if ["queued", "running", "awaiting_approval"].contains(refreshed.status) {
                isRunning = true
                pollTask?.cancel()
                pollTask = Task { await pollRunLoop(runID: refreshed.runID, api: api) }
            } else { isRunning = false }
        } catch { errorMessage = error.localizedDescription; isRunning = false }
    }

    private func resumeRun(_ runID: String, addTokens: Int = 0) async {
        guard let run = currentRun, run.runID == runID,
              let api = session.ownerClient(run.workspaceID, legacy: activeRunClient) else {
            errorMessage = "اتصل بمساحة العمل الأصلية أولًا."
            return
        }
        errorMessage = nil
        isRunning = true
        do {
            let checked = try await api.pollAgentRun(runID: runID)
            guard run.workspaceID == nil || checked.workspaceID == run.workspaceID else { throw URLError(.cannotParseResponse) }
            activeRunClient = api
            let resumed = try await api.resumeAgentRun(
                runID: runID,
                githubToken: run.mode == "develop" ? (api.permitsDevelopmentToken ? session.githubToken : nil) : (needsGitHubToken ? session.githubToken : nil),
                instruction: run.mode == "develop" && !nextDevelopmentInstruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nextDevelopmentInstruction : nil,
                addTokens: addTokens
            )
            currentRun = resumed
            nextDevelopmentInstruction = ""
            pollTask?.cancel()
            pollTask = Task { await pollRunLoop(runID: resumed.runID, api: api) }
        } catch {
            isRunning = false
            errorMessage = error.localizedDescription
        }
    }

    private func retryRun(_ runID: String) async {
        guard let run = currentRun, run.runID == runID,
              let api = session.ownerClient(run.workspaceID, legacy: activeRunClient) else { return }
        errorMessage = nil
        isRunning = true
        do {
            let checked = try await api.pollAgentRun(runID: runID)
            guard run.workspaceID == nil || checked.workspaceID == run.workspaceID else { throw URLError(.cannotParseResponse) }
            let retried = try await api.retryAgentRun(
                runID: runID,
                githubToken: run.mode == "develop" ? (api.permitsDevelopmentToken ? session.githubToken : nil) : (needsGitHubToken ? session.githubToken : nil)
            )
            currentRun = retried
            pollTask?.cancel()
            pollTask = Task { await pollRunLoop(runID: retried.runID, api: api) }
        } catch {
            isRunning = false
            errorMessage = error.localizedDescription
        }
    }

    private func cancelActiveRun() async {
        let runID = currentRun?.runID
        pollTask?.cancel()
        pollTask = nil
        isRunning = false
        if let runID = runID, let api = session.ownerClient(currentRun?.workspaceID, legacy: activeRunClient) {
            do { try await api.cancelAgentRun(runID: runID) }
            catch { errorMessage = error.localizedDescription; return }
            if let refreshed = try? await api.pollAgentRun(runID: runID) {
                currentRun = refreshed
            }
            session.statusBanner = "تم إلغاء تشغيل الوكيل."
        }
    }

    private func pollRunLoop(runID: String, api: ColabAPIClient) async {
        let bgID = session.backgroundService.beginTemporaryTask(name: "agent-\(runID)")
        defer {
            session.backgroundService.endTemporaryTask(bgID)
            if !Task.isCancelled {
                pollTask = nil
            }
        }

        var consecutiveErrors = 0
        while !Task.isCancelled {
            do {
                let updated = try await api.pollAgentRun(runID: runID, previous: currentRun)
                guard !Task.isCancelled, currentRun?.runID == runID, updated.runID == runID else { return }
                if let identity = currentRun?.workspaceID, updated.workspaceID != identity {
                    throw URLError(.cannotParseResponse)
                }
                consecutiveErrors = 0
                currentRun = updated

                if updated.status == "awaiting_approval", let pending = updated.pendingAction {
                    let key = "\(updated.runID):\(pending.tool):\(pending.actionID ?? pending.summary)"
                    if notifiedApprovalKey != key {
                        notifiedApprovalKey = key
                        if session.notificationsEnabled && !session.hasPush(api) {
                            session.notifications.notify(
                                title: "⏳ الوكيل ينتظر موافقتك",
                                body: "راجع الطلب داخل التطبيق."
                            )
                        }
                    }
                }

                if updated.status == "completed" || updated.status == "failed" || updated.status == "cancelled" || updated.status == "paused" {
                    if let mediaPath = updated.mediaURL,
                       let mediaID = updated.mediaID,
                       runMediaURL == nil {
                        if let localURL = await downloadAndPersistAgentMedia(run: updated, mediaPath: mediaPath, mediaID: mediaID, api: api) {
                            runMediaURL = localURL
                        }
                    }
                    isRunning = false
                    if session.notificationsEnabled && !session.hasPush(api) && updated.status != "cancelled" && updated.status != "paused" {
                        session.notifications.notify(
                            title: updated.status == "completed" ? "✅ اكتملت مهمة الوكيل" : "❌ فشلت مهمة الوكيل",
                            body: "افتح التطبيق لمراجعة النتيجة."
                        )
                    }
                    return
                }
            } catch {
                consecutiveErrors += 1
                if consecutiveErrors >= 10 {
                    isRunning = false
                    errorMessage = "توقفت متابعة الوكيل بسبب انقطاع الاتصال."
                    return
                }
            }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
        }
    }

    private func respondToApproval(runID: String, approved: Bool, expected: String?) async {
        guard let api = session.ownerClient(currentRun?.workspaceID, legacy: activeRunClient), !approvalBusy, let run = currentRun, run.runID == runID,
              let pending = run.pendingAction, pending.actionID == expected else { return }
        approvalBusy = true
        defer { approvalBusy = false }
        var note = approvalNote.trimmingCharacters(in: .whitespacesAndNewlines)
        var usageTokens: Int?
        do {
            if approved && pending.tool == "gemini_request" {
                guard expected != nil, let name = pending.args?["model"],
                      [run.model, run.fallbackModel ?? ""].contains("gemini:" + name),
                      availableModels.contains("gemini:" + name), let key = KeychainHelper.load(account: GeminiClient.account),
                      let payload = pending.args?["messages"] else { throw GeminiClient.Failure("راجع إعدادات Gemini.") }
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
            guard currentRun?.pendingAction?.actionID == expected, currentRun?.runID == runID, (session.ownerClient(currentRun?.workspaceID, legacy: activeRunClient)) === api else { return }
            try await api.approveAgentAction(runID: runID, approved: approved, note: note, actionID: expected, usageTokens: usageTokens)
            approvalNote = ""
            if let cur = currentRun, cur.runID == runID, cur.pendingAction?.actionID == expected {
                currentRun = cur.clearingPendingAction()
            }
            session.statusBanner = approved ? "تمت الموافقة والمتابعة." : "تم رفض الإجراء."
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct WorkspaceFilesSheet: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.dismiss) private var dismiss

    @State private var files: [WorkspaceFileItem] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var archiveURL: URL?
    @State private var selectedFile: WorkspaceFileContentResponse?

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage = errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if let archiveURL {
                    ShareLink(item: archiveURL) { Label("مشاركة الأرشيف", systemImage: "square.and.arrow.up") }
                }
                if files.isEmpty && !isLoading {
                    Text("مساحة العمل فارغة حالياً.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(files) { file in
                        Button {
                            Task { await openFile(path: file.path) }
                        } label: {
                            HStack {
                                Image(systemName: "doc.text.fill")
                                    .foregroundStyle(.cyan)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(file.path)
                                        .font(.subheadline.monospaced())
                                        .lineLimit(1)
                                    Text("\(file.sizeBytes) بايت")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                    }
                }
            }
            .navigationTitle("ملفات مساحة العمل")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await loadFiles() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("تحديث الملفات")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("تم") { dismiss() }
                }
            }
            .sheet(item: Binding(
                get: { selectedFile.map { FilePreviewWrapper(data: $0) } },
                set: { if $0 == nil { selectedFile = nil } }
            )) { wrapper in
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            if wrapper.data.truncated {
                                HStack(spacing: 6) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.caption2)
                                    Text("تم عرض أول 32 كيلوبايت فقط من الملف (مقصوص).")
                                        .font(.caption2)
                                }
                                .foregroundStyle(.orange)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                            }
                            Text(wrapper.data.content)
                                .font(.caption.monospaced())
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                        .padding()
                    }
                    .navigationTitle(wrapper.data.path)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("نسخ") {
                                UIPasteboard.general.string = wrapper.data.content
                                session.statusBanner = "تم نسخ محتوى الملف!"
                            }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("إغلاق") { selectedFile = nil }
                        }
                    }
                }
            }
            .task {
                await loadFiles()
            }
        }
    }

    private func loadFiles() async {
        guard let api = session.client else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            files = try await api.fetchWorkspaceFiles()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func openFile(path: String) async {
        guard let api = session.client else { return }
        do {
            archiveURL = nil
            if path.hasPrefix("sources_") && path.hasSuffix(".zip") {
                archiveURL = try await api.sourceArchive(path)
            } else {
                selectedFile = try await api.fetchWorkspaceFileContent(path: path)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct FilePreviewWrapper: Identifiable {
    let data: WorkspaceFileContentResponse
    var id: String { data.path }
}


struct AgentContextUsageView: View {
    let usage: AgentContextUsage

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let window = usage.windowTokens, window > 0 {
                Text("السياق التقديري: \(usage.inputEstimate) + \(usage.outputReserved) / \(window)")
                    .font(.caption.monospacedDigit())
                ProgressView(value: Double(min(window, max(0, usage.inputEstimate + usage.outputReserved))), total: Double(window))
                Text("مدخلات + مساحة محجوزة للرد").font(.caption2)
            } else {
                Text("السياق التقديري: \(usage.inputEstimate) رمز؛ الحد غير معروف")
                    .font(.caption.monospacedDigit())
            }
            if usage.compacted {
                Text("تم ضغط السياق مع الحفاظ على الهدف والتعليمات").font(.caption2)
            }
        }
        .foregroundStyle(.secondary)
    }
}
