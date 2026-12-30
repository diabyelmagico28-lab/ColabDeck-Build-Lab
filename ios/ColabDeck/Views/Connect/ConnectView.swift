import SwiftUI
import UIKit

struct ConnectView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var session: SessionManager
    @State private var showQRScanner = false
    @State private var showNotebookSettings = false
    @State private var showSaveProfileAlert = false
    @State private var showClearConfirm = false
    @State private var editingNode: GPUNodeConfig?
    @State private var showAddNodeSheet = false
    @State private var showDistributedSheet = false
    @State private var newProfileName = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    statusHeaderCard

                    if session.isColabWebActive {
                        backgroundColabCard
                    }

                    if session.needsQuickRestore, let lastModel = session.lastActiveModelID {
                        quickRestoreBanner(modelID: lastModel)
                    }

                    backendPickerCard
                    quickActionsCard
                    multiNodePoolCard
                    if !session.savedProfiles.isEmpty {
                        savedProfilesCard
                    }

                    backgroundProtectionCard

                    if session.selectedBackend != .colab {
                        backendHelperCard
                    }


                    if session.connectionState.isConnected, let health = session.health {
                        telemetryCard(health: health)
                        if let warning = health.storageWarning {
                            Label(warning, systemImage: "externaldrive.badge.exclamationmark").font(.footnote).foregroundStyle(.orange)
                        }
                        if health.catalogVersion == "legacy" {
                            Text("الكتالوج قديم. شغّل النسخة المحدّثة من الدفتر.").font(.footnote)
                        }
                        openAIBridgeCard
                    }

                    manualConnectionCard
                }
                .padding()
            }
            .background(Color(.systemBackground))
            .navigationTitle("مساحة الاتصال")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showNotebookSettings = true
                    } label: {
                        Image(systemName: "gearshape").accessibilityLabel("إعدادات الدفتر")
                    }
                }
                if session.connectionState.isConnected {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Task {
                                await session.refreshStatus()
                                await session.refreshAllPoolNodes()
                            }
                        } label: {
                            Image(systemName: "arrow.clockwise").accessibilityLabel("تحديث الحالة")
                        }
                    }
                }
            }
            .sheet(isPresented: $showQRScanner) {
                QRScannerSheet { url in
                    session.handleDeepLink(url)
                }
            }
            .sheet(item: $editingNode) { node in
                AddSecondaryNodeSheet(editing: node).environmentObject(session)
            }
            .sheet(isPresented: $showAddNodeSheet) {
                AddSecondaryNodeSheet().environmentObject(session)
            }
            .sheet(isPresented: $showDistributedSheet) {
                DistributedShardingSheet().environmentObject(session)
            }
            .sheet(isPresented: $showNotebookSettings) {
                notebookSettingsSheet
            }
            .alert("حفظ ملف اتصال", isPresented: $showSaveProfileAlert) {
                TextField("اسم الخادم (مثلاً: كمبيوتري أو Kaggle)", text: $newProfileName)
                Button("حفظ") {
                    session.saveCurrentProfile(name: newProfileName)
                    newProfileName = ""
                }
                Button("إلغاء", role: .cancel) { newProfileName = "" }
            }
        }
    }

    private var statusHeaderCard: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(session.connectionState.color.opacity(0.18))
                    .frame(width: 52, height: 52)
                Image(systemName: session.connectionState.isConnected ? "bolt.horizontal.circle.fill" : "bolt.slash.circle")
                    .font(.title)
                    .foregroundStyle(session.connectionState.color)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(session.connectionState.statusText)
                    .font(.headline)
                if let gpu = session.health?.gpu {
                    Text(gpu.shortSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("شغّل جلسة Colab أو Kaggle أو خادماً محلياً ثم اربط التطبيق")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if session.connectionState.isConnected {
                Button("فصل") {
                    session.disconnect()
                }
                .buttonStyle(.bordered)
                .tint(.red)
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var backgroundColabCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "globe.badge.chevron.backward")
                    .foregroundStyle(.green)
                    .font(.title3)
                Text("تبويب المتصفح يعمل في خلفية التطبيق")
                    .font(.headline)
                Spacer()
            }
            Text("الجلسة مفتوحة داخل التطبيق دون الحاجة لإغلاقها أثناء المحادثة أو الوكيل أو استوديو 2.5D.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        session.showColabOverlay = true
                    }
                } label: {
                    Label("إظهار الصفحة", systemImage: "macwindow")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)

                Button(role: .destructive) {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        session.closeColabWebTab()
                    }
                } label: {
                    Label("إغلاق", systemImage: "xmark.circle")
                }
                .buttonStyle(.bordered)
            }
        }
        .padding()
        .background(Color.green.opacity(0.11), in: RoundedRectangle(cornerRadius: 16))
    }

    private func quickRestoreBanner(modelID: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "arrow.counterclockwise.circle.fill")
                    .foregroundStyle(.orange)
                    .font(.title3)
                Text("استئناف آخر جلسة")
                    .font(.headline)
                Spacer()
            }
            Text("آخر نموذج استخدمته كان \(modelID). اضغط لإعادة تثبيته تلقائياً على الجلسة الحالية وإكمال محادثاتك.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button {
                Task { await session.quickRestoreLastModel() }
            } label: {
                Label("استئناف \(modelID) الآن", systemImage: "arrow.down.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
        }
        .padding()
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
    }

    private var backgroundProtectionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "shield.lefthalf.filled")
                    .foregroundStyle(.cyan)
                    .font(.title3)
                Text("حماية الجلسة في الخلفية (iOS)")
                    .font(.headline)
                Spacer()
                if session.backgroundService.isRunning {
                    Text("نشط")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.green.opacity(0.2), in: Capsule())
                        .foregroundStyle(.green)
                }
            }

            Toggle(isOn: $session.keepAliveEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("إبقاء التطبيق حيّاً في الخلفية (Keep-Alive)")
                        .font(.subheadline.weight(.medium))
                    Text("يمنع iOS من تجميد تبويب Colab عند التبديل لتطبيق آخر (لا يؤثر على الموسيقى ويستهلك بطارية إضافية خفيفة).")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $session.notificationsEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("إشعارات اكتمال التثبيت والفيديو")
                        .font(.subheadline.weight(.medium))
                    Text("يرسل تنبيهاً محلياً حتى أثناء وجودك داخل التطبيق عند انتهاء التحميل أو الفيديو أو انقطاع الجلسة.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if session.notificationsEnabled {
                Toggle("إشعارات المهام عبر APNs", isOn: $session.remotePush)
                Text("اختياري. يُرسَل معرّف الجهاز للسيرفرات المتصلة ووسيط الإشعارات المهيأ. لا يُرسل نص المحادثة.")
                    .font(.caption2).foregroundStyle(.secondary)
                if !session.pushStatus.isEmpty { Text(session.pushStatus).font(.caption) }
            }
            if let err = session.backgroundService.lastError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var savedProfilesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("ملفات الخوادم المحفوظة (Keychain)", systemImage: "bookmark.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(session.savedProfiles) { profile in
                        HStack(spacing: 6) {
                            Button {
                                session.applyProfile(profile)
                            } label: {
                                Label(profile.name, systemImage: profile.backend.systemImage)
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.plain)

                            Button {
                                session.deleteProfile(profile)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("حذف الملف المحفوظ")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
                    }
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var backendHelperCard: some View {
        let cmd = session.selectedBackend == .local
            ? "python3 colab/start_server.py --host 0.0.0.0 --tunnel none"
            : "python3 colab/start_server.py --backend cloud-gpu --tunnel cloudflared"
        return VStack(alignment: .leading, spacing: 10) {
            if session.selectedBackend == .kaggle {
                Label("تشغيل Kaggle GPU T4 × 2 (30GB VRAM)", systemImage: "server.rack")
                    .font(.subheadline.weight(.bold))
                Text("افتح colab/Kaggle_Launcher.ipynb على Kaggle وفعّل Accelerator: GPU T4 x2 و Internet: On. يتم تفعيل OLLAMA_SCHED_SPREAD=1 تلقائياً وتجميع الـ VRAM الكلي (30GB).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Label(
                    session.selectedBackend == .local ? "تشغيل على كمبيوترك المنزلي (LAN)" : "أمر التشغيل على RunPod / Modal / Vast.ai",
                    systemImage: "terminal.fill"
                )
                .font(.subheadline.weight(.bold))
                Text(cmd)
                    .font(.caption.monospaced())
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                    .environment(\.layoutDirection, .leftToRight)
                Button {
                    UIPasteboard.general.setItems([["public.utf8-plain-text": cmd]], options: [.expirationDate: Date().addingTimeInterval(120), .localOnly: true])
                    session.statusBanner = "تم نسخ أمر التشغيل!"
                } label: {
                    Label("نسخ الأمر", systemImage: "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .font(.caption)
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var openAIBridgeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("OpenAI API Bridge", systemImage: "arrow.left.arrow.right.circle.fill")
                .font(.headline)
            Text("يعمل مع iOS Shortcuts وأدوات Aider / Cline (يدعم GET /v1/models و POST /v1/chat/completions):")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Text(session.openAIBaseURL)
                    .font(.caption2.monospaced())
                    .lineLimit(1)
                    .environment(\.layoutDirection, .leftToRight)
                Spacer()
                Button("نسخ URL") {
                    UIPasteboard.general.string = session.openAIBaseURL
                    session.statusBanner = "تم نسخ Base URL (/v1)"
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("نسخ Token") {
                    UIPasteboard.general.setItems([["public.utf8-plain-text": session.token]], options: [.expirationDate: Date().addingTimeInterval(120), .localOnly: true])
                    session.statusBanner = "تم نسخ Session Token"
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var backendPickerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("مصدر كارت الشاشة (Backend)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                ForEach(BackendPreset.allCases) { preset in
                    let selected = session.selectedBackend == preset
                    Button {
                        session.selectedBackend = preset
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: preset.systemImage)
                                .font(.title3)
                            Text(preset.arabicTitle)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            selected ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 12)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            Text(session.selectedBackend.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var quickActionsCard: some View {
        VStack(spacing: 12) {
            if session.selectedBackend == .colab || session.selectedBackend == .kaggle {
                Button {
                    session.openColabLauncher()
                } label: {
                    Label(
                        session.selectedBackend == .kaggle ? "فتح Kaggle في المتصفح المدمج" : (session.usesDrive ? "فتح الدفتر من Google Drive" : "فتح دفتر Colab"),
                        systemImage: "play.circle.fill"
                    )
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
            }

            if session.selectedBackend == .colab {
                if !session.usesDrive {
                    Button("فتح دفتر التجربة العام") { session.openDriveNotebook() }
                }
                if let link = URL(string: session.colabNotebookURL), link.scheme == "https" {
                    Link("فتح الدفتر في المتصفح الخارجي", destination: link)
                }
                Text("سجّل الدخول بحساب الدفتر، اختر GPU، ثم شغّل الخلية ▶ واضغط زر الربط في النتيجة.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button {
                showQRScanner = true
            } label: {
                Label("مسح رمز QR للربط الفوري", systemImage: "qrcode.viewfinder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func telemetryCard(health: HealthResponse) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("مراقب موارد الجلسة", systemImage: "gauge.with.dots.needle.67percent")
                    .font(.headline)
                Spacer()
                Text(health.backend)
                    .font(.caption2.monospaced())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
            }

            if health.gpu.available {
                meterRow(
                    title: "VRAM (\(health.gpu.name))",
                    used: health.gpu.vramUsedGB,
                    total: health.gpu.vramTotalGB,
                    unit: "GB",
                    tint: .cyan
                )
            }

            if let cards = health.gpu.devices, cards.count > 1 {
                ForEach(cards.indices, id: \.self) { index in
                    let card = cards[index]
                    meterRow(title: "GPU \(index + 1) · \(card.name)", used: card.used,
                             total: card.total, unit: "GB", tint: .indigo)
                }
                if let shared = health.gpu.ollamaShared {
                    Text(shared ? "عملية Ollama واحدة حجزت ذاكرة على أكثر من كرت" : "لم يُرصد حجز مشترك لعملية Ollama")
                        .font(.footnote)
                } else {
                    Text("بيانات عمليات Ollama غير متاحة").font(.footnote)
                }
                if let ids = health.gpu.videoGPUIds, !ids.isEmpty {
                    Text("عدد الكروت في خريطة مكوّنات الفيديو · \(ids.count)").font(.footnote)
                }
                Text("الاستهلاك لكل كرت يشمل جميع العمليات. إجمالي الذاكرة لا يضمن توزيع نموذج بعينه.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if health.ramTotalGB > 0 {
                meterRow(
                    title: "RAM النظام",
                    used: health.ramUsedGB,
                    total: health.ramTotalGB,
                    unit: "GB",
                    tint: .purple
                )
            }

            HStack {
                Label("مساحة التخزين الحرة: \(String(format: "%.1f GB", health.diskFreeGB))", systemImage: "internaldrive")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Label(
                    health.ollamaReachable ? "Ollama جاهز" : "Ollama غير متصل",
                    systemImage: health.ollamaReachable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(health.ollamaReachable ? .green : .orange)
            }

            if let activeLLM = health.activeLLM {
                HStack(spacing: 6) {
                    Label("النموذج النشط: \(activeLLM)", systemImage: "brain.head.profile")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.green.opacity(0.15), in: Capsule())
                        .lineLimit(1)
                    Spacer()
                }
            }

            HStack(spacing: 10) {
                Button {
                    Task { await session.cleanupServerMedia() }
                } label: {
                    Label("تنظيف الملفات", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)

                Button {
                    Task { await session.unloadAllModels() }
                } label: {
                    Label("تفريغ VRAM", systemImage: "memorychip")
                        .frame(maxWidth: .infinity)
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .tint(.orange)
            }

            NavigationLink {
                GPUDashboardView()
            } label: {
                Label("فتح لوحة GPU Orchestrator الكاملة", systemImage: "chart.bar.xaxis")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func meterRow(title: String, used: Double, total: Double, unit: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption.weight(.medium))
                Spacer()
                Text(String(format: "%.1f / %.1f %@", used, total, unit))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: min(max(used, 0), max(total, 0.1)), total: max(total, 0.1))
                .tint(tint)
        }
    }

    private var manualConnectionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("ربط يدوي (الرمز محفوظ بأمان في iOS Keychain)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            Toggle("استعادة الاتصال تلقائيًا", isOn: $session.autoTunnelRecovery)
            if let routes = session.health?.tunnelOrigins, !routes.isEmpty {
                Text("مسارات الخادم المهيأة").font(.caption.bold())
                ForEach(routes, id: \.self) { origin in
                    Label(origin, systemImage: origin == session.baseURL ? "checkmark.circle" : "network")
                        .font(.caption2).lineLimit(1)
                }
            }
            if !session.tunnelNotice.isEmpty { Text(session.tunnelNotice).font(.caption) }
            TextField("https://xxxx.trycloudflare.com", text: $session.baseURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .environment(\.layoutDirection, .leftToRight)
                .textFieldStyle(.roundedBorder)

            if session.baseURL.lowercased().hasPrefix("http://") {
                Label("الاتصال غير مشفّر. استخدم HTTPS لحماية رمز الجلسة.", systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.orange)
            }
            SecureField("Session Token", text: $session.token)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .environment(\.layoutDirection, .leftToRight)
                .textFieldStyle(.roundedBorder)

            HStack {
                Button {
                    session.beginConnection()
                } label: {
                    if case .connecting = session.connectionState {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Label("اختبار والاتصال", systemImage: "link").lineLimit(1).minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)

                if !session.baseURL.isEmpty {
                    Button {
                        showSaveProfileAlert = true
                    } label: {
                        Image(systemName: "bookmark.circle.fill")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("حفظ ملف الاتصال")
                }

                if !session.baseURL.isEmpty || !session.token.isEmpty || !session.githubToken.isEmpty {
                    Button("مسح") {
                        showClearConfirm = true
                    }
                    .buttonStyle(.bordered)
                    .confirmationDialog("مسح بيانات الاتصال", isPresented: $showClearConfirm, titleVisibility: .visible) {
                        Button("مسح بيانات الجلسة فقط", role: .destructive) {
                            session.clearCredentials(includeGitHub: false)
                        }
                        if !session.githubToken.isEmpty {
                            Button("مسح الكل (شامل GitHub Token)", role: .destructive) {
                                session.clearCredentials(includeGitHub: true)
                            }
                        }
                        Button("إلغاء", role: .cancel) {}
                    }
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var notebookSettingsSheet: some View {
        NavigationStack {
            Form {
                Section("المظهر") {
                    Picker("مظهر التطبيق", selection: $session.appearance) {
                        ForEach(AppAppearance.allCases) { item in
                            Text(LocalizedStringKey(item.arabicTitle)).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    Picker("لغة الواجهة والاتجاه", selection: $session.appLanguage) {
                        ForEach(AppLanguage.allCases) { lang in
                            Text(lang.displayTitle).tag(lang)
                        }
                    }
                    .pickerStyle(.segmented)
                    if session.appLanguage != .ar {
                        Text("الترجمة الكاملة للواجهات قيد الاستكمال — تم تحويل اتجاه العرض إلى LTR.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("دفتر تشغيل Colab") {
                    TextField("Colab Notebook URL", text: $session.colabNotebookURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .environment(\.layoutDirection, .leftToRight)
                }
                Section {
                    Button("استعادة رابط دفتر التجربة") {
                        session.colabNotebookURL = SessionManager.githubNotebookURL
                    }
                    Text("يمكنك لصق رابط دفترك الشخصي في الحقل أعلاه. يُحفظ على جهازك.")
                }
                Section("رابط نوتبوك Kaggle المخصّص") {
                    TextField("Kaggle Notebook URL", text: $session.kaggleNotebookURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .environment(\.layoutDirection, .leftToRight)
                    Button("إعادة رابط Kaggle الافتراضي") {
                        session.kaggleNotebookURL = SessionManager.defaultKaggleNotebookURL
                    }
                }
                Section("GitHub Token اختياري لوكيل الرفع (Keychain)") {
                    SecureField("ghp_...", text: $session.githubToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .environment(\.layoutDirection, .leftToRight)
                    Text("يُحفظ داخل iOS Keychain فقط ويُرسل عند استخدام أداة git_push بموافقتك داخل تبويب الوكيل.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("ملاحظة للمستودع الخاص (Private Repo)") {
                    Text("إذا كان مستودع GitHub خاصاً، فعّل Include private repos في تبويب GitHub بـ Colab، أو ارفع ColabDeck_Launcher.ipynb إلى Google Drive وضع رابطه أعلاه.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("الإعدادات المتقدمة")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("تم") {
                        session.flushKeychain()
                        showNotebookSettings = false
                    }
                }
            }
        }
    }

    // MARK: - Multi-Node GPU Pool Card

    private var multiNodePoolCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("تجمع الخوادم المتعددة (\(session.connectedNodeCount) متصل)", systemImage: "server.rack")
                    .font(.headline)
                Spacer()
                if !session.poolNodes.isEmpty {
                    Button {
                        Task { await session.refreshAllPoolNodes() }
                    } label: {
                        Image(systemName: "arrow.clockwise").accessibilityLabel("تحديث الحالة")
                            .font(.caption.weight(.bold))
                    }
                }
            }

            Text("شغّل خادمين أو أكثر بالتوازي (مثل Colab + Kaggle أو كمبيوترين محليين). المهام المستقلة تُوزّع تلقائيًا، ولدمج نموذج GGUF واحد استخدم llama.cpp RPC أدناه.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("سياسة توزيع المهام", selection: $session.schedulingPolicy) {
                ForEach(NodeSchedulingPolicy.allCases) { policy in
                    Text(policy.arabicTitle).tag(policy)
                }
            }
            .pickerStyle(.menu)

            Text(session.schedulingPolicy.subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)

            if session.connectionState.isConnected {
                HStack(spacing: 8) {
                    Circle().fill(Color.green).frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("الخادم الرئيسي (Slot 1)").font(.caption.weight(.bold))
                        Text(session.health?.gpu.shortSummary ?? "متصل")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("افتراضي · محادثة")
                        .font(.caption2)
                        .foregroundStyle(.cyan)
                }
                .padding(10)
                .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            }

            ForEach(session.poolNodes) { node in
                secondaryNodeRow(node)
            }

            HStack(spacing: 8) {
                Button {
                    session.openIsolatedLauncherSlot(backend: session.selectedBackend)
                } label: {
                    Label("جلسة ثانية معزولة", systemImage: "person.2.badge.key.fill")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.cyan)

                Button {
                    showAddNodeSheet = true
                } label: {
                    Label("إضافة خادم يدوي", systemImage: "plus.circle.fill")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }

            Button {
                showDistributedSheet = true
            } label: {
                Label("الكلاستر والذاكرة المدمجة (RPC Cluster)", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(.indigo)

            if !session.recentDispatchLogs.isEmpty {
                DisclosureGroup("سجل قرارات التوزيع (\(session.recentDispatchLogs.count))") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(session.recentDispatchLogs.prefix(5)) { log in
                            HStack(alignment: .top, spacing: 6) {
                                Text(log.taskKind.arabicTitle)
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.cyan)
                                Text("→ \(log.nodeName): \(log.reason)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.caption.weight(.semibold))
            }

            Text("تنويه: التزم بشروط استخدام كل مزوّد حوسبة. لا تُدمج ذاكرة خادمين تلقائيًا عبر واجهة API العادية (فقط عبر llama.cpp RPC لنماذج GGUF عبر نفق خاص مشفّر).")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func secondaryNodeRow(_ node: GPUNodeConfig) -> some View {
        let state = session.nodeStates[node.id]
        let isConn = state?.status.isConnected == true
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(isConn ? Color.green : (state?.status == .connecting ? Color.orange : Color.red.opacity(0.7)))
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(node.name).font(.caption.weight(.bold))
                    Text(state?.gpuSummary ?? (state?.status.arabicText ?? "غير متصل"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if let ms = state?.latencyMS {
                    Text("\(ms)ms")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if isConn {
                    Button("فصل") { session.disconnectPoolNode(node.id) }
                        .font(.caption2)
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                } else {
                    Button("اتصال") { session.beginNodeConnection(node.id) }
                        .font(.caption2)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                }
                Button { editingNode = node } label: {
                    Image(systemName: "pencil").frame(width: 44, height: 44)
                }.accessibilityLabel("تعديل الخادم")
                Button(role: .destructive) {
                    session.removePoolNode(node.id)
                } label: {
                    Image(systemName: "trash").accessibilityLabel("حذف")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach([NodeTaskKind.chat, .agent, .video, .install]) { role in
                        let active = node.assignedRoles.contains(role)
                        Button {
                            var updated = node.assignedRoles.filter { $0 != .any }
                            if active {
                                updated.removeAll { $0 == role }
                            } else {
                                updated.append(role)
                            }
                            session.updateNodeRoles(node.id, roles: updated.isEmpty ? [.any] : updated)
                        } label: {
                            Text(role.arabicTitle)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(active ? Color.cyan.opacity(0.22) : Color(.secondarySystemBackground), in: Capsule())
                                .foregroundStyle(active ? .cyan : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(10)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct AddSecondaryNodeSheet: View {
    var editing: GPUNodeConfig? = nil
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: SessionManager

    @State private var name = ""
    @State private var backend: BackendPreset = .colab
    @State private var baseURL = ""
    @State private var token = ""
    @State private var rpcEndpoint = ""
    @State private var roles: Set<NodeTaskKind> = [.video, .agent]
    @State private var showQR = false
    @State private var errorMsg: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("بيانات الخادم الثانوي (الرمز في Keychain)") {
                    TextField("الاسم (مثال: Colab 2 أو Kaggle)", text: $name)
                    Picker("المصدر", selection: $backend) {
                        ForEach(BackendPreset.allCases) { preset in
                            Text(preset.arabicTitle).tag(preset)
                        }
                    }
                    TextField("https://xxxx.trycloudflare.com", text: $baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .environment(\.layoutDirection, .leftToRight)
                    SecureField("Session Token", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .environment(\.layoutDirection, .leftToRight)
                    TextField("عنوان RPC الخاص (اختياري، مثل 100.x.x.x:50052)", text: $rpcEndpoint)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .environment(\.layoutDirection, .leftToRight)
                }

                Section("المهام المخصّصة لهذا الخادم") {
                    ForEach([NodeTaskKind.chat, .agent, .video, .install]) { kind in
                        Toggle(isOn: Binding(
                            get: { roles.contains(kind) },
                            set: { isOn in
                                if isOn { roles.insert(kind) } else { roles.remove(kind) }
                            }
                        )) {
                            Label(kind.arabicTitle, systemImage: kind.systemImage)
                        }
                    }
                }

                Section {
                    Button {
                        showQR = true
                    } label: {
                        Label("ربط سريع عبر رمز QR", systemImage: "qrcode.viewfinder")
                    }
                }

                if let errorMsg {
                    Text(errorMsg).font(.caption).foregroundStyle(.red)
                }
            }
            .navigationTitle(editing == nil ? "إضافة خادم GPU ثانوي" : "تعديل الخادم")
            .task(id: editing?.id) {
                guard let node = editing else { return }
                name = node.name
                backend = node.backend
                baseURL = node.baseURL
                token = session.nodeToken(for: node.id)
                rpcEndpoint = node.rpcEndpoint ?? ""
                roles = Set(node.assignedRoles)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("حفظ واتصال") {
                        let chosenRoles = roles.isEmpty ? [NodeTaskKind.any] : Array(roles)
                        guard let created = session.addOrUpdatePoolNode(
                            id: editing?.id,
                            name: name,
                            backend: backend,
                            baseURL: baseURL,
                            token: token,
                            notebookURL: editing?.notebookURL ?? "",
                            roles: chosenRoles,
                            rpcEndpoint: rpcEndpoint
                        ) else {
                            errorMsg = "راجع رابط الخادم (يجب أن يبدأ بـ https:// أو http:// بدون اسم مستخدم)."
                            return
                        }
                        session.beginNodeConnection(created.id)
                        dismiss()
                    }
                    .disabled(baseURL.trimmingCharacters(in: .whitespaces).isEmpty || token.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .sheet(isPresented: $showQR) {
                QRScannerSheet { url in
                    session.handleNodePairingDeepLink(url, forNodeID: editing?.id, slotTitle: name.isEmpty ? "خادم ثانوي" : name)
                    dismiss()
                }
            }
        }
    }
}
