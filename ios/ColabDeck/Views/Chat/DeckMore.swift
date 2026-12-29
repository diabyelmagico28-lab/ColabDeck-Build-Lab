import SwiftUI

enum DeckShortcut: String, CaseIterable, Identifiable {
    case workspace, memoryRAG, plugins, projects, browser, agent, appFactory, studio, models, gpuDashboard, youtube, gemini, sessions, newChat
    var id: String { rawValue }
    var info: (String, String, Color) {
        switch self {
        case .browser: return ("وكيل المتصفح", "safari.fill", .blue)
        case .workspace: return ("الملفات المحلية", "doc.on.doc.fill", .orange)
        case .memoryRAG: return ("الذاكرة وRAG", "brain.head.profile", .pink)
        case .plugins: return ("الإضافات وMCP", "puzzlepiece.extension.fill", .mint)
        case .projects: return ("المشاريع", "folder.fill", .cyan)
        case .studio: return ("استوديو الفيديو", "photo.stack.fill", .blue)
        case .agent: return ("الوكلاء", "sparkles", .purple)
        case .appFactory: return ("مصنع التطبيقات", "hammer.circle.fill", .indigo)
        case .models: return ("النماذج", "cube.fill", .teal)
        case .gpuDashboard: return ("لوحة GPU", "chart.bar.xaxis", .green)
        case .youtube: return ("أبحاث يوتيوب", "play.rectangle.fill", .red)
        case .gemini: return ("Gemini API", "sparkle", .indigo)
        case .sessions: return ("جلسات GPU", "bolt.fill", .green)
        case .newChat: return ("محادثة جديدة", "square.and.pencil", .primary)
        }
    }
}

struct DeckMore: View {
    @Environment(\.dynamicTypeSize) private var type
    @State private var query = ""
    @EnvironmentObject private var session: SessionManager
    @StateObject private var voice = DeckVoice()
    @AppStorage("deck.voice.locale") private var locale = "ar-EG"
    @Binding var pinned: String
    @AppStorage("deck.second.shortcut") private var second = ""
    @State private var replacement: DeckShortcut?
    private func togglePin(_ item: DeckShortcut) {
        if pinned == item.id { pinned = second; second = "" }
        else if second == item.id { second = "" }
        else if pinned.isEmpty { pinned = item.id }
        else if second.isEmpty { second = item.id }
        else { replacement = item }
    }
    @Binding var drawer: Bool
    let busy: Bool
    let open: (DeckShortcut) -> Void

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button { drawer = true } label: { DeckMenuIcon() }.accessibilityLabel("المحادثات")
                Spacer()
                Button { open(.sessions) } label: {
                    Image(systemName: "gearshape").frame(width: 44, height: 44)
                        .background(.thinMaterial, in: Circle())
                }.accessibilityLabel("إعدادات الجلسة")
            }
            Text("اضغط مطولًا على أداة لتثبيتها في الشريط السفلي")
                .font(.footnote).foregroundStyle(.secondary)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: type.isAccessibilitySize ? 1 : 2), spacing: 14) {
                    ForEach(DeckShortcut.allCases.filter { query.isEmpty || $0.info.0.localizedCaseInsensitiveContains(query) || $0.rawValue.localizedCaseInsensitiveContains(query) }) { item in
                        Button { open(item) } label: {
                            VStack(alignment: .leading, spacing: 24) {
                                Text(item.info.0).font(.body.weight(.medium)).multilineTextAlignment(.leading)
                                HStack {
                                    Image(systemName: item.info.1).font(.title2).foregroundStyle(item.info.2)
                                    Spacer()
                                    if pinned == item.id || second == item.id { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary) }
                                }
                            }.padding(18).frame(maxWidth: .infinity, minHeight: 114, alignment: .leading)
                            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 24))
                            .overlay(RoundedRectangle(cornerRadius: 24).stroke(.primary.opacity(0.08)))
                        }
                        .disabled(busy && [.projects, .gemini, .newChat, .workspace].contains(item))
                        .contextMenu {
                            Button(pinned == item.id || second == item.id ? "إلغاء التثبيت" : "تثبيت في الشريط السفلي", systemImage: "pin") {
                                togglePin(item)
                            }
                        }
                    }
                }.padding(.vertical, 4)
            }.scrollDismissesKeyboard(.interactively)
            if let notice = voice.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("بحث في الأدوات", text: $query).multilineTextAlignment(.center)
                if !query.isEmpty && !voice.recording {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("مسح البحث")
                } else {
                    Button {
                        if voice.recording || voice.authorizing { voice.stopAll() }
                        else { voice.dictate($query, language: locale, session: session) }
                    } label: { Image(systemName: voice.recording ? "stop.fill" : "mic") }
                    .accessibilityLabel("إملاء البحث")
                }
            }.padding(.horizontal, 16).frame(minHeight: 48)
                .background(Color(.systemBackground), in: Capsule())
                .overlay(Capsule().stroke(.primary.opacity(0.08)))
        }
        .padding(.horizontal, 16).padding(.top, 6).buttonStyle(.plain)
        .background(Color(.secondarySystemBackground).ignoresSafeArea())
        .confirmationDialog("اختر الاختصار الذي تريد استبداله", isPresented: Binding(
            get: { replacement != nil }, set: { if !$0 { replacement = nil } }
        ), titleVisibility: .visible, presenting: replacement) { item in
            Button(DeckShortcut(rawValue: pinned)?.info.0 ?? pinned) { pinned = item.id }
            Button(DeckShortcut(rawValue: second)?.info.0 ?? second) { second = item.id }
            Button("إلغاء", role: .cancel) {}
        }
        .sensoryFeedback(.selection, trigger: pinned + second)
        .onDisappear { voice.stopAll() }
    }
}

