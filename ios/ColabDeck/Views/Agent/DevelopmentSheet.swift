import SwiftUI

struct DevelopmentSheet: View {
    let host: String?
    let model: String
    let hasToken: Bool
    let previous: String?
    let start: (String, Int, Bool, String?, String?, Int, AgentExecutionMode, Int) -> Void
    @Binding var goal: String
    @Environment(\.dismiss) private var dismiss
    @State private var steps = 6
    @State private var executionMode: AgentExecutionMode = .custom
    @State private var timeBudgetMinutes = 30
    @State private var tokenBudget = 128000
    @State private var sendToken = false
    @State private var logText = ""
    @State private var reuse = false

    var body: some View {
        NavigationStack {
            Form {
                Section("التعديل المطلوب") {
                    TextEditor(text: $goal).frame(minHeight: 110)
                    Text("\(goal.count) / 3000").font(.caption)
                }
                if previous != nil {
                    Toggle("استرجاع ملخص المهمة السابقة بعد مراجعته", isOn: $reuse)
                }
                DisclosureGroup("إصلاح أخطاء بناء سابق") {
                    Text("الصق سطور الخطأ فقط بعد إزالة الأسرار. يُرسَل النص للخادم ويُستخرج الملف والسطر ورسالة الخطأ للنموذج. لن يبدأ بناء جديد.")
                        .font(.footnote)
                    TextEditor(text: $logText)
                        .environment(\.layoutDirection, .leftToRight)
                        .font(.system(.caption, design: .monospaced)).frame(minHeight: 90)
                    if logText.unicodeScalars.count > 100000 {
                        Text("اختصر السجل إلى ١٠٠ ألف حرف").foregroundStyle(.orange)
                    }
                }
                Section("نسخة عمل منفصلة") {
                    Text("diabyelmagico28-lab/ColabDeck-Build-Lab").textSelection(.enabled)
                    Text(host ?? "اتصل بالخادم الرئيسي أولًا").foregroundStyle(.secondary)
                    Text(model)
                    Picker("نمط التنفيذ", selection: $executionMode) {
                        ForEach(AgentExecutionMode.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .onChange(of: executionMode) { _, mode in
                        if let value = mode.steps { steps = value }
                    }
                    Stepper("خطوات الدفعة · \(steps)", value: $steps, in: 1...80)
                        .disabled(executionMode != .custom)
                    Stepper("ميزانية الوقت: \(timeBudgetMinutes) دقيقة", value: $timeBudgetMinutes, in: 5...120, step: 5)
                    Stepper("ميزانية التوكنز: \(tokenBudget)", value: $tokenBudget, in: 8000...1000000, step: 8000)
                    if hasToken {
                        Toggle("إرسال مفتاح GitHub للخادم لقراءة المستودع الخاص", isOn: $sendToken)
                    } else {
                        Text("المستودع الخاص يتطلب مفتاح قراءة من إعدادات الجلسة.")
                    }
                }
                Section {
                    Text("استخدم خادمًا موثوقًا. تُحفظ النسخة والمهام عليه. راجع الفرع والخطة والتغييرات قبل تطبيقها. لن يتم البناء أو النشر. صدّر التعديلات قبل انتهاء الجلسة.")
                    if model.hasPrefix("gemini:") {
                        Text("تتطلب طلبات Google موافقتك وقد تكون مدفوعة.")
                    }
                    Button("فحص الفروع وبدء التخطيط") {
                        let request = goal.trimmingCharacters(in: .whitespacesAndNewlines)
                        dismiss()
                        let log = logText.trimmingCharacters(in: .whitespacesAndNewlines)
                        start(request, steps, sendToken, log.isEmpty ? nil : log, reuse ? previous : nil, tokenBudget, executionMode, timeBudgetMinutes * 60)
                    }
                    .disabled(host == nil || logText.unicodeScalars.count > 100000 || goal.trimmingCharacters(in: .whitespacesAndNewlines).count < 2 || goal.unicodeScalars.count > 3000)
                }
            }
            .navigationTitle("تطوير ColabDeck")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { dismiss() }
                }
            }
        }
    }
}

struct DevelopmentProgress: View {
    let run: AgentRunResponse
    let client: ColabAPIClient?
    @Binding var instruction: String
    @State private var patch: URL?
    @State private var notice: String?
    @State private var details = false

