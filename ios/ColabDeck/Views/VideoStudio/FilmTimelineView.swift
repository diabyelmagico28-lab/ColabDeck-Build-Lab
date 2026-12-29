import AVFoundation
import SwiftData
import SwiftUI
import UIKit

struct FilmTimelineView: View {
    let projectID: String
    var initialProject: FilmProjectDetail? = nil
    var overrideClient: ColabAPIClient? = nil
    var nodeName: String? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var session: SessionManager

    private var activeClient: ColabAPIClient? {
        overrideClient ?? session.routedClient(for: .video) ?? session.client
    }

    @State private var project: FilmProjectDetail?
    @State private var isLoading = false
    @State private var isBusy = false
    @State private var errorMessage: String?
    @State private var statusMessage: String?
    @State private var editingScene: FilmSceneItem?
    @State private var showDeleteConfirm = false
    @State private var isDownloading = false
    @State private var downloadedVideoURL: URL?
    @State private var isExportingZIP = false
    @State private var exportedZIPURL: URL?
    @State private var showZIPShareSheet = false

    // Edit scene draft fields
    @State private var draftScript = ""
    @State private var draftPrompt = ""
    @State private var draftCameraMove = "orbit"
    @State private var draftLighting = "golden_hour"
    @State private var draftDuration: Double = 5.0
    @State private var draftSeedText = "0"

