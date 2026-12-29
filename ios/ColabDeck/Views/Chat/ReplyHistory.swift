import SwiftUI

struct ReplyHistory: View {
    let versions: [ReplySnapshot]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(versions.reversed()) { item in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(item.partial ? "رد غير مكتمل" : "إصدار سابق").font(.headline)
                        Text(item.date, format: .dateTime.day().month().hour().minute())
                            .font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: item.text).textSelection(.enabled)
                        ShareLink(item: item.text)
                    }.padding(.vertical, 8)
                }
            }
            .navigationTitle("سجل الردود")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("تم") { dismiss() } }
        }
    }
}
