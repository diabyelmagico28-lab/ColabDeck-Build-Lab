import AVKit
import ImageIO
import Photos
import SwiftUI
import UIKit

struct VideoPlayerCard: View {
    let title: String
    let subtitle: String
    let fileURL: URL
    var autoPlay: Bool = false
    var onDelete: (() -> Void)? = nil

    @State private var player: AVPlayer?
    @State private var endObserver: NSObjectProtocol?
    @State private var isSaving = false
    @State private var saveStatus: String?
    @State private var measuredAspect: CGFloat = 16.0 / 9.0

    private var isVideoMP4: Bool {
        fileURL.pathExtension.lowercased() == "mp4"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text(fileURL.pathExtension.uppercased())
                    .font(.caption2.monospaced().weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.cyan.opacity(0.18), in: Capsule())
                    .foregroundStyle(.cyan)
                if let onDelete = onDelete {
                    Button(role: .destructive, action: onDelete) {
                        Image(systemName: "trash")
                            .font(.subheadline)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.red)
                    .accessibilityLabel("حذف الفيديو")
                }
            }

            if isVideoMP4 {
                VideoPlayer(player: player)
                    .aspectRatio(measuredAspect, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .onAppear {
                        loadPlayer(url: fileURL)
                    }
                    .onChange(of: fileURL) { _, newURL in
                        loadPlayer(url: newURL)
                    }
                    .onDisappear {
                        teardownPlayer()
                    }
            } else {
                AnimatedGIFView(fileURL: fileURL)
                    .aspectRatio(measuredAspect, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }

            HStack(spacing: 10) {
                Button {
                    saveToPhotos()
                } label: {
                    if isSaving {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                    } else {
                        Label("حفظ في الصور", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSaving)

                ShareLink(item: fileURL) {
                    Label("مشاركة", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
            }

            if let saveStatus = saveStatus {
                Text(saveStatus)
                    .font(.caption)
                    .foregroundStyle(saveStatus.contains("تم") ? .green : .red)
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .task(id: fileURL) {
            await probeAspectRatio(url: fileURL)
        }
    }

    private func probeAspectRatio(url: URL) async {
        guard isVideoMP4 else {
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
               let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
               let h = props[kCGImagePropertyPixelHeight] as? CGFloat,
               h > 0 {
                measuredAspect = max(0.4, min(3.0, w / h))
            }
            return
        }
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .video),
              let track = tracks.first,
              let size = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform) else { return }
        let transformed = size.applying(transform)
        let w = abs(transformed.width)
        let h = abs(transformed.height)
        if w > 0 && h > 0 {
            measuredAspect = max(0.4, min(3.0, w / h))
        }
    }

    private func loadPlayer(url: URL) {
        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
            endObserver = nil
        }
        let item = AVPlayerItem(url: url)
        let targetPlayer: AVPlayer
        if let existing = player {
            existing.replaceCurrentItem(with: item)
            targetPlayer = existing
        } else {
            let p = AVPlayer(playerItem: item)
            player = p
            targetPlayer = p
        }
        if let currentItem = targetPlayer.currentItem {
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: currentItem,
                queue: .main
            ) { _ in
                targetPlayer.seek(to: .zero)
                targetPlayer.play()
            }
        }
        if autoPlay {
            targetPlayer.play()
        }
    }

    private func teardownPlayer() {
        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
            endObserver = nil
        }
        player?.pause()
        if !autoPlay {
            player = nil
        }
    }

    private func saveToPhotos() {
        guard !isSaving else { return }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            saveStatus = "الملف غير موجود على الجهاز."
            return
        }
        isSaving = true
        saveStatus = nil
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    isSaving = false
                    saveStatus = "يرجى السماح بالوصول لمكتبة الصور من الإعدادات."
                }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                if self.isVideoMP4 {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: self.fileURL)
                } else {
                    PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: self.fileURL)
                }
            }) { success, error in
                DispatchQueue.main.async {
                    isSaving = false
                    if success {
                        saveStatus = "تم حفظ المقطع في صور الآيفون بنجاح."
                    } else {
                        saveStatus = "فشل الحفظ: \(error?.localizedDescription ?? "خطأ غير معروف")"
                    }
                }
            }
        }
    }
}

private struct AnimatedGIFView: UIViewRepresentable {
    let fileURL: URL

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.clipsToBounds = true
        view.backgroundColor = UIColor.secondarySystemBackground
        context.coordinator.loadIfNeeded(url: fileURL, into: view)
        return view
    }

    func updateUIView(_ uiView: UIImageView, context: Context) {
        context.coordinator.loadIfNeeded(url: fileURL, into: uiView)
    }

    static func dismantleUIView(_ uiView: UIImageView, coordinator: Coordinator) {
        coordinator.decodeTask?.cancel()
        coordinator.decodeTask = nil
    }

    final class Coordinator {
        var loadedURL: URL?
        var decodeTask: Task<Void, Never>?

        func loadIfNeeded(url: URL, into view: UIImageView) {
            guard loadedURL != url else { return }
            loadedURL = url
            decodeTask?.cancel()
            decodeTask = Task.detached(priority: .userInitiated) {
                let decoded = Self.decodeGIF(url: url)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    view.image = decoded
                }
            }
        }

        private static func decodeGIF(url: URL) -> UIImage? {
            guard let data = try? Data(contentsOf: url),
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else {
                return nil
            }
            let count = CGImageSourceGetCount(source)
            var frames: [UIImage] = []
            var duration: Double = 0
            for i in 0..<count {
                if Task.isCancelled { return nil }
                guard let cgImg = CGImageSourceCreateImageAtIndex(source, i, nil) else { continue }
                frames.append(UIImage(cgImage: cgImg))
                if let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any],
                   let gifDict = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
                    let delay = (gifDict[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                        ?? (gifDict[kCGImagePropertyGIFDelayTime] as? Double)
                        ?? 0.08
                    duration += max(0.03, delay)
                } else {
                    duration += 0.08
                }
            }
            if frames.count > 1 {
                return UIImage.animatedImage(with: frames, duration: max(0.4, duration))
            }
            return frames.first
        }
    }
}
