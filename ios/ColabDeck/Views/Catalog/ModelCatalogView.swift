import SwiftUI

struct ModelCatalogView: View {
    @EnvironmentObject private var session: SessionManager
    @State private var selectedCategory: ModelCategory? = nil
    @State private var searchText = ""
    @AppStorage("deck.model.favorites") private var savedFavorites = ""
    @State private var favoritesOnly = false
    @State private var safetyFilter = "all"
    @State private var pendingInstallModel: AIModelItem?
    @State private var showGGUFQuantSheet = false
    @State private var quantSourcePath = ""
    @State private var quantTarget = "Q4_K_M"
    @State private var quantStatusMessage: String?
    @State private var quantErrorMessage: String?
    @State private var isQuantizing = false
    @State private var compareIDs: Set<String> = []
    @State private var comparing = false
    @State private var studioModel: AIModelItem?

    private var favorites: Set<String> {
        Set(savedFavorites.components(separatedBy: "\n").filter { !$0.isEmpty })
    }

    private var comparison: [AIModelItem] {
        session.catalog.filter { compareIDs.contains($0.id) }
    }
    @State private var showCustomPullSheet = false
    @State private var customTag = ""
    @State private var importSource = "ollama"
    @State private var importCategory = "llm"
    @State private var importQuant = "Q4"
    @State private var isAnalyzingImport = false
    @State private var isSubmittingImport = false
    @State private var importPlan: GPUPlanResponse?
    @State private var importError: String?

    private let importQuantOptions = ["FP16", "BF16", "INT8", "Q8", "Q6", "Q5", "Q4", "INT4"]

