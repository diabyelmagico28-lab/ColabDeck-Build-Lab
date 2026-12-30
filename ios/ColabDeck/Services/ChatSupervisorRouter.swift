import Foundation

enum ChatSupervisorRouter {
    private static func normalize(_ text: String) -> String {
        var s = text.lowercased()
        // Strip Arabic tashkeel / tatweel and unify hamza / alef-maqsura / taa-marbuta forms.
        s.unicodeScalars.removeAll { scalar in
            let v = scalar.value
            return (v >= 0x064B && v <= 0x065F) || v == 0x0670 || v == 0x0640
        }
        s = s.replacingOccurrences(of: "أ", with: "ا")
            .replacingOccurrences(of: "إ", with: "ا")
            .replacingOccurrences(of: "آ", with: "ا")
            .replacingOccurrences(of: "ى", with: "ي")
            .replacingOccurrences(of: "ة", with: "ه")
        let collapsed = s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return collapsed
    }

    private static func isASCIIWord(_ term: String) -> Bool {
        term.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 97 && v <= 122) || (v >= 48 && v <= 57) || v == 95 || v == 46 || v == 43 || v == 45
        }
    }

    private static func containsTerm(_ text: String, _ term: String) -> Bool {
        let nt = normalize(term)
        guard !nt.isEmpty else { return false }
        if isASCIIWord(nt) {
            let escaped = NSRegularExpression.escapedPattern(for: nt)
            let pattern = "(?<![a-z0-9])\(escaped)(?![a-z0-9])"
            return text.range(of: pattern, options: .regularExpression) != nil
        }
        return text.contains(nt)
    }

    private static func hasAny(_ text: String, _ terms: [String]) -> Bool {
        terms.contains { containsTerm(text, $0) }
    }

    private static func extractFirstURL(_ raw: String) -> String? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let range = NSRange(raw.startIndex..., in: raw)
        guard let match = detector.firstMatch(in: raw, options: [], range: range),
              let url = match.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return nil
        }
        return url.absoluteString
    }

    private static func hasRepoSlug(_ raw: String, extractedURL: String?) -> Bool {
        guard extractedURL == nil else { return false }
        let pattern = "\\b([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)\\b"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
              let range = Range(match.range(at: 1), in: raw) else {
            return false
        }
        let slug = raw[range].lowercased()
        let skipPrefixes = ["ios/", "android/", "src/", "api/", "app/", "colab/"]
        return !skipPrefixes.contains(where: { slug.hasPrefix($0) })
    }

    private static func knownSiteURL(for norm: String) -> String? {
        let portals: [(keywords: [String], url: String)] = [
            (["هواوي", "اب جاليري", "آب جاليري", "appgallery", "huawei"],
             "https://developer.huawei.com/consumer/en/service/josp/agc/index.html"),
            (["google play", "play console", "بلاي كونسول", "جوجل بلاي"],
             "https://play.google.com/console"),
            (["app store connect", "اب ستور كونكت", "آب ستور كونكت", "testflight", "تيست فلايت"],
             "https://appstoreconnect.apple.com"),
            (["galaxy store", "سامسونج ستور", "جالاكسي ستور", "samsung seller"],
             "https://seller.samsungapps.com"),
        ]
        for entry in portals {
            if entry.keywords.contains(where: { containsTerm(norm, $0) }) {
                return entry.url
            }
        }
        return nil
    }

    static func classifyLocally(
        message: String,
        recentMessages: [String] = [],
        recentUserMessages: [String]? = nil
    ) -> ChatRouteDecision {
        let raw = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let norm = normalize(raw)
        let explicitURL = extractFirstURL(raw)
        let knownPortalURL = explicitURL == nil ? knownSiteURL(for: norm) : nil
        let extractedURL = explicitURL ?? knownPortalURL
        let repoSlug = hasRepoSlug(raw, extractedURL: explicitURL)
        let contextTail = normalize(recentMessages.suffix(3).map { String($0.prefix(200)) }.joined(separator: " "))
        let userPool = recentUserMessages ?? recentMessages

        let nameByID: [String: String] = Dictionary(
            uniqueKeysWithValues: SpecialistAgentItem.fallbackRoster.map { ($0.id, $0.name) }
        )

        let informationalStarts = [
            "ما هو", "ما هي", "ماهو", "ماهي", "يعني ايه", "يعني اي", "اشرح", "عرفني", "وضحلي",
            "ايه الفرق", "ما الفرق", "لماذا", "ليه ", "كيف يعمل", "ازاي بيشتغل", "هل ينفع", "هل يمكن",
            "السلام عليكم", "سلام عليكم", "اهلا", "مرحبا", "صباح الخير", "مساء الخير", "ازيك", "عامل ايه",
            "what is", "what are", "explain", "how does", "why does", "difference between", "hello", "hi ", "hey "
        ]
        let actionVerbs = [
            "ابني", "انشئ", "اعمل", "اعمللي", "اعمله", "اعملها", "اعملي", "اصنع", "سوي", "صمم", "طور",
            "نفذ", "نفذه", "نفذها", "عدل", "عدلي", "حدث", "غير", "ضيف", "اضف", "حول", "حوله", "حولها",
            "خليه", "خليها", "ارفع", "ارفعلي", "نزل", "حمل", "كلون", "استنسخ", "انسخ المستودع", "افحص",
            "راجع", "اصلح", "صلح", "صحح", "اكتب", "ولد", "انتج", "اعرض", "افتح", "ادخل", "تصفح", "عبي",
            "املا", "ابحث", "اجمع", "طلع", "استخرج", "قارن", "لخص", "شغل", "حلل", "اختبر", "جهز", "ابدا",
            "كمل", "ساعدني في بناء", "عاوز اعمل", "عاوز ابني", "عايز اعمل", "عايز ابني", "محتاج اعمل",
            "محتاج ابني", "build", "create", "scaffold", "make ", "make it", "do it", "develop",
            "implement", "edit", "modify", "patch", "fix", "debug", "refactor", "clone", "push",
            "commit", "deploy", "open ", "navigate", "browse", "fill ", "submit", "scrape", "fetch",
            "generate", "render", "produce", "write script", "audit", "review", "test ", "run ", "check ",
            "analyze", "inspect", "search", "research", "compare"
        ]

        let strongQuestionOnly = informationalStarts.contains(where: { norm.hasPrefix(normalize($0)) })
            || raw.hasSuffix("؟") || raw.hasSuffix("?")
        let hasAction = hasAny(norm, actionVerbs)
        let executeNowPhrases = [
            "ممنوع تشرح", "ممنوع عليك تشرح", "بدون شرح", "من غير شرح", "متشرحش", "لا تشرح",
            "نفذ علطول", "نفذ فورا", "نفذ الان", "ابدا التنفيذ", "ابدا تنفيذ", "اشتغل بصمت",
            "كمل تنفيذ", "بطل كلام", "مش عاوز كلام", "stop explaining", "just execute", "just do it",
            "execute now", "start executing"
        ]
        if hasAny(norm, executeNowPhrases) {
            let priorGoal = userPool.reversed().first { cand in
                let trimmed = cand.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.count > 12 && !hasAny(normalize(trimmed), executeNowPhrases)
            } ?? raw
            return ChatRouteDecision(
                shouldDelegate: true,
                confidence: 0.80,
                intentCategory: "direct_execution",
                reasonAR: "طلبت التنفيذ المباشر بدون شرح — تم تحويل المهمة إلى الوكيل بدل الرد بالكلام في الشات.",
                primaryAgent: "coding_agent",
                primaryAgentName: nameByID["coding_agent"] ?? "مهندس البرمجة",
                selectedAgents: ["project_manager", "coding_agent", "qa_agent"],
                recommendedTools: ["list_files", "search_files", "read_file", "patch_file", "write_file", "verify_app_project", "git_status_diff"],
                suggestedMode: "orchestrator",
                suggestedAction: "agent_run",
                extractedURL: extractedURL,
                refinedGoal: String(priorGoal.prefix(1200)),
                classifierSource: "local_heuristic"
            )
        }

        if norm.count <= 3 || (strongQuestionOnly && !hasAction && extractedURL == nil) {
            return ChatRouteDecision(
                shouldDelegate: false,
                confidence: 0.15,
                intentCategory: "general_chat",
                reasonAR: "سؤال مباشر أو محادثة عادية — الأفضل الرد السريع في الشات.",
                primaryAgent: "general_assistant",
                primaryAgentName: nameByID["general_assistant"] ?? "المساعد العام",
                selectedAgents: ["general_assistant"],
                recommendedTools: [],
                suggestedMode: "single",
                suggestedAction: "chat",
                extractedURL: extractedURL,
                refinedGoal: raw,
                classifierSource: "local_heuristic"
            )
        }

        let followupRefs = [
            "اعمله", "اعملها", "اعملي ده", "اعمل ده", "اعمل دي", "نفذه", "نفذها", "حوله", "حولها",
            "خليه", "خليها", "ابداه", "ابداها", "ابدا", "كمله", "كملها", "يلا", "تمام نفذ", "اوكي",
            "do it", "make it", "run it", "go ahead", "start it"
        ]
        var effectiveGoal = raw
        var scoreNorm = norm
        if !userPool.isEmpty && norm.count <= 50 && hasAction && hasAny(norm, followupRefs) {
            if let prior = userPool.reversed().first(where: { cand in
                let trimmed = cand.trimmingCharacters(in: .whitespacesAndNewlines)
                let nc = normalize(trimmed)
                return nc.count > 12 && !hasAny(nc, executeNowPhrases)
            }) {
                effectiveGoal = String("\(prior) — \(raw)".prefix(1200))
                scoreNorm = normalize(effectiveGoal)
            }
        }

        struct Candidate {
            let score: Double
            let category: String
            let reasonAR: String
            let primary: String
            let agents: [String]
            let tools: [String]
            let action: String
        }

        var candidates: [Candidate] = []

        func scoreDomain(
            category: String,
            keywords: [String],
            strongKeywords: [String],
            primary: String,
            agents: [String],
            tools: [String],
            action: String,
            reasonAR: String,
            baseBoost: Double = 0.0
        ) {
            let hits = keywords.filter { containsTerm(scoreNorm, $0) }.count
            let strongHits = strongKeywords.filter { containsTerm(scoreNorm, $0) }.count
            let ctxHit = !contextTail.isEmpty && strongKeywords.contains { containsTerm(contextTail, $0) }
            if hits == 0 && strongHits == 0 && baseBoost <= 0.0 { return }
            var score = baseBoost + Double(strongHits) * 0.34 + Double(hits) * 0.16 + (hasAction ? 0.18 : 0.0) + (ctxHit ? 0.06 : 0.0)
            if !hasAction && strongHits < 2 && baseBoost <= 0.0 {
                score -= 0.18
            }
            score = max(0.0, min(0.98, (score * 100).rounded() / 100))
            candidates.append(Candidate(score: score, category: category, reasonAR: reasonAR, primary: primary, agents: agents, tools: tools, action: action))
        }

        scoreDomain(
            category: "app_factory_ios_apk",
            keywords: ["تطبيق", "ابلكيشن", "موبايل", "ايفون", "اندرويد", "واجهة", "شاشة", "xcode", "xcodegen", "gradle", "kotlin", "swift", "swiftui", "compose", "flutter", "app"],
            strongKeywords: ["ipa", "apk", "ios", "android", "xcodegen", "swiftui", "jetpack compose", "تطبيق ايفون", "تطبيق اندرويد", "مصنع التطبيقات", "scaffold"],
            primary: "coding_agent",
            agents: ["project_manager", "coding_agent", "qa_agent"],
            tools: ["list_files", "search_files", "read_file", "patch_file", "write_file", "scaffold_app", "verify_app_project", "git_status_diff", "git_branch_commit", "run_command"],
            action: "agent_run",
            reasonAR: "تم رصد طلب بناء أو تعديل تطبيق (iOS IPA / Android APK) — تم توجيه مدير المشاريع ومهندس البرمجة وضمان الجودة."
        )

        scoreDomain(
            category: "github_engineering",
            keywords: ["رفع", "مستودع", "ريبو", "برنش", "فرع", "كوميت", "repo", "branch", "commit", "push", "clone", "pr", "pull request", "actions", "ci", "workflow", "git"],
            strongKeywords: ["github", "جيت هب", "جيتهاب", "git_push", "git_clone", "github actions", "build-ipa", "pull request", "كلون", "استنسخ"],
            primary: "coding_agent",
            agents: ["project_manager", "coding_agent", "qa_agent"],
            tools: ["list_files", "search_files", "read_file", "patch_file", "write_file", "git_clone", "git_status_diff", "git_branch_commit", "git_push", "github_api", "verify_app_project", "run_command"],
            action: "agent_run",
            reasonAR: "تم رصد مهمة GitHub أو تعديل مستودع واختبار البناء — تم اختيار فريق الهندسة وGitHub.",
            baseBoost: (repoSlug && hasAction) ? 0.22 : 0.0
        )

        let lowerURL = extractedURL?.lowercased() ?? ""
        let browserBoost: Double = {
            if knownPortalURL != nil && hasAction { return 0.56 }
            if explicitURL != nil && hasAction && !lowerURL.contains("github.com") && !lowerURL.contains("youtube.com") && !lowerURL.contains("youtu.be") {
                return 0.40
            }
            return 0.0
        }()
        scoreDomain(
            category: "browser_automation",
            keywords: ["موقع", "صفحة", "ويب", "website", "webpage", "url", "link", "دخول", "اعدادات", "لوحة تحكم", "هواوي", "appgallery", "play console"],
            strongKeywords: ["متصفح", "browser", "عبي", "املا", "نموذج", "form", "ادخل الموقع", "ادخل علي موقع", "افتح موقع", "تصفح", "اعدادات الصفحة", "fill form", "navigate", "click", "ارفع علي", "ارفعلي"],
            primary: "browser_agent",
            agents: ["browser_agent", "research_agent"],
            tools: ["fetch_url", "browser_edit"],
            action: "browser_task",
            reasonAR: knownPortalURL != nil
                ? "تم رصد بوابة نشر تطبيقات معروفة — سيتم فتحها في المتصفح المُراقَب مع مسودات النشر وحفظ الجلسة."
                : "تم رصد مهمة تصفح أو تعبئة/تعديل على موقع ويب — يُفضّل تشغيل وكيل المتصفح المعزول مع مراجعة الإجراءات.",
            baseBoost: browserBoost
        )

        var videoAgents = ["script_writer", "scene_planner", "character_designer", "video_director", "qa_agent"]
        if hasAny(scoreNorm, ["صوت", "تعليق", "ترجمه", "audio", "voice", "dub", "subtitle", "srt"]) {
            videoAgents.insert("audio_production_agent", at: max(0, videoAgents.count - 1))
        }
        if hasAny(scoreNorm, ["توليد", "انيميشن", "render", "wan", "cogvideo", "animatediff", "diffusers", "video_generation"]) {
            videoAgents.insert("video_generation_agent", at: max(0, videoAgents.count - 1))
        }
        if hasAny(scoreNorm, ["مونتاج", "تجميع", "دمج", "ffmpeg", "timeline", "edit video"]) {
            videoAgents.insert("video_editor", at: max(0, videoAgents.count - 1))
        }
        let directVideoMake = hasAny(scoreNorm, ["فيديو", "مقطع", "فيلم", "قصه", "ماذا لو", "what-if", "what if", "3d", "video", "clip", "reel", "ريلز", "شورتس", "انيميشن"])
        let whatIfBoost: Double = (hasAny(scoreNorm, ["ماذا لو", "what-if", "what if"]) && !strongQuestionOnly) ? 0.25 : 0.0
        scoreDomain(
            category: "video_3d_production",
            keywords: ["فيديو", "فيلم", "مقطع", "مشهد", "مشاهد", "سكريبت", "قصه", "شخصيات", "كاميرا", "video", "film", "clip", "scene", "script", "storyboard", "animation", "3d", "2.5d", "render"],
            strongKeywords: ["فيديو 3d", "اعمل فيديو", "طلع فيديو", "اصنع فيديو", "ولد فيديو", "فيلم", "سكريبت", "2.5d", "استوديو الفيديو", "مشاهد", "مونتاج", "تعليق صوتي", "ماذا لو", "what-if", "what if", "wan 2.1", "cogvideo", "animatediff", "diffusers", "ffmpeg", "make video", "generate video", "create video"],
            primary: "video_director",
            agents: videoAgents,
            tools: ["generate_video_25d", "write_file", "read_file", "run_command"],
            action: (directVideoMake && (hasAction || whatIfBoost > 0)) ? "video_studio" : "agent_run",
            reasonAR: "تم رصد طلب إنتاج فيديو — تم تجهيز الربط المباشر مع استوديو الفيديو (AI) وتمرير وصفك تلقائيًا.",
            baseBoost: whatIfBoost
        )

        let ytBoost = (lowerURL.contains("youtube.com") || lowerURL.contains("youtu.be")) ? 0.45 : 0.0
        scoreDomain(
            category: "youtube_intelligence",
            keywords: ["قناة", "قنوات", "عناوين", "وصف", "افكار", "channel", "seo", "thumbnail", "shorts", "شورتس", "ريلز"],
            strongKeywords: ["يوتيوب", "youtube", "وصف قناة", "وصف القناه", "افكار فيديوهات", "تحليل قناة", "تحليل قناه"],
            primary: "youtube_agent",
            agents: ["research_agent", "youtube_agent", "script_writer"],
            tools: ["fetch_url", "browser_edit", "write_file"],
            action: "agent_run",
            reasonAR: "تم رصد طلب متخصص في YouTube وتخطيط المحتوى — تم اختيار وكيل يوتيوب والبحث.",
            baseBoost: ytBoost
        )

        let gpuInspect = hasAny(norm, ["اعرض", "وريني", "لوحه", "لوحة", "مراقبه", "استهلاك", "dashboard", "monitor", "status", "حاله"])
        scoreDomain(
            category: "gpu_and_model_opt",
            keywords: ["كرت", "كروت", "ذاكره", "ضغط", "سرعه", "توزيع", "quant", "fp16", "bf16", "int8", "int4", "q4", "q5", "q6", "q8", "offload", "t4", "kaggle", "colab"],
            strongKeywords: ["gpu", "vram", "oom", "quantization", "out of memory", "كرت الشاشه", "ضغط النموذج", "توزيع النموذج", "t4 x2"],
            primary: "gpu_orchestrator",
            agents: ["gpu_orchestrator", "model_optimizer"],
            tools: ["run_command", "read_file", "fetch_url"],
            action: gpuInspect ? "gpu_dashboard" : "agent_run",
            reasonAR: "تم رصد طلب خاص بموارد GPU أو ذاكرة VRAM أو ضغط النماذج — تم توجيه وكيل GPU وتحسين النماذج."
        )

        scoreDomain(
            category: "code_qa_audit",
            keywords: ["خطا", "مشكله", "مشاكل", "اختبار", "اختبارات", "فحص", "مراجعه", "مراجعة", "audit", "bug", "error", "crash", "test", "review", "lint"],
            strongKeywords: ["فحص الكود", "فحص المشروع", "فحص التطبيق", "طلع المشاكل", "اصلح الخطا", "code review", "unit test", "verify", "debug", "100 مشكله"],
            primary: "qa_agent",
            agents: ["coding_agent", "qa_agent"],
            tools: ["list_files", "search_files", "read_file", "patch_file", "verify_app_project", "git_status_diff", "run_command"],
            action: "agent_run",
            reasonAR: "تم رصد طلب فحص أو إصلاح أخطاء واختبارات — تم توجيه مهندس البرمجة ووكيل ضمان الجودة."
        )

        scoreDomain(
            category: "deep_research",
            keywords: ["ابحث", "بحث", "تقرير", "مصادر", "قارن", "مقارنه", "احدث", "معلومات", "research", "report", "compare", "sources", "latest"],
            strongKeywords: ["ابحث عن", "ابحث على", "تقرير شامل", "قارن بين", "جمع معلومات", "deep research"],
            primary: "research_agent",
            agents: ["research_agent", "qa_agent"],
            tools: ["fetch_url", "search_files", "write_file"],
            action: "agent_run",
            reasonAR: "تم رصد طلب بحث وجمع معلومات مقارنة — تم اختيار وكيل البحث والمراجعة."
        )

        candidates.sort { $0.score > $1.score }
        guard let top = candidates.first, top.score >= 0.48 else {
            return ChatRouteDecision(
                shouldDelegate: false,
                confidence: candidates.first?.score ?? 0.18,
                intentCategory: "general_chat",
                reasonAR: "يمكن الرد على هذه الرسالة مباشرة داخل المحادثة بدون الحاجة لتشغيل فريق وكلاء.",
                primaryAgent: "general_assistant",
                primaryAgentName: nameByID["general_assistant"] ?? "المساعد العام",
                selectedAgents: ["general_assistant"],
                recommendedTools: [],
                suggestedMode: "single",
                suggestedAction: "chat",
                extractedURL: extractedURL,
                refinedGoal: effectiveGoal,
                classifierSource: "local_heuristic"
            )
        }

        var mergedAgents = top.agents
        var mergedTools = top.tools
        if candidates.count > 1 && candidates[1].score >= 0.48 && candidates[1].category != top.category {
            for extra in candidates[1].agents where !mergedAgents.contains(extra) && mergedAgents.count < 6 {
                mergedAgents.append(extra)
            }
            for t in candidates[1].tools where !mergedTools.contains(t) {
                mergedTools.append(t)
            }
        }

        return ChatRouteDecision(
            shouldDelegate: true,
            confidence: top.score,
            intentCategory: top.category,
            reasonAR: top.reasonAR,
            primaryAgent: top.primary,
            primaryAgentName: nameByID[top.primary] ?? top.primary,
            selectedAgents: mergedAgents,
            recommendedTools: mergedTools,
            suggestedMode: "orchestrator",
            suggestedAction: top.action,
            extractedURL: extractedURL,
            refinedGoal: effectiveGoal,
            classifierSource: "local_heuristic"
        )
    }

    static func isTranscript(_ message: String) -> Bool {
        message.range(of: #"(?im)^\s*###\s+(?:أنت|انت|المساعد|user|assistant)\s*$"#, options: .regularExpression) != nil
    }

    static func requestsReplay(_ message: String) -> Bool {
        let text = normalize(message)
        return text.contains("تنقي محادثه") ||
            (text.range(of: #"\bو?جرب\b"#, options: .regularExpression) != nil &&
                (text.contains("المحادثه") || text.contains("الشات")))
    }

    static func needsConversation(_ message: String) -> Bool {
        let text = normalize(message).trimmingCharacters(in: CharacterSet(charactersIn: " .!؟"))
        return requestsReplay(message) || ["راجع تاني", "راجع مره تانيه"].contains(text)
            || (text.contains("شوف المشاريع دي") && text.contains("مفتوحه المصدر"))
            || text.range(of: #"^(?:(?:تمام|ابدا|حاول|طيب|ماشي)\s+)*(?:تحل|حل|صلح|اصلح) المشاكل دي\b"#, options: .regularExpression) != nil
    }

    static func asksBeforeExecution(_ message: String) -> Bool {
        normalize(message).range(of: #"قبل (?:ما\s*|م)?(?:تبدا|تنفذ|تشتغل|التنفيذ|البدء)[^.!؟،]{0,60}(?<!\w)(?:جاوب|رد|قولي|قول لي|وضح|اشرح|سؤال)"#, options: .regularExpression) != nil
    }

    static func stopsBuildTracking(_ message: String) -> Bool {
        let text = normalize(message).trimmingCharacters(in: CharacterSet(charactersIn: " .!؟"))
        return text.range(of: #"^(?:لو سمحت )?(?:وقف|اوقف|بطل) متابعه (?:البناء|البيلد|(?:ال)?build)$"#,
                          options: .regularExpression) != nil
    }

    static func requestsResume(_ message: String) -> Bool {
        let text = normalize(message).trimmingCharacters(in: CharacterSet(charactersIn: " .!؟"))
        return ["كمل", "استكمل", "كمل المهمه", "تابع التنفيذ", "resume task"].contains(text)
    }

    static func requestsTask(_ message: String) -> Bool {
        normalize(message).range(of: #"^(?:(?:تمام|ماشي|طيب|لو سمحت|يلا|موافق)[،, ]+)*(?:ابدا|ابدء|نفذ|اشتغل|start|execute)\b.*(?:المهمه|مهمه|task)\s+(?:رقم\s+)?(?:\d{1,2}|الاول[ي]?|الثانيه?|التانيه|الثالثه?|التالته|الرابعه?|الخامسه?|السادسه|السابعه|الثامنه|التاسعه|العاشره)\b"#, options: .regularExpression) != nil
    }

    static func requestsCIReview(_ message: String) -> Bool {
        let text = normalize(message)
        return text.range(of: #"اختبار(?:ات)? (?:تكامل|شامل)|integration tests?|(?:البناء|الbuild|build|البيلد|github actions) (?:واقف|وقف|فشل|معلق|متعطل|stuck|failed)|^(?:لا[،, ]+|تمام[،, ]+|طيب[،, ]+)?(?:حلها|صلحها|اصلحها|عالجها|صلح|اصلح).{0,90}(?:هناك|البناء|البيلد|build)"#, options: .regularExpression) != nil
    }

    static func restrictRelease(_ messages: [String]) -> Bool {
        messages.contains { text in
            normalize(text).range(of: #"(?:متعملش|ما تعملش|ممنوع|بدون|لا تعمل|لا تشغل|no |do not |don't )[^.،]{0,40}(?:build|بناء|رفع|push)|مترفعش|لا ترفع"#, options: .regularExpression) != nil
        }
    }

    static func projectFollowup(_ message: String, history: [String]) -> Bool {
        if requestsCIReview(message) { return true }
        let text = normalize(message).trimmingCharacters(in: CharacterSet(charactersIn: " .!؟"))
        if text.range(of: #"^(?:تمام )?ارفع (?:ع|علي) (?:الحاويه العامه|المستودع العام|الريبو العام)(?: الموجوده?)?(?: بس| فقط)?$"#, options: .regularExpression) != nil {
            return true
        }
        let status = text.range(of: #"^(?:هل )?(?:في|فيه|فاضل) (?:مهام|حاجه|حاجات) (?:تاني|تانيه|باقيه)(?: كده)?$"#, options: .regularExpression) != nil
        let build = text.range(of: #"^(?:تمام )?(?:ابني|اعمل build|شغل البناء)(?: و(?:انشي|انشئ|انشا|اعمل)(?: (?:ال)?ipa)?)?(?: الاول| بس| فقط)?$"#, options: .regularExpression) != nil
        return (status || build) && history.suffix(32).contains {
            hasAny(normalize($0), ["github", "جيت هب", "المهمه", "مهام", "colabdeck", "تطبيق", "برمجه", "task", "tasks", "plan"])
        }
    }

    static func route(
        message: String,
        recentMessages: [(role: String, content: String)],
        model: String?,
        installedModels: [String] = [],
        api: ColabAPIClient?,
        taskRunIDs: [String] = [],
        localOnly: Bool = false,
        useLLM: Bool = false
    ) async -> ChatRouteDecision {
        let userOnly = recentMessages.filter { $0.role == "user" }.map(\.content)
        let local = classifyLocally(
            message: message,
            recentMessages: recentMessages.map(\.content),
            recentUserMessages: userOnly
        )
        var prior = userOnly.last == message ? Array(userOnly.dropLast()) : userOnly
        var target = normalize(message)
        while ["حاول", "حاول تاني", "retry", "try again"].contains(target), let previous = prior.popLast() {
            target = normalize(previous)
        }
        let hasGitHubHistory = prior.contains { $0.lowercased().contains("https://github.com/") }
        let clarification = target.hasPrefix("https://github.com/") && prior.last.map {
            normalize($0).range(of: #"^(?:ممكن |لو سمحت )?(?:شوف|بص|افحص|راجع|اعرض|هات|inspect|check|show|review).*(?:github|جيت\s*ها?ب|مستودع|ريبو|repo)"#, options: .regularExpression) != nil
        } == true
        let inspect = clarification || (target.range(of: #"^(?:ممكن |لو سمحت )?(?:شوف|بص|افحص|راجع|اعرض|هات|inspect|check|show|review)"#, options: .regularExpression) != nil
            && (hasAny(target, ["github", "github.com", "جيت هب", "جيت هاب", "جيتهاب", "جيتهب", "مستودع", "ريبو", "repo"])
                || (target.contains("المشروع") && hasGitHubHistory))
            && (!hasAny(target, ["وارفع", "وعدل", "واصلح", "وابني", "push", "deploy", "fix"])
                || hasAny(target, ["من غير", "بدون", "للقراءة", "read-only", "don't", "do not"])))
        let unavailable = ChatRouteDecision(
            shouldDelegate: true, confidence: 1, intentCategory: "github_inspection",
            reasonAR: "تعذّر تأكيد مسار القراءة فقط. اتصل بخادم محدّث وأعد طلب الفحص.",
            primaryAgent: "coding_agent", primaryAgentName: "GitHub", selectedAgents: [],
            recommendedTools: [], suggestedMode: "orchestrator", suggestedAction: "ask_repository",
            extractedURL: nil, refinedGoal: "", classifierSource: "local")
        let followup = projectFollowup(message, history: userOnly)
        let sequence = requestsTask(message) || followup
        let missingPlan = ChatRouteDecision(
            shouldDelegate: false, confidence: 1, intentCategory: "task_sequence",
            reasonAR: "تعذّر تأكيد المهمة من الخطة. اتصل بالخادم المحدّث وأعد الطلب.",
            primaryAgent: "coding_agent", primaryAgentName: "وكيل البرمجة", selectedAgents: [],
            recommendedTools: [], suggestedMode: "orchestrator", suggestedAction: "ask_task",
            extractedURL: nil, refinedGoal: "", classifierSource: "task_sequence")
        let fallback = sequence || (localOnly && local.shouldDelegate) ? missingPlan : (inspect ? unavailable : local)
        guard let api else { return fallback }
        let history = sequence ? recentMessages.filter { item in
            guard item.role == "user" else { return false }
            let text = normalize(item.content)
            return hasAny(text, ["github.com", "فرع", "branch", "مهمه", "مهام", "خطه", "task", "tasks", "plan", "متعملش", "ممنوع",
                                 "لا ترفع", "مترفعش", "بدون", "no build", "do not", "don't"])
        } : recentMessages
        let payloadMsgs = history.suffix(sequence ? 32 : 8).map { item -> [String: String] in
            if sequence {
                return ["role": "user", "content": item.content.count <= 4000 ? item.content : "[plan too long]"]
            }
            if inspect && item.role == "user" {
                // Never cut a repository or branch in half. Send only matching context lines.
                let lines = item.content.components(separatedBy: .newlines).filter {
                    let line = normalize($0)
                    return hasAny(line, ["github.com", "المستودع العام", "public repo", "فرع", "branch",
                                         "جيت هب", "جيت هاب", "جيتهاب", "جيتهب", "المشروع", "مستودع", "ريبو", "repo"])
                }
                let context = item.content.count <= 450 ? item.content : lines.joined(separator: "\n")
                return ["role": item.role, "content": context.count <= 4000 ? context : "https://github.com/"]
            }
            return ["role": item.role, "content": String(item.content.prefix(450))]
        }
        if let remote = try? await api.routeChatMessage(
            message: message,
            recentMessages: payloadMsgs,
            model: model,
            installedModels: installedModels,
            taskRunIDs: followup ? taskRunIDs : [],
            localOnly: localOnly,
            useLLM: useLLM && !followup
        ) {
            if requestsCIReview(message) {
                if remote.suggestedAction == "ask_repository" { return remote }
                guard remote.suggestedAction == "agent_run", remote.shouldDelegate,
                      remote.recommendedTools == ["github_inspect"],
                      remote.refinedGoal.hasPrefix("github_ci_") else { return unavailable }
                return remote
            }
            if localOnly && remote.suggestedAction == "agent_run" {
                let allowed = Set(["list_files", "search_files", "read_file", "patch_file", "write_file",
                                   "git_status_diff", "verify_app_project", "git_clone", "github_inspect"])
                guard !remote.recommendedTools.isEmpty, Set(remote.recommendedTools).isSubset(of: allowed)
                    else { return missingPlan }
            }
            if followup && (remote.shouldDelegate || !remote.recommendedTools.isEmpty ||
                !["ask_task","ask_repository","task_status","review_build","review_push"].contains(remote.suggestedAction)) {
                return missingPlan
            }
            if sequence && remote.classifierSource != "task_sequence" { return missingPlan }
            if inspect && remote.recommendedTools != ["github_inspect"] { return unavailable }
            return remote
        }
        return fallback
    }
}
