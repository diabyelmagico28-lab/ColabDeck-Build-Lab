import SwiftUI

struct ModelRowCard: View {
    let model: AIModelItem
    let isActive: Bool
    let progress: InstallProgressEvent?
    let onInstall: () -> Void
    let onSelect: () -> Void
    let onDelete: () -> Void

    @State private var showDeleteConfirm = false
    @State private var showOffloadConfirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: model.category.systemImage)
                    .font(.title3)
                    .foregroundStyle(.cyan)
                    .frame(width: 36, height: 36)
                    .background(Color.cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(model.name)
                            .font(.headline)
                        if isActive {
                            Text("نشط")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.2), in: Capsule())
                                .foregroundStyle(.green)
                        }
                    }
                    Text(model.arabicSummary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    compatibilityBadge
                    metaPill(icon: "externaldrive", text: model.sizeGB > 0 ? String(format: "%.1f GB", model.sizeGB) : "الحجم غير معروف")
                    if model.id.hasPrefix("distributed:") {
                        metaPill(icon: "server.rack", text: "RPC · النموذج جاهز على المنسّق")
                    } else {
                        metaPill(icon: "memorychip", text: String(format: "تقدير %.1f+ GB VRAM", model.minVRAMGB))
                    }
                    if model.supportsThinking {
                        metaPill(icon: "sparkles", text: "تفكير")
                    }
                    if model.supportsVision {
                        metaPill(icon: "eye", text: "صور")
                    }
                    if model.supportsTools {
                        metaPill(icon: "wrench.and.screwdriver", text: "أدوات")
                    }
                    if model.supportsArabic {
                        metaPill(icon: "text.bubble", text: "عربي")
                    }
                    if let license = model.license, !license.isEmpty {
                        metaPill(icon: "doc.badge.gearshape", text: license)
                    }
                    if model.uncensored {
                        Text("قيود أقل")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .foregroundStyle(.orange)
                    } else if model.category == .llm {
                        Text("مفلتر قياسي")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.secondary.opacity(0.14), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let progress = progress {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(progress.status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Text("\(Int(progress.percent))%")
                            .font(.caption.monospacedDigit().weight(.semibold))
                    }
                    ProgressView(value: min(max(progress.percent, 0), 100), total: 100)
                        .tint(.cyan)
                }
            } else {
                HStack(spacing: 10) {
                    if model.installed {
                        if model.category == .llm {
                            Button {
                                onSelect()
                            } label: {
                                Label(isActive ? "مُفعّل للمحادثة" : "استخدام في المحادثة", systemImage: isActive ? "checkmark.circle.fill" : "bubble.left.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(isActive ? .green : .accentColor)
                        } else if model.category == .imageGen || model.category == .speechToText {
                            Button(model.category == .imageGen ? "توليد صورة" : "تفريغ تسجيل", action: onSelect)
                                .buttonStyle(.borderedProminent)
                        } else {
                            Label("مثبّت في استوديو الفيديو", systemImage: "checkmark.seal.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.green)
                            Spacer()
                        }
                        if !model.id.hasPrefix("distributed:") {
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("حذف النموذج")
                        }
                    } else {
                        Button {
                            if model.compatibility == .incompatible {
                                showOffloadConfirm = true
                            } else {
                                onInstall()
                            }
                        } label: {
                            Label(
                                model.compatibility == .incompatible ? "تثبيت مع Offload (CPU/RAM)" : "تثبيت وتشغيل",
                                systemImage: model.compatibility == .incompatible ? "exclamationmark.triangle.fill" : "arrow.down.circle.fill"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(model.compatibility == .incompatible ? .orange : .accentColor)
                    }
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .confirmationDialog(
            "حذف النموذج \(model.name)؟",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("حذف النموذج ومسح الكاش", role: .destructive) {
                onDelete()
            }
            Button("إلغاء", role: .cancel) {}
        }
        .alert("تشغيل على ذاكرة أكبر من VRAM", isPresented: $showOffloadConfirm) {
            Button("متابعة التثبيت مع Offload") {
                onInstall()
            }
            Button("إلغاء", role: .cancel) {}
        } message: {
            Text("يحتاج \(model.name) حوالي \(String(format: "%.1f", model.minVRAMGB))GB VRAM. قد يعمل ببطء عبر نقل جزء منه إلى CPU/RAM أو يفشل إذا كانت الذاكرة غير كافية.")
        }
    }

    private var compatibilityBadge: some View {
        HStack(spacing: 4) {
            Image(systemName: model.compatibility.iconName)
            Text(model.compatibility.arabicBadge)
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(model.compatibility.color.opacity(0.16), in: Capsule())
        .foregroundStyle(model.compatibility.color)
    }

    private func metaPill(icon: String, text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
            Text(text)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
}
