import SwiftUI
import UIKit

struct DistributedShardingSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: SessionManager

    @State private var refreshID = 0
    @State private var modelID = "qwen2.5-coder:32b"
    @State private var quantization = "Q4"
    @State private var numCtx = 8192
    @State private var statusInfo: DistributedStatusResponse?
    @State private var plan: DistributedPlanResponse?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var infoMessage: String?

    // Worker / Coordinator controls
    @State private var workerBindHost = "127.0.0.1"
    @State private var workerPortText = "50052"
    @State private var coordModelPath = ""
    @State private var coordAlias = "qwen32b-rpc"
    @State private var coordPeersText = ""
    @State private var coordPortText = "8091"

    private let quants = ["FP16", "BF16", "INT8", "Q8", "Q6", "Q5", "Q4", "INT4"]
    private let contexts = [4096, 8192, 16384, 32768]

    private var candidateModels: [String] {
        var ids = session.catalog.filter { $0.category == .llm }.map(\.id)
        for fallback in ["qwen2.5-coder:32b", "qwen3-coder:30b", "dolphin-mixtral:8x7b", "llama3.3:70b"] {
            if !ids.contains(fallback) { ids.insert(fallback, at: 0) }
        }
        return ids
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    RPCClusterPanel(refreshID: refreshID) { model in
                        session.activeModelID = model
                        session.clusterChatRequest = model
                        dismiss()
                    }
                    Divider()
                    Text("التخطيط والتحكم اليدوي").font(.headline)
                    honestyAndSecurityBanner
                    liveNodesCard
                    plannerCard
                    if let plan { planResultCard(plan) }
                    runtimeControlCard
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    }
                    if let infoMessage {
                        Text(infoMessage)
                            .font(.caption)
                            .foregroundStyle(.green)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding()
            }
            .navigationTitle("الكلاستر والذاكرة المدمجة")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { refreshID += 1; Task { await refreshStatus() } } label: {
                        Image(systemName: "arrow.clockwise").accessibilityLabel("تحديث الكلاستر")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("إغلاق") { dismiss() }
                }
            }
            .task {
                if let active = session.activeModelID, !active.isEmpty {
                    modelID = active
                }
                await refreshStatus()
                if session.client != nil {
                    await computePlan()
                }
            }
        }
    }

    private var honestyAndSecurityBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("دمج حقيقي لنموذج GGUF واحد عبر الطبقات", systemImage: "point.3.connected.trianglepath.dotted")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.cyan)
            Text("١) الأسرع: دمج كرتين على نفس الخادم (مثل Kaggle T4×2) عبر OLLAMA_SCHED_SPREAD=1 أو --split-mode layer.\n٢) بين خادمين منفصلين: llama.cpp RPC (rpc-server + llama-server --rpc) عبر شبكة خاصة مشفّرة فقط (Tailscale / WireGuard / SSH Tunnel) — ممنوع فتح المنفذ على الإنترنت العام. التزم بشروط كل مزوّد حوسبة.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.cyan.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
    }

    private var liveNodesCard: some View {
        let specs = session.buildDistributedNodeSpecs()
        let totalFree = specs.reduce(0.0) { $0 + $1.vramFreeGB }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("الأجهزة المشاركة في التخطيط (\(specs.count))", systemImage: "server.rack")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Text(String(format: "إجمالي حر %.1f GB", totalFree))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if specs.isEmpty {
                Text("اتصل بخادم واحد أو أكثر من مساحة الاتصال لعرض السعة الفعلية. يمكنك التخطيط التقديري الآن بعد الاتصال.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else {
                ForEach(Array(specs.enumerated()), id: \.offset) { idx, node in
                    HStack {
                        Image(systemName: idx == 0 ? "cpu.fill" : (node.isSameHost ? "memorychip" : "network"))
                            .foregroundStyle(idx == 0 ? .cyan : (node.isSameHost ? .indigo : .purple))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(node.name).font(.caption.weight(.semibold))
                            Text(node.isSameHost ? "نفس الخادم (PCIe)" : "خادم مستقل • زمن استجابة \(node.latencyMS)ms")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(String(format: "%.1f GB VRAM", node.vramFreeGB))
                            .font(.caption2.monospacedDigit())
                    }
                    .padding(8)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private var plannerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("حاسبة تقسيم النموذج (Layer Sharding)")
                .font(.subheadline.weight(.bold))

            Picker("النموذج", selection: $modelID) {
                ForEach(candidateModels, id: \.self) { id in
                    Text(id).tag(id)
                }
            }
            .pickerStyle(.menu)

            TextField("أو اكتب معرّف النموذج يدويًا", text: $modelID)
                .font(.caption.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .environment(\.layoutDirection, .leftToRight)
                .textFieldStyle(.roundedBorder)

            HStack {
                Picker("الضغط", selection: $quantization) {
                    ForEach(quants, id: \.self) { q in Text(q).tag(q) }
                }
                .pickerStyle(.menu)
                Spacer()
                Picker("السياق", selection: $numCtx) {
                    ForEach(contexts, id: \.self) { c in Text("\(c / 1024)K").tag(c) }
                }
                .pickerStyle(.menu)
            }

            Button {
                Task { await computePlan() }
            } label: {
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Label("احسب خطة الدمج و--tensor-split", systemImage: "function")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isLoading || session.client == nil)
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private func planResultCard(_ p: DistributedPlanResponse) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(p.strategyArabicLabel)
                    .font(.subheadline.weight(.bold))
                Spacer()
                Text(p.verifiedActive ? "نشط فعليًا" : "خطة غير مُثبتة")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background((p.verifiedActive ? Color.green : Color.orange).opacity(0.18), in: Capsule())
                    .foregroundStyle(p.verifiedActive ? .green : .orange)
            }

            HStack(spacing: 12) {
                metricChip("المطلوب", String(format: "%.1f GB", p.totalRequiredGB))
                metricChip("المتاح GPU", String(format: "%.1f GB", p.totalUsableVRAMGB))
                metricChip("على GPU", String(format: "%.0f%%", p.gpuLayerPct))
            }

            Text("السرعة المتوقعة (تقديرية): \(p.estimatedTPSRange)")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let split = p.tensorSplit {
                Text("tensor-split: \(split)")
                    .font(.caption.monospaced())
                    .padding(6)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                    .environment(\.layoutDirection, .leftToRight)
            }

            ForEach(p.allocations) { alloc in
                HStack {
                    Text(alloc.name).font(.caption.weight(.semibold)).lineLimit(1)
                    Spacer()
                    Text(String(format: "%.1f GB (%.0f%%)", alloc.allocatedGB, alloc.sharePct))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.cyan)
                }
            }

            if let warning = p.warning, !warning.isEmpty {
                Text(warning)
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }

            Divider()
            commandRow("١) أمر الخادم الثانوي (Worker):", p.workerCommand)
            commandRow("٢) نفق SSH المشفّر (من الرئيسي للثانوي):", p.sshTunnelCommand)
            commandRow("٣) أمر الخادم الرئيسي (Coordinator):", p.coordinatorCommand)

            Text(p.securityNoteAR)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private func metricChip(_ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.caption.monospacedDigit().weight(.bold))
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
    }

    private func commandRow(_ title: String, _ cmd: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption2.weight(.semibold))
                Spacer()
                Button("نسخ") {
                    UIPasteboard.general.setItems([["public.utf8-plain-text": cmd]], options: [.expirationDate: Date().addingTimeInterval(120), .localOnly: true])
                    session.statusBanner = "تم نسخ الأمر!"
                }
                .font(.caption2)
            }
            Text(verbatim: cmd)
                .font(.caption2.monospaced())
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(white: 0.10), in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(.white)
                .environment(\.layoutDirection, .leftToRight)
        }
    }

    private var runtimeControlCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("تشغيل فعلي على الخادم المتصل")
                .font(.subheadline.weight(.bold))

            if let st = statusInfo {
                HStack {
                    Label(st.rpcBinaryAvailable ? "rpc-server متاح" : "rpc-server غير مثبّت", systemImage: st.rpcBinaryAvailable ? "checkmark.circle.fill" : "xmark.circle")
                        .font(.caption2)
                        .foregroundStyle(st.rpcBinaryAvailable ? .green : .orange)
                    Spacer()
                    Label(st.llamaServerAvailable ? "llama-server متاح" : "llama-server غير مثبّت", systemImage: st.llamaServerAvailable ? "checkmark.circle.fill" : "xmark.circle")
                        .font(.caption2)
                        .foregroundStyle(st.llamaServerAvailable ? .green : .orange)
                }

                if st.workerRunning {
                    HStack {
                        Text("Worker نشط: \(st.workerEndpoint ?? "")").font(.caption).foregroundStyle(.green)
                        Spacer()
                        Button("إيقاف") { Task { await stopWorker() } }
                            .buttonStyle(.bordered).tint(.red).controlSize(.small)
                    }
                } else {
                    HStack {
                        TextField("127.0.0.1", text: $workerBindHost)
                            .font(.caption.monospaced()).textFieldStyle(.roundedBorder)
                            .environment(\.layoutDirection, .leftToRight)
                        TextField("50052", text: $workerPortText)
                            .font(.caption.monospaced()).textFieldStyle(.roundedBorder).frame(width: 74)
                            .environment(\.layoutDirection, .leftToRight)
                        Button("تشغيل Worker") { Task { await startWorker() } }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }

                Divider()

                if st.coordinatorRunning {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("المنسّق نشط: \(st.coordinatorModelID ?? "")").font(.caption.weight(.bold)).foregroundStyle(.green)
                        Text("الآن يمكنك اختياره مباشرة داخل الشات كنموذج محادثة.")
                            .font(.caption2).foregroundStyle(.secondary)
                        Button("إيقاف المنسّق", role: .destructive) { Task { await stopCoordinator() } }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                } else {
                    if !st.localGGUFFiles.isEmpty {
                        Menu("اختيار ملف GGUF موجود (\(st.localGGUFFiles.count))") {
                            ForEach(st.localGGUFFiles) { file in
                                Button("\(file.name) (\(String(format: "%.1f GB", file.sizeGB)))") {
                                    coordModelPath = file.path
                                }
                            }
                        }
                        .font(.caption)
                    }
                    TextField("مسار ملف .gguf داخل مساحة العمل", text: $coordModelPath)
                        .font(.caption.monospaced()).textFieldStyle(.roundedBorder)
                        .environment(\.layoutDirection, .leftToRight)
                    HStack {
                        TextField("alias (مثال: qwen32b-rpc)", text: $coordAlias)
                            .font(.caption.monospaced()).textFieldStyle(.roundedBorder)
                            .environment(\.layoutDirection, .leftToRight)
                        TextField("port", text: $coordPortText)
                            .font(.caption.monospaced()).textFieldStyle(.roundedBorder).frame(width: 70)
                            .environment(\.layoutDirection, .leftToRight)
                    }
                    TextField("عناوين RPC الخاصة (مفصولة بفاصلة، مثال: 127.0.0.1:50052)", text: $coordPeersText)
                        .font(.caption.monospaced()).textFieldStyle(.roundedBorder)
                        .environment(\.layoutDirection, .leftToRight)
                    Button("تشغيل المنسّق الموزّع (llama-server)") {
                        Task { await startCoordinator() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(coordModelPath.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                if !st.rpcBinaryAvailable || !st.llamaServerAvailable {
                    commandRow("أمر تثبيت llama.cpp مع CUDA + RPC:", st.installHint)
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private func refreshStatus() async {
        guard let api = session.client else { return }
        do {
            statusInfo = try await api.fetchDistributedStatus()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func computePlan() async {
        guard let api = session.client else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            plan = try await api.planDistributedSharding(
                modelID: modelID.trimmingCharacters(in: .whitespacesAndNewlines),
                quantization: quantization,
                numCtx: numCtx,
                nodes: session.buildDistributedNodeSpecs()
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func startWorker() async {
        guard let api = session.client else { return }
        errorMessage = nil
        infoMessage = nil
        do {
            let port = Int(workerPortText) ?? 50052
            statusInfo = try await api.startDistributedWorker(bindHost: workerBindHost, port: port)
            infoMessage = "تم تشغيل عامل RPC."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func stopWorker() async {
        guard let api = session.client else { return }
        do {
            statusInfo = try await api.stopDistributedWorker()
            infoMessage = "تم إيقاف عامل RPC."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func startCoordinator() async {
        guard let api = session.client else { return }
        errorMessage = nil
        infoMessage = nil
        do {
            let peers = coordPeersText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard let port = Int(coordPortText), (1024...65535).contains(port),
                  peers.allSatisfy({ value in
                      guard let idx = value.lastIndex(of: ":"), idx != value.startIndex,
                            let port = Int(value[value.index(after: idx)...]) else { return false }
                      return !value.contains(where: { $0.isWhitespace }) && (1024...65535).contains(port)
                  }) else {
                errorMessage = "راجع عناوين الخوادم. استخدم host:port ومنفذًا من 1024 إلى 65535."
                return
            }
            statusInfo = try await api.startDistributedCoordinator(
                modelPath: coordModelPath.trimmingCharacters(in: .whitespacesAndNewlines),
                alias: coordAlias.trimmingCharacters(in: .whitespacesAndNewlines),
                rpcPeers: peers,
                tensorSplit: plan?.tensorSplit,
                ctxSize: numCtx,
                port: port
            )
            await session.refreshStatus()
            refreshID += 1
            infoMessage = "بدأ تشغيل المنسّق. تابع حالة النموذج أعلى الشاشة."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func stopCoordinator() async {
        guard let api = session.client else { return }
        do {
            statusInfo = try await api.stopDistributedCoordinator()
            await session.refreshStatus()
            infoMessage = "تم إيقاف المنسّق الموزّع."
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
