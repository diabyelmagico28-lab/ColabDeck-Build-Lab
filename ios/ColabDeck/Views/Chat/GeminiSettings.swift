import SwiftUI
import SwiftData

struct GeminiSettings: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let chat: ChatConversation
    @AppStorage("deck.gemini.catalog") private var catalog = ""
    @AppStorage("deck.gemini.confirmEachSend") private var confirmEachSend = false
    @State private var key = ""
    @State private var saved = KeychainHelper.load(account: GeminiClient.account) != nil
    @State private var names: [String] = []
    @State private var status = ""
    @State private var loading = false
    @State private var search: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(saved ? "مفتاح محفوظ · أدخل بديلًا أو اتركه فارغًا" : "Gemini API key", text: $key)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .environment(\.layoutDirection, .leftToRight)
                        .onChange(of: key) { _, value in
                            names = value.isEmpty && saved ? catalog.components(separatedBy: "\n").filter { !$0.isEmpty } : []
                        }
                    HStack {
                        Link("جلب مفتاح API", destination: URL(string: "https://aistudio.google.com/apikey")!)
                        Spacer()
                        PasteButton(payloadType: String.self) { values in
                            if let value = values.first {
                                key = value.trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                        }
                        .accessibilityLabel("لصق مفتاح Gemini")
                    }
                    Link("الاستخدام والحصص في Google AI Studio", destination: URL(string: "https://aistudio.google.com/usage")!)
                    Link("الفوترة وخطة المشروع", destination: URL(string: "https://aistudio.google.com/billing")!)
                    Button(saved && key.isEmpty ? "تحديث النماذج بالمفتاح المحفوظ" : "تحقّق واحفظ واعرض النماذج", action: verify)
                        .disabled(!saved && key.isEmpty)
                    if loading { ProgressView() }
                    if saved {
                        Button("حذف المفتاح من الجهاز", role: .destructive) {
                            if KeychainHelper.delete(account: GeminiClient.account) {
                                catalog = ""
                                saved = false
                                key = ""
                                names = []
                                status = "تم حذف المفتاح. لا تُرسل المحادثات تلقائيًا لخادم بديل."
                            } else { status = "تعذّر حذف المفتاح." }
                        }
                    }
                } header: { Text("Gemini API") } footer: {
                    Text("المفتاح شخصي لكل التطبيق ويُحفظ في Keychain على جهازك. التحقق يطلب قائمة النماذج من Google فقط. استبداله يؤثر في كل محادثات Gemini.")
                }
                if !status.isEmpty { Text(status).font(.footnote) }
                Section {
                    if chat.geminiModel != nil {
                        Button("العودة إلى جلسة GPU لهذه المحادثة") { select(nil) }
                    }
                    ForEach(names, id: \.self) { name in
                        Button { select(name) } label: {
                            HStack {
                                Text(verbatim: name)
                                if name == chat.geminiModel { Image(systemName: "checkmark") }
                            }
                        }
                    }
                    Toggle("تأكيد قبل كل رسالة في الشات", isOn: $confirmEachSend)
                } header: { Text("النموذج لهذه المحادثة") } footer: {
                    Text("عند الإرسال إلى Gemini يصل نص المحادثة والسياق المفعّل والصورة المرفقة مباشرة إلى Google. قد تُحسب رسوم حسب مشروعك. لا يُرسل المفتاح إلى جلسة GPU.")
                }
            }.disabled(loading)
            .navigationTitle("Gemini").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("إغلاق") { search?.cancel(); dismiss() } }
            .onAppear {
                if saved && !catalog.isEmpty {
                    names = catalog.components(separatedBy: "\n").filter { !$0.isEmpty }
                    status = "قائمة محفوظة. حدّثها للتأكد من الإتاحة الحالية."
                }
            }
            .onDisappear { search?.cancel(); key = "" }
        }
    }

    private func select(_ model: String?) {
        let old = chat.geminiModel
        chat.geminiModel = model
        do {
            if chat.modelContext != nil { try context.save() }
            dismiss()
        } catch { chat.geminiModel = old; status = "تعذّر حفظ الاختيار." }
    }

    private func verify() {
        let entered = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = entered.isEmpty ? KeychainHelper.load(account: GeminiClient.account) ?? "" : entered
        loading = true
        status = ""
        names = []
        search = Task { @MainActor in
            defer { loading = false }
            do {
                let result = try await GeminiClient(key: value).models()
                try Task.checkCancellation()
                guard entered.isEmpty || KeychainHelper.save(value: value, account: GeminiClient.account) else {
                    status = "تعذّر الحفظ في Keychain."
                    return
                }
                saved = true
                catalog = result.joined(separator: "\n")
                key = ""
                names = result
                status = "تم التحقق من قائمة Google. اختر نموذجًا للمحادثة."
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
        }
    }
}
