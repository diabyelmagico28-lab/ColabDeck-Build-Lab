import SwiftUI
import SwiftData
import PDFKit
import UniformTypeIdentifiers

private enum DeckImport {
    struct Problem: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func read(_ url: URL) throws -> String {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, size > 0, size <= 12_000_000 else {
            throw Problem(message: "الحد الأقصى للملف ١٢ ميجابايت.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: 12_000_001), data.count == size else {
            throw Problem(message: "تعذّرت قراءة الملف كاملًا أو تغيّر حجمه أثناء الاستيراد.")
        }
        let ext = url.pathExtension.lowercased()
        let content: String
        if ext == "pdf" {
            guard let doc = PDFDocument(data: data), !doc.isLocked, doc.pageCount <= 300 else {
                throw Problem(message: "اختر PDF غير مشفر لا يزيد عن ٣٠٠ صفحة.")
            }
            var result = ""
            for page in 0..<doc.pageCount {
                let text = doc.page(at: page)?.string ?? ""
                if !text.isEmpty { result += "\n[ص \(page + 1)]\n" + text }
                if result.utf8.count > 1_500_000 { throw Problem(message: "النص كبير. قسّم المستند إلى أجزاء أصغر.") }
            }
            content = result
        } else {
            guard data.count <= 1_500_000, let text = String(data: data, encoding: .utf8), !text.contains("\0") else {
                throw Problem(message: "اختر ملف نص UTF-8 بحجم لا يتعدى ١٫٥ ميجابايت.")
            }
            content = text
        }
        let clean = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw Problem(message: "لم أجد نصًا قابلًا للقراءة. ملفات PDF المصوّرة تحتاج استخراج النص أولًا.") }
        return clean
    }
}

struct DeckWorkspace: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \DeckEntry.created, order: .reverse) private var entries: [DeckEntry]
    @Query(sort: \DeckProject.name) private var projects: [DeckProject]
    @Bindable var chat: ChatConversation
    let query: String
    @State var note: String
    @State private var scope = 0
    @State private var importer = false
    @State private var loading = false
    @State private var error = ""
    @State private var pending: DeckEntry?
    @State private var filter = ""
    private var project: DeckProject? { projects.first { $0.id == chat.projectID } }
    private var owner: UUID? { scope == 0 ? chat.id : (scope == 1 ? project?.id : nil) }
    private var visible: [DeckEntry] {
        entries.filter { $0.scope == owner && (filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter) || $0.body.localizedCaseInsensitiveContains(filter)) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("المشروع", selection: Binding<UUID?>(get: { chat.projectID }, set: { value in
                        scope = 0
                        chat.projectID = value
                        save()
                    })) {
                        Text("بدون مشروع").tag(nil as UUID?)
                        ForEach(projects.filter { $0.archived != true || $0.id == chat.projectID }) { Text($0.name).tag(Optional($0.id)) }
                    }
                    Toggle("استخدام المراجع والتعليمات", isOn: Binding(get: { chat.ignoreReferences != true }, set: {
                        chat.ignoreReferences = !$0
                        save()
                    }))
                    Toggle("تضمين الذاكرة العامة", isOn: Binding(get: { chat.ignoreGlobalMemory != true }, set: {
                        chat.ignoreGlobalMemory = !$0
                        save()
                    })).disabled(chat.ignoreReferences == true)
                    NavigationLink("معاينة سياق المسودة") {
                        DeckPreview(text: DeckContext.build(chat: chat, project: project, entries: entries, query: query))
                    }
                } footer: {
                    Text("عند الإرسال تُضاف التعليمات ومقتطفات من العناصر المفعّلة إلى طلب النموذج. المعاينة تتغيّر مع نص السؤال وحجم السياق.")
                }
                Section {
                    Picker("النطاق", selection: $scope) {
                        Text("المحادثة").tag(0)
                        if project != nil { Text("المشروع").tag(1) }
                        Text("عام").tag(2)
                    }.pickerStyle(.segmented)
                    TextField("ما الذي تحب أن يتذكّره المساعد؟", text: $note, axis: .vertical).lineLimit(2...6)
                    Button("حفظ في الذاكرة", systemImage: "brain") {
                        let value = note.trimmingCharacters(in: .whitespacesAndNewlines)
                        add(title: String(value.prefix(52)), body: value, file: false, target: owner)
                        if error.isEmpty { note = "" }
                    }.disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if scope != 2 {
                        Button("استيراد ملفات", systemImage: "doc.badge.plus") { importer = true }
                        if loading { ProgressView("استخراج النص…") }
                    }
                } footer: {
                    Text(scope == 2 ? "الذاكرة العامة المفعّلة متاحة لكل المحادثات على الجهاز." : "يُحفظ النص المستخرج فقط من PDF أو TXT أو Markdown أو CSV أو JSON أو الكود. فعّل العنصر لاستخدامه.")
                }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                Section("المحفوظات · \(visible.count)") {
                    TextField("بحث في الملفات والذاكرة", text: $filter)
                    ForEach(visible) { entry in
                        entryRow(entry)
                    }
                }
            }
            .disabled(loading)
            .navigationTitle("الملفات والذاكرة")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("تم") { dismiss() }.disabled(loading) }
            .interactiveDismissDisabled(loading)
            .fileImporter(isPresented: $importer, allowedContentTypes: [.pdf, .text, .plainText, .commaSeparatedText, .json, .sourceCode, .xml, .html], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): load(urls)
                case .failure(let problem): error = problem.localizedDescription
                }
            }
            .alert("حذف العنصر من الجهاز؟", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { entry in
                Button("حذف", role: .destructive) { context.delete(entry); save() }
                Button("إلغاء", role: .cancel) {}
            } message: { entry in Text(entry.title) }
        }
    }

    private func entryRow(_ item: DeckEntry) -> some View {
        HStack {
            NavigationLink {
                DeckEntryEditor(item: item)
            } label: {
                Label(item.title, systemImage: item.isFile ? "doc.text" : "brain").lineLimit(2)
            }
            Toggle("تفعيل", isOn: Binding(get: { item.enabled }, set: { value in
                item.enabled = value
                save()
            })).labelsHidden().tint(.teal)
        }.swipeActions {
            Button("حذف", role: .destructive) { pending = item }
        }
    }

    private func load(_ urls: [URL]) {
        guard let target = owner, !urls.isEmpty else { return }
        guard urls.count <= 12 else { error = "اختر حتى ١٢ ملفًا في المرة الواحدة."; return }
        loading = true
        error = ""
        Task { @MainActor in
            defer { loading = false }
            var failures: [String] = []
            for url in urls {
                do {
                    let content = try await Task.detached(priority: .userInitiated) {
                        try DeckImport.read(url)
                    }.value
                    guard target == owner, !chat.isDeleted else {
                        error = "تغيّر نطاق الملفات. توقف الاستيراد."
                        return
                    }
                    add(title: url.lastPathComponent, body: content, file: true, target: target)
                    if !error.isEmpty { failures.append(url.lastPathComponent + " — " + error) }
                } catch {
                    failures.append(url.lastPathComponent + " — " + error.localizedDescription)
                }
            }
            error = failures.joined(separator: "\n")
        }
    }

    private func add(title: String, body: String, file: Bool, target: UUID?) {
        if target == chat.id && chat.modelContext == nil { context.insert(chat) }
        context.insert(DeckEntry(scope: target, title: title, body: body, isFile: file))
        filter = ""
        save()
    }

    private func save() {
        if chat.modelContext == nil && !chat.isDeleted { context.insert(chat) }
        do { try context.save(); error = "" }
        catch { self.error = "تعذر الحفظ على الجهاز."; context.rollback() }
    }
}

