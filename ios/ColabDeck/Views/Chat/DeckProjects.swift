import SwiftUI
import SwiftData

struct DeckProjects: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \DeckProject.name) private var projects: [DeckProject]
    @Query private var threads: [ChatConversation]
    @Query private var entries: [DeckEntry]
    @Binding var selection: UUID?
    var current: ChatConversation
    @State private var editing: DeckProject?
    @State private var deleting: DeckProject?
    @State private var name = ""
    @State private var instructions = ""
    @State private var summary = ""
    @State private var symbol = "folder"
    @State private var archived = false
    private let symbols = ["folder", "film", "book", "chevron.left.forwardslash.chevron.right", "music.note", "camera"]
    @State private var failure = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("مشاريعي") {
                    Button("عرض كل المحادثات") { selection = nil; dismiss() }
                    Toggle("عرض المشاريع المؤرشفة", isOn: $archived)
                    ForEach(projects.filter { ($0.archived == true) == archived }) { project in
                        HStack {
                            Button {
                                selection = project.id
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Label(project.name, systemImage: selection == project.id ? "checkmark.circle.fill" : (project.symbol ?? "folder"))
                                    if let detail = project.summary, !detail.isEmpty {
                                        Text(verbatim: detail).font(.subheadline).lineLimit(2)
                                    }
                                    Text("\(threads.filter { $0.projectID == project.id }.count) محادثة · \(entries.filter { $0.scope == project.id }.count) مرجع")
                                        .font(.caption).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.plain)
                            Menu {
                                Button("تعديل", systemImage: "pencil") {
                                    editing = project
                                    name = project.name
                                    instructions = project.instructions
                                    summary = project.summary ?? ""
                                    symbol = project.symbol ?? "folder"
                                }
                                Button(archived ? "استعادة" : "أرشفة", systemImage: "archivebox") {
                                    project.archived = !archived
                                    do {
                                        try context.save()
                                        if selection == project.id { selection = nil }
                                        if editing?.id == project.id { reset() }
                                    } catch { context.rollback(); failure = "تعذّر تحديث الأرشيف." }
                                }
                                Button("حذف", systemImage: "trash", role: .destructive) { deleting = project }
                            } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                                .accessibilityLabel("خيارات المشروع")
                        }
                    }
                }
                Section(editing == nil ? "إنشاء مشروع" : "تعديل المشروع") {
                    TextField("اسم المشروع", text: $name)
                    TextField("وصف محلي لا يُرسل للنموذج", text: $summary, axis: .vertical).lineLimit(1...4)
                    Picker("الأيقونة", selection: $symbol) {
                        ForEach(symbols, id: \.self) { key in Image(systemName: key).tag(key) }
                    }.pickerStyle(.segmented)
                    TextField("تعليمات للمساعد في هذا المشروع", text: $instructions, axis: .vertical).lineLimit(3...8)
                    Text("تُرسل التعليمات مع كل طلب في المشروع. حدّها ١٢٠٠ حرف. يمكنك إيقافها من مراجع المحادثة.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button(editing == nil ? "إنشاء واختيار المشروع" : "حفظ التعديلات") { saveProject() }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || instructions.count > 1200)
                    if editing != nil { Button("إلغاء التعديل") { reset() } }
                }
                if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
            }
            .navigationTitle("المشاريع")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("تم") { dismiss() } }
            .alert("حذف المشروع؟", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { item in
                Button("حذف", role: .destructive) { remove(item) }
                Button("إلغاء", role: .cancel) {}
            } message: { _ in
                Text("سيتم حذف تعليمات المشروع وملفاته وذاكرته. ستبقى المحادثات ومرفقاتها الخاصة خارج المشروع.")
            }
        }
    }

    private func reset() { editing = nil; name = ""; instructions = ""; summary = ""; symbol = "folder"; failure = "" }

    private func saveProject() {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !projects.contains(where: { $0.id != editing?.id && $0.name.localizedCaseInsensitiveCompare(clean) == .orderedSame }) else {
            failure = "اسم المشروع مستخدم بالفعل."
            return
        }
        let project = editing ?? DeckProject(name: clean)
        if editing == nil { context.insert(project) }
        project.summary = summary
        project.symbol = symbol
        project.name = clean
        project.instructions = instructions
        do { try context.save(); selection = project.id; dismiss() }
        catch { context.rollback(); failure = "تعذر حفظ المشروع." }
    }

    private func remove(_ item: DeckProject) {
        let id = item.id
        if editing?.id == id { reset() }
        for chat in threads where chat.projectID == id { chat.projectID = nil }
        if current.projectID == id { current.projectID = nil }
        for entry in entries where entry.scope == id { context.delete(entry) }
        context.delete(item)
        do {
            try context.save()
            if selection == id { selection = nil }
        } catch { context.rollback(); failure = "تعذر حذف المشروع." }
    }
}
