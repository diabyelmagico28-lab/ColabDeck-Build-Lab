import SwiftUI
import UIKit

struct WhatIfStudioSheet: View {
    var initialScript: String = ""
    @EnvironmentObject private var session: SessionManager
    @Environment(\.dismiss) private var dismiss

    @State private var filmName = "whatif_story"
    @State private var title = ""
    @State private var scriptText = ""
    @State private var fps = 27
    @State private var targetChapterSec: Double = 75
    @State private var voiceProfile = "ar_male_narrator"
    @State private var preferGPU = true

    @State private var busy = false
    @State private var errorMessage: String?
    @State private var runResult: WhatIfAutoRunResult?
    @State private var status: WhatIfRunStatus?
    @State private var metadata: WhatIfMetadataResult?
    @State private var kitStatus: WhatIfKitStatus?
    @State private var kitZipRelpath = ""
    @State private var subtitlesFile: String?
    @State private var enrichSummary: String?
    @State private var invalidateShotIndex = 0
    @State private var downloadedURL: URL?
    @State private var notice: String?

    private var api: ColabAPIClient? { session.client }

    var body: some View {
        NavigationStack {
            Form {
                Section("إعدادات الحلقة (720p)") {
                    TextField("معرّف المشروع (إنجليزي بدون مسافات)", text: $filmName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("عنوان YouTube", text: $title)
                    Picker("الصوت", selection: $voiceProfile) {
                        Text("راوي عربي").tag("ar_male_narrator")
                        Text("راوية عربية").tag("ar_female_narrator")
                        Text("حماسي").tag("ar_energetic")
                        Text("هادئ").tag("ar_calm")
                    }
                    Stepper("الإطارات: \(fps) fps", value: $fps, in: 12...60)
                    Stepper("مدة الفصل: \(Int(targetChapterSec)) ثانية", value: $targetChapterSec, in: 15...180, step: 15)
                    Toggle("تفعيل كرت الشاشة (GPU / NVENC)", isOn: $preferGPU)
                }

                Section("النص الكامل (حتى 15 دقيقة)") {
                    TextEditor(text: $scriptText)
                        .frame(minHeight: 140)
                }

                Section("التشغيل والدمج") {
                    Button {
                        Task { await startPlan() }
                    } label: {
                        Label("تقسيم النص وتجهيز الفصول", systemImage: "film.stack")
                    }
                    .disabled(busy || api == nil || scriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button {
                        Task { await refreshStatus() }
                    } label: {
                        Label("تحديث حالة الفصول", systemImage: "arrow.clockwise")
                    }
                    .disabled(busy || api == nil)

                    Button {
                        Task { await mergeAndPrepareDownload() }
                    } label: {
                        Label("دمج الفصول تلقائيًا", systemImage: "wand.and.stars")
                    }
                    .disabled(busy || api == nil)

                    Button {
                        Task { await buildMetadata() }
                    } label: {
                        Label("توليد وصف وفصول YouTube", systemImage: "list.bullet.rectangle")
                    }
                    .disabled(busy || api == nil || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button {
                        Task { await generateSubtitles() }
                    } label: {
                        Label("توليد ترجمة عربية (SRT RTL)", systemImage: "captions.bubble")
                    }
                    .disabled(busy || api == nil || (runResult?.shots?.isEmpty ?? true))

                    Button {
                        Task { await enrichShots() }
                    } label: {
                        Label("إثراء الكاميرا والتمثيل والمؤثرات", systemImage: "sparkles")
                    }
                    .disabled(busy || api == nil || (runResult?.shots?.isEmpty ?? true))

                    if let status, status.ready {
                        Button {
                            Task { await downloadFinal() }
                        } label: {
                            Label("تحميل الفيديو الكامل (MP4)", systemImage: "arrow.down.circle.fill")
                        }
                        .disabled(busy || api == nil)
                    }
                }

                Section("محرّك what-if-kit") {
                    TextField("مسار zip اختياري داخل workspace", text: $kitZipRelpath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        Task { await checkKitStatus() }
                    } label: {
                        Label("فحص حالة المحرّك", systemImage: "checkmark.seal")
                    }
                    .disabled(busy || api == nil)
                    Button {
                        Task { await configureKit() }
                    } label: {
                        Label("تهيئة 720p / \(fps)fps / GPU", systemImage: "cpu")
                    }
                    .disabled(busy || api == nil)
                    if let ks = kitStatus {
                        LabeledContent("الحالة", value: ks.installed ? "جاهز" : "غير مثبّت")
                        if let w = ks.width, let h = ks.height, let f = ks.fps {
                            LabeledContent("الإعدادات", value: "\(w)×\(h) @ \(f)fps")
                        }
                        LabeledContent("GPU", value: ks.gpu_configured ? "مفعّل" : "غير مفعّل")
                    }
                }

                Section("إعادة رندر لقطة محددة") {
                    Stepper("رقم اللقطة: \(invalidateShotIndex)", value: $invalidateShotIndex, in: 0...500)
                    Button {
                        Task { await invalidateShot() }
                    } label: {
                        Label("إبطال الفصل لإعادة الرندر", systemImage: "arrow.uturn.backward.circle")
                    }
                    .disabled(busy || api == nil)
                }

                if let subtitlesFile {
                    Section("الترجمة") { LabeledContent("الملف", value: subtitlesFile) }
                }
                if let enrichSummary {
                    Section("الإثراء") { Text(enrichSummary).font(.caption) }
                }

                if let st = status {
                    Section("الحالة") {
                        LabeledContent("الوضع", value: st.state)
                        if let done = st.completed_chapters, let total = st.total_chapters {
                            LabeledContent("الفصول", value: "\(done) / \(total)")
                        }
                        if let dur = st.total_duration_sec {
                            LabeledContent("المدة التقديرية", value: String(format: "%.1f ث", dur))
                        }
                    }
                } else if let res = runResult {
                    Section("الخطة الجاهزة") {
                        LabeledContent("عدد الفصول", value: "\(res.status.total_chapters)")
                        LabeledContent("عدد اللقطات", value: "\(res.status.total_shots)")
                        LabeledContent("NVENC", value: res.has_nvenc == true ? "متاح" : "CPU Fallback")
                    }
                }

                if let meta = metadata {
                    Section("وصف وفصول YouTube") {
                        Text(meta.timestamps).font(.caption.monospaced()).textSelection(.enabled)
                        Button("نسخ الوصف") {
                            UIPasteboard.general.string = meta.description
                            notice = "تم نسخ الوصف مع الفصول."
                        }
                    }
                }

                if let downloadedURL {
                    Section("الملف الجاهز") {
                        ShareLink(item: downloadedURL) {
                            Label("حفظ أو مشاركة MP4", systemImage: "square.and.arrow.up")
                        }
                    }
                }

                if let notice {
                    Section { Text(notice).font(.caption).foregroundStyle(.green) }
                }
                if let errorMessage {
                    Section { Text(errorMessage).font(.caption).foregroundStyle(.red) }
                }
                if api == nil {
                    Section { Text("اتصل بخادم Colab أو Kaggle أولًا.").font(.caption).foregroundStyle(.orange) }
                }
            }
            .navigationTitle("استوديو What-If 3D")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("إغلاق") { dismiss() }
                }
            }
            .overlay {
                if busy { ProgressView().padding(18).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12)) }
            }
            .onAppear {
                if scriptText.isEmpty && !initialScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    scriptText = initialScript
                }
            }
        }
    }

    private func cleanName() -> String {
        filmName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func startPlan() async {
        guard let api else { return }
        busy = true; errorMessage = nil; notice = nil
        defer { busy = false }
        do {
            runResult = try await api.startWhatIfRun(
                filmName: cleanName(),
                scriptText: scriptText,
                width: 1280,
                height: 720,
                fps: fps,
                targetChapterSec: targetChapterSec,
                voiceProfile: voiceProfile,
                preferGPU: preferGPU
            )
            status = try await api.fetchWhatIfStatus(filmName: cleanName())
            notice = "تم تقسيم النص وتجهيز خطة الفصول بنجاح."
        } catch { errorMessage = error.localizedDescription }
    }

    private func refreshStatus() async {
        guard let api else { return }
        busy = true; errorMessage = nil
        defer { busy = false }
        do {
            status = try await api.fetchWhatIfStatus(filmName: cleanName())
        } catch { errorMessage = error.localizedDescription }
    }

    private func mergeAndPrepareDownload() async {
        guard let api else { return }
        busy = true; errorMessage = nil; notice = nil
        defer { busy = false }
        do {
            let merged = try await api.mergeWhatIfChapters(filmName: cleanName())
            status = try await api.fetchWhatIfStatus(filmName: cleanName())
            notice = "تم دمج \(merged.chapters_merged) فصول."
        } catch { errorMessage = error.localizedDescription }
    }

    private func buildMetadata() async {
        guard let api else { return }
        busy = true; errorMessage = nil
        defer { busy = false }
        do {
            metadata = try await api.buildWhatIfMetadata(filmName: cleanName(), title: title, scriptText: scriptText)
        } catch { errorMessage = error.localizedDescription }
    }

    private func downloadFinal() async {
        guard let api else { return }
        busy = true; errorMessage = nil; notice = nil
        defer { busy = false }
        do {
            let bytes = try await api.downloadWhatIfVideo(filmName: cleanName())
            let safeStem = cleanName().components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "_")
            let safeName = (safeStem.isEmpty || safeStem == "." || safeStem == "..") ? "whatif_story" : safeStem
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeName).mp4")
            try bytes.write(to: dest, options: .atomic)
            downloadedURL = dest
            notice = "تم تحميل الفيديو وجاهز للمشاركة أو الحفظ."
        } catch { errorMessage = error.localizedDescription }
    }

    private func generateSubtitles() async {
        guard let api, let shots = runResult?.shots, !shots.isEmpty else { return }
        busy = true; errorMessage = nil; notice = nil
        defer { busy = false }
        do {
            let res = try await api.generateWhatIfSubtitles(filmName: cleanName(), shots: shots, fmt: "srt", rtl: true)
            subtitlesFile = res.file
            notice = "تم إنشاء ملف الترجمة العربية: \(res.file)"
        } catch { errorMessage = error.localizedDescription }
    }

    private func enrichShots() async {
        guard let api, let shots = runResult?.shots, !shots.isEmpty else { return }
        busy = true; errorMessage = nil; notice = nil
        defer { busy = false }
        do {
            let res = try await api.enrichWhatIfShots(filmName: cleanName(), shots: shots)
            enrichSummary = "\(res.shots.count) لقطة • \(res.sfx_cues.count) مؤثر صوتي • \(res.shorts_clips.count) مقطع Shorts"
            notice = "تم إثراء اللقطات بحركة الكاميرا والتمثيل والمؤثرات."
        } catch { errorMessage = error.localizedDescription }
    }

    private func checkKitStatus() async {
        guard let api else { return }
        busy = true; errorMessage = nil
        defer { busy = false }
        do {
            kitStatus = try await api.fetchWhatIfKitStatus()
            notice = kitStatus?.installed == true ? "المحرّك جاهز." : (kitStatus?.message ?? "المحرّك غير مثبّت.")
        } catch { errorMessage = error.localizedDescription }
    }

    private func configureKit() async {
        guard let api else { return }
        busy = true; errorMessage = nil; notice = nil
        defer { busy = false }
        do {
            kitStatus = try await api.configureWhatIfKit(
                zipRelpath: kitZipRelpath.isEmpty ? nil : kitZipRelpath,
                width: 1280,
                height: 720,
                fps: fps,
                preferGPU: preferGPU
            )
            notice = "تم تهيئة المحرّك على 1280×720 @ \(fps)fps."
        } catch { errorMessage = error.localizedDescription }
    }

    private func invalidateShot() async {
        guard let api else { return }
        busy = true; errorMessage = nil; notice = nil
        defer { busy = false }
        do {
            let res = try await api.invalidateWhatIfShot(filmName: cleanName(), shotIndex: invalidateShotIndex)
            status = try await api.fetchWhatIfStatus(filmName: cleanName())
            notice = "تم إبطال الفصل \(res.invalidated_chapter) لإعادة الرندر."
        } catch { errorMessage = error.localizedDescription }
    }
}
