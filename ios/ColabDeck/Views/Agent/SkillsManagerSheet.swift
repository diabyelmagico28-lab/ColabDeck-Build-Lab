import SwiftUI

struct AgentToolOption: Identifiable {
    let id: String
    let arabicTitle: String
    let icon: String
    let requiresApproval: Bool

    static let all: [AgentToolOption] = [
        AgentToolOption(id: "list_files", arabicTitle: "قائمة الملفات", icon: "folder.fill", requiresApproval: false),
        AgentToolOption(id: "search_files", arabicTitle: "بحث في الكود", icon: "magnifyingglass", requiresApproval: false),
        AgentToolOption(id: "read_file", arabicTitle: "قراءة ملف", icon: "doc.text.fill", requiresApproval: false),
        AgentToolOption(id: "patch_file", arabicTitle: "تعديل دقيق", icon: "pencil.and.outline", requiresApproval: true),
        AgentToolOption(id: "write_file", arabicTitle: "كتابة ملف", icon: "square.and.pencil", requiresApproval: true),
        AgentToolOption(id: "run_command", arabicTitle: "تشغيل أمر", icon: "terminal.fill", requiresApproval: true),
        AgentToolOption(id: "scaffold_app", arabicTitle: "إنشاء IPA/APK", icon: "hammer.circle.fill", requiresApproval: true),
        AgentToolOption(id: "verify_app_project", arabicTitle: "فحص التطبيق", icon: "checkmark.shield.fill", requiresApproval: false),
        AgentToolOption(id: "git_clone", arabicTitle: "استنساخ GitHub", icon: "arrow.down.doc.fill", requiresApproval: true),
        AgentToolOption(id: "git_status_diff", arabicTitle: "حالة وفروقات Git", icon: "arrow.triangle.branch", requiresApproval: false),
        AgentToolOption(id: "git_branch_commit", arabicTitle: "فرع وCommit", icon: "point.3.connected.trianglepath.dotted", requiresApproval: true),
        AgentToolOption(id: "git_push", arabicTitle: "رفع GitHub", icon: "arrow.up.doc.fill", requiresApproval: true),
        AgentToolOption(id: "github_api", arabicTitle: "GitHub API/CI", icon: "cloud.fill", requiresApproval: true),
        AgentToolOption(id: "wiki_search", arabicTitle: "بحث ويكيبيديا", icon: "globe", requiresApproval: true),
        AgentToolOption(id: "file_outline", arabicTitle: "هيكل الكود", icon: "list.bullet.indent", requiresApproval: false),
        AgentToolOption(id: "compare_files", arabicTitle: "مقارنة ملفين", icon: "doc.on.doc", requiresApproval: false),
        AgentToolOption(id: "create_zip", arabicTitle: "ضغط ملفات", icon: "doc.zipper", requiresApproval: true),
        AgentToolOption(id: "generate_image", arabicTitle: "توليد صورة", icon: "photo", requiresApproval: true),
        AgentToolOption(id: "transcribe_audio", arabicTitle: "تفريغ WAV", icon: "waveform", requiresApproval: true),
        AgentToolOption(id: "studio_result", arabicTitle: "نتيجة الاستوديو", icon: "tray.full", requiresApproval: false),
        AgentToolOption(id: "fetch_url", arabicTitle: "جلب ويب", icon: "globe", requiresApproval: true),
        AgentToolOption(id: "browser_edit", arabicTitle: "تجهيز تعديل صفحة", icon: "safari", requiresApproval: true),
        AgentToolOption(id: "generate_video_25d", arabicTitle: "فيديو 2.5D", icon: "cube.transparent.fill", requiresApproval: true),
        AgentToolOption(id: "repo_map", arabicTitle: "خريطة الكود", icon: "map.fill", requiresApproval: false),
        AgentToolOption(id: "inspect_mobile_artifact", arabicTitle: "فحص IPA/APK", icon: "doc.badge.gearshape", requiresApproval: false),
        AgentToolOption(id: "generate_app_icon", arabicTitle: "توليد أيقونة", icon: "app.badge.fill", requiresApproval: true),
        AgentToolOption(id: "build_ui_preview", arabicTitle: "معاينة الواجهة", icon: "iphone.gen3", requiresApproval: true),
    ]
}

