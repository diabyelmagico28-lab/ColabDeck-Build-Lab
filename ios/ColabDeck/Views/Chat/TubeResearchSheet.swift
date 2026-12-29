import SwiftUI
import SwiftData

struct TubeResearchSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var draft: String
    var chat: ChatConversation? = nil
    @Environment(\.modelContext) private var context

    private var baseline: TubeBaseline? {
        guard let data = chat?.youtubeBaseline else { return nil }
        do {
            return try JSONDecoder().decode(TubeBaseline.self, from: data)
        } catch {
            print("[ColabDeck] Failed to decode TubeBaseline: \(error.localizedDescription)")
            return nil
        }
    }
    @AppStorage("tube.channels") private var saved = ""
    @AppStorage("tube.region") private var region = "DE"
    @State private var key = TubeKey.read()
    @State private var mode = TubeMode.topic
    @State private var query = ""
    @State private var days = 7
    @State private var report: TubeReport?
    @State private var notice = ""
    @State private var search: Task<Void, Never>?
    @State private var task = "حلّل الأنماط واقترح ٥ أفكار أصلية مع افتتاحية لكل فكرة."
    private let tasks = [
        "حلّل الأنماط واقترح ٥ أفكار أصلية مع افتتاحية لكل فكرة.",
        "اقترح عناوين ووصفًا وكلمات مفتاحية وتصوّرًا للصورة المصغرة.",
        "اكتب سيناريو أصليًا مقسمًا إلى مشاهد مستلهمًا من الموضوعات الناجحة."
    ]
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var channels: [String] { saved.split(separator: "\n").map(String.init) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    SecureField("YouTube Data API v3", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    HStack {
                        Button("حفظ المفتاح") {
                            notice = TubeKey.save(key.trimmingCharacters(in: .whitespacesAndNewlines))
                                ? "تم الحفظ في Keychain" : "تعذر حفظ المفتاح"
                        }.disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Spacer()
                        Button("حذف المفتاح", role: .destructive) {
                            if TubeKey.save("") { key = ""; notice = "تم الحذف" }
                            else { notice = "تعذر الحذف" }
                        }
                    }.buttonStyle(.borderless)
                } footer: {
                    Text("الطلب يصل إلى Google مباشرة ويستهلك من حصتك. الحفظ اختياري على هذا الجهاز.")
                }
                .disabled(search != nil)
                Section {
                    Picker("البحث", selection: $mode) {
                        ForEach(TubeMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    if mode != .popular {
                        TextField(mode == .channel ? "@handle أو UC…" : "مثال: Was wäre wenn", text: $query)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    if mode == .channel {
                        Button("حفظ القناة للرجوع إليها") { saved = (channels + [term]).joined(separator: "\n") }
                            .disabled(term.isEmpty || term.contains("\n") || channels.contains(term))
                        ForEach(channels, id: \.self) { handle in
                            Button { query = handle } label: { Text(verbatim: handle) }
                                .swipeActions {
                                    Button("إزالة", role: .destructive) {
                                        saved = channels.filter { $0 != handle }.joined(separator: "\n")
                                    }
                                }
                        }
                    } else {
                        TextField("رمز البلد مثل DE أو EG", text: $region)
                            .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    }
                    if mode == .topic {
                        Picker("آخر", selection: $days) {
                            ForEach([1, 7, 30, 90], id: \.self) { Text("\($0) يوم").tag($0) }
                        }
                    }
                    Button("بحث وتحديث النتائج", action: run)
                        .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                            (mode != .popular && term.isEmpty) || (mode != .channel && region.count != 2))
                }.disabled(search != nil)
                if search != nil { ProgressView("جاري البحث…") }
                if !notice.isEmpty { Text(notice).font(.footnote) }
                if chat != nil && (report != nil || chat?.youtubeBaseline != nil) { comparisonPanel }
                if let report { results(report) }
            }
            .navigationTitle("أبحاث يوتيوب")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إغلاق") { dismiss() } }
            }
            .onDisappear { search?.cancel() }
        }
    }

    private var comparisonPanel: some View {
        Section {
            if let baseline {
                Text(baseline.observedAt, format: .dateTime.day().month().year().hour().minute())
                if let report {
                    let count = report.videos.filter { baseline.change(for: $0, at: report.timestamp) != nil }.count
                    Text("فيديوهات قابلة للمقارنة: \(count)")
                }
            }
            if let report {
                Button(chat?.youtubeBaseline == nil ? "حفظ قراءة للمقارنة" : "استبدال القراءة المحفوظة") {
                    saveBaseline(TubeBaseline(report: report))
                }
            }
            if chat?.youtubeBaseline != nil {
                Button("مسح القراءة", role: .destructive) { saveBaseline(nil) }
            }
        } header: {
            Text("قياس تغير المشاهدات")
        } footer: {
            Text("تُحفظ معرّفات الفيديوهات وعدّاداتها وتوقيت البحث محليًا لهذه المحادثة فقط. كرّر البحث بعد ساعة وحتى ٣٠ يومًا. تظهر الفروق للفيديوهات المشتركة فقط، وتُستبعد العدّادات المنخفضة عن القراءة السابقة. لا يوجد تحديث تلقائي.")
        }.disabled(search != nil)
    }

    private func saveBaseline(_ value: TubeBaseline?) {
        guard let chat else { return }
        let old = chat.youtubeBaseline
        do {
            let data = try value.map { try JSONEncoder().encode($0) }
            if chat.modelContext == nil { context.insert(chat) }
            chat.youtubeBaseline = data
            try context.save()
            report?.comparison = value
            notice = value == nil ? "تم مسح القراءة." : "تم حفظ القراءة للمقارنة التالية."
        } catch {
            chat.youtubeBaseline = old
            notice = "تعذّر حفظ التغيير على الجهاز."
        }
    }

    @ViewBuilder private func results(_ result: TubeReport) -> some View {
        Section(result.source) {
            Text("الترتيب بمتوسط المشاهدات في الساعة منذ النشر للفيديوهات الأقدم من ساعة. المضاعف يقارن بوسيط المعدلات في عينة القناة عند توفر ٥ فيديوهات مؤهلة على الأقل. قد تشمل العينة Shorts.")
                .font(.caption).foregroundStyle(.secondary)
            if !result.keywords.isEmpty {
                Text("وسوم متكررة: " + result.keywords.joined(separator: "، "))
            }
            Picker("المطلوب من النموذج", selection: $task) {
                ForEach(tasks, id: \.self) { Text($0).tag($0) }
            }
            Button("إضافة أول \(min(8, result.videos.count)) للمسودة") {
                draft += (draft.isEmpty ? "" : "\n\n") + result.draft(task: task)
                dismiss()
            }
            Text("راجع العناوين القادمة من يوتيوب قبل الإرسال. لا تحتاج هذه المهمة إلى صلاحيات ملفات أو أوامر.")
                .font(.caption)
        }
        ForEach(result.videos) { video in
            VStack(alignment: .leading, spacing: 5) {
                if let url = URL(string: video.link) {
                    Link(destination: url) { Text(verbatim: video.title) }
                }
                Text(verbatim: video.channel).font(.subheadline)
                Text(video.date, style: .date).font(.caption)
                Text(result.summary(video)).font(.caption.monospacedDigit())
            }
        }
    }

    private func run() {
        notice = ""
        report = nil
        let client = TubeClient(key: key.trimmingCharacters(in: .whitespacesAndNewlines))
        search = Task { @MainActor in
            defer { search = nil }
            do {
                var result = try await client.fetch(mode: mode, query: term, region: region.uppercased(), days: days)
                if !Task.isCancelled { result.comparison = baseline; report = result }
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }
}
