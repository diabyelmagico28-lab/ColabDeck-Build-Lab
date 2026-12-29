import SwiftUI

struct MemoryAndPluginsSheet: View {
    enum Tab: String, CaseIterable, Identifiable {
        case memory = "الذاكرة وRAG"
        case plugins = "الإضافات وMCP"
        var id: String { rawValue }
    }

    @EnvironmentObject private var session: SessionManager
    @Environment(\.dismiss) private var dismiss

    let initialTab: Tab
    let projectID: String?

    @State private var selectedTab: Tab = .memory
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var statusMessage: String?

    // Memory & RAG state
    @State private var policy = MemoryPolicy(enabled: true, scopes: [:])
    @State private var items: [MemoryItem] = []
    @State private var searchQuery = ""
    @State private var searchResults: [MemoryItem]?
    @State private var newScope = "project"
    @State private var newTitle = ""
    @State private var newContent = ""
    @State private var ingestSource = "notes.md"
    @State private var ingestText = ""
    @State private var editingItem: MemoryItem?
    @State private var editTitle = ""
    @State private var editContent = ""

    // Plugins / MCP state
    @State private var plugins: [PluginItem] = []
    @State private var mcpID = ""
    @State private var mcpName = ""
    @State private var mcpURL = ""
    @State private var mcpDesc = ""
    @State private var mcpPerms: Set<String> = ["read", "network"]

    private let scopes = ["user", "project", "conversation", "task", "agent", "decision", "error_solution"]
    private let allPermissions = ["read", "write", "network", "sensitive"]

