import Foundation

struct SkillItem: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let description: String
    let instructions: String
    let recommendedTools: [String]
    let builtin: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case description
        case instructions
        case recommendedTools = "recommended_tools"
        case builtin
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        instructions = try c.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        recommendedTools = try c.decodeIfPresent([String].self, forKey: .recommendedTools) ?? []
        builtin = try c.decodeIfPresent(Bool.self, forKey: .builtin) ?? false
    }
}

struct SkillsListResponse: Codable {
    let skills: [SkillItem]
}

struct SingleSkillResponse: Codable {
    let skill: SkillItem
}

enum AgentExecutionMode: String, CaseIterable, Identifiable {
    case custom, quick, standard, deep
    case longRunning = "long_running"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .custom: return "مخصص"
        case .quick: return "مهمة سريعة"
        case .standard: return "مهمة عادية"
        case .deep: return "عمل عميق"
        case .longRunning: return "مشروع طويل"
        }
    }
    var steps: Int? {
        switch self {
        case .custom: return nil
        case .quick: return 6
        case .standard: return 16
        case .deep: return 40
        case .longRunning: return 80
        }
    }
}

enum AgentModeType: String, CaseIterable, Identifiable, Codable {
    case single = "single"
    case team = "team"
    case orchestrator = "orchestrator"

    var id: String { rawValue }

    var arabicTitle: String {
        switch self {
        case .single: return "وكيل واحد"
        case .team: return "فريق (مخطط + منفذ + مراجع)"
        case .orchestrator: return "منسّق (16 وكيل)"
        }
    }
}

struct SpecialistAgentItem: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let englishName: String
    let category: String
    let icon: String
    let description: String
    let defaultTools: [String]
    let instructions: String

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case englishName = "english_name"
        case category
        case icon
        case description
        case defaultTools = "default_tools"
        case instructions
    }

    static let fallbackRoster: [SpecialistAgentItem] = [
        SpecialistAgentItem(id: "general_assistant", name: "المساعد العام", englishName: "General Assistant", category: "core", icon: "person.crop.circle.fill", description: "تنسيق المهام العامة والإجابة وتلخيص الخطوات.", defaultTools: ["list_files", "read_file", "search_files", "fetch_url"], instructions: ""),
        SpecialistAgentItem(id: "research_agent", name: "وكيل البحث", englishName: "Research Agent", category: "web", icon: "magnifyingglass.circle.fill", description: "البحث وجمع الحقائق من صفحات الويب العامة.", defaultTools: ["fetch_url", "search_files", "write_file"], instructions: ""),
        SpecialistAgentItem(id: "coding_agent", name: "مهندس البرمجة والتطبيقات (IPA/APK)", englishName: "Coding & App Engineer", category: "engineering", icon: "chevron.left.forwardslash.chevron.right", description: "بناء وتعديل تطبيقات iOS IPA وAndroid APK بدقة مع GitHub Actions.", defaultTools: ["list_files", "search_files", "read_file", "patch_file", "write_file", "run_command", "scaffold_app", "verify_app_project", "git_status_diff", "git_branch_commit", "git_clone", "git_push", "github_api"], instructions: ""),
        SpecialistAgentItem(id: "browser_agent", name: "وكيل المتصفح", englishName: "Browser Agent", category: "web", icon: "safari.fill", description: "التنقل في المواقع وتجهيز التعديلات لمراجعة المستخدم.", defaultTools: ["fetch_url", "browser_edit"], instructions: ""),
        SpecialistAgentItem(id: "gpu_orchestrator", name: "وكيل إدارة GPU", englishName: "GPU Orchestrator", category: "core", icon: "cpu.fill", description: "إدارة كروت الشاشة والذاكرة ومنع أخطاء OOM.", defaultTools: ["run_command", "read_file"], instructions: ""),
        SpecialistAgentItem(id: "model_optimizer", name: "وكيل تحسين النماذج", englishName: "Model Optimization Agent", category: "core", icon: "slider.horizontal.3", description: "اختيار مستوى الضغط المناسب (FP16–INT4/Q4) وتحسين الأداء.", defaultTools: ["read_file", "fetch_url", "run_command"], instructions: ""),
        SpecialistAgentItem(id: "video_director", name: "مخرج الفيديو", englishName: "Video Director", category: "video", icon: "film.fill", description: "قيادة الرؤية البصرية والإخراج للمشاهد السينمائية.", defaultTools: ["generate_video_25d", "write_file", "read_file"], instructions: ""),
        SpecialistAgentItem(id: "script_writer", name: "كاتب السكريبت", englishName: "Script Writer", category: "video", icon: "doc.text.fill", description: "كتابة سكريبتات قصصية احترافية بالعربية والإنجليزية.", defaultTools: ["write_file", "read_file"], instructions: ""),
        SpecialistAgentItem(id: "scene_planner", name: "مخطط المشاهد", englishName: "Scene Planner", category: "video", icon: "rectangle.split.3x1.fill", description: "تقسيم السكريبت إلى مشاهد مع الكاميرا والإضاءة والـ Prompts.", defaultTools: ["write_file", "read_file"], instructions: ""),
        SpecialistAgentItem(id: "character_designer", name: "مصمم الشخصيات", englishName: "Character Designer", category: "video", icon: "person.2.fill", description: "تثبيت هوية الشخصيات والأسلوب البصري طوال الفيلم.", defaultTools: ["write_file", "read_file"], instructions: ""),
        SpecialistAgentItem(id: "video_generation_agent", name: "وكيل توليد الفيديو", englishName: "Video Generation Agent", category: "video", icon: "video.fill", description: "توليد مقاطع الفيديو 2.5D/3D عبر النماذج المتاحة.", defaultTools: ["generate_video_25d", "write_file"], instructions: ""),
        SpecialistAgentItem(id: "audio_production_agent", name: "وكيل الصوت", englishName: "Audio Production Agent", category: "video", icon: "waveform", description: "تخطيط التعليق الصوتي والمؤثرات ومزامنة الصوت.", defaultTools: ["write_file", "run_command"], instructions: ""),
        SpecialistAgentItem(id: "video_editor", name: "مونتير الفيديو", englishName: "Video Editor", category: "video", icon: "scissors", description: "تنظيم خط المشاهد الزمني والترجمة والتجميع بـ FFmpeg.", defaultTools: ["run_command", "read_file", "write_file"], instructions: ""),
        SpecialistAgentItem(id: "youtube_agent", name: "وكيل يوتيوب", englishName: "YouTube Agent", category: "web", icon: "play.rectangle.fill", description: "بحث أفكار وعناوين وأوصاف قنوات يوتيوب.", defaultTools: ["fetch_url", "browser_edit", "write_file"], instructions: ""),
        SpecialistAgentItem(id: "project_manager", name: "مدير المشاريع", englishName: "Project Manager", category: "engineering", icon: "list.bullet.clipboard.fill", description: "تقسيم الهدف لخطوات وتنسيق تسليم المهام بين الوكلاء.", defaultTools: ["list_files", "read_file", "search_files", "write_file", "git_status_diff"], instructions: ""),
        SpecialistAgentItem(id: "qa_agent", name: "وكيل ضمان الجودة", englishName: "Quality Assurance Agent", category: "engineering", icon: "checkmark.seal.fill", description: "فحص الكود والمشاريع والاختبارات وكشف الأخطاء قبل التسليم.", defaultTools: ["list_files", "search_files", "read_file", "verify_app_project", "git_status_diff", "run_command"], instructions: "")
    ]
}