struct DeckMenuIcon: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Capsule().frame(width: 18, height: 1.7)
            Capsule().frame(width: 12, height: 1.7)
        }.frame(width: 44, height: 44)
    }
}

struct DeckDock: View {
    let tab: Int
    @Binding var more: Bool
    let busy: Bool
    let navigate: (Bool) -> Void
    let open: (DeckShortcut) -> Void
    @AppStorage("deck.pinned.shortcut") private var pinned = "agent"
    @AppStorage("deck.second.shortcut") private var second = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func dockIcon(_ icon: String, _ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title3.weight(.medium)).frame(width: 60, height: 44)
                .foregroundStyle(active ? Color.primary : Color.secondary)
                .background(Color.primary.opacity(active ? 0.08 : 0), in: Capsule())
        }.accessibilityLabel(title).accessibilityAddTraits(active ? .isSelected : [])
    }

    var body: some View {
        HStack(spacing: 4) {
            dockIcon(tab != 1 || more ? "house" : "house.fill", "الرئيسية", active: tab == 1 && !more) { navigate(false) }
            ForEach([pinned, second].compactMap({ DeckShortcut(rawValue: $0) })) { shortcut in
                dockIcon(shortcut.info.1, shortcut.info.0, active: shortcut.destination == tab) { open(shortcut) }
                    .disabled(busy && [.newChat, .workspace, .projects, .gemini].contains(shortcut))
                    .contextMenu { Button("إلغاء التثبيت", systemImage: "pin.slash") { if pinned == shortcut.id { pinned = second }; second = "" } }
            }
            dockIcon(tab == 1 && more ? "circle.grid.2x2.fill" : "circle.grid.2x2", "المزيد", active: tab == 1 && more) {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                navigate(true)
            }
        }.buttonStyle(.plain).padding(.vertical, 5).frame(maxWidth: .infinity)
            .background(tab == 1 && more ? Color(.systemGroupedBackground) : Color(.systemBackground))
            .sensoryFeedback(.selection, trigger: more)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: more)
    }

}

extension DeckShortcut {
    var destination: Int? {
        switch self {
        case .models: return 0
        case .studio: return 2
        case .agent: return 3
        case .sessions: return 4
        default: return nil
        }
    }
}
