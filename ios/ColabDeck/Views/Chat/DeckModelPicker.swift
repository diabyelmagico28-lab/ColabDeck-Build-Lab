import SwiftUI

struct DeckModelPicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    let local: [String]
    let google: [String]
    let selected: String
    let select: (String, Bool) -> Void
    let work: () -> Void

    private func matches(_ id: String) -> Bool {
        query.isEmpty || id.localizedCaseInsensitiveContains(query)
    }

    private func row(_ name: String, cloud: Bool) -> some View {
        let current = (cloud ? "gemini:" + name : name) == selected
        return Button {
            select(name, cloud)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: cloud ? "sparkle" : "cpu").foregroundStyle(cloud ? Color.indigo : Color.secondary)
                Text(verbatim: name).font(.body).foregroundStyle(.primary)
                    .environment(\.layoutDirection, .leftToRight)
                Spacer()
                if current { Image(systemName: "checkmark").font(.body.bold()) }
            }.padding(.vertical, 6).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : [])
    }

    var body: some View {
        NavigationStack {
            List {
                if query.isEmpty {
                    Section {
                        Button { dismiss(); work() } label: {
                            Label("العمل بالأدوات", systemImage: "sparkles")
                        }
                    } footer: { Text("ينتقل النموذج المختار ونص المسودة إلى الوكيل. راجع المهمة قبل تشغيلها.") }
                }
                if local.contains(where: matches) {
                    Section("خادم الجلسة · Ollama") {
                        ForEach(local.filter(matches), id: \.self) { row($0, cloud: false) }
                    }
                }
                if google.contains(where: matches) {
                    Section {
                        ForEach(google.filter(matches), id: \.self) { row($0, cloud: true) }
                    } header: { Text("Google · Gemini API") } footer: {
                        Text("الاتصال مباشر من الهاتف. قد تُطبّق رسوم على حساب Google.")
                    }
                }
                if !(local + google).contains(where: matches) {
                    Text(query.isEmpty ? "أضف مفتاح Gemini أو اربط جلسة وثبّت نموذجًا من قائمة المزيد." : "لا يوجد نموذج مطابق.")
                        .foregroundStyle(.secondary)
                }
            }
            .searchable(text: $query, prompt: "البحث في النماذج")
            .navigationTitle("اختيار النموذج")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("تم") { dismiss() } }
        }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
}