struct SpecialistsListResponse: Codable {
    let agents: [SpecialistAgentItem]
}

enum ChatSupervisorMode: String, CaseIterable, Identifiable, Codable {
    case autoExecute = "auto"
    case suggest = "suggest"
    case off = "off"

    var id: String { rawValue }

    var arabicTitle: String {
        switch self {
        case .autoExecute: return "تلقائي"
        case .suggest: return "اقتراح"
        case .off: return "إيقاف"
        }
    }

    var systemImage: String {
        switch self {
        case .autoExecute: return "sparkles.rectangle.stack.fill"
        case .suggest: return "lightbulb.fill"
        case .off: return "pause.circle"
        }
    }
}

struct ChatRouteDecision: Codable, Equatable {
    let shouldDelegate: Bool
    let confidence: Double
    let intentCategory: String
    let reasonAR: String
    let primaryAgent: String
    let primaryAgentName: String
    let selectedAgents: [String]
    let recommendedTools: [String]
    let suggestedMode: String
    let suggestedAction: String
    let extractedURL: String?
    let refinedGoal: String
    let classifierSource: String

    enum CodingKeys: String, CodingKey {
        case shouldDelegate = "should_delegate"
        case confidence
        case intentCategory = "intent_category"
        case reasonAR = "reason_ar"
        case primaryAgent = "primary_agent"
        case primaryAgentName = "primary_agent_name"
        case selectedAgents = "selected_agents"
        case recommendedTools = "recommended_tools"
        case suggestedMode = "suggested_mode"
        case suggestedAction = "suggested_action"
        case extractedURL = "extracted_url"
        case refinedGoal = "refined_goal"
        case classifierSource = "classifier_source"
    }

    init(
        shouldDelegate: Bool,
        confidence: Double,
        intentCategory: String,
        reasonAR: String,
        primaryAgent: String,
        primaryAgentName: String,
        selectedAgents: [String],
        recommendedTools: [String],
        suggestedMode: String,
        suggestedAction: String,
        extractedURL: String?,
        refinedGoal: String,
        classifierSource: String
    ) {
        self.shouldDelegate = shouldDelegate
        self.confidence = confidence
        self.intentCategory = intentCategory
        self.reasonAR = reasonAR
        self.primaryAgent = primaryAgent
        self.primaryAgentName = primaryAgentName
        self.selectedAgents = selectedAgents
        self.recommendedTools = recommendedTools
        self.suggestedMode = suggestedMode
        self.suggestedAction = suggestedAction
        self.extractedURL = extractedURL
        self.refinedGoal = refinedGoal
        self.classifierSource = classifierSource
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shouldDelegate = try c.decodeIfPresent(Bool.self, forKey: .shouldDelegate) ?? false
        confidence = try c.decodeIfPresent(Double.self, forKey: .confidence) ?? 0.0
        intentCategory = try c.decodeIfPresent(String.self, forKey: .intentCategory) ?? "general_chat"
        reasonAR = try c.decodeIfPresent(String.self, forKey: .reasonAR) ?? ""
        primaryAgent = try c.decodeIfPresent(String.self, forKey: .primaryAgent) ?? "general_assistant"
        primaryAgentName = try c.decodeIfPresent(String.self, forKey: .primaryAgentName) ?? "المساعد العام"
        selectedAgents = try c.decodeIfPresent([String].self, forKey: .selectedAgents) ?? [primaryAgent]
        recommendedTools = try c.decodeIfPresent([String].self, forKey: .recommendedTools) ?? []
        suggestedMode = try c.decodeIfPresent(String.self, forKey: .suggestedMode) ?? "single"
        suggestedAction = try c.decodeIfPresent(String.self, forKey: .suggestedAction) ?? "chat"
        extractedURL = try c.decodeIfPresent(String.self, forKey: .extractedURL)
        refinedGoal = try c.decodeIfPresent(String.self, forKey: .refinedGoal) ?? ""
        classifierSource = try c.decodeIfPresent(String.self, forKey: .classifierSource) ?? "server"
    }
}

