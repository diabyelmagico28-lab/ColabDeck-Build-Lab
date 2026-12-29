// macOS: swiftc ios/ColabDeck/Services/TubeClient.swift ios/Tests/TubeReportChecks.swift -o /tmp/tube-check && /tmp/tube-check
import Foundation

@main
struct TubeReportChecks {
    static func main() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func sample(_ id: Int, _ views: Int, _ age: Double = 24) -> TubeVideo {
            TubeVideo(id: String(id), title: "Sample \(id)", channel: "Example",
                      date: now.addingTimeInterval(-age * 3600), views: views,
                      tags: ["Example", "example", "unique-\(id)"])
        }
        let videos = [sample(1, 1200), sample(2, 600), sample(3, 240), sample(4, 480),
                      sample(5, 720), sample(6, 9999, 0.5)]
        func make(_ rows: [TubeVideo], channel: Bool = true) -> TubeReport {
            TubeReport(videos: rows, source: "fixture", channel: channel, now: now)
        }
        let report = make(videos)
        precondition(report.baseline == 25)
        precondition(report.videos.first?.id == "1")
        precondition(report.videos.last?.id == "6")
        precondition(report.keywords == ["example"])
        precondition(report.draft(task: "test").contains("watch?v=1"))
        precondition(make(videos, channel: false).baseline == nil)
        precondition(make(Array(videos.dropFirst())).baseline == nil)
        precondition(make(videos + [sample(7, 960)]).baseline == 27.5)
        precondition(make((1...5).map { sample($0, 0) }).baseline == nil)
        precondition(make([]).keywords.isEmpty)
        let saved = TubeBaseline(report: report)
        let later = now.addingTimeInterval(7200)
        let change = saved.change(for: sample(1, 1500), at: later)
        precondition(change?.delta == 300 && change?.rate == 150)
        precondition(saved.change(for: sample(1, 1200), at: later)?.rate == 0)
        precondition(saved.change(for: sample(1, 1199), at: later) == nil)
        precondition(saved.change(for: sample(99, 2000), at: later) == nil)
        precondition(saved.change(for: sample(1, 1500), at: now.addingTimeInterval(3599)) == nil)
        precondition(saved.change(for: sample(1, 1500), at: now.addingTimeInterval(31 * 86400)) == nil)
        print("TubeReport checks passed")
    }
}
