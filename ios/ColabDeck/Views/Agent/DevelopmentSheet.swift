import SwiftUI

struct DevelopmentSheet: View {
    let host: String?
    let model: String
    let hasToken: Bool
    let previous: String?
    let start: (String, Int, Bool, String?, String?) -> Void
    @Binding var goal: String
    @Environment(\.dismiss) private var dismiss
    @State private var steps = 6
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
                    Stepper("خطوات الدفعة · \(steps)", value: $steps, in: 1...16)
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
                        start(request, steps, sendToken, log.isEmpty ? nil : log, reuse ? previous : nil)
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
    @EnvironmentObject private var session: SessionManager
    @State private var preview: DevelopmentBuildPreview?
    @State private var approvedPush = false
    @State private var approvedBuild = false
    @State private var busy = false
    @State private var result: DevelopmentPublication?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading) {
            if let result {
                Text("تم رفع \(result.commit.prefix(9)). راجع نتيجة البناء على GitHub.")
                if let url = URL(string: "https://github.com/diabyelmagico28-lab/ColabDeck-Build-Lab/actions?query=branch%3A\(result.branch)") {
                    Link("متابعة البناء", destination: url)
                }
            } else {
                Button("مراجعة طلب الرفع والبناء") {
                    busy = true
                    approvedPush = false
                    approvedBuild = false
                    error = nil
                    Task {
                        defer { busy = false }
                        do { preview = try await client.developmentPreview(id) }
                        catch { self.error = error.localizedDescription }
                    }
                }.disabled(busy)
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .sheet(item: $preview) { plan in
            NavigationStack {
                Form {
                    Section("الوجهة") {
                        Text(plan.repository)
                        Text("\(plan.source) · \(plan.base.prefix(10))")
                        Text(plan.branch)
                        Text(plan.digest).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    Section("الملفات") {
                        ForEach(plan.files, id: \.self) { Text($0) }
                    }
                    Section {
                        Text("سيُرسل مفتاح GitHub إلى \(client.baseURLString) لإنشاء فرع جديد. لا يتغير main. حذف الفرع لاحقًا لا يسترجع دقائق البناء.")
                        Toggle("أوافق على رفع النسخة المراجعة", isOn: $approvedPush)
                        Text("الرفع لهذا الفرع يبدأ بناء IPA غير موقّع عبر GitHub Actions. رصيد الحساب غير معروف وقد تُحتسب رسوم.")
                        Toggle("أوافق على هذا البناء وتكلفته المحتملة", isOn: $approvedBuild)
                        if !client.permitsDevelopmentToken { Text("يلزم اتصال HTTPS لإرسال مفتاح GitHub.") }
                        if session.githubToken.isEmpty { Text("أضف مفتاح GitHub من إعدادات الجلسة.") }
                        Button("رفع وبدء بناء واحد") {
                            guard !busy else { return }
                            busy = true
                            let token = session.githubToken
                            Task {
                                defer { busy = false; preview = nil }
                                do {
                                    result = try await client.publishReviewedDevelopment(id, preview: plan, githubToken: token,
                                        approvePush: approvedPush, approveBuild: approvedBuild)
                                } catch { self.error = error.localizedDescription }
                            }
                        }
                        .disabled(busy || !approvedPush || !approvedBuild || !client.permitsDevelopmentToken || session.githubToken.isEmpty)
                    }.disabled(busy)
                }
                .navigationTitle("موافقة مستقلة")
                .interactiveDismissDisabled(busy)
                .toolbar { Button("إلغاء") { preview = nil }.disabled(busy) }
            }
        }
    }
}