struct AgentLogEntry: Identifiable, Codable {
    let id: String
    let role: String
    let agentID: String?
    let agentName: String?
    let status: String?
    let durationMS: Int?
    let message: String
    let tool: String?
    let output: String?
    let timestamp: Double

    enum CodingKeys: String, CodingKey {
        case id
        case role
        case agentID = "agent_id"
        case agentName = "agent_name"
        case status
        case durationMS = "duration_ms"
        case message
        case tool
        case output
        case timestamp
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        role = try c.decode(String.self, forKey: .role)
        agentID = try c.decodeIfPresent(String.self, forKey: .agentID)
        agentName = try c.decodeIfPresent(String.self, forKey: .agentName)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        durationMS = try c.decodeIfPresent(Int.self, forKey: .durationMS)
        message = try c.decode(String.self, forKey: .message)
        tool = try c.decodeIfPresent(String.self, forKey: .tool)
        output = try c.decodeIfPresent(String.self, forKey: .output)
        timestamp = try c.decodeIfPresent(Double.self, forKey: .timestamp) ?? 0
    }

    var arabicRole: String {
        if let agentName, !agentName.isEmpty { return agentName }
        switch role {
        case "planner": return "المخطّط"
        case "reviewer": return "المراجع"
        default: return "المنفّذ"
        }
    }

    var roleIcon: String {
        if let agentID, let spec = SpecialistAgentItem.fallbackRoster.first(where: { $0.id == agentID }) {
            return spec.icon
        }
        switch role {
        case "planner": return "list.bullet.clipboard.fill"
        case "reviewer": return "checkmark.seal.fill"
        default: return "hammer.fill"
        }
    }
}

private struct AnyJSONDisplay: Decodable {
    let text: String

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) {
            text = s
        } else if let b = try? c.decode(Bool.self) {
            text = b ? "true" : "false"
        } else if let i = try? c.decode(Int.self) {
            text = String(i)
        } else if let d = try? c.decode(Double.self) {
            text = String(d)
        } else if let arr = try? c.decode([AnyJSONDisplay].self) {
            text = "[" + arr.map(\.text).joined(separator: ", ") + "]"
        } else if let dict = try? c.decode([String: AnyJSONDisplay].self) {
            let pairs = dict.keys.sorted().map { "\($0): \(dict[$0]?.text ?? "")" }
            text = "{" + pairs.joined(separator: ", ") + "}"
        } else if c.decodeNil() {
            text = "null"
        } else {
            text = ""
        }
    }
}

struct AgentPendingAction: Codable {
    let actionID: String?
    let tool: String
    let args: [String: String]?
    let summary: String

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        actionID = try c.decodeIfPresent(String.self, forKey: .actionID)
        tool = try c.decode(String.self, forKey: .tool)
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? tool
        if let rawArgs = try? c.decodeIfPresent([String: AnyJSONDisplay].self, forKey: .args) {
            args = rawArgs.mapValues(\.text)
        } else {
            args = nil
        }
    }

    enum CodingKeys: String, CodingKey {
        case actionID = "action_id"
        case tool
        case args
        case summary
    }
}

struct AgentContextUsage: Codable {
    let windowTokens: Int?
    let modelLimitReported: Int?
    let inputEstimate: Int
    let outputReserved: Int
    let originalMessages: Int
    let sentMessages: Int
    let compacted: Bool
    let estimated: Bool

    enum CodingKeys: String, CodingKey {
        case windowTokens = "window_tokens"
        case modelLimitReported = "model_limit_reported"
        case inputEstimate = "input_estimate"
        case outputReserved = "output_reserved"
        case originalMessages = "original_messages"
        case sentMessages = "sent_messages"
        case compacted, estimated
    }
}

struct AgentProgressTask: Identifiable, Codable {
    let id: Int
    let title: String
    let status: String
    let agent: String
    let repair: Bool
    let filesTouched: Int

    enum CodingKeys: String, CodingKey {
        case id, title, status, agent, repair
        case filesTouched = "files_touched"
    }
}

struct AgentRunProgress: Codable {
    let source: String
    let available: Bool
    let phase: String
    let operationCount: Int
    let batchSteps: Int?
    let activeTool: String?
    let recoveryRequired: Bool
    let reviewCompleted: Int?
    let reviewTotal: Int?
    let taskCompleted: Int?
    let taskTotal: Int?
    let tasks: [AgentProgressTask]
    let turn: Int?

    enum CodingKeys: String, CodingKey {
        case source, available, phase, tasks, turn
        case operationCount = "operation_count"
        case batchSteps = "batch_steps"
        case activeTool = "active_tool"
        case recoveryRequired = "recovery_required"
        case reviewCompleted = "review_completed"
        case reviewTotal = "review_total"
        case taskCompleted = "task_completed"
        case taskTotal = "task_total"
    }
}

// Identity only; no credentials or duplicate start request in the handoff.
struct AgentRunHandoff: Codable {
    static let storageKey = "deck.agent.runHandoff"
    let runID: String
    let workspaceID: String?
    let host: String
}

struct ACPActivity: Decodable {
    struct Message: Decodable {
        struct Params: Decodable {
            struct Update: Decodable {
                struct Content: Decodable { let text: String }
                let sessionUpdate: String?
                let toolCallId: String?
                let title: String?
                let status: String?
                let content: Content?
            }
            let sessionId: String
            let update: Update?
            let toolCall: Update?
        }
        let method: String
        let params: Params
    }
    let workspaceID: String?
    let cursor: String?
    let replay: Bool
    let messages: [Message]

