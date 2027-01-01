import CoreGraphics

/// How the two cameras share the video frame. Coordinates are top-left based.
struct SceneLayout: Equatable {
    enum Mode { case pictureInPicture, split }

    var mode: Mode = .pictureInPicture
    var backIsMain = true
    /// Centre of the small picture, as a fraction of the frame.
    var insetCenter = CGPoint(x: 0.8, y: 0.17)

    static let insetScale: CGFloat = 0.32
    static let margin: CGFloat = 0.03

    func mainRect(in size: CGSize) -> CGRect {
        switch mode {
        case .pictureInPicture: return CGRect(origin: .zero, size: size)
        case .split: return CGRect(x: 0, y: 0, width: size.width, height: size.height / 2)
        }
    }

    func insetRect(in size: CGSize) -> CGRect {
        guard mode == .pictureInPicture else {
            return CGRect(x: 0, y: size.height / 2, width: size.width, height: size.height / 2)
        }
        let w = size.width * Self.insetScale
        let h = size.height * Self.insetScale
        let m = size.width * Self.margin
        let x = min(max(insetCenter.x * size.width - w / 2, m), size.width - w - m)
        let y = min(max(insetCenter.y * size.height - h / 2, m), size.height - h - m)
        return CGRect(x: x, y: y, width: w, height: h).integral
    }
}
