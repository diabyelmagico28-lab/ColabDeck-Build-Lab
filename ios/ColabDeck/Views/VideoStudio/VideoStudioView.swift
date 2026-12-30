import AVFoundation
import PhotosUI
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct VideoStudioView: View {
    enum StudioMode: String, CaseIterable, Identifiable {
        case parallax = "صورة ← 2.5D"
        case textToVideo = "توليد فيديو"
        case film = "فيلم 3D"
        var id: String { rawValue }
    }

    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var session: SessionManager
    @Query(sort: \SavedVideoItem.createdAt, order: .reverse)
    private var savedVideos: [SavedVideoItem]

    @State private var mode: StudioMode = .parallax

    @State private var script = ""
    @State private var minutes = 15
    @State private var hd = false
    @State private var sendingFilm = false
    @State private var filmEngine = "wan21-1.3b"
    @State private var filmProjectTitle = ""
    @State private var filmVoiceEnabled = false
    @State private var filmSubtitlesEnabled = true
    @State private var isPlanningProject = false
    @State private var projectServer: ColabAPIClient?
    @State private var projectNode: String?
    @State private var serverProjects: [FilmProjectDetail] = []
    @State private var openedProject: FilmProjectDetail?
    @State private var openedProjectClient: ColabAPIClient?
    @State private var openedProjectNodeName: String?
    @State private var showProjectZIPImporter = false
    @State private var isImportingZIP = false
    @State private var showWhatIfStudio = false

    // Parallax 2.5D inputs
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var selectedImageData: Data?
    @State private var selectedUIImage: UIImage?
    @State private var motion: ParallaxMotion = .orbit
    @State private var durationSec: Double = 3.0
    @State private var intensityPct: Double = 50.0

    // Text-to-Video 2.5D inputs
    @State private var selectedVideoModelID = "wan21-1.3b"
    @State private var stylePreset: VideoStylePreset = .cinematic25d
    @State private var aspectRatio: VideoAspectRatio = .landscape16x9
    @State private var isDraftQuality = true
    @State private var promptText = "مدينة مستقبلية عربية وقت الغروب بطبقات عمق سينمائية وإضاءة دافئة"
    @State private var selectedFrameCount = 25

    // Advanced T2V/I2V options
    @State private var showAdvancedVideoOptions = false
    @State private var autoTranslateArabic = true
    @State private var negativePromptText = ""
    @State private var seedText = ""
    @State private var i2vPhotoItem: PhotosPickerItem?
    @State private var i2vImageData: Data?
    @State private var i2vUIImage: UIImage?

    // Progress & result
    @State private var isWorking = false
    @State private var jobStage = ""
    @State private var jobProgress: Double = 0
    @State private var errorMessage: String?
    @State private var latestVideoURL: URL?
    @State private var latestVideoTitle = ""
    @State private var latestVideoSubtitle = ""
    @State private var activeJobTask: Task<Void, Never>?
    @State private var inFlightDownloads: Set<String> = []

    private let alignedFrameOptions = [17, 25, 33, 41, 49]

    private var availableVideoModels: [(id: String, label: String)] {
        let fromCatalog = session.catalog.filter { $0.category == .videoGen }
        if !fromCatalog.isEmpty {
            return fromCatalog.map { item in
                let badge = item.compatibility == .incompatible ? " ⚠️" : ""
                return (item.id, "\(item.name) (\(String(format: "%.1f", item.minVRAMGB))GB)\(badge)")
            }
        }
        return [
            ("wan21-1.3b", "Wan2.1 T2V 1.3B (8.2GB)"),
            ("animatediff-2.5d", "AnimateDiff 2.5D (6.5GB)"),
            ("cogvideox-2b", "CogVideoX 2B (8.5GB)"),
            ("ltx-video-2b", "LTX-Video 2B (10GB)")
        ]
    }

    private func receiveVideoDraft() {
        guard let draft = session.videoDraft else { return }
        if draft.targetFilmMode {
            mode = .film
            if !draft.prompt.isEmpty { script = draft.prompt }
            if !draft.title.isEmpty && filmProjectTitle.isEmpty { filmProjectTitle = draft.title }
            if filmEngine == "geometry" { filmEngine = draft.preferredModelID }
        } else {
            mode = .textToVideo
            if !draft.prompt.isEmpty { promptText = draft.prompt }
            if availableVideoModels.contains(where: { $0.id == draft.preferredModelID }) {
                selectedVideoModelID = draft.preferredModelID
            }
        }
        session.videoDraft = nil
        session.statusBanner = "تم استقبال وصف الفيديو من المحادثة."
    }

    private var galleryVideos: [SavedVideoItem] {
        let latestName = latestVideoURL?.lastPathComponent
        return savedVideos.filter { $0.localFileName != latestName }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Picker("الوضع", selection: $mode) {
                        ForEach(StudioMode.allCases) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)

                    if !session.connectionState.isConnected {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                            Text("اتصل بالخادم لتشغيل الاستوديو.")
                                .font(.caption)
                            Spacer()
                        }
                        .padding(12)
                        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(.orange)
                    }

                    if mode == .film {
                        filmPanel
                    } else if mode == .parallax {
                        parallaxSection
                    } else {
                        textToVideoSection
                    }

                    if isWorking {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(jobStage.isEmpty ? "جارٍ المعالجة..." : jobStage)
                                    .font(.footnote.weight(.medium))
                                Spacer()
                                Text("\(Int(jobProgress))%")
                                    .font(.caption.monospacedDigit())
                                Button("إيقاف") {
                                    activeJobTask?.cancel()
                                    activeJobTask = nil
                                    isWorking = false
                                    jobStage = "تم إيقاف المتابعة محلياً."
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.red)
                            }
                            ProgressView(value: min(max(jobProgress, 0), 100), total: 100)
                                .tint(Color(red: 0.05, green: 0.52, blue: 0.45))
                        }
                        .padding()
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                    }

                    if let errorMessage = errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                            .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                    }

                    if let latestURL = latestVideoURL {
                        VideoPlayerCard(
                            title: latestVideoTitle,
                            subtitle: latestVideoSubtitle,
                            fileURL: latestURL,
                            autoPlay: true,
                            onDelete: {
                                deleteSavedFile(named: latestURL.lastPathComponent)
                                latestVideoURL = nil
                            }
                        )
                    }

                    if !galleryVideos.isEmpty {
                        savedGallerySection
                    }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(.systemBackground))
            .navigationTitle("استوديو الفيديو")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showWhatIfStudio = true
                    } label: {
                        Label("What-If", systemImage: "film.stack")
                    }
                }
            }
            .sheet(isPresented: $showWhatIfStudio) {
                WhatIfStudioSheet().environmentObject(session)
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                Task {
                    guard let newItem = newItem,
                          let data = try? await newItem.loadTransferable(type: Data.self),
                          let uiImage = UIImage(data: data) else {
                        return
                    }
                    selectedUIImage = uiImage
                    let compressed = await Task.detached(priority: .userInitiated) {
                        uiImage.resizedForUpload(maxDimension: 1280, compressionQuality: 0.85) ?? data
                    }.value
                    selectedImageData = compressed
                }
            }
            .onChange(of: i2vPhotoItem) { _, newItem in
                Task {
                    guard let newItem = newItem,
                          let data = try? await newItem.loadTransferable(type: Data.self),
                          let uiImage = UIImage(data: data) else {
                        return
                    }
                    i2vUIImage = uiImage
                    let compressed = await Task.detached(priority: .userInitiated) {
                        uiImage.resizedForUpload(maxDimension: 1024, compressionQuality: 0.82) ?? data
                    }.value
                    i2vImageData = compressed
                }
            }
            .onChange(of: session.catalog) { _, _ in
                if !availableVideoModels.contains(where: { $0.id == selectedVideoModelID }),
                   let first = availableVideoModels.first {
                    selectedVideoModelID = first.id
                }
            }
            .onChange(of: session.activeServerJobs.map { "\($0.jobID):\($0.status)" }) { _, _ in
                Task { await syncCompletedVideoJobs() }
            }
            .onChange(of: mode) { _, newMode in
                if newMode == .film { Task { await loadServerFilmProjects() } }
            }
            .onChange(of: session.connectionState.isConnected) { _, isConn in
                if isConn { Task { await loadServerFilmProjects() } }
            }
            .onAppear {
                receiveVideoDraft()
                pruneMissingAndOrphanFiles()
                Task {
                    await syncCompletedVideoJobs()
                    await loadServerFilmProjects()
                }
            }
            .onChange(of: session.videoDraft?.id) { _, _ in
                receiveVideoDraft()
            }
            .navigationDestination(item: $openedProject) { proj in
                FilmTimelineView(projectID: proj.projectID, initialProject: proj, overrideClient: openedProjectClient, nodeName: openedProjectNodeName)
            }
            .fileImporter(isPresented: $showProjectZIPImporter, allowedContentTypes: [.zip]) { result in
                switch result {
                case .success(let url):
                    Task { await importProjectZIP(from: url) }
                case .failure(let err):
                    errorMessage = "تعذّر فتح ملف ZIP: \(err.localizedDescription)"
                }
            }
        }
    }

    private var filmPanel: some View {
        let words = script.split(whereSeparator: { $0.isWhitespace }).count
        let films = session.activeServerJobs.filter { $0.modelID == "script-3d" }
        let canPlan = (session.connectedNodeCount > 0 || session.client != nil) && words > 0 && words <= minutes * 300 && script.unicodeScalars.count <= 100000
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("من السكريبت إلى فيلم 3D").font(.headline)
                    Spacer()
                    Text(filmEngine == "geometry" ? "هندسي · CPU" : "AI · GPU")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background((filmEngine == "geometry" ? Color.teal : Color.indigo).opacity(0.18), in: Capsule())
                        .foregroundStyle(filmEngine == "geometry" ? .teal : .indigo)
                }

                TextField("عنوان المشروع (اختياري)", text: $filmProjectTitle)
                    .textFieldStyle(.roundedBorder)

                Picker("محرك المشاهد", selection: $filmEngine) {
                    ForEach(availableVideoModels.filter { ["wan21-1.3b", "wan21-14b", "cogvideox-2b", "cogvideox-5b"].contains($0.id) }, id: \.id) { item in
                        Text(item.label).tag(item.id)
                    }
                    Text("معاينة هندسية Animatic · CPU (ليست AI)").tag("geometry")
                }

                if filmEngine == "geometry" {
                    Text("⚠️ هذه معاينة هندسية (Animatic) لترتيب المشاهد والتوقيت فقط ولا تصلح للنشر كمحتوى نهائي. لصنع محتوى حقيقي اختر نموذج AI مثل Wan 2.1 أو CogVideoX على GPU.")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                } else {
                    Text("توليد فعلي بالذكاء الاصطناعي (Diffusers GPU): سيولّد الخادم \(minutes * 12) مشهدًا. يوزّع المشاهد على كرتين إذا اتسعت ذاكرة كل منهما، أو يحاول توزيع النموذج. يُفضّل وصف المشاهد بالإنجليزية.")
                        .font(.footnote)
                        .foregroundStyle(.indigo)
                }

                Text("يُرسل النص إلى الخادم المتصل. يدعم حفظ Checkpoints لكل مشهد للاستكمال بعد انقطاع الجلسة.")
                    .font(.caption).foregroundStyle(.secondary)

                TextEditor(text: $script).frame(minHeight: 170)
                    .accessibilityLabel("نص الفيلم")
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(.secondary.opacity(0.25)))

                Stepper("المدة · \(minutes) دقيقة", value: $minutes, in: 1...60)
                Text("\(words) كلمة · \(minutes * 12) مشهد · الحد الأقصى \(minutes * 300) كلمة و١٠٠ ألف حرف").font(.caption)

                Picker("الجودة", selection: $hd) {
                    Text("360p · 12 fps").tag(false)
                    Text("720p · 24 fps").tag(true)
                }.pickerStyle(.segmented)

                Toggle("تضمين ترجمة نصية (SRT)", isOn: $filmSubtitlesEnabled)
                    .font(.caption)
                Toggle("تعليق صوتي محلي (عند توفر espeak-ng على الخادم)", isOn: $filmVoiceEnabled)
                    .font(.caption)

                Button {
                    Task { await planAndOpenFilmProject() }
                } label: {
                    if isPlanningProject {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Label("بناء خطة المشاهد والـ Timeline (مع Checkpoints)", systemImage: "film.stack.fill")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isPlanningProject || sendingFilm || !canPlan)

                if let job = films.first(where: { $0.status == "running" }) {
                    ProgressView(job.stage, value: Double(job.progress), total: 100)
                    Button("إلغاء إنتاج الفيلم السريع", role: .destructive) { submitFilm(cancel: job.jobID) }
                        .disabled(sendingFilm)
                } else {
                    Button("إنتاج الفيلم مباشرة على الخادم") { submitFilm(cancel: nil) }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                        .disabled(sendingFilm || isPlanningProject || !canPlan)
                    if let job = films.first {
                        Text(job.error ?? job.stage).font(.footnote)
                        if job.status == "completed", let id = job.mediaID,
                           !savedVideos.contains(where: { $0.localFileName == id + ".mp4" }) {
                            Button("تنزيل الفيلم") { Task { await syncCompletedVideoJobs() } }
                        }
                    }
                }
            }
            .padding()
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("مشاريع الفيديو المحفوظة على الخادم (Checkpoints)", systemImage: "externaldrive.badge.checkmark")
                        .font(.subheadline.weight(.bold))
                    Spacer()
                    Button {
                        showProjectZIPImporter = true
                    } label: {
                        if isImportingZIP {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "square.and.arrow.down")
                                .font(.caption)
                        }
                    }
                    .disabled(isImportingZIP || (session.connectedNodeCount == 0 && session.client == nil))
                    .accessibilityLabel("استيراد مشروع فيديو ZIP")

                    Button {
                        Task { await loadServerFilmProjects() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                    }
                    .disabled(session.connectedNodeCount == 0 && session.client == nil)
                    .accessibilityLabel("تحديث مشاريع الفيديو")
                }

                if serverProjects.isEmpty {
                    Text(session.connectedNodeCount == 0 && session.client == nil ? "اتصل بالخادم لعرض المشاريع المحفوظة واستكمالها." : "لا توجد مشاريع محفوظة بعد. أنشئ خطة مشاهد أعلاه.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(serverProjects) { proj in
                        NavigationLink {
                            FilmTimelineView(projectID: proj.projectID, initialProject: proj, overrideClient: projectServer, nodeName: projectNode)
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(proj.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        Text(proj.isAIEngine ? "AI · GPU" : "هندسي · CPU")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(proj.isAIEngine ? .indigo : .teal)
                                        Text("• \(proj.completedScenes)/\(proj.totalScenes) مشهد")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                        if proj.failedScenes > 0 {
                                            Text("• \(proj.failedScenes) فشل")
                                                .font(.caption2)
                                                .foregroundStyle(.red)
                                        }
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.forward")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(12)
                            .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding()
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private func loadServerFilmProjects() async {
        let route = session.client(for: .video, recordLog: false)
        guard let api = route?.client ?? session.client else { serverProjects = []; return }
        projectServer = api
        projectNode = route?.nodeName
        serverProjects = []
        if let list = try? await api.fetchFilmProjects(), projectServer === api {
            serverProjects = list
        }
    }

    private func planAndOpenFilmProject() async {
        let routed = session.client(for: .video)
        guard let api = routed?.client ?? session.client else { return }
        isPlanningProject = true
        errorMessage = nil
        defer { isPlanningProject = false }
        let trimmedTitle = filmProjectTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleToSend = trimmedTitle.isEmpty ? "فيلم 3D (\(minutes)د)" : trimmedTitle
        do {
            let created = try await api.planFilmProject(
                title: titleToSend,
                script: script,
                seconds: minutes * 60,
                engine: filmEngine,
                hd: hd,
                stylePreset: stylePreset.rawValue,
                plannerModel: nil,
                voiceEnabled: filmVoiceEnabled,
                subtitlesEnabled: filmSubtitlesEnabled
            )
            await loadServerFilmProjects()
            openedProjectClient = api
            openedProjectNodeName = routed?.nodeName
            openedProject = created
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func submitFilm(cancel: String?) {
        guard let api = session.routedClient(for: .video) ?? session.client else { return }
        sendingFilm = true
        errorMessage = nil
        Task {
            defer { sendingFilm = false }
            do {
                if let cancel {
                    _ = try await api.cancelFilm(id: cancel)
                } else {
                    _ = try await api.startFilm(script: script, minutes: minutes, hd: hd, engine: filmEngine)
                }
                await session.syncRunningJobs()
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func pruneMissingAndOrphanFiles() {
        let fm = FileManager.default
        var keptNames = Set<String>()
        var didChange = false
        for item in savedVideos {
            if fm.fileExists(atPath: item.localFileURL.path) {
                keptNames.insert(item.localFileName)
            } else {
                modelContext.delete(item)
                didChange = true
            }
        }
        if didChange {
            do { try modelContext.save() } catch { session.statusBanner = "تعذّر حفظ التعديلات. \(error.localizedDescription)" }
        }
        session.cleanupOrphanedLocalVideos(keeping: keptNames)
    }

    private func deleteSavedFile(named fileName: String) {
        if let item = savedVideos.first(where: { $0.localFileName == fileName }) {
            try? FileManager.default.removeItem(at: item.localFileURL)
            modelContext.delete(item)
            do { try modelContext.save() } catch { session.statusBanner = "تعذّر حفظ التعديلات. \(error.localizedDescription)" }
        }
    }

    private func measureDurationSeconds(url: URL, fallback: Double) async -> Double {
        guard url.pathExtension.lowercased() == "mp4" else { return fallback }
        let asset = AVURLAsset(url: url)
        if let cm = try? await asset.load(.duration) {
            let secs = cm.seconds
            if secs.isFinite && secs > 0 {
                return secs
            }
        }
        return fallback
    }

    private func syncCompletedVideoJobs() async {
        guard let api = session.client else { return }
        let completedJobs = session.activeServerJobs.filter {
            $0.kind == "video" && $0.status == "completed" && $0.mediaID != nil && $0.mediaURL != nil
        }
        for completed in completedJobs {
            guard let mediaID = completed.mediaID, let mediaURL = completed.mediaURL else { continue }
            let ext = (completed.mimeType ?? "").contains("mp4") ? "mp4" : "gif"
            let fileName = "\(mediaID).\(ext)"
            if savedVideos.contains(where: { $0.localFileName == fileName }) || inFlightDownloads.contains(fileName) {
                continue
            }
            inFlightDownloads.insert(fileName)
            defer { inFlightDownloads.remove(fileName) }
            do {
                let localURL = try await api.downloadMedia(mediaPath: mediaURL, fileName: fileName)
                let descriptor = FetchDescriptor<SavedVideoItem>(
                    predicate: #Predicate { $0.localFileName == fileName }
                )
                let alreadyExists = ((try? modelContext.fetch(descriptor))?.isEmpty == false)
                if !alreadyExists {
                    let dur = await measureDurationSeconds(url: localURL, fallback: 2.0)
                    let saved = SavedVideoItem(
                        title: completed.modelID == "script-3d" ? "فيلم 3D" : "فيديو 2.5D (\(completed.modelID))",
                        prompt: completed.stage,
                        engine: completed.modelID,
                        motion: "server-job",
                        localFileName: fileName,
                        durationSec: dur
                    )
                    modelContext.insert(saved)
                    do { try modelContext.save() }
                    catch {
                        modelContext.delete(saved)
                        throw error
                    }
                    if latestVideoURL == nil || (mode == .film && completed.modelID == "script-3d" && completed.jobID == completedJobs.first(where: { $0.modelID == "script-3d" })?.jobID) {
                        latestVideoURL = localURL
                        latestVideoTitle = saved.title
                        latestVideoSubtitle = completed.modelID
                    }
                }
            } catch {
                if completed.modelID == "script-3d" { errorMessage = error.localizedDescription }
            }
        }
    }

    private var parallaxSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("يحوّل أي صورة إلى فيديو 2.5D Parallax باستخدام Depth Anything V2 عبر مهمة خلفية لا تتوقف عند انقطاع النفق.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                ZStack {
                    if let uiImage = selectedUIImage {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFill()
                            .frame(height: 190)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    } else {
                        RoundedRectangle(cornerRadius: 14)
                            .fill(Color(.tertiarySystemGroupedBackground))
                            .frame(height: 160)
                            .overlay {
                                VStack(spacing: 8) {
                                    Image(systemName: "photo.badge.plus")
                                        .font(.largeTitle)
                                        .foregroundStyle(.cyan)
                                    Text("اختر صورة من ألبوم الآيفون")
                                        .font(.subheadline.weight(.semibold))
                                }
                            }
                    }
                }
            }

            Text("حركة الكاميرا (2.5D Camera)")
                .font(.subheadline.weight(.semibold))

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110))], spacing: 8) {
                ForEach(ParallaxMotion.allCases) { m in
                    let isSelected = motion == m
                    Button {
                        motion = m
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: m.iconName)
                            Text(m.arabicTitle)
                                .lineLimit(1)
                        }
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(
                            isSelected ? Color.accentColor : Color(.tertiarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                        .foregroundStyle(isSelected ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(String(format: "المدة: %.1f ثانية", durationSec))
                    .font(.caption)
                Slider(value: $durationSec, in: 1.5...6.0, step: 0.5)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("شدة العمق (Parallax): \(Int(intensityPct))%")
                    .font(.caption)
                Slider(value: $intensityPct, in: 15...100, step: 5)
            }

            Button {
                startParallaxTask()
            } label: {
                Label("تحويل إلى فيديو 2.5D", systemImage: "cube.transparent.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(selectedImageData == nil || !session.connectionState.isConnected || isWorking)
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var textToVideoSection: some View {
        let dims = aspectRatio.dimensions(isDraft: isDraftQuality)
        return VStack(alignment: .leading, spacing: 14) {
            Text("توليد مقاطع فيديو 2.5D بالذكاء الاصطناعي من الكتالوج الديناميكي مع ضبط تلقائي للأبعاد والإطارات لكل نموذج.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text("نموذج الفيديو")
                    .font(.subheadline.weight(.semibold))
                Picker("النموذج", selection: $selectedVideoModelID) {
                    ForEach(availableVideoModels, id: \.id) { item in
                        Text(item.label).tag(item.id)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
            }

            if selectedVideoModelID == "wan21-i2v-480p" {
                Text("أرفق صورة بداية. يُقص الإطار إلى 832 × 480 أو 480 × 832 حسب الاتجاه.").font(.caption)
            }
            if selectedVideoModelID == "cogvideox-5b" {
                Text("CogVideoX 5B · 720×480 · 49 إطارًا · 8 fps").font(.footnote)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("المقاس وجودة المعاينة (\(dims.width)×\(dims.height))")
                        .font(.subheadline.weight(.semibold))
                    HStack(spacing: 8) {
                        ForEach(VideoAspectRatio.allCases) { ratio in
                            let selected = aspectRatio == ratio
                            Button(ratio.arabicTitle) {
                                aspectRatio = ratio
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                selected ? Color.accentColor : Color(.tertiarySystemGroupedBackground),
                                in: Capsule()
                            )
                            .foregroundStyle(selected ? .white : .primary)
                            .buttonStyle(.plain)
                        }
                    }
                    Toggle("معاينة سريعة (Draft — أسرع على T4)", isOn: $isDraftQuality)
                        .font(.caption)
                }

            }
            VStack(alignment: .leading, spacing: 6) {
                Text("نمط الـ 2.5D")
                    .font(.subheadline.weight(.semibold))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(VideoStylePreset.allCases) { preset in
                            let selected = stylePreset == preset
                            Button {
                                stylePreset = preset
                            } label: {
                                Text(preset.arabicTitle)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(
                                        selected ? Color.accentColor : Color(.tertiarySystemGroupedBackground),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(selected ? .white : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("وصف المشهد (Prompt)")
                    .font(.subheadline.weight(.semibold))
                TextEditor(text: $promptText)
                    .frame(minHeight: 88)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
            }

            if selectedVideoModelID != "cogvideox-5b" {
                Text(selectedVideoModelID == "animatediff-2.5d" ? "عدد الإطارات (AnimateDiff ≤ 32)" : "عدد الإطارات")
                    .font(.subheadline.weight(.semibold))
                Picker("عدد الإطارات", selection: $selectedFrameCount) {
                    ForEach(alignedFrameOptions, id: \.self) { count in
                        Text("\(count)").tag(count)
                    }
                }
                .pickerStyle(.segmented)
            }

            DisclosureGroup("خيارات متقدمة (ترجمة / Seed / صورة بداية I2V)", isExpanded: $showAdvancedVideoOptions) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("ترجمة الوصف العربي للإنجليزية تلقائياً", isOn: $autoTranslateArabic)
                        .font(.caption)

                    TextField("Negative Prompt (اختياري)", text: $negativePromptText)
                        .font(.caption)
                        .textFieldStyle(.roundedBorder)

                    TextField("Seed رقمي ثابت (اختياري)", text: $seedText)
                        .font(.caption)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)

                    HStack(spacing: 10) {
                        PhotosPicker(selection: $i2vPhotoItem, matching: .images) {
                            Label(i2vUIImage == nil ? "إرفاق صورة بداية (I2V)" : "تغيير صورة I2V", systemImage: "photo.on.rectangle")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)

                        if let thumb = i2vUIImage {
                            Image(uiImage: thumb)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 38, height: 38)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            Button {
                                i2vUIImage = nil
                                i2vImageData = nil
                                i2vPhotoItem = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if i2vUIImage != nil,
                       let modelEntry = session.catalog.first(where: { $0.id == selectedVideoModelID }),
                       !modelEntry.supportsVision {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption2)
                            Text("النموذج المختار (\(modelEntry.name)) مخصص للنص فقط — يدعم I2V نماذج Wan 2.1 I2V وWan2.2 5B وLTX-2.3.")
                                .font(.caption2)
                        }
                        .foregroundStyle(.orange)
                    }
                }
                .padding(.top, 8)
            }
            .font(.caption.weight(.semibold))
            .tint(Color(red: 0.05, green: 0.52, blue: 0.45))

            Button {
                startTextToVideoTask()
            } label: {
                Label("توليد فيديو 2.5D الآن", systemImage: "film.stack.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(promptText.trimmingCharacters(in: .whitespacesAndNewlines).count < 3 || !session.connectionState.isConnected || isWorking)
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var savedGallerySection: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            Text("معرض الفيديوهات المحفوظة على الآيفون")
                .font(.headline)
            ForEach(galleryVideos) { item in
                VideoPlayerCard(
                    title: item.title,
                    subtitle: "\(item.engine) • \(item.motion)",
                    fileURL: item.localFileURL,
                    autoPlay: false,
                    onDelete: {
                        deleteSavedFile(named: item.localFileName)
                    }
                )
            }
        }
    }

    private func startParallaxTask() {
        activeJobTask?.cancel()
        activeJobTask = Task {
            await runParallaxConversion()
        }
    }

    private func startTextToVideoTask() {
        activeJobTask?.cancel()
        activeJobTask = Task {
            await runTextToVideoGeneration()
        }
    }

    private func containsArabic(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) || (0x0750...0x077F).contains($0.value) }
    }

    private func runParallaxConversion() async {
        guard let api = session.routedClient(for: .video) ?? session.client, let imageData = selectedImageData else { return }
        let bgID = session.backgroundService.beginTemporaryTask(name: "parallax-25d")
        errorMessage = nil
        isWorking = true
        jobStage = "إرسال مهمة 2.5D Parallax إلى الخادم..."
        jobProgress = 10
        defer {
            isWorking = false
            activeJobTask = nil
            session.backgroundService.endTemporaryTask(bgID)
        }

        let normalizedIntensity = 0.015 + (intensityPct / 100.0) * 0.065
        do {
            var job = try await api.startParallax25DJob(
                imageData: imageData,
                motion: motion,
                durationSec: durationSec,
                fps: 16,
                intensity: normalizedIntensity
            )
            var retries = 0
            while job.status != "completed" && job.status != "failed" {
                try Task.checkCancellation()
                jobStage = job.stage
                jobProgress = Double(job.progress)
                try await Task.sleep(nanoseconds: 1_000_000_000)
                do {
                    job = try await api.pollJob(jobID: job.jobID)
                    retries = 0
                } catch {
                    retries += 1
                    if retries >= 5 { throw error }
                }
            }
            guard job.status == "completed", let mediaURL = job.mediaURL, let mediaID = job.mediaID else {
                errorMessage = job.error ?? "فشل تحويل 2.5D."
                return
            }
            jobStage = "تنزيل المقطع إلى الآيفون..."
            jobProgress = 90
            let ext = (job.mimeType ?? "").contains("mp4") ? "mp4" : "gif"
            let fileName = "\(mediaID).\(ext)"
            inFlightDownloads.insert(fileName)
            defer { inFlightDownloads.remove(fileName) }
            let localURL = try await api.downloadMedia(mediaPath: mediaURL, fileName: fileName)
            let descriptor = FetchDescriptor<SavedVideoItem>(
                predicate: #Predicate { $0.localFileName == fileName }
            )
            let alreadyExists = ((try? modelContext.fetch(descriptor))?.isEmpty == false)
            let title = "2.5D Parallax (\(motion.arabicTitle))"
            if !alreadyExists {
                let saved = SavedVideoItem(
                    title: title,
                    prompt: "تحويل صورة إلى فيديو 2.5D",
                    engine: "depth-anything-v2",
                    motion: motion.rawValue,
                    localFileName: fileName,
                    durationSec: durationSec
                )
                modelContext.insert(saved)
                do { try modelContext.save() } catch { session.statusBanner = "تعذّر حفظ التعديلات. \(error.localizedDescription)" }
            }

            latestVideoURL = localURL
            latestVideoTitle = title
            latestVideoSubtitle = "\(Int(durationSec))s • \(motion.arabicTitle)"
            jobProgress = 100
            if session.notificationsEnabled {
                session.notifications.notify(title: "🎬 اكتمل فيديو 2.5D Parallax", body: title)
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func preferredTranslationModel() -> String? {
        let installed = session.installedLLMModels
        guard !installed.isEmpty else { return nil }
        let nonThinking = installed.first { id in
            let lower = id.lowercased()
            if lower.contains("r1") || lower.contains("think") { return false }
            if let entry = session.catalog.first(where: { $0.id == id || $0.repoOrTag == id }) {
                return !entry.supportsThinking
            }
            return true
        }
        return nonThinking ?? installed.first
    }

    private func runTextToVideoGeneration() async {
        if selectedVideoModelID == "wan21-i2v-480p" && i2vImageData == nil {
            errorMessage = "أضف صورة بداية لتحريكها بنموذج Wan 2.1 I2V"
            return
        }
        guard let api = session.routedClient(for: .video) ?? session.client else { return }
        let bgID = session.backgroundService.beginTemporaryTask(name: "video-gen-25d")
        errorMessage = nil
        isWorking = true
        jobStage = "إرسال مهمة التوليد إلى الخادم..."
        jobProgress = 5
        defer {
            isWorking = false
            activeJobTask = nil
            session.backgroundService.endTemporaryTask(bgID)
        }

        var promptToSend = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        if autoTranslateArabic, containsArabic(promptToSend), let llm = preferredTranslationModel() {
            jobStage = "تحسين وترجمة الوصف للإنجليزية عبر \(llm)..."
            if let translated = await api.translatePromptToEnglish(model: llm, arabicPrompt: promptToSend) {
                promptToSend = translated
            }
        }

        let dims = aspectRatio.dimensions(isDraft: isDraftQuality)
        let fixedSize = selectedVideoModelID == "cogvideox-5b"
        let format = selectedVideoModelID == "wan21-i2v-480p" ? (dims.width >= dims.height ? "832×480" : "480×832") : (fixedSize ? "720×480" : aspectRatio.arabicTitle)
        let steps = fixedSize ? 50 : (isDraftQuality ? 16 : 24)
        let parsedSeed = Int(seedText.trimmingCharacters(in: .whitespacesAndNewlines))
        let i2vB64 = i2vImageData?.base64EncodedString()

        do {
            var job = try await api.startVideoGeneration(
                modelID: selectedVideoModelID,
                prompt: promptToSend,
                stylePreset: stylePreset,
                numFrames: fixedSize ? 49 : selectedFrameCount,
                width: fixedSize ? 720 : dims.width,
                height: fixedSize ? 480 : dims.height,
                steps: steps,
                negativePrompt: negativePromptText,
                seed: parsedSeed,
                imageBase64: i2vB64
            )
            var retries = 0
            while job.status != "completed" && job.status != "failed" {
                try Task.checkCancellation()
                jobStage = job.stage
                jobProgress = Double(job.progress)
                try await Task.sleep(nanoseconds: 1_500_000_000)
                do {
                    job = try await api.pollJob(jobID: job.jobID)
                    retries = 0
                } catch {
                    retries += 1
                    if retries >= 5 { throw error }
                }
            }
            guard job.status == "completed", let mediaURL = job.mediaURL, let mediaID = job.mediaID else {
                errorMessage = job.error ?? "فشل توليد الفيديو."
                return
            }
            jobStage = "تنزيل الفيديو إلى الآيفون..."
            jobProgress = 92
            let ext = (job.mimeType ?? "").contains("mp4") ? "mp4" : "gif"
            let fileName = "\(mediaID).\(ext)"
            inFlightDownloads.insert(fileName)
            defer { inFlightDownloads.remove(fileName) }
            let localURL = try await api.downloadMedia(mediaPath: mediaURL, fileName: fileName)
            let descriptor = FetchDescriptor<SavedVideoItem>(
                predicate: #Predicate { $0.localFileName == fileName }
            )
            let alreadyExists = ((try? modelContext.fetch(descriptor))?.isEmpty == false)
            let title = String(promptText.prefix(30))
            if !alreadyExists {
                let realDuration = await measureDurationSeconds(url: localURL, fallback: 2.0)
                let saved = SavedVideoItem(
                    title: title,
                    prompt: promptToSend,
                    engine: selectedVideoModelID,
                    motion: "\(format) • \(stylePreset.rawValue)",
                    localFileName: fileName,
                    durationSec: realDuration
                )
                modelContext.insert(saved)
                do { try modelContext.save() } catch { session.statusBanner = "تعذّر حفظ التعديلات. \(error.localizedDescription)" }
            }

            latestVideoURL = localURL
            latestVideoTitle = title
            latestVideoSubtitle = "\(selectedVideoModelID) • \(format)"
            jobProgress = 100
            if session.notificationsEnabled {
                session.notifications.notify(title: "🎬 اكتمل توليد الفيديو 2.5D", body: title)
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importProjectZIP(from url: URL) async {
        guard let api = projectServer ?? session.routedClient(for: .video) ?? session.client else {
            errorMessage = "لا يوجد اتصال بخادم الفيديو لاستيراد المشروع."
            return
        }
        isImportingZIP = true
        errorMessage = nil
        defer { isImportingZIP = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            if let size = values.fileSize, size > 200 * 1024 * 1024 {
                errorMessage = "حجم ملف ZIP أكبر من الحد المسموح (200 MB)."
                return
            }
            let data = try Data(contentsOf: url)
            let imported = try await api.importFilmProjectZIP(archiveData: data)
            await loadServerFilmProjects()
            openedProjectClient = api
            openedProjectNodeName = projectNode
            openedProject = imported
            session.statusBanner = "تم استيراد مشروع الفيديو «\(imported.title)» بنجاح."
        } catch {
            errorMessage = "تعذّر استيراد ملف ZIP: \(error.localizedDescription)"
        }
    }
}
