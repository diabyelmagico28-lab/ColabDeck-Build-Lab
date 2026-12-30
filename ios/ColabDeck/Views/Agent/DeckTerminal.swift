import SwiftUI
import SwiftTerm

struct DeckTerminalPage: Decodable {
    let runID: String
    let workspaceID: String?
    let lines: [String]
    let cursor: String?
    let reset: Bool
}

private struct OutputTerminal: UIViewRepresentable {
    let text: String
    final class Coordinator { var previous = "" }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> TerminalView {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 340, height: 440))
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: TerminalView, context: Context) {
        guard context.coordinator.previous != text else { return }
        context.coordinator.previous = text
        let safe = String(text.unicodeScalars.filter { $0.value == 10 ||
            ($0.value >= 32 && !(127...159).contains($0.value)) })
        view.feed(text: "\u{1b}[3J\u{1b}[2J\u{1b}[H" + safe.replacingOccurrences(of: "\n", with: "\r\n"))
    }
}

struct DeckTerminalButton: View {
    let run: AgentRunResponse
    let client: ColabAPIClient
    @State private var open = false
    @State private var lines: [String] = []
    @State private var notice = ""
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Button("Terminal · عرض فقط", systemImage: "terminal") { open = true }
            .font(.caption)
            .sheet(isPresented: $open) {
                NavigationStack {
                    VStack {
                        if !notice.isEmpty { Text(notice).font(.caption) }
                        if lines.isEmpty { Text("في انتظار مخرجات الأوامر المعتمدة").font(.caption) }
                        OutputTerminal(text: lines.suffix(40).joined(separator: "\n"))
                            .environment(\.layoutDirection, .leftToRight)
                        DisclosureGroup("آخر ٢٠٠ سطر") {
                            ScrollView {
                                Text(verbatim: lines.joined(separator: "\n")).font(.caption.monospaced())
                                    .textSelection(.enabled).environment(\.layoutDirection, .leftToRight)
                            }.frame(maxHeight: 220)
                        }.padding(.horizontal)
                    }
                    .navigationTitle("Terminal").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("تم") { open = false } }
                    .task(id: phase) {
                        guard phase == .active else { return }
                        var cursor: String?
                        lines = []
                        while !Task.isCancelled {
                            do {
                                let page = try await client.terminalPage(run, after: cursor)
                                guard !Task.isCancelled else { return }
                                lines = Array(((page.reset ? [] : lines) + page.lines).suffix(200))
                                cursor = page.cursor
                                notice = ""
                                if ["completed","failed","cancelled"].contains(run.status) { return }
                            } catch { notice = "تعذر تحديث المخرجات" }
                            try? await Task.sleep(nanoseconds: notice.isEmpty ? 1_500_000_000 : 5_000_000_000)
                        }
                    }
                }
            }.id(run.runID)
    }
}