    var body: some View {
        VStack(alignment: .leading) {
            if run.status == "paused" {
                TextField("توجيه إضافي قبل الاستكمال", text: $instruction, axis: .vertical)
                    .lineLimit(1...3).textFieldStyle(.roundedBorder)
            }
            if let error = run.error { Text(error).foregroundStyle(.orange) }
            HStack {
                Button("سجل التنفيذ") { details = true }
                if ["completed", "paused"].contains(run.status) {
                    if let patch {
                        ShareLink(item: patch) { Label("حفظ التعديلات", systemImage: "square.and.arrow.up") }
                    } else {
                        Button("تنزيل التعديلات") {
                            guard let client else { return }
                            Task {
                                do {
                                    patch = try await client.developmentPatch(runID: run.runID)
                                    notice = nil
                                } catch { notice = error.localizedDescription }
                            }
                        }
                    }
                }
            }
            if run.status == "completed", let client { DevelopmentBuildButton(id: run.runID, client: client) }
            if let notice { Text(notice) }
        }
        .font(.footnote)
        .onChange(of: run.status) { _, _ in patch = nil; notice = nil }
        .sheet(isPresented: $details) {
            NavigationStack {
                List {
                    Text(run.goal)
                    ForEach(run.steps) { entry in
                        VStack(alignment: .leading) {
                            Text(entry.message)
                            if let output = entry.output {
                                Text(verbatim: output).font(.caption.monospaced()).textSelection(.enabled)
                            }
                        }
                    }
                }
                .navigationTitle("سجل التنفيذ")
                .toolbar { Button("إغلاق") { details = false } }
            }
        }
    }
}

private struct DevelopmentBuildButton: View {
    let id: String
    let client: ColabAPIClient
    @State private var review: DevelopmentFileReview?
    @State private var busy = false
    @State private var result: DevelopmentPublication?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading) {
            if let result {
                Text("تم نشر الفرع \(result.branch) — \(result.commit.prefix(9))")
                if let number = result.pr_number,
                   let url = URL(string: "https://github.com/diabyelmagico28-lab/ColabDeck-Build-Lab/pull/\(number)") {
                    Link("Draft PR #\(number)", destination: url)
                } else if result.pr_status == "unconfirmed" || result.pr_status == "pending" {
                    Text("تم نشر الفرع لكن لم يتم تأكيد إنشاء PR. تحقق من GitHub قبل المحاولة مجددًا.")
                        .foregroundStyle(.orange)
                }
                if let url = URL(string: "https://github.com/diabyelmagico28-lab/ColabDeck-Build-Lab/actions?query=branch%3A\(result.branch)") {
                    Link("متابعة CI على GitHub", destination: url)
                }
            } else {
                Button("مراجعة التعديلات ملف بملف") {
                    busy = true
                    error = nil
                    Task {
                        defer { busy = false }
                        do { review = try await client.developmentFileReview(id) }
                        catch { self.error = error.localizedDescription }
                    }
                }.disabled(busy)
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .sheet(item: $review) { manifest in
            DevelopmentReviewSheet(id: id, client: client, review: manifest) { publication in
                result = publication
                review = nil
            }
        }
    }
}

private struct DevelopmentReviewSheet: View {
    let id: String
    let client: ColabAPIClient
    let review: DevelopmentFileReview
    let onPublished: (DevelopmentPublication) -> Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: SessionManager
    @State private var decisions: [String: Bool] = [:]
    @State private var buildBranch = false
    @State private var createPR = false
    @State private var plan: DevelopmentReviewPlan?
    @State private var approvePush = false
    @State private var approveBuild = false
    @State private var approvePR = false
    @State private var busy = false
    @State private var error: String?

    private var accepted: [String] { review.files.map(\.path).filter { decisions[$0] == true } }
    private var rejected: [String] { review.files.map(\.path).filter { decisions[$0] == false } }

