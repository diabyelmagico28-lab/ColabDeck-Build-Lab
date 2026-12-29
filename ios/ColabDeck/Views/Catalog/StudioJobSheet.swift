import SwiftUI
import UniformTypeIdentifiers

struct StudioJobSheet: View {
    let model: AIModelItem
    let client: ColabAPIClient
    @Environment(\.dismiss) private var dismiss
    @State private var prompt = ""
    @State private var seed = ""
    @State private var language = "auto"
    @State private var picking = false
    @State private var audio: Data?
    @State private var name = ""
    @State private var busy = false
    @State private var note = ""
    @State private var download: URL?
    @State private var image: UIImage?
    @State private var transcript = ""
    @State private var work: Task<Void, Never>?
    @State private var jobID: String?
    @State private var capabilities: StudioCapabilitiesResponse?

    private var speech: Bool { model.category == .speechToText }
    private var bookmark: String { "deck.studio." + client.baseURLString + "." + model.id }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if speech {
                        Button(name.isEmpty ? "اختيار تسجيل WAV" : name) { picking = true }
                        Picker("اللغة", selection: $language) {
                            Text("تلقائي").tag("auto")
                            Text("عربي").tag("ar")
                            Text("English").tag("en")
                            Text("Deutsch").tag("de")
                        }
                        Text("PCM‏ 16-bit حتى ٥ دقائق و١٢ ميجابايت.").font(.caption)
                    } else {
                        TextField("صف الصورة", text: $prompt, axis: .vertical).lineLimit(3...9)
                        TextField("بذرة اختيارية من 0 إلى 2147483647", text: $seed).keyboardType(.numberPad)
                    }
                } footer: {
                    Text("يُرسل الإدخال للخادم المتصل فقط عند التشغيل. قد يفرّغ نموذج المحادثة من الذاكرة. تُحفظ النتيجة على الخادم وعلى الجهاز بعد التنزيل.")
                    Text(client.baseURLString)
                }
                .disabled(busy || jobID != nil)
                if busy {
                    ProgressView(note)
                } else if jobID != nil {
                    Button("متابعة المهمة") { launch() }
                    Button("نسيان المتابعة على الجهاز", role: .destructive) { clearBookmark() }
                    Text("نسيان المتابعة لا يوقف الخادم.").font(.caption)
                } else {
                    Button(speech ? "إرسال التسجيل وتفريغه" : "توليد صورة 768 × 768") { launch() }
                        .disabled(speech ? audio == nil : invalidImageRequest)
                }
                if let cap = capabilities {
                    if speech && !cap.whisper {
                        Text("تنبيه: مكتبات تفريغ الصوت غير متاحة حاليًا على الخادم.").font(.caption).foregroundStyle(.orange)
                    } else if !speech && (!cap.diffusers || !cap.torch) {
                        Text("تنبيه: مكتبات توليد الصور (Diffusers/PyTorch) غير متاحة حاليًا على الخادم.").font(.caption).foregroundStyle(.orange)
                    } else if !cap.cudaAvailable {
                        Text("ملاحظة: لا يوجد GPU CUDA نشط — قد يكون التنفيذ بطيئًا جدًا أو غير متاح.").font(.caption).foregroundStyle(.orange)
                    }
                }
                if !busy && !note.isEmpty { Text(note) }
                if let image { Image(uiImage: image).resizable().scaledToFit() }
                if !transcript.isEmpty { Text(transcript).textSelection(.enabled) }
                if let download { ShareLink(item: download) }
            }
            .navigationTitle(model.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("إغلاق") { dismiss() } }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.wav]) { result in
                do {
                    let url = try result.get()
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
                    guard size <= 12_000_000 else { note = "الحجم يتجاوز ١٢ ميجابايت"; return }
                    audio = try Data(contentsOf: url)
                    name = url.lastPathComponent
                    note = ""
                } catch { note = error.localizedDescription }
            }
            .onAppear { jobID = UserDefaults.standard.string(forKey: bookmark) }
            .task { capabilities = try? await client.fetchStudioCapabilities() }
            .onDisappear { work?.cancel() }
        }
    }

    private var invalidImageRequest: Bool {
        prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || prompt.unicodeScalars.count > 1500
            || (!seed.isEmpty && !((0...2147483647).contains(Int(seed) ?? -1)))
    }

    private func clearBookmark() {
        jobID = nil
        UserDefaults.standard.removeObject(forKey: bookmark)
    }

    private func launch() {
        busy = true
        note = "الاتصال بالخادم"
        image = nil
        transcript = ""
        download = nil
        work = Task { @MainActor in
            defer { busy = false }
            do {
                var job: VideoJobResponse
                if let jobID {
                    job = try await client.pollJob(jobID: jobID)
                } else {
                    job = try await client.submitStudio(model.id, prompt: prompt, seed: Int(seed),
                                                        audio: audio, language: language)
                    jobID = job.jobID
                    UserDefaults.standard.set(job.jobID, forKey: bookmark)
                }
                while ["running","queued"].contains(job.status) {
                    note = job.stage
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    job = try await client.pollJob(jobID: job.jobID)
                }
                guard job.status == "completed", let id = job.mediaID else {
                    note = job.error ?? job.stage
                    clearBookmark()
                    return
                }
                let data = try await client.studioData(id)
                if speech {
                    guard let text = String(data: data, encoding: .utf8) else { throw ColabAPIError.emptyResponse }
                    transcript = text
                } else {
                    guard let preview = UIImage(data: data) else { throw ColabAPIError.emptyResponse }
                    image = preview
                }
                var file = URL.documentsDirectory.appendingPathComponent(id + (speech ? ".txt" : ".png"))
                try data.write(to: file, options: [.atomic, .completeFileProtection])
                var res = URLResourceValues()
                res.isExcludedFromBackup = true
                try? file.setResourceValues(res)
                download = file
                note = "تم الحفظ على الجهاز"
                clearBookmark()
            } catch { if !Task.isCancelled { note = error.localizedDescription } }
        }
    }
}