    func merged(with previous: ACPActivity?, pendingID: String?) -> ACPActivity {
        guard !replay, let previous, previous.workspaceID == workspaceID else { return self }
        var seen = Set<String>()
        let combined = (previous.messages + messages).filter { message in
            let params = message.params
            if let call = params.toolCall {
                guard let id = call.toolCallId, id == pendingID else { return false }
                return seen.insert("approval." + id).inserted
            }
            if let id = params.update?.toolCallId { return seen.insert("step." + id).inserted }
            return params.update?.content != nil && seen.insert("final").inserted
        }
        return ACPActivity(workspaceID: workspaceID, cursor: cursor, replay: false, messages: combined)
    }
}

struct AgentRunEvent: Codable, Identifiable {
    let cursor: String
    let kind: String
    let status: String
    let count: Int
    var id: String { cursor }
}

struct AgentRunResponse: Identifiable, Codable {
    var eventCursor: String? = nil
    var events: [AgentRunEvent]? = nil
    let progress: AgentRunProgress?
    let contextUsage: AgentContextUsage?
    let runID: String
    let status: String
    let mode: String
    let goal: String
    let model: String
    let fallbackModel: String?
    let tokenBudget: Int?
    let tokensUsed: Int?
    let tokenEstimatedCalls: Int?
    let lastInferenceModel: String?
    let workspaceID: String?
    let selectedAgents: [String]?
    let activeAgent: String?
    let paused: Bool?
    let canResume: Bool?
    let canRetry: Bool?
    var steps: [AgentLogEntry]
    let pendingAction: AgentPendingAction?
    let finalAnswer: String?
    let mediaID: String?
    let mediaURL: String?
    let mimeType: String?
    let error: String?

    var id: String { runID }

    func clearingPendingAction() -> AgentRunResponse {
        AgentRunResponse(
            runID: runID,
            status: "running",
            mode: mode,
            goal: goal,
            model: model,
            fallbackModel: fallbackModel, tokenBudget: tokenBudget, tokensUsed: tokensUsed,
            tokenEstimatedCalls: tokenEstimatedCalls, contextUsage: contextUsage, progress: progress, lastInferenceModel: lastInferenceModel, workspaceID: workspaceID,
            selectedAgents: selectedAgents,
            activeAgent: activeAgent,
            paused: false,
            canResume: false,
            canRetry: false,
            steps: steps,
            pendingAction: nil,
            finalAnswer: finalAnswer,
            mediaID: mediaID,
            mediaURL: mediaURL,
            mimeType: mimeType,
            error: error
        )
    }

    init(
        runID: String,
        status: String,
        mode: String,
        goal: String,
        model: String,
        fallbackModel: String? = nil,
        tokenBudget: Int? = nil,
        tokensUsed: Int? = nil,
        tokenEstimatedCalls: Int? = nil,
        contextUsage: AgentContextUsage? = nil,
        progress: AgentRunProgress? = nil,
        lastInferenceModel: String? = nil,
        workspaceID: String? = nil,
        selectedAgents: [String]? = nil,
        activeAgent: String? = nil,
        paused: Bool? = nil,
        canResume: Bool? = nil,
        canRetry: Bool? = nil,
        steps: [AgentLogEntry],
        pendingAction: AgentPendingAction?,
        finalAnswer: String?,
        mediaID: String?,
        mediaURL: String?,
        mimeType: String?,
        error: String?
    ) {
        self.runID = runID
        self.status = status
        self.mode = mode
        self.goal = goal
        self.model = model
        self.fallbackModel = fallbackModel
        self.tokenBudget = tokenBudget
        self.tokensUsed = tokensUsed
        self.tokenEstimatedCalls = tokenEstimatedCalls
        self.contextUsage = contextUsage
        self.progress = progress
        self.lastInferenceModel = lastInferenceModel
        self.workspaceID = workspaceID
        self.selectedAgents = selectedAgents
        self.activeAgent = activeAgent
        self.paused = paused
        self.canResume = canResume
        self.canRetry = canRetry
        self.steps = steps
        self.pendingAction = pendingAction
        self.finalAnswer = finalAnswer
        self.mediaID = mediaID
        self.mediaURL = mediaURL
        self.mimeType = mimeType
        self.error = error
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        eventCursor = try c.decodeIfPresent(String.self, forKey: .eventCursor)
        events = try c.decodeIfPresent([AgentRunEvent].self, forKey: .events)
        runID = try c.decode(String.self, forKey: .runID)
        status = try c.decode(String.self, forKey: .status)
        mode = try c.decode(String.self, forKey: .mode)
        goal = try c.decode(String.self, forKey: .goal)
        model = try c.decode(String.self, forKey: .model)
        fallbackModel = try c.decodeIfPresent(String.self, forKey: .fallbackModel)
        tokenBudget = try c.decodeIfPresent(Int.self, forKey: .tokenBudget)
        tokensUsed = try c.decodeIfPresent(Int.self, forKey: .tokensUsed)
        tokenEstimatedCalls = try c.decodeIfPresent(Int.self, forKey: .tokenEstimatedCalls)
        contextUsage = try c.decodeIfPresent(AgentContextUsage.self, forKey: .contextUsage)
        progress = try? c.decodeIfPresent(AgentRunProgress.self, forKey: .progress)
        lastInferenceModel = try c.decodeIfPresent(String.self, forKey: .lastInferenceModel)
        workspaceID = try c.decodeIfPresent(String.self, forKey: .workspaceID)
        selectedAgents = try c.decodeIfPresent([String].self, forKey: .selectedAgents)
        activeAgent = try c.decodeIfPresent(String.self, forKey: .activeAgent)
        paused = try c.decodeIfPresent(Bool.self, forKey: .paused)
        canResume = try c.decodeIfPresent(Bool.self, forKey: .canResume)
        canRetry = try c.decodeIfPresent(Bool.self, forKey: .canRetry)
        steps = try c.decodeIfPresent([AgentLogEntry].self, forKey: .steps) ?? []
        pendingAction = try c.decodeIfPresent(AgentPendingAction.self, forKey: .pendingAction)
        finalAnswer = try c.decodeIfPresent(String.self, forKey: .finalAnswer)
        mediaID = try c.decodeIfPresent(String.self, forKey: .mediaID)
        mediaURL = try c.decodeIfPresent(String.self, forKey: .mediaURL)
        mimeType = try c.decodeIfPresent(String.self, forKey: .mimeType)
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }

    enum CodingKeys: String, CodingKey {
        case eventCursor = "event_cursor"
        case events
        case runID = "run_id"
        case status
        case mode
        case goal
        case model
        case fallbackModel = "fallback_model"
        case tokenBudget = "token_budget"
        case tokensUsed = "tokens_used"
        case tokenEstimatedCalls = "token_estimated_calls"
        case contextUsage = "context_usage"
        case progress
        case lastInferenceModel = "last_inference_model"
        case workspaceID = "workspace_id"
        case selectedAgents = "selected_agents"
        case activeAgent = "active_agent"
        case paused
        case canResume = "can_resume"
        case canRetry = "can_retry"
        case steps
        case pendingAction = "pending_action"
        case finalAnswer = "final_answer"
        case mediaID = "media_id"
        case mediaURL = "media_url"
        case mimeType = "mime_type"
        case error
    }
}

struct AgentRunsListResponse: Codable {
    let runs: [AgentRunResponse]
}

struct GitHubRepoItem: Codable, Identifiable, Hashable {
    let name: String
    let fullName: String
    let isPrivate: Bool
    let defaultBranch: String
    let cloneURL: String
    let htmlURL: String
    let description: String?

    var id: String { fullName }

    enum CodingKeys: String, CodingKey {
        case name
        case fullName = "full_name"
        case isPrivate = "private"
        case defaultBranch = "default_branch"
        case cloneURL = "clone_url"
        case htmlURL = "html_url"
        case description
    }
}

struct GitHubReposResponse: Codable {
    let repos: [GitHubRepoItem]
}

struct GitHubRunItem: Codable, Identifiable, Hashable {
    let id: Int
    let name: String
    let status: String
    let conclusion: String?
    let headBranch: String
    let htmlURL: String
    let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case status
        case conclusion
        case headBranch = "head_branch"
        case htmlURL = "html_url"
        case createdAt = "created_at"
    }
}

struct GitHubRunsResponse: Codable {
    let runs: [GitHubRunItem]
}

struct GitCloneResponse: Codable {
    let status: String
    let subdir: String
    let output: String
}

struct AppScaffoldResponse: Codable {
    let subdir: String
    let platform: String
    let template: String?
    let appName: String
    let bundleID: String
    let filesCreated: [String]
    let workflows: [String]
    let iconB64: String?
    let previewPath: String?
    let buildNote: String

    enum CodingKeys: String, CodingKey {
        case subdir
        case platform
        case template
        case appName = "app_name"
        case bundleID = "bundle_id"
        case filesCreated = "files_created"
        case workflows
        case iconB64 = "icon_b64"
        case previewPath = "preview_path"
        case buildNote = "build_note"
    }
}

struct AppVerifyResponse: Codable {
    let subdir: String
    let detectedPlatforms: [String]
    let checksPassed: Bool
    let issues: [String]
    let warnings: [String]
    let localToolchains: [String: Bool]
    let summary: String

    enum CodingKeys: String, CodingKey {
        case subdir
        case detectedPlatforms = "detected_platforms"
        case checksPassed = "checks_passed"
        case issues
        case warnings
        case localToolchains = "local_toolchains"
        case summary
    }
}

struct GitHubLogDiagnostic: Codable, Hashable {
    let file: String?
    let line: Int?
    let column: Int?
    let message: String?
}

struct GitHubFailedJobSummary: Codable, Identifiable, Hashable {
    let jobID: Int
    let name: String
    let conclusion: String
    let failedSteps: [String]
    let diagnostics: [GitHubLogDiagnostic]
    let logTail: String

    var id: Int { jobID }

    enum CodingKeys: String, CodingKey {
        case jobID = "job_id"
        case name
        case conclusion
        case failedSteps = "failed_steps"
        case diagnostics
        case logTail = "log_tail"
    }
}

struct GitHubRunLogsResponse: Codable {
    let owner: String
    let repo: String
    let runID: Int
    let failedJobs: [GitHubFailedJobSummary]
    let totalDiagnostics: Int
    let summary: String

    enum CodingKeys: String, CodingKey {
        case owner
        case repo
        case runID = "run_id"
        case failedJobs = "failed_jobs"
        case totalDiagnostics = "total_diagnostics"
        case summary
    }
}

struct AppInspectMetadata: Codable {
    let displayName: String?
    let bundleID: String?
    let version: String?
    let build: String?
    let minOSVersion: String?
    let permissions: [String]?
    let urlSchemes: [String]?
    let atsArbitraryLoads: Bool?
    let atsLocalNetworking: Bool?
    let hasCodeSignature: Bool?
    let hasMobileProvision: Bool?
    let hasManifest: Bool?
    let dexCount: Int?
    let hasResourcesArsc: Bool?
    let nativeABIs: [String]?
    let hasSignature: Bool?
    let secretHitFiles: [String]?
    let entryCount: Int?