struct SkillsManagerSheet: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.dismiss) private var dismiss

    @Binding var enabledSkillIDs: Set<String>

    @State private var editingSkillID: String?
    @State private var newName: String = ""
    @State private var newDescription: String = ""
    @State private var newInstructions: String = ""
    @State private var selectedTools: Set<String> = ["list_files", "read_file", "write_file"]
    @State private var isSaving: Bool = false
    @State private var errorMessage: String?
    @State private var importMarkdown: String = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if session.skills.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(.secondary)
                            Text(session.connectionState.isConnected
                                 ? "لا توجد مهارات محمّلة حالياً. اضغط تحديث."
                                 : "اتصل بجلسة GPU أولاً لجلب وإدارة المهارات.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach(session.skills) { skill in
                            skillRow(skill)
                        }
                    }
                } header: {
                    HStack {
                        Text("المهارات المتاحة (SKILL)")
                        Spacer()
                        Button {
                            Task { await session.refreshSkills() }
                        } label: {
                            Label("تحديث", systemImage: "arrow.clockwise")
                                .font(.caption)
                        }
                        .disabled(!session.connectionState.isConnected)
                    }
                }

                Section(editingSkillID == nil ? "إنشاء مهارة مخصّصة جديدة" : "تعديل المهارة المخصّصة") {
                    TextField("اسم المهارة (مثال: مصمم API بايثون)", text: $newName)
                    TextField("وصف قصير بالعربية", text: $newDescription)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("التعليمات (Instructions)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $newInstructions)
                            .frame(minHeight: 90)
                            .font(.footnote)
                            .scrollContentBackground(.hidden)
                            .padding(4)
                            .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("الأدوات الموصى بها")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 6)], spacing: 6) {
                            ForEach(AgentToolOption.all) { tool in
                                let isOn = selectedTools.contains(tool.id)
                                Button {
                                    if isOn {
                                        selectedTools.remove(tool.id)
                                    } else {
                                        selectedTools.insert(tool.id)
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: tool.icon)
                                            .font(.caption2)
                                        Text(tool.arabicTitle)
                                            .font(.caption2.weight(.medium))
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .padding(.horizontal, 6)
                                    .background(
                                        isOn ? Color.cyan.opacity(0.2) : Color(.tertiarySystemGroupedBackground),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(isOn ? .cyan : .secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.vertical, 4)

                    if let errorMessage = errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else {
                        let trimmedInstrCount = newInstructions.trimmingCharacters(in: .whitespacesAndNewlines).count
                        if trimmedInstrCount > 0 && trimmedInstrCount < 4 {
                            Text("اكتب 4 أحرف على الأقل في التعليمات.")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }

                    HStack(spacing: 10) {
                        Button {
                            Task { await saveSkill() }
                        } label: {
                            HStack {
                                Spacer()
                                if isSaving {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Label(editingSkillID == nil ? "حفظ المهارة على الخادم" : "تحديث المهارة", systemImage: editingSkillID == nil ? "plus.circle.fill" : "checkmark.circle.fill")
                                        .fontWeight(.semibold)
                                }
                                Spacer()
                            }
                        }
                        .disabled(isSaving || !session.connectionState.isConnected || newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || newInstructions.trimmingCharacters(in: .whitespacesAndNewlines).count < 4)

                        if editingSkillID != nil {
                            Button("إلغاء التعديل") {
                                resetForm()
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("استيراد مهارة (SKILL.md)") {
                    TextEditor(text: $importMarkdown)
                        .frame(minHeight: 80)
                        .font(.caption.monospaced())
                        .environment(\.layoutDirection, .leftToRight)
                    Button("استيراد SKILL.md إلى الخادم") {
                        Task { await importSkillMarkdown() }
                    }
                    .disabled(isSaving || !session.connectionState.isConnected || importMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("إدارة المهارات")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("تم") { dismiss() }
                }
            }
            .task {
                if session.connectionState.isConnected && session.skills.isEmpty {
                    await session.refreshSkills()
                }
            }
        }
    }

    @ViewBuilder
    private func skillRow(_ skill: SkillItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Toggle(isOn: Binding(
                    get: { enabledSkillIDs.contains(skill.id) },
                    set: { isOn in
                        if isOn {
                            enabledSkillIDs.insert(skill.id)
                        } else {
                            enabledSkillIDs.remove(skill.id)
                        }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(skill.name)
                                .font(.subheadline.weight(.semibold))
                            Text(skill.builtin ? "أساسي" : "مخصّصة")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    (skill.builtin ? Color.blue : Color.purple).opacity(0.18),
                                    in: Capsule()
                                )
                                .foregroundStyle(skill.builtin ? .blue : .purple)
                        }
                        if !skill.description.isEmpty {
                            Text(skill.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .tint(.cyan)

                if !skill.builtin {
                    Button {
                        editingSkillID = skill.id
                        newName = skill.name
                        newDescription = skill.description
                        newInstructions = skill.instructions
                        selectedTools = Set(skill.recommendedTools)
                    } label: {
                        Image(systemName: "pencil")
                            .font(.subheadline)
                            .foregroundStyle(.cyan)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("تعديل المهارة")

                    Button(role: .destructive) {
                        Task { await removeSkill(skill) }
                    } label: {
                        Image(systemName: "trash")
                            .font(.subheadline)
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("حذف المهارة")
                }
            }

            if !skill.recommendedTools.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(skill.recommendedTools, id: \.self) { tool in
                            Text(tool)
                                .font(.caption2.monospaced())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(.tertiarySystemFill), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if !skill.instructions.isEmpty {
                DisclosureGroup("عرض التعليمات") {
                    Text(skill.instructions)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                        .textSelection(.enabled)
                }
                .font(.caption2.weight(.medium))
                .tint(.cyan)
            }
        }
        .padding(.vertical, 2)
    }

    private func resetForm() {
        editingSkillID = nil
        newName = ""
        newDescription = ""
        newInstructions = ""
        selectedTools = ["list_files", "read_file", "write_file"]
    }

    private func saveSkill() async {
        guard let api = session.client else {
            errorMessage = "اتصل بجلسة GPU أولاً."
            return
        }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            let saved = try await api.saveSkill(
                id: editingSkillID,
                name: newName.trimmingCharacters(in: .whitespacesAndNewlines),
                description: newDescription.trimmingCharacters(in: .whitespacesAndNewlines),
                instructions: newInstructions.trimmingCharacters(in: .whitespacesAndNewlines),
                recommendedTools: Array(selectedTools).sorted()
            )
            await session.refreshSkills()
            enabledSkillIDs.insert(saved.id)
            let wasEdit = editingSkillID != nil
            resetForm()
            session.statusBanner = wasEdit ? "تم تحديث المهارة: \(saved.name)" : "تمت إضافة المهارة: \(saved.name)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importSkillMarkdown() async {
        guard let api = session.client else { return }
        isSaving = true; errorMessage = nil; defer { isSaving = false }
        do {
            let imported = try await api.importSkill(markdown: importMarkdown)
            importMarkdown = ""
            await session.refreshSkills()
            enabledSkillIDs.insert(imported.id)
            session.statusBanner = "تم استيراد المهارة: \(imported.name)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func removeSkill(_ skill: SkillItem) async {
        guard let api = session.client else { return }
        do {
            try await api.deleteSkill(id: skill.id)
            enabledSkillIDs.remove(skill.id)
            if editingSkillID == skill.id {
                resetForm()
            }
            await session.refreshSkills()
            session.statusBanner = "تم حذف المهارة: \(skill.name)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
