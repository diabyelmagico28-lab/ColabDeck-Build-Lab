import SwiftUI

struct GPUDashboardView: View {
    @EnvironmentObject private var session: SessionManager
    @State private var data: GPUOrchestratorResponse?
    @State private var isLoading = false
    @State private var autoRefresh = true
    @State private var errorMessage: String?
    @State private var statusMessage: String?
    @State private var isUnloading = false

    // Model & Quantization Analyzer state
    @State private var analyzeModelID = ""
    @State private var analyzeQuantization = "Q4"
    @State private var analyzeNumCtx = 8192
    @State private var isAnalyzing = false
    @State private var planResult: GPUPlanResponse?
    @State private var selectedNodeID: UUID? = nil
    @State private var showDistributedSheet = false

    private let quantizationPresets = ["FP16", "BF16", "INT8", "Q8", "Q6", "Q5", "Q4", "INT4"]
    private let contextPresets = [4096, 8192, 16384, 32768]

    private var activeClient: ColabAPIClient? {
        if let id = selectedNodeID, let node = session.poolNodes.first(where: { $0.id == id }) {
            return session.nodeClient(for: node)
        }
        return session.client
    }

    private var isSelectedNodeConnected: Bool {
        if let id = selectedNodeID {
            return session.nodeStates[id]?.status.isConnected == true
        }
        return session.connectionState.isConnected
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if !session.poolNodes.isEmpty || session.connectedNodeCount > 1 {
                    multiNodeOverviewCard
                }

                if !isSelectedNodeConnected {
                    ContentUnavailableView {
                        Label("غير متصل بخادم GPU", systemImage: "cpu.fill")
                    } description: {
                        Text("اتصل بـ Colab أو Kaggle أو خادم GPU لعرض قراءات الكروت الحقيقية وتحليل النماذج.")
                    }
                } else {
                    if let errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                            Text(errorMessage)
                                .font(.caption)
                            Spacer()
                        }
                        .padding(12)
                        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(.red)
                    }