private struct DeckPreview: View {
    let text: String
    var body: some View {
        ScrollView {
            Text(verbatim: text.isEmpty ? "لا يوجد سياق إضافي مفعّل." : text)
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
        }.navigationTitle("السياق الإضافي")
    }
}

private struct DeckEntryEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let item: DeckEntry
    @State private var title = ""
    @State private var bodyText = ""
    @State private var failed = false
    @State private var editingCopy = false
    var body: some View {
        Form {
            TextField("الاسم", text: $title)
            if item.isFile && !editingCopy {
                Text(verbatim: bodyText).textSelection(.enabled)
                Button("تعديل نسخة نصية", systemImage: "doc.on.doc") {
                    editingCopy = true
                    title += " · نسخة"
                }
            } else {
                TextEditor(text: $bodyText).frame(minHeight: 180)
            }
            if editingCopy {
                Text("تُحفظ النسخة في النطاق نفسه وتبقى غير مفعّلة. لن يتغيّر الأصل.").font(.footnote)
            }
            ShareLink(item: bodyText) { Label("مشاركة النص", systemImage: "square.and.arrow.up") }
            if failed { Text("فشل الحفظ").foregroundStyle(.red) }
        }
        .navigationTitle(item.isFile ? "معاينة الملف" : "تحرير الذاكرة")
        .onAppear { title = item.title; bodyText = item.body }
        .toolbar {
            Button(editingCopy ? "حفظ نسخة" : "حفظ") {
                if editingCopy {
                    context.insert(DeckEntry(scope: item.scope, title: title, body: bodyText, isFile: true))
                } else {
                    item.title = title
                    item.body = bodyText
                }
                do { try context.save(); dismiss() }
                catch { failed = true; context.rollback() }
            }.disabled(title.isEmpty || bodyText.isEmpty || (editingCopy && bodyText.utf8.count > 1_500_000))
        }
    }
}
