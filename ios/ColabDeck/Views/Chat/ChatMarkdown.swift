import SwiftUI
import UIKit

extension ChatDetailView {
    @ViewBuilder
    func formattedTextBlock(_ raw: String) -> some View {
        let lines = raw.components(separatedBy: "\n")
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    Spacer().frame(height: 2)
                } else if trimmed.hasPrefix("### ") {
                    inlineMarkdownText(String(trimmed.dropFirst(4)))
                        .font(.subheadline.weight(.bold))
                } else if trimmed.hasPrefix("## ") {
                    inlineMarkdownText(String(trimmed.dropFirst(3)))
                        .font(.headline.weight(.bold))
                } else if trimmed.hasPrefix("# ") {
                    inlineMarkdownText(String(trimmed.dropFirst(2)))
                        .font(.title3.weight(.bold))
                } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                    HStack(alignment: .top, spacing: 6) {
                        Text("•")
                            .font(.body.weight(.bold))
                            .foregroundStyle(.secondary)
                        inlineMarkdownText(String(trimmed.dropFirst(2)))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    inlineMarkdownText(trimmed)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    func inlineMarkdownText(_ text: String) -> some View {
        if let attr = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            Text(attr)
                .textSelection(.enabled)
        } else {
            Text(text)
                .textSelection(.enabled)
        }
    }

    func markdownTableCard(rows: [[String]]) -> some View {
        ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                    HStack(spacing: 0) {
                        Button {
                            UIPasteboard.general.string = row.joined(separator: "\t")
                            session.statusBanner = "تم نسخ الصف"
                        } label: {
                            Image(systemName: "doc.on.doc").frame(width: 44, height: 44)
                        }.accessibilityLabel("نسخ الصف")
                        ForEach(Array(row.enumerated()), id: \.offset) { colIdx, cell in
                            inlineMarkdownText(cell)
                                .font(rowIdx == 0 ? .caption.weight(.bold) : .caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .frame(minWidth: 88, alignment: .leading)
                            if colIdx < row.count - 1 {
                                Divider()
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .background(rowIdx == 0 ? Color(.tertiarySystemBackground) : Color.clear)
                    if rowIdx < rows.count - 1 {
                        Divider()
                    }
                }
            }
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.primary.opacity(0.12)))
        }
    }

    func codeBlockCard(code: String, language: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text((language?.isEmpty == false ? language! : "Code").uppercased())
                    .font(.caption2.monospaced().weight(.bold))
                    .foregroundStyle(.cyan)
                Spacer()
                Button {
                    UIPasteboard.general.string = code
                    session.statusBanner = "تم نسخ الكود!"
                } label: {
                    Label("نسخ", systemImage: "doc.on.doc")
                        .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
            }
            ScrollView(.horizontal, showsIndicators: true) {
                Text(verbatim: code)
                    .font(.subheadline.monospaced())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .padding(12)
        .background(Color(white: 0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    struct MessageSegment: Identifiable {
        enum Kind {
            case text
            case code
            case table
        }
        let id: Int
        let kind: Kind
        let language: String?
        let text: String
        var rows: [[String]] = []
    }

    static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|"), trimmed.contains("-") else { return false }
        let allowed = CharacterSet(charactersIn: "|-: ")
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func splitTableRow(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func parseMessageSegments(_ text: String) -> [MessageSegment] {
        var segments: [MessageSegment] = []
        let lines = text.components(separatedBy: "\n")
        var buffer: [String] = []
        var inCode = false
        var fenceLen = 0
        var codeLang: String? = nil
        var nextID = 0

        func flushTextOrCode() {
            guard !buffer.isEmpty else { return }
            let joined = buffer.joined(separator: "\n")
            segments.append(
                MessageSegment(id: nextID, kind: inCode ? .code : .text, language: inCode ? codeLang : nil, text: joined)
            )
            nextID += 1
            buffer.removeAll(keepingCapacity: true)
        }

        var idx = 0
        while idx < lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let ticks = trimmed.prefix(while: { $0 == "`" }).count
            if ticks >= 3 {
                if !inCode {
                    flushTextOrCode()
                    inCode = true
                    fenceLen = ticks
                    let lang = trimmed.dropFirst(ticks).trimmingCharacters(in: .whitespaces)
                    codeLang = lang.isEmpty ? nil : String(lang.prefix(16))
                    idx += 1
                    continue
                } else if ticks >= fenceLen && trimmed.dropFirst(ticks).trimmingCharacters(in: .whitespaces).isEmpty {
                    flushTextOrCode()
                    inCode = false
                    fenceLen = 0
                    codeLang = nil
                    idx += 1
                    continue
                }
            }
            if !inCode,
               trimmed.contains("|"),
               idx + 1 < lines.count,
               isTableSeparator(lines[idx + 1]) {
                flushTextOrCode()
                var rows: [[String]] = [splitTableRow(line)]
                idx += 2
                while idx < lines.count {
                    let rowLine = lines[idx].trimmingCharacters(in: .whitespaces)
                    if rowLine.isEmpty || !rowLine.contains("|") { break }
                    rows.append(splitTableRow(rowLine))
                    idx += 1
                }
                segments.append(MessageSegment(id: nextID, kind: .table, language: nil, text: "", rows: rows))
                nextID += 1
                continue
            }
            buffer.append(line)
            idx += 1
        }
        flushTextOrCode()
        return segments
    }

    static func splitThinking(_ raw: String) -> (thinking: String?, answer: String) {
        var remaining = raw
        var thoughts: [String] = []
        var answerParts: [String] = []

        while let startRange = remaining.range(of: "<think>") {
            let before = String(remaining[..<startRange.lowerBound])
            if !before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                answerParts.append(before.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            if let endRange = remaining.range(of: "</think>", range: startRange.upperBound..<remaining.endIndex) {
                let th = String(remaining[startRange.upperBound..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !th.isEmpty { thoughts.append(th) }
                remaining = String(remaining[endRange.upperBound...])
            } else {
                let th = String(remaining[startRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !th.isEmpty { thoughts.append(th) }
                remaining = ""
                break
            }
        }
        if !remaining.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            answerParts.append(remaining.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (
            thoughts.isEmpty ? nil : thoughts.joined(separator: "\n\n"),
            answerParts.joined(separator: "\n\n")
        )
    }
}
