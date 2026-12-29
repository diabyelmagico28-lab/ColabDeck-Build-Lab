import GoogleSignIn
import SwiftUI

struct ChannelEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: String
    @State private var channel: ChannelDescription?
    @State private var user: GIDGoogleUser?
    @State private var confirm = false
    @State private var busy = false
    @State private var notice = ""
    private let scope = "https://www.googleapis.com/auth/youtube.force-ssl"

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("تسجيل الدخول إلى YouTube وقراءة القناة") { Task { await authorize() } }
                    if let channel {
                        Text(verbatim: channel.name)
                        Text(verbatim: channel.id).font(.caption.monospaced())
                        DisclosureGroup("الوصف الحالي") { Text(verbatim: channel.text) }
                    }
                } footer: {
                    Text("تفويض مستقل عن Gemini. لا يصل رمز حساب YouTube إلى النموذج أو خادم الجلسة. صلاحية Google تشمل إدارة بيانات أخرى بالقناة؛ هذه الشاشة تعدّل الوصف فقط.")
                }
                Section("الوصف المقترح") {
                    TextEditor(text: $draft).frame(minHeight: 160)
                    Text("\(draft.count) / 1000").font(.caption)
                    Button("مراجعة النشر") { confirm = true }
                        .disabled(channel == nil || draft.count > 1000 || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || channel?.text == draft)
                }
                if !notice.isEmpty { Text(notice).font(.footnote) }
                if busy { ProgressView() }
                if user != nil {
                    Button("تسجيل الخروج من YouTube") {
                        GIDSignIn.sharedInstance.signOut()
                        user = nil
                        channel = nil
                        notice = ""
                    }
                }
            }
            .disabled(busy)
            .interactiveDismissDisabled(busy)
            .navigationTitle("وصف قناة YouTube").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("إغلاق") { dismiss() }.disabled(busy) }
            .alert("نشر الوصف علنًا على قناة \(channel?.name ?? "")؟", isPresented: $confirm) {
                Button("نشر التغيير", role: .destructive) { Task { await publish() } }
                Button("إلغاء", role: .cancel) {}
            } message: { Text(verbatim: draft) }
        }
    }

    @MainActor private func authorize() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        channel = nil
        user = nil
        notice = ""
        guard let prefix = Bundle.main.object(forInfoDictionaryKey: "DeckYouTubeClient") as? String,
              prefix.range(of: #"^[0-9]+-[A-Za-z0-9-]+$"#, options: .regularExpression) != nil else {
            notice = "تحتاج هذه النسخة إلى إعداد معرّف OAuth لنظام iOS قبل ربط قناة YouTube."
            return
        }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              var host = scene.keyWindow?.rootViewController else { notice = "تعذّر فتح تسجيل الدخول."; return }
        while let top = host.presentedViewController { host = top }
        do {
            let auth = GIDSignIn.sharedInstance
            auth.configuration = GIDConfiguration(clientID: prefix + ".apps.googleusercontent.com")
            let result = try await auth.signIn(withPresenting: host, hint: nil, additionalScopes: [scope])
            user = result.user
            guard result.user.grantedScopes?.contains(scope) == true else { notice = "لم تُمنح صلاحية تعديل القناة."; return }
            channel = try await ChannelAPI.read(token: result.user.accessToken.tokenString)
        } catch { notice = "لم تكتمل قراءة القناة. راجع حساب YouTube وتفعيل Data API." }
    }

    @MainActor private func publish() async {
        guard let user, let original = channel, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let fresh = try await user.refreshTokensIfNeeded()
            channel = try await ChannelAPI.update(original, text: draft, token: fresh.accessToken.tokenString)
            notice = "تم نشر الوصف والتحقق منه."
        } catch {
            channel = nil
            notice = "تعذّر تأكيد التغيير. أعد قراءة القناة وتحقّق من الوصف قبل إعادة المحاولة."
        }
    }
}