    enum CodingKeys: String, CodingKey {
        case displayName = "display_name"
        case bundleID = "bundle_id"
        case version
        case build
        case minOSVersion = "min_os_version"
        case permissions
        case urlSchemes = "url_schemes"
        case atsArbitraryLoads = "ats_arbitrary_loads"
        case atsLocalNetworking = "ats_local_networking"
        case hasCodeSignature = "has_code_signature"
        case hasMobileProvision = "has_mobileprovision"
        case hasManifest = "has_manifest"
        case dexCount = "dex_count"
        case hasResourcesArsc = "has_resources_arsc"
        case nativeABIs = "native_abis"
        case hasSignature = "has_signature"
        case secretHitFiles = "secret_hit_files"
        case entryCount = "entry_count"
    }
}

struct ScreenshotDesignSpec: Codable {
    let title: String
    let subtitle: String
    let background: String
    let accent: String
    let foreground: String
    let items: [String]
    let layout: String
}

struct StoreMetadataDraft: Codable {
    var description_en = ""
    var description_ar = ""
    var keywords_en = ""
    var keywords_ar = ""
}

struct BackendKitResult: Decodable {
    let status: String
    let output_dir: String
    let files: [String]
    let provider: String
    let platform: String
}

struct StoreKitResult: Decodable {
    struct PermissionFile: Decodable {
        let file: String
        let keys: [String]
    }
    let status: String
    let output_dir: String
    let files: [String]
    let permissions: [PermissionFile]
}

struct ArtifactSizeReport: Codable {
    struct Entry: Codable {
        let path: String
        let bytes: Int
        let compressed_bytes: Int
    }
    let archive_bytes: Int
    let uncompressed_bytes: Int
    let largest_entries: [Entry]
}

struct MobSFResult: Codable {
    let status: String
    let security_score: Double?
}


struct AppInspectResponse: Codable {
    let fileName: String
    let platform: String
    let sizeBytes: Int
    let sha256: String
    let score: Int
    let issues: [String]
    let warnings: [String]
    let checks: [String]
    let metadata: AppInspectMetadata
    let summary: String
    let sizeReport: ArtifactSizeReport?
    let mobsf: MobSFResult?

    enum CodingKeys: String, CodingKey {
        case fileName = "file_name"
        case platform
        case sizeBytes = "size_bytes"
        case sha256
        case score
        case issues
        case warnings
        case checks
        case metadata
        case sizeReport = "size_report"
        case mobsf
        case summary
    }
}

struct AppPreviewResponse: Codable {
    let appName: String
    let template: String
    let primaryLanguage: String
    let accentColor: String
    let previewPath: String?
    let screens: [String]
    let html: String
    let summary: String

    enum CodingKeys: String, CodingKey {
        case appName = "app_name"
        case template
        case primaryLanguage = "primary_language"
        case accentColor = "accent_color"
        case previewPath = "preview_path"
        case screens
        case html
        case summary
    }
}

struct AppSnapshotItem: Codable, Identifiable, Hashable {
    let snapshotID: String
    let subdir: String
    let label: String
    let fileCount: Int
    let sizeBytes: Int
    let rawBytes: Int
    let createdAt: Double

    var id: String { snapshotID }

    enum CodingKeys: String, CodingKey {
        case snapshotID = "snapshot_id"
        case subdir
        case label
        case fileCount = "file_count"
        case sizeBytes = "size_bytes"
        case rawBytes = "raw_bytes"
        case createdAt = "created_at"
    }
}

struct AppSnapshotsResponse: Codable {
    let snapshots: [AppSnapshotItem]
}

struct AppSnapshotRestoreResponse: Codable {
    let snapshotID: String
    let subdir: String
    let restoredFiles: Int
    let label: String
    let summary: String

    enum CodingKeys: String, CodingKey {
        case snapshotID = "snapshot_id"
        case subdir
        case restoredFiles = "restored_files"
        case label
        case summary
    }
}

struct AppRepoMapFile: Codable, Identifiable, Hashable {
    let path: String
    let language: String
    let lines: Int
    let hasMain: Bool
    let types: [String]
    let functions: [String]
    let imports: [String]

    var id: String { path }

    enum CodingKeys: String, CodingKey {
        case path
        case language
        case lines
        case hasMain = "has_main"
        case types
        case functions
        case imports
    }
}

struct AppRepoMapResponse: Codable {
    let subdir: String
    let files: [AppRepoMapFile]
    let totalFiles: Int
    let summary: String

    enum CodingKeys: String, CodingKey {
        case subdir
        case files
        case totalFiles = "total_files"
        case summary
    }
}

struct WorkspaceFileItem: Identifiable, Codable, Hashable {
    let path: String
    let sizeBytes: Int
    let modifiedAt: Double

    var id: String { path }

    enum CodingKeys: String, CodingKey {
        case path
        case sizeBytes = "size_bytes"
        case modifiedAt = "modified_at"
    }
}

struct WorkspaceFilesResponse: Codable {
    let files: [WorkspaceFileItem]
}

struct WorkspaceFileContentResponse: Codable {
    let path: String
    let content: String
    let truncated: Bool
}

struct ServerProfile: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var backend: BackendPreset
    var baseURL: String
    var notebookURL: String

    init(
        id: UUID = UUID(),
        name: String,
        backend: BackendPreset,
        baseURL: String,
        notebookURL: String = ""
    ) {
        self.id = id
        self.name = name
        self.backend = backend
        self.baseURL = baseURL
        self.notebookURL = notebookURL
    }
}

enum VideoAspectRatio: String, CaseIterable, Identifiable, Codable {
    case landscape16x9 = "16:9"
    case portrait9x16 = "9:16"
    case square1x1 = "1:1"

    var id: String { rawValue }

    var arabicTitle: String {
        switch self {
        case .landscape16x9: return "16:9 عرضي"
        case .portrait9x16: return "9:16 ريلز"
        case .square1x1: return "1:1 مربع"
        }
    }