    private var api: ColabAPIClient? {
        session.routedClient(for: .agent) ?? session.client
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                Picker("القسم", selection: $selectedTab) {
                    ForEach(Tab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                if api == nil {
                    Label("اتصل بجلسة GPU لإدارة الذاكرة السحابية وإضافات MCP.", systemImage: "bolt.slash")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.horizontal)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                }
                if let statusMessage {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.green)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                }

                if selectedTab == .memory {
                    memoryView
                } else {
                    pluginsView
                }
            }
            .padding(.top, 8)
            .navigationTitle("الذاكرة والإضافات")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(busy)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        Task { await refreshAll() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(busy || api == nil)
                    .accessibilityLabel("تحديث")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("إغلاق") { dismiss() }
                }
            }
            .onAppear { selectedTab = initialTab }
            .task { await refreshAll() }
            .sheet(item: $editingItem) { item in
                NavigationStack {
                    Form {
                        TextField("العنوان", text: $editTitle)
                        TextEditor(text: $editContent).frame(minHeight: 140)
                    }
                    .navigationTitle("تعديل الذاكرة")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { editingItem = nil } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("حفظ") {
                                Task { await saveEdit(item) }
                            }
                            .disabled(busy || editContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Memory & Hybrid RAG

    private var memoryView: some View {
        List {
            Section("السياسة والتحكم") {
                Toggle("تفعيل الذاكرة الدائمة على الخادم", isOn: Binding(
                    get: { policy.enabled },
                    set: { enabled in Task { await updatePolicy(enabled: enabled, scopes: policy.scopes) } }
                ))
                .disabled(api == nil || busy)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(scopes, id: \.self) { sc in
                            let on = policy.scopes[sc] ?? true
                            Button {
                                var updated = policy.scopes
                                updated[sc] = !on
                                Task { await updatePolicy(enabled: policy.enabled, scopes: updated) }
                            } label: {
                                Text(scopeLabel(sc))
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(on ? Color.cyan.opacity(0.2) : Color(.tertiarySystemFill), in: Capsule())
                                    .foregroundStyle(on ? .cyan : .secondary)
                            }
                            .buttonStyle(.plain)
                            .disabled(api == nil || busy)
                        }
                    }
                }
            }

            Section("بحث هجين RAG (BM25 + TF-IDF)") {
                HStack {
                    TextField("ابحث بالعربية أو الإنجليزية...", text: $searchQuery)
                    Button("بحث") { Task { await runSearch() } }
                        .disabled(busy || api == nil || searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let results = searchResults {
                    if results.isEmpty {
                        Text("لا توجد نتائج مطابقة.").font(.caption).foregroundStyle(.secondary)
                    } else {
                        ForEach(results) { item in
                            memoryRow(item, showScore: true)
                        }
                        Button("مسح نتائج البحث") { searchResults = nil }.font(.caption)
                    }
                }
            }

            Section("إضافة ذاكرة جديدة") {
                Picker("النطاق", selection: $newScope) {
                    ForEach(scopes, id: \.self) { sc in Text(scopeLabel(sc)).tag(sc) }
                }
                TextField("عنوان اختياري", text: $newTitle)
                TextField("المعلومة أو القرار...", text: $newContent, axis: .vertical).lineLimit(2...5)
                Button("حفظ في الذاكرة") { Task { await addEntry() } }
                    .disabled(busy || api == nil || newContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Section("فهرسة نص طويل (Chunking)") {
                TextField("اسم المصدر (مثال: docs.md)", text: $ingestSource)
                TextEditor(text: $ingestText).frame(minHeight: 80)
                Button("تقسيم وفهرسة في RAG") { Task { await ingestDoc() } }
                    .disabled(busy || api == nil || ingestText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Section("العناصر المحفوظة (\(items.count))") {
                if items.isEmpty {
                    Text("لا توجد عناصر محفوظة بعد.").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(items) { item in
                        memoryRow(item, showScore: false)
                    }
                }
            }
        }
    }

    private func memoryRow(_ item: MemoryItem, showScore: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(scopeLabel(item.scope))
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.cyan.opacity(0.16), in: Capsule())
                if !item.title.isEmpty {
                    Text(item.title).font(.caption.weight(.semibold)).lineLimit(1)
                }
                Spacer()
                if showScore, let score = item.score {
                    Text(String(format: "%.2f", score)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Text(item.content).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            HStack {
                Button("تعديل") {
                    editingItem = item
                    editTitle = item.title
                    editContent = item.content
                }
                .font(.caption2)
                Spacer()
                Button("حذف", role: .destructive) {
                    Task { await removeMemory(item.id) }
                }
                .font(.caption2)
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 2)
    }

    // MARK: - Plugins & MCP

    private var pluginsView: some View {
        List {
            Section("الإضافات المسجّلة (\(plugins.count))") {
                if plugins.isEmpty {
                    Text("لا توجد إضافات محمّلة.").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(plugins) { plugin in
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle(isOn: Binding(
                                get: { plugin.enabled },
                                set: { enabled in Task { await setPluginEnabled(plugin, enabled: enabled) } }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(plugin.name).font(.subheadline.weight(.semibold))
                                        Text(plugin.kind == "mcp" ? "MCP" : "أساسي")
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Color.purple.opacity(0.16), in: Capsule())
                                        Text(plugin.connected ? "متصل" : "غير متصل")
                                            .font(.caption2)
                                            .foregroundStyle(plugin.connected ? .green : .secondary)
                                    }
                                    if !plugin.description.isEmpty {
                                        Text(plugin.description).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .disabled(busy || api == nil)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 5) {
                                    ForEach(plugin.permissions, id: \.self) { perm in
                                        let granted = plugin.grantedPermissions.contains(perm)
                                        Button {
                                            var next = Set(plugin.grantedPermissions)
                                            if granted { next.remove(perm) } else { next.insert(perm) }
                                            Task { await updatePluginPerms(plugin, enabled: plugin.enabled, perms: Array(next).sorted()) }
                                        } label: {
                                            Label(perm, systemImage: granted ? "checkmark.shield.fill" : "shield")
                                                .font(.caption2)
                                                .padding(.horizontal, 7).padding(.vertical, 3)
                                                .background(granted ? Color.green.opacity(0.18) : Color(.tertiarySystemFill), in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(busy || api == nil)
                                    }
                                }
                            }
                            if plugin.kind == "mcp" {
                                Button("حذف إضافة MCP", role: .destructive) {
                                    Task { await removePlugin(plugin.id) }
                                }
                                .font(.caption2)
                                .buttonStyle(.borderless)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }

            Section("إضافة خادم MCP خارجي (HTTPS فقط)") {
                let normalizedMCPID = mcpID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let validMCPID = normalizedMCPID.range(of: #"^[a-z0-9][a-z0-9_-]{1,47}$"#, options: .regularExpression) != nil
                TextField("المعرّف (مثل my-mcp)", text: $mcpID)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .environment(\.layoutDirection, .leftToRight)
                if !normalizedMCPID.isEmpty && !validMCPID {
                    Text("استخدم أحرفًا إنجليزية صغيرة وأرقامًا و(- أو _) فقط (٢ إلى ٤٨ حرفًا).")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                TextField("الاسم", text: $mcpName)
                TextField("https://example.com/mcp", text: $mcpURL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .environment(\.layoutDirection, .leftToRight)
                TextField("وصف قصير (بدون أي مفاتيح)", text: $mcpDesc)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(allPermissions, id: \.self) { perm in
                            let on = mcpPerms.contains(perm)
                            Button {
                                if on { mcpPerms.remove(perm) } else { mcpPerms.insert(perm) }
                            } label: {
                                Text(perm)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(on ? Color.cyan.opacity(0.2) : Color(.tertiarySystemFill), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Button("تسجيل إضافة MCP (معطّلة افتراضيًا)") {
                    Task { await registerMCP() }
                }
                .disabled(busy || api == nil || !validMCPID || mcpName.isEmpty || !mcpURL.lowercased().hasPrefix("https://"))
            }
        }
    }

    private func scopeLabel(_ sc: String) -> String {
        switch sc {
        case "user": return "المستخدم"
        case "project": return "المشروع"
        case "conversation": return "المحادثة"
        case "task": return "المهمة"
        case "agent": return "الوكيل"
        case "decision": return "القرارات"
        case "error_solution": return "الأخطاء والحلول"
        default: return sc
        }
    }

    // MARK: - Actions

    private func refreshAll() async {
        guard let api else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            async let memResp = api.fetchMemory(projectID: projectID)
            async let plugResp = api.fetchPlugins()
            let (m, p) = try await (memResp, plugResp)
            policy = m.policy
            items = m.items
            plugins = p.plugins
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func updatePolicy(enabled: Bool, scopes: [String: Bool]) async {
        guard let api else { return }
        busy = true; errorMessage = nil; defer { busy = false }
        do { policy = try await api.updateMemoryPolicy(enabled: enabled, scopes: scopes) }
        catch { errorMessage = error.localizedDescription }
    }

    private func runSearch() async {
        guard let api else { return }
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let res = try await api.searchMemory(query: searchQuery, projectID: projectID)
            searchResults = res.results
            statusMessage = res.disabled ? "الذاكرة معطّلة حاليًا." : "تم العثور على \(res.results.count) نتيجة (\(res.engine))."
        } catch { errorMessage = error.localizedDescription }
    }

    private func addEntry() async {
        guard let api else { return }
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let item = try await api.addMemory(scope: newScope, content: newContent, projectID: projectID, title: newTitle)
            items.insert(item, at: 0)
            newTitle = ""; newContent = ""
            statusMessage = "تم حفظ الذاكرة."
        } catch { errorMessage = error.localizedDescription }
    }

    private func ingestDoc() async {
        guard let api else { return }
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let res = try await api.ingestMemory(projectID: projectID, source: ingestSource, text: ingestText)
            ingestText = ""
            statusMessage = "تمت فهرسة \(res.ingestedCount) مقطع من \(res.source)."
            await refreshAll()
        } catch { errorMessage = error.localizedDescription }
    }

    private func saveEdit(_ item: MemoryItem) async {
        guard let api else { return }
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let updated = try await api.updateMemory(id: item.id, content: editContent, title: editTitle)
            if let idx = items.firstIndex(where: { $0.id == item.id }) { items[idx] = updated }
            if var sr = searchResults, let sIdx = sr.firstIndex(where: { $0.id == item.id }) {
                sr[sIdx] = updated
                searchResults = sr
            }
            editingItem = nil
            statusMessage = "تم تحديث العنصر."
        } catch { errorMessage = error.localizedDescription }
    }

    private func removeMemory(_ id: String) async {
        guard let api else { return }
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            try await api.deleteMemory(id: id)
            items.removeAll { $0.id == id }
            searchResults?.removeAll { $0.id == id }
        } catch { errorMessage = error.localizedDescription }
    }

    private func setPluginEnabled(_ plugin: PluginItem, enabled: Bool) async {
        await updatePluginPerms(plugin, enabled: enabled, perms: plugin.grantedPermissions)
    }

    private func updatePluginPerms(_ plugin: PluginItem, enabled: Bool, perms: [String]) async {
        guard let api else { return }
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let updated = try await api.togglePlugin(id: plugin.id, enabled: enabled, grantedPermissions: perms)
            if let idx = plugins.firstIndex(where: { $0.id == plugin.id }) { plugins[idx] = updated }
        } catch { errorMessage = error.localizedDescription }
    }

    private func registerMCP() async {
        guard let api else { return }
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let created = try await api.registerMCPPlugin(
                id: mcpID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                name: mcpName.trimmingCharacters(in: .whitespacesAndNewlines),
                endpointURL: mcpURL.trimmingCharacters(in: .whitespacesAndNewlines),
                description: mcpDesc.trimmingCharacters(in: .whitespacesAndNewlines),
                permissions: Array(mcpPerms).sorted()
            )
            plugins.append(created)
            mcpID = ""; mcpName = ""; mcpURL = ""; mcpDesc = ""
            statusMessage = "تم تسجيل إضافة MCP (معطّلة افتراضيًا)."
        } catch { errorMessage = error.localizedDescription }
    }

    private func removePlugin(_ id: String) async {
        guard let api else { return }
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            try await api.deletePlugin(id: id)
            plugins.removeAll { $0.id == id }
        } catch { errorMessage = error.localizedDescription }
    }
}
