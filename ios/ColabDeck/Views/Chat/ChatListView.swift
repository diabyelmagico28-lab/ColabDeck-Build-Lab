import SwiftData
import SwiftUI
import UIKit

struct ChatListView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var session: SessionManager
    @Query(sort: \ChatConversation.updatedAt, order: .reverse)
    private var conversations: [ChatConversation]
    @State private var activeConversation: ChatConversation?
    @State private var searchText = ""
    @State private var renamingConversation: ChatConversation?
    @State private var renameText = ""

    @Query(sort: \DeckProject.name) private var projects: [DeckProject]
    @Query private var entries: [DeckEntry]
    @State private var projectFilter: UUID?
    @State private var showWorkspace = false
    @State private var showProjects = false
    @State private var archive = false
    @AppStorage("deck.groupByProject") private var groupByProject = true

    private struct ProjectSection: Identifiable {
        let id: UUID?
        let name: String
        let items: [ChatConversation]
    }

    private var projectSections: [ProjectSection] {
        let groups = Dictionary(grouping: filteredConversations, by: { $0.projectID })
        let names = Dictionary(projects.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return groups.map { key, items in
            ProjectSection(id: key, name: key.flatMap { names[$0] } ?? "بدون مشروع", items: items)
        }.sorted { first, second in
            let a = first.items.first
            let b = second.items.first
            if (a?.pinned == true) != (b?.pinned == true) { return a?.pinned == true }
            return (a?.updatedAt ?? .distantPast) > (b?.updatedAt ?? .distantPast)
        }
    }
    private var filteredConversations: [ChatConversation] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = conversations.filter { conv in
            if let projectFilter, conv.projectID != projectFilter { return false }
            guard (conv.archived == true) == archive else { return false }
            return q.isEmpty || conv.title.localizedCaseInsensitiveContains(q)
                || (conv.geminiModel ?? conv.modelID).localizedCaseInsensitiveContains(q)
                || conv.draftText?.localizedCaseInsensitiveContains(q) == true
                || conv.messages.contains(where: { $0.content.localizedCaseInsensitiveContains(q) })
        }
        return matches.filter { $0.pinned == true } + matches.filter { $0.pinned != true }
    }

    @Binding var selectedTab: Int
    @State private var drawer = false
    @Binding var more: Bool
    @Binding var pendingTool: DeckShortcut?
    @State private var webTask = false
    @State private var gemini = false
    @State private var showMemoryRAG = false
    @State private var showPlugins = false
    @State private var showAppFactory = false
    @State private var showGPUDashboard = false
    @State private var showTube = false
    @State private var tubeDraft = ""
    @AppStorage("deck.pinned.shortcut") private var pinned = "agent"
    @State private var pendingDelete: ChatConversation?
    @State private var draft = ChatConversation()
    @Binding var isBusy: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.layoutDirection) private var direction
    @State private var screenWidth: CGFloat = 0
    @State private var keyboardVisible = false

    private var current: ChatConversation { activeConversation ?? draft }

    var body: some View {
        ZStack(alignment: .leading) {
            VStack(spacing: 0) {
                ZStack {
                    NavigationStack {
                        AnyView(
                            ChatDetailView(conversation: current, selectedTab: $selectedTab,
                                           drawer: $drawer, isStreaming: $isBusy, startNew: createConversation,
                                           openBranch: { activeConversation = $0; drawer = false }, more: more)
                                .id(current.id)
                        )
                    }
                    .opacity(more ? 0 : 1).allowsHitTesting(!more).accessibilityHidden(more)
                    if more {
                        DeckMore(pinned: $pinned, drawer: $drawer, busy: isBusy, open: openTool)
                    }
                }
                if !keyboardVisible {
                    DeckDock(tab: 1, more: $more, busy: isBusy, navigate: { more = $0 }, open: openTool)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: keyboardVisible)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardVisible = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardVisible = false
            }
            .accessibilityHidden(drawer)
            if drawer {
                Color.black.opacity(0.35).ignoresSafeArea()
                    .onTapGesture { drawer = false }
                GeometryReader { size in
                    history
                        .frame(width: min(365, size.size.width * 0.88))
                        .frame(maxHeight: .infinity)
                        .background(Color(.systemBackground).ignoresSafeArea())
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .transition(.move(edge: .leading))
            }
        }
        .background {
            GeometryReader { proxy in
                Color.clear.onChange(of: proxy.size.width, initial: true) { _, width in screenWidth = width }
            }
        }
        .simultaneousGesture(DragGesture(minimumDistance: 18).onEnded { gesture in
            let rtl = direction == .rightToLeft
            let start = rtl ? screenWidth - gesture.startLocation.x : gesture.startLocation.x
            let travel = gesture.translation.width * (rtl ? -1 : 1)
            guard screenWidth > 0, abs(travel) > 1.6 * abs(gesture.translation.height) else { return }
            if drawer && travel < -65 { drawer = false }
            else if !drawer && start <= 28 && travel > 58 { drawer = true }
        })
        .sensoryFeedback(.selection, trigger: drawer)
        .toolbar(.hidden, for: .tabBar)
        .onChange(of: session.clusterChatRequest, initial: true) { _, model in
            guard let model else { return }
            session.clusterChatRequest = nil
            if isBusy {
                session.statusBanner = "أنهِ الرد الجاري ثم افتح محادثة جديدة للنموذج الموزّع."
            } else {
                session.activeModelID = model
                selectedTab = 1
                createConversation()
            }
        }
        .task(id: pendingTool) {
            guard selectedTab == 1, let tool = pendingTool else { return }
            pendingTool = nil
            openTool(tool)
        }
        .onAppear {
            let referenced = Set(
                conversations.flatMap { $0.messages.compactMap(\.localImageFileName) }
            )
            ChatDetailView.cleanupOrphanedChatImages(referencedFileNames: referenced)
        }
        .fullScreenCover(isPresented: $webTask) {
            WebTask(goal: current.draftText ?? "", model: current.geminiModel ?? current.modelID, google: current.geminiModel != nil)
        }
        .sheet(isPresented: $gemini) { GeminiSettings(chat: current) }
        .sheet(isPresented: $showWorkspace) {
            DeckWorkspace(chat: current, query: current.draftText ?? "", note: "")
        }
        .sheet(isPresented: $showProjects) {
            DeckProjects(selection: $projectFilter, current: current)
        }
        .sheet(isPresented: $showMemoryRAG) {
            MemoryAndPluginsSheet(initialTab: .memory, projectID: current.projectID?.uuidString)
                .environmentObject(session)
        }
        .sheet(isPresented: $showPlugins) {
            MemoryAndPluginsSheet(initialTab: .plugins, projectID: current.projectID?.uuidString)
                .environmentObject(session)
        }
        .sheet(isPresented: $showAppFactory) {
            AppFactoryGitHubSheet { handedGoal, _, handedAgents, handedTools in
                let localFallback = current.modelID.isEmpty ? (session.activeModelID ?? session.installedLLMModels.first ?? "") : current.modelID
                let model = current.geminiModel.map { "gemini:" + $0 } ?? localFallback
                session.workDraft = SessionManager.WorkDraft(
                    model: model,
                    text: handedGoal,
                    mode: .orchestrator,
                    selectedAgents: handedAgents,
                    enabledTools: handedTools,
                    autoStart: false
                )
                switchTab(3)
            }
            .environmentObject(session)
        }
        .sheet(isPresented: $showGPUDashboard) {
            NavigationStack {
                GPUDashboardView().environmentObject(session)
                    .toolbar { Button("إغلاق") { showGPUDashboard = false } }
            }
        }
        .sheet(isPresented: $showTube) {
            TubeResearchSheet(draft: $tubeDraft)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: drawer)
        .onChange(of: drawer) { _, open in
            if open {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            } else { searchText = ""; archive = false }
        }
        .alert("حذف المحادثة؟", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { item in
            Button("حذف", role: .destructive) { deleteConversation(item) }
            Button("إلغاء", role: .cancel) {}
        } message: { item in Text(item.title) }
        .alert("إعادة تسمية المحادثة", isPresented: Binding(
                get: { renamingConversation != nil },
                set: { if !$0 { renamingConversation = nil } }
            )) {
                TextField("عنوان المحادثة", text: $renameText)
                Button("حفظ") {
                    let clean = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let conv = renamingConversation, !clean.isEmpty {
                        conv.title = clean
                        conv.updatedAt = Date()
                        saveHistory()
                    }
                    renamingConversation = nil
                }
                Button("إلغاء", role: .cancel) {
                    renamingConversation = nil
                }
            }
    }

    private func openTool(_ item: DeckShortcut) {
        if isBusy && [.newChat, .workspace, .projects, .gemini].contains(item) { return }
        switch item {
        case .newChat: createConversation()
        case .projects: more = false; drawer = true; showProjects = true
        case .workspace: showWorkspace = true
        case .memoryRAG: more = false; showMemoryRAG = true
        case .plugins: more = false; showPlugins = true
        case .appFactory: more = false; showAppFactory = true
        case .gpuDashboard: more = false; showGPUDashboard = true
        case .youtube: more = false; showTube = true
        case .browser: webTask = true
        case .gemini: more = false; gemini = true
        case .models: switchTab(0)
        case .studio: switchTab(2)
        case .agent: switchTab(3)
        case .sessions: switchTab(4)
        }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "square.stack.3d.up.fill")
                Text("ColabDeck").font(.title3.bold())
                Spacer()
                Button { drawer = false } label: { Image(systemName: "xmark").frame(width: 40, height: 40) }
                    .accessibilityLabel("إغلاق القائمة")
            }
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("بحث في المحادثات", text: $searchText)
                if !searchText.isEmpty {
                    Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("مسح البحث")
                }
            }
            .padding(11)
            .background(Color(.secondarySystemBackground), in: Capsule())

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    projectPicker
                    if searchText.isEmpty && !archive {
                        destination("محادثة جديدة", "square.and.pencil", action: createConversation)
                            .disabled(isBusy)
                        destination("ملفات وذاكرة المحادثة الحالية", "folder") { showWorkspace = true }
                            .disabled(isBusy)
                        destination("الوكيل", "sparkles") { switchTab(3) }
                        destination("استوديو الفيديو", "film") { switchTab(2) }
                        destination("مكتبة النماذج", "square.grid.2x2") { switchTab(0) }
                        Divider().padding(.vertical, 9)
                    }
                    HStack {
                        Text(archive ? "الأرشيف" : (searchText.isEmpty ? "المحادثات" : "نتائج البحث"))
                            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        Spacer()
                        Button(archive ? "رجوع" : "الأرشيف") { archive.toggle() }
                            .font(.footnote.weight(.medium)).padding(8)
                    }.padding(.leading, 8)
                    if filteredConversations.isEmpty {
                        Text(archive ? "لا توجد محادثات مطابقة في الأرشيف." : searchText.isEmpty ? "هتلاقي محادثاتك هنا بعد أول رسالة." : "مفيش نتائج مطابقة.")
                            .font(.footnote).foregroundStyle(.secondary).padding(8)
                    }
                    if groupByProject && projectFilter == nil {
                        ForEach(projectSections) { section in
                            HStack {
                                Label(section.name, systemImage: section.id == nil ? "tray" : "folder")
                                Spacer()
                                Text(String(section.items.count)).monospacedDigit()
                            }
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.top, 10)
                            ForEach(section.items) { conv in historyRow(conv) }
                        }
                    } else {
                        ForEach(filteredConversations) { conv in historyRow(conv) }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            Divider()
            destination("الجلسة والإعدادات", "slider.horizontal.3") { switchTab(4) }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private var projectPicker: some View {
        HStack {
            Menu {
                Button("كل المحادثات") { projectFilter = nil }
                Toggle("تجميع حسب المشروع", isOn: $groupByProject)
                ForEach(projects.filter { $0.archived != true }) { project in
                    Button(project.name) { projectFilter = project.id }
                }
            } label: {
                HStack {
                    Image(systemName: "folder")
                    Text(projects.first(where: { $0.id == projectFilter })?.name ?? "كل المحادثات").lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption)
                }.font(.subheadline.weight(.medium))
            }
            Spacer()
            Button { showProjects = true } label: {
                Label("المشاريع", systemImage: "folder.badge.plus").font(.footnote)
            }.disabled(isBusy)
        }.padding(.horizontal, 8).padding(.vertical, 10)
    }

    private func historyRow(_ conv: ChatConversation) -> some View {
        HStack(spacing: 4) {
            Button {
                more = false
                activeConversation = conv
                drawer = false
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        if conv.pinned == true { Image(systemName: "pin.fill").font(.caption2) }
                        Text(conv.messages.isEmpty && conv.title == "محادثة جديدة" ? (conv.draftText.map { String($0.prefix(60)) } ?? conv.title) : conv.title).lineLimit(1).font(.subheadline.weight(.medium))
                    }
                    HStack(spacing: 6) {
                        SessionStatusBadge(id: conv.id)
                        if conv.draftText != nil || conv.draftPhoto != nil {
                            Text("مسودة").foregroundStyle(.orange)
                        }
                        Text(conv.geminiModel ?? conv.modelID).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(conv.updatedAt, style: .relative).lineLimit(1)
                    }.font(.caption2).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 9).contentShape(Rectangle())
            }.disabled(isBusy)
            Menu {
                Menu("نقل إلى مشروع") {
                    Button("بدون مشروع") { conv.projectID = nil; saveHistory() }
                    ForEach(projects.filter { $0.archived != true }) { project in
                        Button(project.name) { conv.projectID = project.id; saveHistory() }
                    }
                }.disabled(isBusy)
                Button(conv.pinned == true ? "إلغاء التثبيت" : "تثبيت", systemImage: "pin") {
                    conv.pinned = conv.pinned != true
                    saveHistory()
                }
                Button("إعادة تسمية", systemImage: "pencil") {
                    renameText = conv.title
                    renamingConversation = conv
                }
                Button(archive ? "استعادة" : "أرشفة", systemImage: "archivebox") {
                    conv.archived = !archive
                    saveHistory()
                }
                Button("حذف", systemImage: "trash", role: .destructive) { pendingDelete = conv }
                    .disabled(isBusy && conv.id == current.id)
            } label: { Image(systemName: "ellipsis").frame(width: 42, height: 44) }
            .accessibilityLabel("خيارات المحادثة")
        }
        .padding(.horizontal, 9)
        .background(conv.id == current.id ? Color.primary.opacity(0.08) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 14))
    }

    private func saveHistory() {
        do { try modelContext.save() }
        catch { session.statusBanner = "تعذّر حفظ التغييرات محليًا." }
    }

    private func destination(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 24)
                Text(title).font(.body.weight(.medium))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10).contentShape(Rectangle())
        }
    }

    private func switchTab(_ tab: Int) {
        drawer = false
        more = false
        selectedTab = tab
    }

    private func createConversation() {
        guard !isBusy else { return }
        more = false
        draft = ChatConversation(modelID: session.activeModelID ?? session.installedLLMModels.first ?? "qwen2.5:7b")
        draft.projectID = projectFilter
        activeConversation = nil
        drawer = false
    }

    private func deleteConversation(_ conv: ChatConversation) {
        if current.id == conv.id {
            createConversation()
        }
        UserDefaults.standard.removeObject(forKey: "deck.runStatus." + conv.id.uuidString)
        let files = conv.messages.compactMap(\.localImageURL)
        for item in entries where item.scope == conv.id { modelContext.delete(item) }
        modelContext.delete(conv)
        do { try modelContext.save() }
        catch {
            modelContext.rollback()
            session.statusBanner = "تعذّر حذف المحادثة."
            return
        }
        UserDefaults.standard.removeObject(forKey: "deck.supervisor." + conv.id.uuidString)
        UserDefaults.standard.removeObject(forKey: "deck.supervisor." + conv.id.uuidString + ".tasks")
        UserDefaults.standard.removeObject(forKey: "deck.host." + conv.id.uuidString)
        for url in files {
            try? FileManager.default.removeItem(at: url)
        }
    }

}

private struct SessionStatusBadge: View {
    @AppStorage private var status: String
    init(id: UUID) {
        _status = AppStorage(wrappedValue: "", "deck.runStatus." + id.uuidString)
    }

    var body: some View {
        if let label = ["queued":"انتظار", "running":"تنفيذ", "awaiting_approval":"موافقة",
                        "completed":"اكتملت", "failed":"فشلت", "paused":"متوقفة", "cancelled":"ملغاة"][status] {
            Text(label).font(.caption2.weight(.medium))
                .foregroundStyle(status == "awaiting_approval" ? Color.orange : Color.primary)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Color.secondary.opacity(0.12), in: Capsule())
                .accessibilityLabel("آخر حالة معروفة للمهمة " + label)
        }
    }
}