                    if let statusMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                            Text(statusMessage)
                                .font(.caption)
                            Spacer()
                        }
                        .padding(12)
                        .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(.green)
                    }

                    Button {
                        showDistributedSheet = true
                    } label: {
                        Label("دمج الطبقات لنموذج كبير (llama.cpp RPC)", systemImage: "point.3.connected.trianglepath.dotted")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)

                    if let d = data {
                        gpuCardsSection(d)
                        systemMetricsCard(d)
                        plannedVsVerifiedCard(d.plannedVsVerified)
                        loadedModelsCard(d)
                        tasksQueueCard(active: d.activeTasks, pending: d.pendingTasks)
                        modelAnalyzerCard
                        decisionLogsCard(d.decisionLogs)
                    } else if isLoading {
                        VStack(spacing: 10) {
                            ProgressView()
                            Text("جارٍ قراءة بيانات العتاد من الخادم...")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 40)
                    } else {
                        modelAnalyzerCard
                    }
                }
            }
            .padding()
        }
        .background(Color(.systemBackground))
        .navigationTitle("لوحة GPU Orchestrator")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showDistributedSheet) {
            DistributedShardingSheet().environmentObject(session)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 10) {
                    Button {
                        autoRefresh.toggle()
                    } label: {
                        Image(systemName: autoRefresh ? "pause.circle" : "play.circle")
                    }
                    .accessibilityLabel(autoRefresh ? "إيقاف التحديث التلقائي" : "تشغيل التحديث التلقائي")

                    Button {
                        Task { await loadTelemetry(silent: false) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isLoading || !isSelectedNodeConnected)
                    .accessibilityLabel("تحديث القراءات")
                }
            }
        }
        .refreshable {
            await session.refreshAllPoolNodes()
            await loadTelemetry(silent: false)
        }
        .task(id: "\(selectedNodeID?.uuidString ?? "primary")|\(autoRefresh)|\(isSelectedNodeConnected)") {
            if analyzeModelID.isEmpty {
                analyzeModelID = session.activeModelID ?? session.catalog.first?.id ?? "qwen2.5:7b"
            }
            data = nil
            await loadTelemetry(silent: false)
            guard autoRefresh && isSelectedNodeConnected else { return }
            while !Task.isCancelled && autoRefresh && isSelectedNodeConnected {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if Task.isCancelled { break }
                await loadTelemetry(silent: true)
            }
        }
    }

    private var multiNodeOverviewCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("تجمع الخوادم (\(session.connectedNodeCount) متصل)", systemImage: "server.rack")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Text(String(format: "سعة مستقلة: %.1f GB حر", session.totalPoolFreeVRAMGB))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button {
                        selectedNodeID = nil
                    } label: {
                        HStack(spacing: 4) {
                            Circle().fill(session.connectionState.isConnected ? Color.green : Color.secondary).frame(width: 7, height: 7)
                            Text("الرئيسي").font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(selectedNodeID == nil ? Color.accentColor.opacity(0.2) : Color(.tertiarySystemGroupedBackground), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    ForEach(session.poolNodes) { node in
                        let st = session.nodeStates[node.id]?.status.isConnected == true
                        Button {
                            selectedNodeID = node.id
                        } label: {
                            HStack(spacing: 4) {
                                Circle().fill(st ? Color.green : Color.orange).frame(width: 7, height: 7)
                                Text(node.name).font(.caption.weight(.semibold)).lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(selectedNodeID == node.id ? Color.accentColor.opacity(0.2) : Color(.tertiarySystemGroupedBackground), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Text("كل خادم مستقل افتراضيًا للمهام المتوازية. لتشغيل نموذج GGUF واحد على أكثر من خادم، استخدم أداة دمج الطبقات llama.cpp RPC بالأسفل.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - GPU Devices

    private func gpuCardsSection(_ d: GPUOrchestratorResponse) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("كروت الشاشة المكتشفة (\(d.gpuCount))", systemImage: "memorychip.fill")
                    .font(.headline)
                Spacer()
                if autoRefresh {
                    Text("مباشر")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.green.opacity(0.16), in: Capsule())
                        .foregroundStyle(.green)
                }
            }

            if !d.gpuAvailable || d.gpus.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "desktopcomputer")
                        .font(.title2)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("وضع CPU فقط (لا يوجد GPU متاح)")
                            .font(.subheadline.weight(.semibold))
                        Text("سيتم تنفيذ المهام الهندسية على المعالج فقط، بينما تتطلب نماذج Diffusers وOllama الكبيرة كرت GPU.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding()
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                ForEach(d.gpus) { gpu in
                    gpuDeviceCard(gpu)
                }
            }
        }
    }

    private func gpuDeviceCard(_ gpu: GPUDeviceMetrics) -> some View {
        let ratio = gpu.total > 0 ? min(max(gpu.used / gpu.total, 0), 1) : 0
        let tint: Color = ratio > 0.88 ? .red : (ratio > 0.65 ? .orange : .cyan)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("GPU \(gpu.index + 1)", systemImage: "cpu.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(tint)
                Text(gpu.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(String(format: "%.0f%%", ratio * 100))
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(tint)
            }

            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: min(max(gpu.used, 0), max(gpu.total, 0.1)), total: max(gpu.total, 0.1))
                    .tint(tint)
                HStack {
                    Text(String(format: "المستخدم: %.2f / %.2f GB", gpu.used, gpu.total))
                        .font(.caption.monospacedDigit())
                    Spacer()
                    Text(String(format: "الحر: %.2f GB", gpu.free))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 12) {
                metricPill(
                    icon: "waveform.path.ecg",
                    label: "الاستخدام",
                    value: gpu.utilization.map { String(format: "%.0f%%", $0) } ?? "غير متاح"
                )
                metricPill(
                    icon: "thermometer.medium",
                    label: "الحرارة",
                    value: gpu.temperature.map { String(format: "%.0f°C", $0) } ?? "غير متاح"
                )
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func metricPill(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption2.monospacedDigit().weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
    }

    // MARK: - System Metrics

    private func systemMetricsCard(_ d: GPUOrchestratorResponse) -> some View {
        let cpuVal = d.cpu.utilizationPct.map { String(format: "%.0f%%", $0) }
            ?? d.cpu.load1m.map { String(format: "Load %.2f", $0) }
            ?? "غير متاح"
        let tpsVal = d.tokensPerSec.map { String(format: "%.1f tok/s", $0) } ?? "غير متاح"
        return VStack(alignment: .leading, spacing: 12) {
            Text("موارد النظام والأداء")
                .font(.headline)

            if d.ram.totalGB > 0 {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("RAM النظام")
                            .font(.caption.weight(.medium))
                        Spacer()
                        Text(String(format: "%.1f / %.1f GB", d.ram.usedGB, d.ram.totalGB))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(
                        value: min(max(d.ram.usedGB, 0), max(d.ram.totalGB, 0.1)),
                        total: max(d.ram.totalGB, 0.1)
                    )
                    .tint(.purple)
                }
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                statBox(title: "CPU (\(d.cpu.cores) أنوية)", value: cpuVal, icon: "cpu")
                statBox(title: "القرص الحر", value: String(format: "%.1f GB", d.diskFreeGB), icon: "internaldrive")
                statBox(
                    title: d.tokensPerSecModel.map { "السرعة (\($0))" } ?? "سرعة التوليد",
                    value: tpsVal,
                    icon: "speedometer"
                )
                statBox(
                    title: "نماذج محمّلة",
                    value: "\(d.loadedModels.count + (d.activeVideoPipeline == nil ? 0 : 1))",
                    icon: "square.stack.3d.up"
                )
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func statBox(title: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption2)
                    .foregroundStyle(.cyan)
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.subheadline.monospacedDigit().weight(.bold))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Planned vs Verified

    private func plannedVsVerifiedCard(_ pv: PlannedVsVerified) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("خطة التوزيع مقابل التوزيع المؤكد", systemImage: "checkmark.shield.fill")
                    .font(.headline)
                Spacer()
                Text(pv.verifiedOnHardware ? "مؤكد" : "غير مؤكد بعد")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        (pv.verifiedOnHardware ? Color.green : Color.orange).opacity(0.16),
                        in: Capsule()
                    )
                    .foregroundStyle(pv.verifiedOnHardware ? .green : .orange)
            }

            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("خطة التوزيع (تقديرية)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Text(pv.plannedModelID ?? "لم يُخطط لنموذج بعد")
                        .font(.caption.weight(.semibold))
                    if let strat = pv.plannedStrategy {
                        Text(strat)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.cyan)
                    }
                    if let summary = pv.plannedSummary {
                        Text(summary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if let ids = pv.plannedGPUIDs, !ids.isEmpty {
                        Text("الكروت المخططة: \(ids.map { "GPU \($0 + 1)" }.joined(separator: "، "))")
                            .font(.caption2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))

                VStack(alignment: .leading, spacing: 4) {
                    Text("التوزيع المؤكد على العتاد")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    if !pv.verifiedGPUIDs.isEmpty {
                        Text("فيديو: \(pv.verifiedGPUIDs.map { "GPU \($0 + 1)" }.joined(separator: "، "))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    } else if let shared = pv.verifiedOllamaShared {
                        Text(shared ? "Ollama حجز أكثر من كرت" : "Ollama على كرت واحد")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(shared ? .green : .primary)
                    } else {
                        Text("بانتظار تحميل فعلي")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                    Text(pv.verificationNote)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - Loaded Models

    private func loadedModelsCard(_ d: GPUOrchestratorResponse) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("النماذج المحمّلة في الذاكرة", systemImage: "square.stack.3d.down.right.fill")
                    .font(.headline)
                Spacer()
                Button {
                    Task { await unloadUnused() }
                } label: {
                    if isUnloading {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("تفريغ غير المستخدم", systemImage: "trash.slash")
                            .font(.caption.weight(.semibold))
                    }
                }
                .buttonStyle(.bordered)
                .tint(.orange)
                .disabled(isUnloading)
            }

            if d.loadedModels.isEmpty && d.activeVideoPipeline == nil {
                Text("لا توجد نماذج محمّلة حاليًا في VRAM أو RAM.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(d.loadedModels) { m in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(m.name)
                                .font(.subheadline.monospaced().weight(.semibold))
                                .lineLimit(1)
                            Spacer()
                            Text(String(format: "%.1f GB VRAM", m.vramGB))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.cyan)
                        }
                        HStack(spacing: 10) {
                            Text(String(format: "الحجم: %.1f GB", m.sizeGB))
                            Text(String(format: "CPU Offload: %.0f%%", m.cpuOffloadPct))
                            if let ctx = m.contextLength {
                                Text("Ctx: \(ctx)")
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                }

                if let pipe = d.activeVideoPipeline {
                    HStack {
                        Label("مسار الفيديو: \(pipe)", systemImage: "film.fill")
                            .font(.caption.weight(.semibold))
                        Spacer()
                        if !d.activeVideoGPUIDs.isEmpty {
                            Text(d.activeVideoGPUIDs.map { "GPU \($0 + 1)" }.joined(separator: " + "))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.green)
                        }
                    }
                    .padding(10)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - Tasks Queue

    private func tasksQueueCard(active: [OrchestratorTaskItem], pending: [OrchestratorTaskItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("طابور المهام (\(active.count) نشطة · \(pending.count) بالانتظار)", systemImage: "list.bullet.rectangle")
                .font(.headline)

            if active.isEmpty && pending.isEmpty {
                Text("لا توجد مهام نشطة أو منتظرة حاليًا.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(active + pending) { task in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(task.modelID)
                                .font(.caption.weight(.bold))
                                .lineLimit(1)
                            Spacer()
                            Text(task.status == "running" ? "\(task.progress)%" : "بالانتظار")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(task.status == "running" ? .cyan : .secondary)
                            if let eta = task.etaSeconds, task.status == "running" {
                                Text("• \(formatETA(eta))")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if task.status == "running" {
                            ProgressView(value: Double(min(max(task.progress, 0), 100)), total: 100)
                                .tint(.cyan)
                        }
                        Text(task.stage)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        if let plan = task.placementPlan, !plan.isEmpty {
                            Text(plan)
                                .font(.caption2)
                                .foregroundStyle(.indigo)
                        }
                    }
                    .padding(10)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - Interactive Model & Quantization Analyzer

    private var modelAnalyzerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("محلل التوافق وضغط النماذج", systemImage: "slider.horizontal.3")
                .font(.headline)

            Text("يحلّل متطلبات الذاكرة والأوزان وKV Cache لكل مستوى ضغط دون استبدال نموذجك تلقائيًا.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                TextField("معرّف النموذج (مثل qwen2.5-coder:32b)", text: $analyzeModelID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .environment(\.layoutDirection, .leftToRight)
                    .textFieldStyle(.roundedBorder)

                Menu {
                    ForEach(session.catalog) { item in
                        Button(item.name) {
                            analyzeModelID = item.id
                        }
                    }
                } label: {
                    Image(systemName: "chevron.down.circle.fill")
                        .font(.title3)
                }
                .accessibilityLabel("اختيار من الكتالوج")
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("الضغط (Quantization)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Picker("الضغط", selection: $analyzeQuantization) {
                        ForEach(quantizationPresets, id: \.self) { q in
                            Text(q).tag(q)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("طول السياق (num_ctx)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Picker("السياق", selection: $analyzeNumCtx) {
                        ForEach(contextPresets, id: \.self) { ctx in
                            Text("\(ctx)").tag(ctx)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                }
            }

            Button {
                Task { await runPlanAnalysis() }
            } label: {
                if isAnalyzing {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Label("تحليل التوافق وخطة التوزيع", systemImage: "wand.and.stars")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isAnalyzing || analyzeModelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || activeClient == nil)

            if let plan = planResult {
                planResultSection(plan)
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func planResultSection(_ plan: GPUPlanResponse) -> some View {
        let riskColor: Color = plan.oomRisk == "high" ? .red : (plan.oomRisk == "medium" ? .orange : .green)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(plan.strategyArabicLabel)
                    .font(.subheadline.weight(.bold))
                Spacer()
                Text("خطر OOM: \(oomRiskLabel(plan.oomRisk))")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(riskColor.opacity(0.16), in: Capsule())
                    .foregroundStyle(riskColor)
            }

            HStack(spacing: 12) {
                Text(String(format: "المقدّر: %.1f GB", plan.estimatedVRAMGB))
                Text(String(format: "أوزان: %.1f GB", plan.weightGB))
                Text(String(format: "KV: %.1f GB", plan.kvCacheGB))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            Text(plan.reason)
                .font(.caption)

            if let warning = plan.warning, !warning.isEmpty {
                Text(warning)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("مقارنة مستويات الضغط (\(plan.modelID))")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)

                ForEach(plan.quantizationOptions) { opt in
                    HStack(spacing: 8) {
                        Text(opt.preset)
                            .font(.caption.monospaced().weight(.bold))
                            .frame(width: 44, alignment: .leading)
                        Text(String(format: "%.1f GB", opt.estimatedVRAMGB))
                            .font(.caption.monospacedDigit())
                            .frame(width: 58, alignment: .leading)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(opt.qualityLabel)
                                .font(.caption2)
                            Text(opt.speedLabel)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(fitVerdictLabel(opt.fitVerdict))
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(fitVerdictColor(opt.fitVerdict))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        opt.preset == plan.quantization
                            ? Color.accentColor.opacity(0.14)
                            : Color(.tertiarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                }
            }
        }
        .padding(.top, 4)
    }

    // MARK: - Decision Logs

    private func decisionLogsCard(_ logs: [OrchestratorDecisionLog]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("سجل قرارات الوكيل (\(logs.count))", systemImage: "text.alignright")
                .font(.headline)

            if logs.isEmpty {
                Text("لم تُسجّل قرارات توزيع بعد.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(logs.prefix(20)) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(entry.event)
                                .font(.caption2.monospaced().weight(.bold))
                                .foregroundStyle(.cyan)
                            if let model = entry.modelID {
                                Text("• \(model)")
                                    .font(.caption2.weight(.semibold))
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text(entry.verified ? "مؤكد" : "خطة")
                                .font(.caption2)
                                .foregroundStyle(entry.verified ? .green : .orange)
                        }
                        Text(entry.reason)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - Helpers

    private func loadTelemetry(silent: Bool) async {
        guard let api = activeClient else { return }
        if !silent {
            isLoading = true
            errorMessage = nil
        }
        defer {
            if !silent { isLoading = false }
        }
        do {
            data = try await api.fetchGPUOrchestrator()
            errorMessage = nil
        } catch {
            if !silent {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func runPlanAnalysis() async {
        guard let api = activeClient else { return }
        let model = analyzeModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return }
        isAnalyzing = true
        errorMessage = nil
        defer { isAnalyzing = false }
        do {
            planResult = try await api.planGPUModel(modelID: model, quantization: analyzeQuantization, numCtx: analyzeNumCtx)
            await loadTelemetry(silent: true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func unloadUnused() async {
        guard let api = activeClient else { return }
        isUnloading = true
        errorMessage = nil
        statusMessage = nil
        defer { isUnloading = false }
        do {
            try await api.unloadUnusedGPU()
            statusMessage = "تم تفريغ النماذج غير المستخدمة من الذاكرة."
            await loadTelemetry(silent: true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func formatETA(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)ث" }
        let mins = seconds / 60
        let secs = seconds % 60
        return secs > 0 ? "\(mins)د \(secs)ث" : "\(mins)د"
    }

    private func oomRiskLabel(_ risk: String) -> String {
        switch risk {
        case "high": return "مرتفع"
        case "medium": return "متوسط"
        default: return "منخفض"
        }
    }

    private func fitVerdictLabel(_ verdict: String) -> String {
        switch verdict {
        case "single_gpu": return "كرت واحد"
        case "multi_gpu_plan": return "خطة كرتين"
        case "cpu_offload": return "RAM/CPU"
        case "incompatible": return "غير مناسب"
        default: return verdict
        }
    }

    private func fitVerdictColor(_ verdict: String) -> Color {
        if verdict == "single_gpu" || verdict.contains("كرت واحد") {
            return .green
        } else if verdict == "multi_gpu_plan" || verdict.contains("كرتين") {
            return .cyan
        } else if verdict == "cpu_offload" || verdict.contains("Offload") || verdict.contains("RAM") {
            return .orange
        } else if verdict == "incompatible" || verdict.contains("أكبر") {
            return .red
        }
        return .secondary
    }
}