    private let cameraMoves = ["orbit", "dolly_in", "pan_right", "crane_up", "tracking"]
    private let lightingPresets = ["golden_hour", "neon_rim", "dramatic_noon", "moonlit_blue", "studio_soft"]

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if let errorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text(errorMessage).font(.caption)
                        Spacer()
                    }
                    .padding(12)
                    .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(.red)
                }

                if let statusMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                        Text(statusMessage).font(.caption)
                        Spacer()
                    }
                    .padding(12)
                    .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(.green)
                }

                if let proj = project {
                    headerCard(proj)
                    actionsCard(proj)

                    if let videoURL = downloadedVideoURL {
                        VideoPlayerCard(
                            title: proj.title,
                            subtitle: "\(proj.engineLabel) • \(proj.totalScenes) مشهد",
                            fileURL: videoURL,
                            autoPlay: false
                        )
                    }

                    if !proj.characters.isEmpty || !proj.locations.isEmpty {
                        bibleCard(proj)
                    }

                    timelineSection(proj)
                } else if isLoading {
                    ProgressView("جارٍ تحميل خطة المشروع...")
                        .padding(.vertical, 40)
                } else {
                    ContentUnavailableView("تعذّر تحميل المشروع", systemImage: "film.stack")
                }
            }
            .padding()
        }
        .background(Color(.systemBackground))
        .navigationTitle(project?.title ?? "Timeline الفيلم")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await refreshProject(silent: false) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isLoading)
                .accessibilityLabel("تحديث المشاهد")
            }
        }
        .sheet(item: $editingScene) { scene in
            sceneEditorSheet(scene)
        }
        .sheet(isPresented: $showZIPShareSheet) {
            if let url = exportedZIPURL {
                FilmZIPShareSheet(items: [url])
            }
        }
        .confirmationDialog("حذف المشروع نهائيًا؟", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("حذف المشروع وجميع المشاهد المحفوظة", role: .destructive) {
                Task { await deleteProject() }
            }
            Button("إلغاء", role: .cancel) {}
        }
        .task(id: projectID) {
            if project == nil, let initialProject {
                project = initialProject
            }
            await refreshProject(silent: project != nil)
            checkExistingLocalVideo()
        }
        .task(id: "\(projectID):\(project?.status == "rendering" || project?.status == "assembling")") {
            let st = project?.status ?? ""
            guard st == "rendering" || st == "assembling" else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { break }
                await refreshProject(silent: true)
                checkExistingLocalVideo()
                let updated = project?.status ?? ""
                if updated != "rendering" && updated != "assembling" { break }
            }
        }
    }

    // MARK: - Header

    private func headerCard(_ proj: FilmProjectDetail) -> some View {
        let ratio = proj.totalScenes > 0 ? Double(proj.completedScenes) / Double(proj.totalScenes) : 0
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(proj.title)
                        .font(.headline)
                    HStack(spacing: 6) {
                        Text(proj.isAIEngine ? "توليد AI (Diffusers GPU)" : "مشاهد هندسية مبرمجة (CPU)")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background((proj.isAIEngine ? Color.indigo : Color.teal).opacity(0.18), in: Capsule())
                            .foregroundStyle(proj.isAIEngine ? .indigo : .teal)

                        Text(statusArabicLabel(proj.status))
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(statusColor(proj.status).opacity(0.16), in: Capsule())
                            .foregroundStyle(statusColor(proj.status))
                    }
                }
                Spacer()
                Text(proj.hd ? "720p" : "360p")
                    .font(.caption2.monospaced().weight(.bold))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: min(max(ratio, 0), 1), total: 1)
                    .tint(proj.failedScenes > 0 ? .orange : .cyan)
                HStack(spacing: 12) {
                    Text("مكتمل: \(proj.completedScenes)/\(proj.totalScenes)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                    if proj.failedScenes > 0 {
                        Text("فاشل: \(proj.failedScenes)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.red)
                    }
                    Text("متبقٍ: \(proj.pendingScenes)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(max(1, proj.seconds / 60))د")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if let plan = proj.placementPlan, !plan.isEmpty {
                Text("التوزيع: \(plan)")
                    .font(.caption2)
                    .foregroundStyle(.cyan)
            }

            if let verified = proj.verifiedGPUIDs, !verified.isEmpty {
                Text("كروت مؤكدة: \(verified.map { "GPU \($0 + 1)" }.joined(separator: "، "))")
                    .font(.caption2)
                    .foregroundStyle(.green)
            }

            if let perGPU = proj.scenesPerGPU, !perGPU.isEmpty {
                let summary = perGPU.sorted(by: { $0.key < $1.key })
                    .map { "GPU \((Int($0.key).map { "\($0 + 1)" } ?? $0.key)) → \($0.value) مشهد" }
                    .joined(separator: " • ")
                Text(summary)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let voiceStatus = proj.voiceStatus, proj.voiceEnabled || voiceStatus != "disabled" {
                Text("الصوت (TTS): \(voiceStatusArabicLabel(voiceStatus))")
                    .font(.caption2)
                    .foregroundStyle(voiceStatus == "unavailable_no_tts" ? .orange : .secondary)
            }

            if let lastErr = proj.lastError, !lastErr.isEmpty {
                Text(lastErr)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - Actions

    private func actionsCard(_ proj: FilmProjectDetail) -> some View {
        let running = proj.status == "rendering" || proj.status == "assembling"
        return VStack(spacing: 10) {
            HStack(spacing: 10) {
                if running {
                    Button {
                        Task { await runAction { try await $0.pauseFilmProject(id: proj.projectID) } }
                    } label: {
                        Label("إيقاف مؤقت", systemImage: "pause.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .disabled(isBusy)
                } else {
                    Button {
                        Task {
                            await runAction(successText: "بدأ/استُكمل الإنتاج مع حفظ الـ Checkpoints.") {
                                try await $0.renderFilmProject(id: proj.projectID)
                            }
                        }
                    } label: {
                        Label(proj.completedScenes > 0 && proj.pendingScenes > 0 ? "استكمال الإنتاج" : "تشغيل الإنتاج", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isBusy || proj.totalScenes == 0)
                }

                if proj.failedScenes > 0 && !running {
                    Button {
                        Task {
                            await runAction(successText: "تجري إعادة المشاهد الفاشلة فقط.") {
                                try await $0.retryFailedFilmScenes(id: proj.projectID)
                            }
                        }
                    } label: {
                        Label("إعادة الفاشلة (\(proj.failedScenes))", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .disabled(isBusy)
                }
            }

            HStack(spacing: 10) {
                Button {
                    Task {
                        await runAction(successText: "بدأ تجميع المشاهد المكتملة بـ FFmpeg.") {
                            try await $0.assembleFilmProject(id: proj.projectID)
                        }
                    }
                } label: {
                    Label("تجميع MP4 نهائي", systemImage: "film.stack")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isBusy || running || proj.completedScenes == 0)

                Button {
                    Task { await exportProjectZIP(proj) }
                } label: {
                    if isExportingZIP {
                        ProgressView()
                    } else {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isBusy || isExportingZIP)
                .accessibilityLabel("تصدير نسخة احتياطية ZIP")

                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .disabled(isBusy || running)
                .accessibilityLabel("حذف المشروع")
            }

            if let mediaURL = proj.finalMediaURL, let mediaID = proj.finalMediaID {
                Button {
                    Task { await downloadFinalVideo(proj: proj, mediaID: mediaID, mediaURL: mediaURL) }
                } label: {
                    if isDownloading {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Label("تنزيل وتشغيل الفيلم النهائي على الآيفون", systemImage: "arrow.down.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .disabled(isDownloading)
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - Story Bible

    private func bibleCard(_ proj: FilmProjectDetail) -> some View {
        DisclosureGroup("الشخصيات والأماكن والأسلوب البصري (\(proj.characters.count) شخصية)") {
            VStack(alignment: .leading, spacing: 8) {
                if !proj.styleBible.isEmpty {
                    Text("Style Bible: \(proj.styleBible)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if !proj.characters.isEmpty {
                    ForEach(proj.characters) { ch in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ch.name)
                                .font(.caption.weight(.bold))
                            Text(ch.description)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text("ثابت الهوية: \(ch.styleAnchor)")
                                .font(.caption2)
                                .foregroundStyle(.cyan)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                if !proj.locations.isEmpty {
                    Text("الأماكن: \(proj.locations.joined(separator: " • "))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 8)
        }
        .font(.subheadline.weight(.semibold))
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - Scene Timeline

    private func timelineSection(_ proj: FilmProjectDetail) -> some View {
        let running = proj.status == "rendering" || proj.status == "assembling"
        return LazyVStack(alignment: .leading, spacing: 10) {
            Text("خط المشاهد الزمني (\(proj.scenes.count) مشهد)")
                .font(.headline)

            ForEach(proj.scenes) { scene in
                sceneCard(scene, running: running, projectID: proj.projectID)
            }
        }
    }

    private func sceneCard(_ scene: FilmSceneItem, running: Bool, projectID: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("#\(scene.index + 1)")
                    .font(.caption.monospacedDigit().weight(.bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())

                Text(statusArabicLabel(scene.status))
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(statusColor(scene.status))

                if let gpuIdx = scene.gpuIndex {
                    Text("GPU \(gpuIdx + 1)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.cyan)
                }

                Spacer()

                Text(String(format: "%.1fs", scene.durationSec))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if !scene.scriptText.isEmpty {
                Text(scene.scriptText)
                    .font(.caption.weight(.medium))
                    .lineLimit(3)
            }

            Text(scene.prompt)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .environment(\.layoutDirection, .leftToRight)

            HStack(spacing: 8) {
                Label(scene.cameraMove, systemImage: "video")
                Label(scene.lighting, systemImage: "sun.max")
                Text("Seed \(scene.seed)")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)

            if let err = scene.error, !err.isEmpty {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }

            HStack(spacing: 10) {
                Button {
                    openEditor(scene)
                } label: {
                    Label("تعديل", systemImage: "pencil")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(running || isBusy)

                Button {
                    Task {
                        await runAction(successText: "بدأت إعادة توليد المشهد #\(scene.index + 1).") {
                            try await $0.regenerateFilmScene(projectID: projectID, index: scene.index)
                        }
                    }
                } label: {
                    Label("إعادة توليد", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(.cyan)
                .disabled(running || isBusy)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Scene Editor Sheet

    private func sceneEditorSheet(_ scene: FilmSceneItem) -> some View {
        NavigationStack {
            Form {
                Section("المشهد #\(scene.index + 1)") {
                    TextField("نص السكريبت للمشهد", text: $draftScript, axis: .vertical)
                        .lineLimit(2...5)
                    TextField("Visual Prompt (يفضّل بالإنجليزية لنماذج AI)", text: $draftPrompt, axis: .vertical)
                        .lineLimit(3...7)
                        .environment(\.layoutDirection, .leftToRight)
                }
                Section("الكاميرا والإضاءة والتوقيت") {
                    Picker("حركة الكاميرا", selection: $draftCameraMove) {
                        ForEach(cameraMoves, id: \.self) { m in Text(m).tag(m) }
                    }
                    Picker("الإضاءة", selection: $draftLighting) {
                        ForEach(lightingPresets, id: \.self) { l in Text(l).tag(l) }
                    }
                    Stepper(String(format: "المدة: %.1f ثانية", draftDuration), value: $draftDuration, in: 1.0...20.0, step: 0.5)
                    TextField("Seed", text: $draftSeedText)
                        .keyboardType(.numberPad)
                }
            }
            .navigationTitle("تعديل المشهد #\(scene.index + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { editingScene = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("حفظ") {
                        Task { await saveEditedScene(scene) }
                    }
                    .disabled(isBusy)
                }
            }
        }
    }

    // MARK: - Networking

    private func refreshProject(silent: Bool) async {
        guard let api = activeClient else { return }
        if !silent { isLoading = true }
        defer { if !silent { isLoading = false } }
        do {
            let loaded = try await api.fetchFilmProject(id: projectID)
            guard loaded.projectID == projectID else {
                errorMessage = "هذا المشروع لا يتطابق مع المشروع المطلوب على الخادم."
                return
            }
            project = loaded
            if !silent { errorMessage = nil }
        } catch {
            if !silent { errorMessage = error.localizedDescription }
        }
    }

    private func runAction(successText: String? = nil, _ op: (ColabAPIClient) async throws -> FilmProjectDetail) async {
        guard let api = activeClient else { return }
        isBusy = true
        errorMessage = nil
        statusMessage = nil
        defer { isBusy = false }
        do {
            project = try await op(api)
            statusMessage = successText
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func openEditor(_ scene: FilmSceneItem) {
        draftScript = scene.scriptText
        draftPrompt = scene.prompt
        draftCameraMove = scene.cameraMove
        draftLighting = scene.lighting
        draftDuration = scene.durationSec
        draftSeedText = String(scene.seed)
        editingScene = scene
    }

    private func saveEditedScene(_ scene: FilmSceneItem) async {
        guard let api = activeClient else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            let parsedSeed = Int(draftSeedText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? scene.seed
            _ = try await api.updateFilmScene(
                projectID: projectID,
                index: scene.index,
                prompt: draftPrompt,
                scriptText: draftScript,
                cameraMove: draftCameraMove,
                lighting: draftLighting,
                durationSec: draftDuration,
                seed: parsedSeed
            )
            editingScene = nil
            statusMessage = "تم حفظ تعديلات المشهد #\(scene.index + 1) (أصبح بانتظار إعادة التوليد)."
            await refreshProject(silent: true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func deleteProject() async {
        guard let api = activeClient else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            try await api.deleteFilmProject(id: projectID)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func checkExistingLocalVideo() {
        guard let mediaID = project?.finalMediaID else { return }
        let fileName = "\(mediaID).mp4"
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("Videos", isDirectory: true).appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: url.path) {
            downloadedVideoURL = url
        }
    }

    private func downloadFinalVideo(proj: FilmProjectDetail, mediaID: String, mediaURL: String) async {
        guard let api = activeClient else { return }
        isDownloading = true
        errorMessage = nil
        defer { isDownloading = false }
        do {
            let fileName = "\(mediaID).mp4"
            let localURL = try await api.downloadMedia(mediaPath: mediaURL, fileName: fileName)
            let descriptor = FetchDescriptor<SavedVideoItem>(
                predicate: #Predicate { $0.localFileName == fileName }
            )
            let alreadyExists = ((try? modelContext.fetch(descriptor))?.isEmpty == false)
            if !alreadyExists {
                var dur = Double(proj.seconds)
                let asset = AVURLAsset(url: localURL)
                if let cm = try? await asset.load(.duration), cm.seconds.isFinite && cm.seconds > 0 {
                    dur = cm.seconds
                }
                let saved = SavedVideoItem(
                    title: proj.title,
                    prompt: proj.styleBible,
                    engine: proj.engine,
                    motion: "timeline-\(proj.totalScenes)scenes",
                    localFileName: fileName,
                    durationSec: dur
                )
                modelContext.insert(saved)
                do { try modelContext.save() } catch { session.statusBanner = "تعذّر حفظ التعديلات. \(error.localizedDescription)" }
            }
            downloadedVideoURL = localURL
            statusMessage = "تم تنزيل الفيلم النهائي وحفظه على الآيفون."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func exportProjectZIP(_ proj: FilmProjectDetail) async {
        guard let api = activeClient else {
            errorMessage = "لا يوجد اتصال بخادم الفيديو لتصدير النسخة الاحتياطية."
            return
        }
        isExportingZIP = true
        errorMessage = nil
        statusMessage = nil
        defer { isExportingZIP = false }
        do {
            let zipData = try await api.exportFilmProjectZIP(id: proj.projectID)
            let safeName = proj.projectID.replacingOccurrences(of: "/", with: "_")
            var tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("ColabDeck_\(safeName).zip")
            try zipData.write(to: tempURL, options: .atomic)
            var rv = URLResourceValues()
            rv.isExcludedFromBackup = true
            try? tempURL.setResourceValues(rv)
            exportedZIPURL = tempURL
            showZIPShareSheet = true
            statusMessage = "تم تجهيز النسخة الاحتياطية ZIP (\(ByteCountFormatter.string(fromByteCount: Int64(zipData.count), countStyle: .file)))."
        } catch {
            errorMessage = "تعذّر تصدير النسخة الاحتياطية: \(error.localizedDescription)"
        }
    }

    // MARK: - Labels

    private func statusArabicLabel(_ status: String) -> String {
        switch status {
        case "planned": return "مخطّط"
        case "pending": return "بالانتظار"
        case "rendering": return "قيد الإنتاج"
        case "ready_to_assemble": return "جاهز للتجميع"
        case "assembling": return "قيد التجميع"
        case "paused": return "متوقف مؤقتًا"
        case "completed": return "مكتمل"
        case "failed": return "فشل"
        default: return status
        }
    }

    private func statusColor(_ status: String) -> Color {
        switch status {
        case "completed": return .green
        case "rendering", "assembling": return .cyan
        case "ready_to_assemble": return .teal
        case "paused": return .orange
        case "failed": return .red
        default: return .secondary
        }
    }

    private func voiceStatusArabicLabel(_ status: String) -> String {
        switch status {
        case "disabled": return "معطّل"
        case "pending": return "بانتظار التجميع"
        case "unavailable_no_tts": return "غير متاح (لا يوجد espeak-ng على الخادم)"
        default: return status
        }
    }
}

private struct FilmZIPShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
