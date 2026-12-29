import UIKit

extension UIImage {
    /// Downscale oversized iPhone photos and normalize EXIF orientation before base64 upload.
    func resizedForUpload(maxDimension: CGFloat = 1280, compressionQuality: CGFloat = 0.80) -> Data? {
        let longest = max(size.width, size.height)
        guard longest > 0 else { return jpegData(compressionQuality: compressionQuality) }
        if longest <= maxDimension && imageOrientation == .up {
            return jpegData(compressionQuality: compressionQuality)
        }
        let scale = longest > maxDimension ? (maxDimension / longest) : 1.0
        let newSize = CGSize(
            width: max(1, (size.width * scale).rounded()),
            height: max(1, (size.height * scale).rounded())
        )
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        let normalized = renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: newSize))
        }
        return normalized.jpegData(compressionQuality: compressionQuality)
    }
}