    var body: some View {
        NavigationStack {
            Form {
                Section("المستودع") {
                    Text(review.repository).font(.footnote)
                    Text("\(review.source) — \(review.base.prefix(10))")
                    Text("\(accepted.count) قبول · \(rejected.count) رفض · \(review.files.count - decisions.count) بدون قرار")
                }
                Section("الملفات") {
                    ForEach(review.files) { file in
                        VStack(alignment: .leading, spacing: 8) {
                            NavigationLink {
                                DevelopmentDiffView(id: id, client: client, review: review, file: file)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(file.path).font(.footnote.monospaced()).textSelection(.enabled)
                                    HStack {
                                        Text("+\(file.additions)").foregroundStyle(.green)
                                        Text("−\(file.deletions)").foregroundStyle(.red)
                                        Text(file.status).foregroundStyle(.secondary)
                                    }.font(.caption)
                                }
                            }
                            if file.group != nil {
                                Text("ملفات مترابطة مع الدفاتر؛ القرار يشمل المجموعة.").font(.caption).foregroundStyle(.secondary)
                            }
                            if !file.publishable {
                                Text("نشر حذف الملف غير مدعوم. يمكن رفضه.").font(.caption).foregroundStyle(.orange)
                            }
                            HStack {
                                Button {
                                    decide(file, true)
                                } label: {
                                    Label(decisions[file.path] == true ? "مقبول" : "قبول", systemImage: decisions[file.path] == true ? "checkmark.circle.fill" : "checkmark.circle")
                                }
                                .buttonStyle(.borderless).tint(.green)
                                .disabled(!groupFiles(file).allSatisfy(\.publishable))
                                Spacer()
                                Button {
                                    decide(file, false)
                                } label: {
                                    Label(decisions[file.path] == false ? "مرفوض" : "رفض", systemImage: decisions[file.path] == false ? "xmark.circle.fill" : "xmark.circle")
                                }.buttonStyle(.borderless).tint(.red)
                            }
                        }.padding(.vertical, 3)
                    }
                }.disabled(busy)
                Section("خطة النشر") {
                    Toggle("فرع Build بدل فرع Review", isOn: $buildBranch)
                    Toggle("إنشاء Draft PR", isOn: $createPR)
                        .disabled(review.source != "lab-phase-4")
                    Text("الملفات المرفوضة لا تُنشر ولا تُحذف من مساحة العمل. إنشاء الفرع أو PR قد يشغّل CI تلقائيًا حسب إعدادات GitHub.")
                        .font(.footnote)
                    Button("معاينة خطة النشر") {
                        prepare()
                    }.disabled(decisions.count != review.files.count || accepted.isEmpty)
                }.disabled(busy)
                if let plan {
                    Section("الموافقة النهائية") {
                        Text(plan.branch).font(.caption.monospaced())
                        Text(plan.digest).font(.caption.monospaced()).textSelection(.enabled)
                        Text("نشر \(plan.files.count) ملف، استبعاد \(plan.rejected_files.count) ملف.")
                        if plan.create_pr { Text("Draft PR → \(plan.source)") }
                        Text("المفتاح سيُرسل إلى \(client.baseURLString) عبر HTTPS لتنفيذ الخطة فقط.")
                            .font(.caption)
                        Toggle("أوافق على نشر الفرع الجديد", isOn: $approvePush)
                        Toggle("أوافق على تشغيل CI/Build المحتمل", isOn: $approveBuild)
                        if plan.create_pr { Toggle("أوافق على إنشاء Draft PR", isOn: $approvePR) }
                        if !client.permitsDevelopmentToken { Text("يلزم HTTPS لإرسال مفتاح GitHub.") }
                        if session.githubToken.isEmpty { Text("أضف مفتاح GitHub في الإعدادات أولًا.") }
                        Button("تنفيذ الخطة المعتمدة") { publish(plan) }
                            .disabled(!approvePush || !approveBuild || (plan.create_pr && !approvePR)
                                      || !client.permitsDevelopmentToken || session.githubToken.isEmpty)
                    }.disabled(busy)
                }
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("مراجعة Diff")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(busy)
            .onChange(of: buildBranch) { _, _ in invalidate() }
            .onChange(of: createPR) { _, _ in invalidate() }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("إغلاق") { dismiss() }.disabled(busy) } }
        }
    }

    private func groupFiles(_ file: DevelopmentReviewFile) -> [DevelopmentReviewFile] {
        guard let group = file.group else { return [file] }
        return review.files.filter { $0.group == group }
    }

    private func decide(_ file: DevelopmentReviewFile, _ accept: Bool) {
        for item in groupFiles(file) { decisions[item.path] = accept }
        invalidate()
    }

    private func invalidate() {
        plan = nil
        approvePush = false
        approveBuild = false
        approvePR = false
        error = nil
    }

    private func prepare() {
        invalidate()
        busy = true
        let yes = accepted, no = rejected, build = buildBranch, pr = createPR
        Task {
            defer { busy = false }
            do {
                plan = try await client.developmentReviewPlan(id, review: review, accepted: yes, rejected: no,
                                                              buildBranch: build, createPR: pr)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func publish(_ plan: DevelopmentReviewPlan) {
        busy = true
        let token = session.githubToken, push = approvePush, build = approveBuild, pr = approvePR
        Task {
            defer { busy = false }
            do {
                let publication = try await client.publishFileReview(id, plan: plan, githubToken: token,
                                                                     approvePush: push, approveBuild: build, approvePR: pr)
                onPublished(publication)
            } catch {
                invalidate()
                self.error = error.localizedDescription
            }
        }
    }
}

private struct DevelopmentDiffView: View {
    let id: String
    let client: ColabAPIClient
    let review: DevelopmentFileReview
    let file: DevelopmentReviewFile
    @State private var page: DevelopmentDiffPage?
    @State private var history: [Int] = []
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading) {
            if let page {
                Text("\(page.offset)–\(page.end) / \(page.total_bytes) bytes")
                    .font(.caption.monospaced())
                ScrollView([.horizontal, .vertical]) {
                    Text(verbatim: page.content)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .environment(\.layoutDirection, .leftToRight)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button("السابق") {
                        if let target = history.last { load(target, backward: true) }
                    }.disabled(busy || history.isEmpty)
                    Spacer()
                    Button("التالي") {
                        if let target = page.next_offset { load(target, backward: false) }
                    }.disabled(busy || page.next_offset == nil)
                }
            }
            if busy { ProgressView() }
            if let error {
                Text(error).foregroundStyle(.red)
                if page == nil { Button("إعادة المحاولة") { load(0, backward: false) }.disabled(busy) }
            }
        }
        .padding()
        .navigationTitle(file.path)
        .navigationBarTitleDisplayMode(.inline)
        .task { if page == nil && !busy { load(0, backward: false) } }
    }

    private func load(_ offset: Int, backward: Bool) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let newPage = try await client.developmentFileDiff(id, review: review, file: file, offset: offset)
                if backward { _ = history.popLast() }
                else if let page { history.append(page.offset) }
                page = newPage
            } catch { self.error = error.localizedDescription }
        }
    }
}


