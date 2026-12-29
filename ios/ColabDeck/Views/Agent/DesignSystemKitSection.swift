import SwiftUI

struct DesignSystemResult: Decodable {
    let status, output_dir, platform: String
    let files: [String]
    let tokens: DesignSystemTokens
}

struct DesignSystemTokens: Decodable {
    let brand, appearance, language: String
    let minimum_target, radius: Int
    let spacing: [Int]
    let typography: [String]
    let light, dark: DesignSystemPalette
}

struct DesignSystemPalette: Decodable {
    let background, surface, text, muted, accent, on_accent: String
    let minimum_contrast: Double
}

struct DesignSystemKitSection: View {
    let client: ColabAPIClient?
    let subdir, platform, accent, language: String
    @State private var appearance = "system"
    @State private var result: DesignSystemResult?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Section("نظام التصميم") {
            Picker("المظهر الافتراضي", selection: $appearance) {
                Text("تلقائي").tag("system")
                Text("فاتح").tag("light")
                Text("داكن").tag("dark")
            }.disabled(busy)
            Text("ثيمات فاتحة وداكنة، ألوان متباينة، خطوط مرنة، ودعم العربية والإنجليزية.")
                .font(.footnote).foregroundStyle(.secondary)
            Button {
                generate()
            } label: {
                Label("توليد Design System Kit", systemImage: "paintpalette")
                    .frame(minHeight: 44)
            }.disabled(busy || client == nil || subdir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if busy { ProgressView("جاري التوليد") }
            if let result, let client {
                Text(result.output_dir).font(.caption.monospaced()).textSelection(.enabled)
                DesignPalettePreview(title: "فاتح", palette: result.tokens.light)
                DesignPalettePreview(title: "داكن", palette: result.tokens.dark)
                Text("مسودة فقط؛ الملفات الأصلية لم تتغير. راجع الملفات واختبر الوصول على الجهاز.")
                    .font(.footnote).foregroundStyle(.secondary)
                ForEach(result.files, id: \.self) { file in
                    NavigationLink {
                        DesignKitFileView(client: client, path: result.output_dir + "/" + file)
                    } label: {
                        Label(file, systemImage: "doc.text")
                            .font(.footnote.monospaced())
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .onChange(of: appearance) { _, _ in result = nil; error = nil }
    }

    private func generate() {
        guard let client, !busy else { return }
        busy = true
        result = nil
        error = nil
        Task {
            defer { busy = false }
            do {
                result = try await client.prepareDesignSystem(
                    subdir: subdir.trimmingCharacters(in: .whitespacesAndNewlines), platform: platform,
                    accent: accent, appearance: appearance, language: language)
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct DesignPalettePreview: View {
    let title: LocalizedStringKey
    let palette: DesignSystemPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Text("نص ثانوي").font(.body).foregroundStyle(color(palette.muted))
            Text("لون الهوية")
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 48)
                .foregroundStyle(color(palette.on_accent))
                .background(color(palette.accent), in: RoundedRectangle(cornerRadius: 12))
            Text("أقل تباين: \(palette.minimum_contrast, specifier: "%.2f"):1")
                .font(.caption).foregroundStyle(color(palette.text))
        }
        .padding(16)
        .foregroundStyle(color(palette.text))
        .background(color(palette.surface), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }

    private func color(_ hex: String) -> Color {
        guard hex.count == 7, hex.first == "#", let value = UInt32(hex.dropFirst(), radix: 16) else { return .primary }
        return Color(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255,
                     blue: Double(value & 255) / 255)
    }
}

private struct DesignKitFileView: View {
    let client: ColabAPIClient
    let path: String
    @State private var file: WorkspaceFileContentResponse?
    @State private var error: String?

    var body: some View {
        Group {
            if let file {
                VStack(alignment: .leading) {
                    if file.truncated { Text("المحتوى المعروض غير كامل.").foregroundStyle(.orange) }
                    ScrollView([.horizontal, .vertical]) {
                        Text(verbatim: file.content)
                            .font(.caption.monospaced()).textSelection(.enabled)
                            .environment(\.layoutDirection, .leftToRight)
                    }
                    if !file.truncated { ShareLink(item: file.content) }
                }
            } else if let error { Text(error).foregroundStyle(.red) }
            else { ProgressView() }
        }
        .padding()
        .navigationTitle(path.split(separator: "/").last.map(String.init) ?? path)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do { file = try await client.fetchWorkspaceFileContent(path: path) }
            catch { self.error = error.localizedDescription }
        }
    }
}
