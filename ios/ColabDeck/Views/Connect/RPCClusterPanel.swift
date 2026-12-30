import SwiftUI
import UIKit

struct RPCClusterPanel: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.scenePhase) private var phase
    let refreshID: Int
    let openChat: (String) -> Void
    @State private var snapshot: RPCClusterSnapshot?
    @State private var excluded = Set<String>()
    @State private var working = false
    @State private var generation = 0
    @State private var failure: String?
    @State private var copied = false
    @State private var remove: RPCClusterSnapshot.Worker?
    @State private var alias = "my-gguf"
    @State private var useHub = false
    @State private var path = ""
    @State private var repo = ""
    @State private var filename = ""
    @State private var context = "8192"
    @State private var layers = "999"
    @State private var split = ""
    @State private var synced: String?

    private var chosen: [String] {
        snapshot?.workers.filter { $0.online && !excluded.contains($0.id) }.map(\.id) ?? []
    }

    var body: some View {
        VStack(spacing: 16) {
            if let s = snapshot {
                summary(s)
                workers(s)
                controls(s)
            } else if session.client == nil {
                Text("اتصل بالخادم الرئيسي من تبويب الجلسة أولًا.")
            } else if failure == nil {
                ProgressView("جارٍ جلب الكلاستر…")
            }
            if let failure {
                Text(failure).font(.callout).foregroundStyle(.red).textSelection(.enabled)
            }
            Text("استخدم شبكة خاصة مشفّرة فقط مثل Tailscale أو WireGuard أو نفق SSH، حتى على LAN. لا تفتح منفذ RPC للعامة. الربط عبر الإنترنت أبطأ من الشبكة المحلية.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .environment(\.layoutDirection, .rightToLeft)
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                if !working { await refresh() }
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
            }
        }
        .onChange(of: refreshID) { _, _ in if !working { Task { await refresh() } } }
        .alert("إزالة الخادم؟", isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }), presenting: remove) { worker in
            Button("إزالة", role: .destructive) { perform("workers/" + worker.id, method: "DELETE") }
            Button("إلغاء", role: .cancel) {}
        } message: { worker in Text(worker.name) }
    }

    private func summary(_ s: RPCClusterSnapshot) -> some View {
        let badge: (String, Color) = switch s.status {
        case "running": ("يعمل", .green)
        case "starting": ("جارٍ التشغيل", .blue)
        case "degraded": ("اتصال متعثر", .orange)
        case "error": ("خطأ", .red)
        default: ("متوقف", .secondary)
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("الذاكرة المجمّعة", systemImage: "memorychip").font(.headline)
                Spacer()
                Text(badge.0).font(.caption.bold()).foregroundStyle(badge.1)
                    .padding(8).background(badge.1.opacity(0.12), in: Capsule())
            }
            Text(gb(s.total_pooled_vram_gb)).font(.largeTitle.bold()).monospacedDigit()
            Text("الرئيسي · \(s.coordinator_gpu.name ?? "بلا GPU") · \(gb(s.coordinator_gpu.vram_total_gb ?? 0))")
            Text("الخوادم المتصلة · \(s.online_worker_count) · \(gb(max(0, s.total_pooled_vram_gb - (s.coordinator_gpu.vram_total_gb ?? 0))))")
            if let local = s.coordinator_gpu.vram_free_gb, let remote = s.remote_free_gb {
                let ids = s.active ? s.worker_ids : chosen
                let selected = s.workers.filter { $0.online && ids.contains($0.id) }.reduce(0.0) { $0 + $1.vram_free_gb }
                Text("المتاح محليًا \(gb(local)) · عن بُعد \(gb(remote))")
                Text("المتاح للمجموعة المحددة \(gb(local + selected))").font(.subheadline.bold())
            }
            Text("السعة المتصلة تقديرية. التوزيع الفعلي يعتمد على الأجهزة المحددة والذاكرة المتاحة.").font(.footnote).foregroundStyle(.secondary)
            if let model = s.active_model {
                Text(model).font(.body.monospaced()).textSelection(.enabled)
                Text("توزيع الطبقات · \(s.tensor_split ?? "تلقائي")")
                if s.status == "running" && synced == model {
                    Button("فتح في الشات") { openChat(model) }.buttonStyle(.borderedProminent)
                }
            }
            if let message = s.last_error {
                Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).textSelection(.enabled)
            }
        }.clusterCard()
    }

    private func workers(_ s: RPCClusterSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("الخوادم الثانوية", systemImage: "server.rack").font(.headline)
            if s.online_worker_count == 0 {
                Text("شغّل خلية Worker في الحساب الثاني على نفس الشبكة الخاصة واتركها تعمل. سيظهر الخادم هنا تلقائيًا.")
            }
            ForEach(s.workers) { worker in
                Divider()
                HStack {
                    Button {
                        if excluded.contains(worker.id) { excluded.remove(worker.id) } else { excluded.insert(worker.id) }
                    } label: {
                        let checked = s.active ? s.worker_ids.contains(worker.id) : chosen.contains(worker.id)
                        Image(systemName: checked ? "checkmark.circle.fill" : "circle").frame(width: 44, height: 44)
                            .accessibilityLabel(checked ? "إلغاء تحديد \(worker.name)" : "تحديد \(worker.name)")
                    }.disabled(!worker.online || s.active || working)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(worker.name).bold()
                        Text(worker.online ? "متصل" : "غير متصل").foregroundStyle(worker.online ? Color.green : Color.orange)
                        if let age = worker.heartbeat_age_seconds {
                            Text("آخر إشارة منذ \(age) ث").font(.caption).foregroundStyle(.secondary)
                        }
                        Text(worker.gpu_name)
                        Text("الإجمالي \(gb(worker.vram_total_gb)) · المتاح \(gb(worker.vram_free_gb))")
                        Text(worker.rpc_addr).monospaced().textSelection(.enabled)
                    }.font(.subheadline)
                    Spacer()
                    Button(role: .destructive) { remove = worker } label: {
                        Image(systemName: "trash").frame(width: 44, height: 44)
                    }.disabled(working || (s.active && s.worker_ids.contains(worker.id))).accessibilityLabel("إزالة \(worker.name)")
                }
            }
            Text("الكود يحتوي على رمز الجلسة الكامل ••••••. لا تشاركه أو تحفظه في دفتر عام. امسح الخلية بعد الاستخدام.").font(.footnote).foregroundStyle(.orange)
            Button { copyWorker() } label: {
                Label("نسخ كود ربط خادم ثانوي (Worker)", systemImage: "doc.on.doc")
            }.buttonStyle(.bordered).disabled(working)
            if copied { Text("تم النسخ لمدة دقيقتين").font(.caption).foregroundStyle(.green) }
        }.clusterCard()
    }

    private func controls(_ s: RPCClusterSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("تشغيل نموذج GGUF").font(.headline)
            if s.active {
                if s.status == "starting" { ProgressView("جارٍ تحميل النموذج وتوزيع الطبقات…") }
                Button("إيقاف الكلاستر وتفريغ الذاكرة", role: .destructive) { perform("stop") }
                    .buttonStyle(.bordered).disabled(working)
            } else {
                if !s.llama_available {
                    Text("فعّل enable_rpc في دفتر المنسّق أو ثبّت llama-server مع دعم RPC.").foregroundStyle(.orange)
                }
                field("اسم النموذج", $alias)
                Picker("المصدر", selection: $useHub) {
                    Text("مسار محلي").tag(false)
                    Text("Hugging Face").tag(true)
                }.pickerStyle(.segmented)
                if useHub {
                    field("owner/repo", $repo)
                    field("model.gguf", $filename)
                } else {
                    field("models/model.gguf", $path)
                    Text("المسار على الخادم الرئيسي داخل مساحة العمل أو مجلد النماذج.").font(.caption)
                }
                DisclosureGroup("إعدادات متقدمة") {
                    VStack(alignment: .leading) {
                        Text("طول السياق · 1024–131072")
                        field("ctx_size", $context).keyboardType(.numberPad)
                        Text("طبقات GPU · 0–999")
                        field("n_gpu_layers", $layers).keyboardType(.numberPad)
                        Text("نسب التوزيع حسب ترتيب الأجهزة في llama.cpp")
                        field("1,1", $split)
                        Text("اترك الحقل فارغًا للتوزيع التلقائي.").font(.caption)
                    }.padding(.top, 8)
                }
                Button { if let launch { perform("start", launch: launch) } } label: {
                    HStack {
                        if working { ProgressView() }
                        Text("تشغيل الكلاستر").frame(maxWidth: .infinity)
                    }
                }.buttonStyle(.borderedProminent).disabled(working || chosen.isEmpty || launch == nil || !s.llama_available)
                if chosen.isEmpty { Text("اختر خادمًا متصلًا لبدء التشغيل.").font(.caption) }
            }
        }.clusterCard()
    }

    private var launch: RPCClusterLaunch? {
        guard let ctx = Int(context), (1024...131072).contains(ctx), let count = Int(layers), (0...999).contains(count),
              !clean(alias).isEmpty, useHub ? (!clean(repo).isEmpty && !clean(filename).isEmpty) : !clean(path).isEmpty else { return nil }
        return RPCClusterLaunch(name: clean(alias), worker_ids: chosen, gguf_path: useHub ? nil : clean(path),
            hf_repo: useHub ? clean(repo) : nil, hf_filename: useHub ? clean(filename) : nil,
            ctx_size: ctx, n_gpu_layers: count, tensor_split: clean(split).isEmpty ? nil : clean(split))
    }

    private func clean(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func gb(_ value: Double) -> String { String(format: "%.1f GB", value) }
    private func field(_ label: String, _ binding: Binding<String>) -> some View {
        TextField(label, text: binding).textInputAutocapitalization(.never).autocorrectionDisabled()
            .textFieldStyle(.roundedBorder).environment(\.layoutDirection, .leftToRight)
    }

    @MainActor private func refresh() async {
        guard let api = session.client else { snapshot = nil; return }
        generation += 1
        let ticket = generation
        do {
            let result = try await api.clusterStatus()
            guard !Task.isCancelled, ticket == generation, api === session.client else { return }
            snapshot = result
            failure = nil
            let desired = result.status == "running" ? result.active_model : nil
            if desired != synced || session.catalog.first(where: { $0.id.hasPrefix("distributed:") })?.id != desired {
                let catalog = try await api.fetchCatalog()
                guard !Task.isCancelled, ticket == generation, api === session.client else { return }
                session.catalog = catalog.models
                synced = desired
                let health = try await api.fetchHealth()
                guard !Task.isCancelled, ticket == generation, api === session.client else { return }
                session.health = health
                if session.activeModelID?.hasPrefix("distributed:") == true { session.activeModelID = desired }
            }
        } catch ColabAPIError.serverError(404, _) {
            failure = "الدفتر الحالي لا يدعم الكلاستر. شغّل الدفتر المحدّث أو استخدم التحكم اليدوي بالأسفل."
        } catch {
            if ticket == generation && !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    @MainActor private func perform(_ path: String, method: String = "POST", launch: RPCClusterLaunch? = nil) {
        guard !working, let api = session.client else { return }
        working = true
        generation += 1
        Task {
            defer { working = false }
            do {
                _ = try await api.clusterRequest(path, method: method, launch: launch)
                await refresh()
            } catch { failure = error.localizedDescription }
        }
    }

    @MainActor private func copyWorker() {
        guard let api = session.client else { return }
        working = true
        Task {
            defer { working = false }
            do {
                let code = try await api.clusterWorkerCode()
                guard api === session.client else { return }
                UIPasteboard.general.setItems([["public.utf8-plain-text": code]],
                    options: [.expirationDate: Date().addingTimeInterval(120), .localOnly: true])
                copied = true
                try? await Task.sleep(for: .seconds(2))
                copied = false
            } catch { failure = error.localizedDescription }
        }
    }
}

private extension View {
    func clusterCard() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding()
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
    }
}