    func dimensions(isDraft: Bool) -> (width: Int, height: Int) {
        switch self {
        case .landscape16x9:
            return isDraft ? (384, 256) : (640, 384)
        case .portrait9x16:
            return isDraft ? (256, 384) : (384, 640)
        case .square1x1:
            return isDraft ? (320, 320) : (512, 512)
        }
    }
}


// MARK: - P2 Plugins / MCP, P4 Memory & RAG, P5 Studio Capabilities

struct PluginItem: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let kind: String
    let description: String
    let endpointURL: String?
    let permissions: [String]
    let grantedPermissions: [String]
    let requiresCredential: Bool
    let enabled: Bool
    let connected: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, kind, description, permissions, enabled, connected
        case endpointURL = "endpoint_url"
        case grantedPermissions = "granted_permissions"
        case requiresCredential = "requires_credential"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "builtin"
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        endpointURL = try c.decodeIfPresent(String.self, forKey: .endpointURL)
        permissions = try c.decodeIfPresent([String].self, forKey: .permissions) ?? []
        grantedPermissions = try c.decodeIfPresent([String].self, forKey: .grantedPermissions) ?? []
        requiresCredential = try c.decodeIfPresent(Bool.self, forKey: .requiresCredential) ?? false
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        connected = try c.decodeIfPresent(Bool.self, forKey: .connected) ?? false
    }
}

struct PluginsListResponse: Codable {
    let plugins: [PluginItem]
    let builtinCount: Int
    let customCount: Int
    let note: String?

    enum CodingKeys: String, CodingKey {
        case plugins, note
        case builtinCount = "builtin_count"
        case customCount = "custom_count"
    }
}

struct PluginSingleResponse: Codable {
    let plugin: PluginItem
}

struct MemoryPolicy: Codable, Hashable {
    let enabled: Bool
    let scopes: [String: Bool]
}

struct MemoryPolicyResponse: Codable {
    let policy: MemoryPolicy
}

struct MemoryItem: Codable, Identifiable, Hashable {
    let id: String
    let scope: String
    let projectID: String?
    let title: String
    let content: String
    let tags: [String]
    let source: String
    let score: Double?
    let createdAt: Double
    let updatedAt: Double

    enum CodingKeys: String, CodingKey {
        case id, scope, title, content, tags, source, score
        case projectID = "project_id"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

struct MemorySingleResponse: Codable {
    let item: MemoryItem
}

struct MemoryListResponse: Codable {
    let policy: MemoryPolicy
    let items: [MemoryItem]
    let total: Int
}

struct MemorySearchResponse: Codable {
    let results: [MemoryItem]
    let disabled: Bool
    let engine: String
}

struct MemoryIngestResponse: Codable {
    let ingestedCount: Int
    let projectID: String
    let source: String

    enum CodingKeys: String, CodingKey {
        case source
        case ingestedCount = "ingested_count"
        case projectID = "project_id"
    }
}

struct StudioCapabilitiesResponse: Codable, Hashable {
    let ffmpeg: Bool
    let ffprobe: Bool
    let blender: Bool
    let espeakNG: Bool
    let piper: Bool
    let kokoro: Bool
    let chatterbox: Bool
    let f5TTS: Bool
    let xtts: Bool
    let whisper: Bool
    let demucs: Bool
    let rife: Bool
    let realesrgan: Bool
    let wav2lip: Bool
    let diffusers: Bool
    let controlnet: Bool
    let torch: Bool
    let numpy: Bool
    let cudaAvailable: Bool
    let note: String?

    enum CodingKeys: String, CodingKey {
        case ffmpeg, ffprobe, blender, piper, kokoro, chatterbox, xtts, whisper, demucs, rife, realesrgan, wav2lip, diffusers, controlnet, torch, numpy, note
        case espeakNG = "espeak_ng"
        case f5TTS = "f5_tts"
        case cudaAvailable = "cuda_available"
    }
}

struct AutoHealRequest: Encodable {
    let repo: String
    let runID: Int?
    let projectDir: String
    let maxAttempts: Int
    let githubToken: String

    enum CodingKeys: String, CodingKey {
        case repo
        case runID = "run_id"
        case projectDir = "project_dir"
        case maxAttempts = "max_attempts"
        case githubToken = "github_token"
    }
}

struct AutoHealResponse: Decodable, Identifiable {
    struct Diagnosis: Decodable {
        let file: String
        let line: Int
        let message: String
    }

    struct Change: Decodable {
        let path: String
        let diff: String
    }

    let status: String
    let reviewID: String
    let snapshotID: String
    let runID: Int
    let attempts: Int
    let diagnosis: Diagnosis
    let diffs: [Change]
    var id: String { reviewID }

    enum CodingKeys: String, CodingKey {
        case status, attempts, diagnosis, diffs
        case reviewID = "review_id"
        case snapshotID = "snapshot_id"
        case runID = "run_id"
    }
}

struct AutoHealReview: Encodable {
    let reviewID: String
    enum CodingKeys: String, CodingKey {
        case reviewID = "review_id"
    }
}

struct AutoHealDecision: Decodable {
    let status: String
}

struct LocalBuildRequest: Encodable {
    let projectDir: String
    let target: String
    let approved: Bool
    let acceptAndroidLicenses: Bool

    enum CodingKeys: String, CodingKey {
        case target, approved
        case projectDir = "project_dir"
        case acceptAndroidLicenses = "accept_android_licenses"
    }
}

struct LocalBuildJob: Decodable {
    let jobID: String
    let target: String
    let status: String
    let stage: String
    let progress: Int
    let error: String?
    let warning: String?
    let mediaID: String?
    let sizeBytes: Int?
    let inspection: AppInspectResponse?