    private var filteredModels: [AIModelItem] {
        session.catalog.filter { item in
            let matchesCat = (selectedCategory == nil) || (item.category == selectedCategory)
            let matchesSafety: Bool = {
                switch safetyFilter {
                case "uncensored": return item.uncensored
                case "filtered": return item.category == .llm && !item.uncensored
                default: return true
                }
            }()
            let matchesSearch = searchText.isEmpty
                || item.name.localizedCaseInsensitiveContains(searchText)
                || item.arabicSummary.localizedCaseInsensitiveContains(searchText)
                || item.id.localizedCaseInsensitiveContains(searchText)
                || item.tags.contains { $0.localizedCaseInsensitiveContains(searchText) }
            return matchesCat && matchesSafety && matchesSearch && (!favoritesOnly || favorites.contains(item.id))
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if !session.connectionState.isConnected {
                    ContentUnavailableView {
                        Label("وصّل الجلسة لاختيار نموذج", systemImage: "cloud.slash")
                    } description: {
                        Text("بعد الربط هنظهر لك النماذج المتوافقة مع موارد الجلسة.")
                    } actions: {
                        if session.selectedBackend == .kaggle || session.selectedBackend == .colab {
                            Button(session.selectedBackend == .kaggle ? "فتح Kaggle في المتصفح المدمج" : (session.usesDrive ? "فتح Google Drive" : "فتح Colab")) {
                                session.openColabLauncher()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 14) {
                            gpuStatusBar
                            categoryChips
                            if filteredModels.isEmpty {
                                ContentUnavailableView("لا توجد نماذج مطابقة", systemImage: "magnifyingglass")
                            }
                            let knownIDs = Set(session.catalog.flatMap { [$0.id, $0.repoOrTag] })
                            let customActive = session.installProgress.filter { !knownIDs.contains($0.key) }.sorted { $0.key < $1.key }
                            if !customActive.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("تحميلات مخصّصة جارية")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.secondary)
                                    ForEach(customActive, id: \.key) { tag, prog in
                                        VStack(alignment: .leading, spacing: 6) {
                                            HStack {
                                                Text(tag)
                                                    .font(.subheadline.monospaced().weight(.semibold))
                                                Spacer()
                                                Text("\(Int(prog.percent))%")
                                                    .font(.caption.monospacedDigit())
                                            }
                                            Text(prog.status)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                            ProgressView(value: min(max(prog.percent, 0), 100), total: 100)
                                                .tint(Color(red: 0.05, green: 0.52, blue: 0.45))
                                        }
                                        .padding(12)
                                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                                    }
                                }
                            }
                            LazyVStack(spacing: 12) {
                                ForEach(filteredModels) { model in
                                    modelActions(model)
                                    ModelRowCard(
                                        model: model,
                                        isActive: session.activeModelID == model.id || session.activeModelID == model.repoOrTag,
                                        progress: session.installProgress[model.id] ?? session.installProgress[model.repoOrTag],
                                        onInstall: {
                                            if model.compatibility == .incompatible || model.compatibility == .quantized {
                                                pendingInstallModel = model
                                            } else {
                                                Task { await session.installModel(model.id, category: model.category) }
                                            }
                                        },
                                        onSelect: {
                                            if model.category == .llm {
                                                session.selectActiveModel(model.id)
                                            } else {
                                                studioModel = model
                                            }
                                        },
                                        onDelete: {
                                            Task { await session.deleteModel(model.id) }
                                        }
                                    )
                                }
                            }
                        }
                        .padding()
                    }
                    .background(Color(.systemBackground))
                    .refreshable {
                        await session.refreshStatus()
                    }
                }
            }
            .navigationTitle("مكتبة النماذج")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "ابحث عن نموذج (مثل Qwen أو Wan2.1)")
            .toolbar {
                if session.connectionState.isConnected {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        NavigationLink {
                            GPUDashboardView()
                        } label: {
                            Image(systemName: "chart.bar.xaxis")
                        }
                        .accessibilityLabel("لوحة GPU Orchestrator")

                        Button {
                            Task { await session.unloadAllModels() }
                        } label: {
                            Image(systemName: "memorychip")
                        }
                        .accessibilityLabel("تفريغ الذاكرة")
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button {
                            quantErrorMessage = nil
                            quantStatusMessage = nil
                            showGGUFQuantSheet = true
                        } label: {
                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                        }
                        .accessibilityLabel("ضغط ملف GGUF")

                        Button {
                            importError = nil
                            importPlan = nil
                            showCustomPullSheet = true
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("استيراد نموذج")
                    }
                }
            }
            .sheet(item: $studioModel) { model in
                if let client = session.client {
                    StudioJobSheet(model: model, client: client)
                } else {
                    Text("أعد الاتصال بالخادم")
                }
            }
            .sheet(isPresented: $comparing) {
                NavigationStack {
                    List {
                        ForEach(comparison) { model in
                            Section(model.name) {
                                Text(model.repoOrTag).font(.caption).textSelection(.enabled)
                                LabeledContent("الحجم بالجيجابايت", value: String(model.sizeGB))
                                LabeledContent("ذاكرة فيديو تقديرية", value: "\(model.minVRAMGB) – \(model.recommendedVRAMGB) GB")
                                LabeledContent("التوافق التقديري", value: model.compatibility.arabicBadge)
                                if model.supportsVision { Label("يدعم الصور", systemImage: "photo") }
                                if model.supportsThinking { Label("يدعم الاستدلال", systemImage: "brain") }
                                Text(model.tags.joined(separator: " · ")).font(.caption)
                                Text(model.installed ? "مثبّت" : "غير مثبّت")
                            }
                        }
                    }
                    .navigationTitle("مقارنة النماذج")
                    .toolbar { Button("إغلاق") { comparing = false } }
                }
            }
            .sheet(isPresented: $showCustomPullSheet) {
                importAnalyzerSheet
            }
            .sheet(isPresented: $showGGUFQuantSheet) {
                ggufQuantSheet
            }
            .alert("تحذير حجم الذاكرة (VRAM)", isPresented: Binding(
                get: { pendingInstallModel != nil },
                set: { if !$0 { pendingInstallModel = nil } }
            )) {
                Button("اختيار نسخة أصغر (Q4)") {
                    if let m = pendingInstallModel {
                        customTag = m.repoOrTag
                        importSource = m.repoOrTag.lowercased().hasPrefix("hf.co/") ? "huggingface" : "ollama"
                        importCategory = m.category == .videoGen ? "video_gen" : "llm"
                        importQuant = "Q4"
                        importPlan = nil
                        importError = nil
                        showCustomPullSheet = true
                    }
                    pendingInstallModel = nil
                }
                Button("تثبيت على أي حال") {
                    if let m = pendingInstallModel {
                        Task { await session.installModel(m.id, category: m.category) }
                    }
                    pendingInstallModel = nil
                }
                Button("إلغاء", role: .cancel) { pendingInstallModel = nil }
            } message: {
                if let m = pendingInstallModel {
                    Text("\(m.name) مصنّف «\(m.compatibility.arabicBadge)» (يتطلب \(m.minVRAMGB)–\(m.recommendedVRAMGB) GB VRAM). هل تريد تحليل نسخة Q4 أصغر أو المتابعة كما هو؟")
                }
            }
        }
    }

    private var importAnalyzerSheet: some View {
        NavigationStack {
            Form {
                Section("مصدر الاستيراد") {
                    Picker("المصدر", selection: $importSource) {
                        Text("Ollama").tag("ollama")
                        Text("Hugging Face").tag("huggingface")
                        Text("GGUF").tag("gguf")
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: importSource) { _, newVal in
                        if newVal == "ollama" {
                            importCategory = "llm"
                        }
                        importPlan = nil
                    }

                    if importSource != "ollama" {
                        Picker("نوع النموذج", selection: $importCategory) {
                            Text("محادثة / برمجة (LLM)").tag("llm")
                            Text("توليد فيديو (Diffusers)").tag("video_gen")
                        }
                        .pickerStyle(.menu)
                        .onChange(of: importCategory) { _, newCat in
                            importQuant = newCat == "video_gen" ? "FP16" : "Q4"
                            importPlan = nil
                        }
                    }

                    Picker("مستوى الضغط المتوقع", selection: $importQuant) {
                        ForEach(importQuantOptions, id: \.self) { q in
                            Text(q).tag(q)
                        }
                    }
                    .pickerStyle(.menu)
                    .onChange(of: importQuant) { _, _ in
                        importPlan = nil
                    }
                }

                Section("معرّف أو رابط النموذج") {
                    TextField(
                        importSource == "ollama"
                            ? "مثال: qwen3:14b أو deepseek-coder-v2:16b"
                            : "مثال: https://huggingface.co/owner/repo أو owner/repo",
                        text: $customTag
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .environment(\.layoutDirection, .leftToRight)

                    Button {
                        Task { await analyzeImportModel() }
                    } label: {
                        HStack {
                            if isAnalyzingImport {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "slider.horizontal.3")
                            }
                            Text("تحليل التوافق والضغط قبل التثبيت")
                        }
                    }
                    .disabled(
                        isAnalyzingImport
                            || customTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || session.client == nil
                    )

                    Text("لا يستبدل التطبيق نموذجك الحالي تلقائيًا بعد التثبيت. الحجم على القرص يختلف عن ذاكرة التشغيل.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let importError {
                    Section {
                        Text(importError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                if let plan = importPlan {
                    Section("نتيجة تحليل الذاكرة (\(plan.quantization))") {
                        HStack {
                            Text(plan.strategyArabicLabel)
                                .font(.subheadline.weight(.bold))
                            Spacer()
                            Text(String(format: "%.1f GB", plan.estimatedVRAMGB))
                                .font(.caption.monospacedDigit().weight(.bold))
                                .foregroundStyle(plan.oomRisk == "high" ? .red : (plan.oomRisk == "medium" ? .orange : .green))
                        }
                        Text(plan.reason)
                            .font(.caption)
                        if let warning = plan.warning, !warning.isEmpty {
                            Text(warning)
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        ForEach(plan.quantizationOptions) { opt in
                            HStack {
                                Text(opt.preset)
                                    .font(.caption.monospaced().weight(.bold))
                                    .frame(width: 44, alignment: .leading)
                                Text(String(format: "%.1f GB", opt.estimatedVRAMGB))
                                    .font(.caption.monospacedDigit())
                                Spacer()
                                Text(opt.qualityLabel)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(opt.fitVerdict)
                                    .font(.caption2.weight(.semibold))
                            }
                        }
                    }
                }

                Section {
                    Button("Qwen 3 · 14B (برمجة ومحادثة عامة)") {
                        importSource = "ollama"; importCategory = "llm"; customTag = "qwen3:14b"
                    }
                    Button("DeepSeek Coder V2 · 16B (برمجة)") {
                        importSource = "ollama"; importCategory = "llm"; customTag = "deepseek-coder-v2:16b"
                    }
                    Button("Dolphin 3 · 8B (قيود أقل)") {
                        importSource = "ollama"; importCategory = "llm"; customTag = "dolphin3:8b"
                    }
                    Button("Dolphin Llama 3 · 8B · Q4_K_M · 4.9 GB") {
                        importSource = "ollama"; importCategory = "llm"; customTag = "dolphin-llama3:8b-v2.9-q4_K_M"
                    }
                    Button("Dolphin Llama 3 · 8B · Q5_K_M · 5.7 GB") {
                        importSource = "ollama"; importCategory = "llm"; customTag = "dolphin-llama3:8b-v2.9-q5_K_M"
                    }
                    Link("عرض الإصدارات على Ollama", destination: URL(string: "https://ollama.com/library/dolphin-llama3/tags")!)
                } header: {
                    Text("نسخ جاهزة للاستيراد")
                } footer: {
                    Text("اضغط لاختيار النسخة ثم اضغط تحليل أو تثبيت. Q4 أصغر وQ5/Q8 يحتفظ بدقة أكبر. نماذج Dolphin ذات قيود أقل وقد تنتج محتوى غير مناسب؛ راجع الردود والتراخيص قبل الاستخدام.")
                }
            }
            .navigationTitle("استيراد وتحليل نموذج")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { showCustomPullSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await submitImportModel() }
                    } label: {
                        if isSubmittingImport {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("استيراد وتثبيت")
                        }
                    }
                    .disabled(
                        isSubmittingImport
                            || customTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || session.client == nil
                    )
                }
            }
        }
    }

    private func analyzeImportModel() async {
        guard let api = session.client else { return }
        let ref = customTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ref.isEmpty else { return }
        isAnalyzingImport = true
        importError = nil
        defer { isAnalyzingImport = false }
        do {
            importPlan = try await api.planGPUModel(modelID: ref, quantization: importQuant, numCtx: 8192)
        } catch {
            importError = error.localizedDescription
        }
    }

    private func submitImportModel() async {
        guard let api = session.client else { return }
        let ref = customTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ref.isEmpty else { return }
        isSubmittingImport = true
        importError = nil
        defer { isSubmittingImport = false }
        do {
            _ = try await api.importModel(
                sourceType: importSource,
                reference: ref,
                category: importCategory,
                quantization: importCategory == "video_gen" ? nil : importQuant
            )
            await session.syncRunningJobs()
            showCustomPullSheet = false
            customTag = ""
            importPlan = nil
            session.statusBanner = "بدأ استيراد النموذج على الخادم."
        } catch {
            importError = error.localizedDescription
        }
    }

    private var gpuStatusBar: some View {
        HStack {
            Image(systemName: "cpu.fill")
                .foregroundStyle(.cyan)
            Text(session.health?.gpu.shortSummary ?? "جارٍ فحص GPU...")
                .font(.footnote.weight(.semibold))
            Spacer()
            Text("\(session.catalog.count) نموذج")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func modelActions(_ model: AIModelItem) -> some View {
        let favorite = favorites.contains(model.id)
        let selected = compareIDs.contains(model.id)
        return HStack {
            Button {
                var ids = favorites
                if favorite { ids.remove(model.id) } else { ids.insert(model.id) }
                savedFavorites = ids.sorted().joined(separator: "\n")
            } label: {
                Image(systemName: favorite ? "star.fill" : "star")
            }
            .accessibilityLabel(favorite ? "إزالة من المفضلة" : "إضافة للمفضلة")
            Text(model.name).lineLimit(1).font(.caption)
            Spacer()
            Button(selected ? "إلغاء المقارنة" : "للمقارنة") {
                if selected { compareIDs.remove(model.id) } else { compareIDs.insert(model.id) }
            }
            .disabled(!selected && comparison.count >= 3)
        }
        .buttonStyle(.borderless)
        .font(.footnote)
    }

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if !comparison.isEmpty {
                    chipButton(title: "مقارنة (\(comparison.count))", isSelected: true) { comparing = true }
                        .disabled(comparison.count < 2)
                    Button("مسح") { compareIDs.removeAll() }
                }
                chipButton(title: "المفضلة", isSelected: favoritesOnly) { favoritesOnly.toggle() }
                chipButton(title: "قيود أقل", isSelected: safetyFilter == "uncensored") {
                    safetyFilter = (safetyFilter == "uncensored") ? "all" : "uncensored"
                }
                chipButton(title: "مفلتر قياسي", isSelected: safetyFilter == "filtered") {
                    safetyFilter = (safetyFilter == "filtered") ? "all" : "filtered"
                }
                chipButton(title: "الكل", isSelected: selectedCategory == nil && !favoritesOnly && safetyFilter == "all") {
                    favoritesOnly = false
                    safetyFilter = "all"
                    selectedCategory = nil
                }
                ForEach(ModelCategory.allCases) { cat in
                    chipButton(title: cat.arabicTitle, isSelected: selectedCategory == cat) {
                        selectedCategory = cat
                    }
                }
            }
        }
    }

    private var ggufQuantSheet: some View {
        NavigationStack {
            Form {
                Section("ضغط ملف GGUF محليًا على الخادم") {
                    TextField("مسار ملف .gguf داخل workspace", text: $quantSourcePath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .environment(\.layoutDirection, .leftToRight)
                    Picker("درجة الضغط المستهدفة", selection: $quantTarget) {
                        ForEach(["Q4_K_M", "Q5_K_M", "Q6_K", "Q8_0", "Q4_0"], id: \.self) { q in
                            Text(q).tag(q)
                        }
                    }
                    Button {
                        Task { await submitGGUFQuantize() }
                    } label: {
                        HStack {
                            if isQuantizing { ProgressView().controlSize(.small) }
                            Text("بدء الضغط عبر llama-quantize")
                        }
                    }
                    .disabled(isQuantizing || session.client == nil || quantSourcePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Text("يتطلب تثبيت أداة llama-quantize على خادم Colab/Kaggle. لا يستبدل الملف الأصلي.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let msg = quantStatusMessage {
                    Section { Text(msg).font(.caption).foregroundStyle(.green) }
                }
                if let err = quantErrorMessage {
                    Section { Text(err).font(.caption).foregroundStyle(.red) }
                }
            }
            .navigationTitle("ضغط GGUF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("إغلاق") { showGGUFQuantSheet = false }
                }
            }
        }
    }

    private func submitGGUFQuantize() async {
        guard let api = session.client else { return }
        isQuantizing = true
        quantErrorMessage = nil
        quantStatusMessage = nil
        defer { isQuantizing = false }
        do {
            let res = try await api.quantizeGGUF(
                sourcePath: quantSourcePath.trimmingCharacters(in: .whitespacesAndNewlines),
                quantType: quantTarget
            )
            quantStatusMessage = res.message
        } catch {
            quantErrorMessage = error.localizedDescription
        }
    }

    private func chipButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    isSelected ? Color.accentColor : Color(.secondarySystemGroupedBackground),
                    in: Capsule()
                )
                .foregroundStyle(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }
}