/// Shared server-backed progress for chat and Agent Workspace. Counts describe a
/// particular plan or review, never a fabricated overall completion percentage.
struct AgentRunProgressView: View {
    let run: AgentRunResponse
    @State private var expanded = false

    private func phaseLabel(_ phase: String) -> String {
        switch phase {
        case "planning", "planner": return "إعداد الخطة"
        case "executing", "worker": return "تنفيذ المهمة"
        case "reviewing", "review", "reviewer": return "مراجعة التعديلات"
        case "reviewed": return "اكتملت المراجعة"
        case "completed": return "اكتمل التنفيذ"
        case "preparing": return "تهيئة التنفيذ"
        default: return "متابعة التنفيذ"
        }
    }

    var body: some View {
        if let progress = run.progress {
            VStack(alignment: .leading, spacing: 6) {
                if !progress.available {
                    Label("تعذر قراءة نقطة التقدم؛ أعد الاتصال", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                } else {
                    HStack {
                        Text(phaseLabel(progress.phase)).fontWeight(.semibold)
                        Spacer()
                        if let turn = progress.turn {
                            Text("الخطوات المسجلة: \(turn)").monospacedDigit()
                        } else if let steps = progress.batchSteps {
                            Text("خطوات الدفعة: \(steps)").monospacedDigit()
                        }
                    }
                    if let done = progress.taskCompleted, let total = progress.taskTotal, total > 0 {
                        Text("المهام المنجزة: \(done) / \(total)").monospacedDigit()
                        ProgressView(value: Double(max(0, min(done,total))), total: Double(total))
                    }
                    if let done = progress.reviewCompleted, let total = progress.reviewTotal, total > 0 {
                        Text("أجزاء المراجعة المعتمدة: \(done) / \(total)").monospacedDigit()
                        ProgressView(value: Double(max(0, min(done,total))), total: Double(total))
                    }
                    if let tool = progress.activeTool, run.status == "running" {
                        Text(tool).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    if !progress.tasks.isEmpty {
                        DisclosureGroup("خطة التنفيذ", isExpanded: $expanded) {
                            ForEach(progress.tasks) { task in
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: task.status == "done" ? "checkmark.circle.fill" :
                                            task.status == "running" ? "arrow.clockwise" : "circle")
                                        .foregroundStyle(task.status == "done" ? Color.green : Color.secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(task.title).foregroundStyle(.primary)
                                        Text(task.repair ? "إصلاح · \(task.agent)" : task.agent)
                                            .font(.caption2)
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }
                }
                if progress.recoveryRequired {
                    Label("يوجد إجراء غير مؤكد؛ راجع الاستعادة قبل المتابعة", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.vertical, 4)
        }
    }
}