    enum CodingKeys: String, CodingKey {
        case target, status, stage, progress, error, warning, inspection
        case jobID = "job_id"
        case mediaID = "media_id"
        case sizeBytes = "size_bytes"
    }
}

struct FlutterPreviewTicket: Decodable {
    let ticket: String
}

struct SimulatorScreenshots: Decodable, Identifiable {
    struct Shot: Decodable {
        let platform: String
        let pngBase64: String

        enum CodingKeys: String, CodingKey {
            case platform
            case pngBase64 = "png_base64"
        }
    }

    let screenshots: [Shot]
    var id: String { screenshots.map(\.platform).joined(separator: "-") }
}

struct AppUITestResults: Decodable, Identifiable {
    struct Result: Decodable, Identifiable {
        let framework: String
        let status: String
        let exitCode: Int
        let pngBase64: String?
        var id: String { framework }

        enum CodingKeys: String, CodingKey {
            case framework, status
            case exitCode = "exit_code"
            case pngBase64 = "png_base64"
        }
    }

    let results: [Result]
    var id: String { results.map(\.framework).joined(separator: "-") }
}

struct LocalScreenshotAnalyzeResult: Decodable {
    let model: String
    let design: ScreenshotDesignSpec
}

struct AppIconResult: Decodable {
    let subdir: String
    let accent_color: String
    let files_written: [String]
    let icon_b64: String
    let summary: String
}

struct GGUFQuantizeResult: Decodable {
    let status: String
    let quant_type: String
    let source_path: String
    let output_path: String?
    let size_bytes: Int?
    let message: String
}

struct WhatIfChapterItem: Decodable, Identifiable {
    let index: Int
    let filename: String
    let first_shot_idx: Int
    let last_shot_idx: Int
    let start_sec: Double
    let end_sec: Double
    let start_frame: Int
    let end_frame: Int
    let duration_sec: Double
    let status: String
    var id: Int { index }
}

struct WhatIfManifest: Decodable {
    let film_name: String
    let width: Int
    let height: Int
    let fps: Int
    let total_duration_sec: Double
    let target_chapter_sec: Double
    let voice_profile: String
    let prefer_gpu: Bool
    let final_filename: String
    let chapters: [WhatIfChapterItem]
}

struct WhatIfRunStatus: Decodable {
    let film_name: String
    let state: String
    let ready: Bool
    let total_chapters: Int?
    let completed_chapters: Int?
    let width: Int?
    let height: Int?
    let fps: Int?
    let total_duration_sec: Double?
    let download_path: String?
    let size_bytes: Int?
    let current_chapter: Int?
    let error: String?
}

struct WhatIfShotItem: Codable, Identifiable {
    let index: Int?
    let start: Double
    let end: Double
    let text: String
    let camera: String?
    let transition: String?
    var id: Int { index ?? Int((start * 1000).rounded()) }
}

struct WhatIfAutoRunResult: Decodable {
    struct StatusSummary: Decodable {
        let film_name: String
        let state: String
        let total_duration_sec: Double
        let total_shots: Int
        let total_chapters: Int
        let completed_chapters: Int
        let download_path: String
    }
    let status: StatusSummary
    let manifest: WhatIfManifest
    let shots: [WhatIfShotItem]?
    let has_nvenc: Bool?
}

struct WhatIfKitStatus: Decodable {
    let installed: Bool
    let width: Int?
    let height: Int?
    let fps: Int?
    let gpu_configured: Bool
    let files: [String]
    let message: String
    let has_nvenc: Bool?
    let patched_files: [String]?
}

struct WhatIfSFXCue: Decodable {
    let time_sec: Double
    let sound: String
    let gain_db: Double
}

struct WhatIfShortsClip: Decodable {
    let index: Int
    let start_sec: Double
    let end_sec: Double
    let duration_sec: Double
}

struct WhatIfEnrichResult: Decodable {
    let shots: [WhatIfShotItem]
    let sfx_cues: [WhatIfSFXCue]
    let shorts_clips: [WhatIfShortsClip]
}

struct WhatIfInvalidateResult: Decodable {
    let invalidated_chapter: Int
    let filename: String
    let cached_chapters: [Int]
}

struct WhatIfQAResult: Decodable {
    let ok: Bool
    let issues: [String]
}

struct WhatIf3DValidationResult: Decodable {
    let ok: Bool
    let format: String
    let version: String?
    let size_bytes: Int
    let loader_snippet: String?

    enum CodingKeys: String, CodingKey {
        case ok, format, version, size_bytes, loader_snippet
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decode(Bool.self, forKey: .ok)
        format = try c.decode(String.self, forKey: .format)
        if let s = try? c.decode(String.self, forKey: .version) {
            version = s
        } else if let i = try? c.decode(Int.self, forKey: .version) {
            version = String(i)
        } else {
            version = nil
        }
        size_bytes = try c.decode(Int.self, forKey: .size_bytes)
        loader_snippet = try c.decodeIfPresent(String.self, forKey: .loader_snippet)
    }
}

struct WhatIfLockResult: Decodable {
    let locked: Bool?
    let ok: Bool?
    let digest: String?
    let drifted: [String]?
}

struct WhatIfDispatchResult: Decodable {
    struct Assignment: Decodable {
        let node_id: String
        let chapters: [Int]
    }
    let assignments: [Assignment]
    let parallel_batches: [[Int]]
}

struct WhatIfMergeResult: Decodable {
    let final_file: String
    let size_bytes: Int
    let chapters_merged: Int
    let has_master_audio: Bool
    let download_path: String
}

struct WhatIfSubtitlesResult: Decodable {
    let file: String
    let fmt: String
    let arabic_voices: [String]
}

struct WhatIfMetadataResult: Decodable {
    let title: String
    let description: String
    let tags: [String]
    let timestamps: String
}
