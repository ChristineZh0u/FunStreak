import UIKit

/// A dual photo is ONE image (docs/DUAL_CAMERA_POST_PLAN.md D1): the back photo fills a 3:4 portrait frame and the selfie sits
/// top-left as a small rounded inset with a cream border. Nothing else is drawn (no filters, no effects). The result then goes
/// through `PhotoPrep` like any photo (metadata stripped, at most 150 KB).
enum DualPhotoCompositor {
    /// The output frame: 3:4 portrait, sized for PhotoPrep's 1600 px long edge.
    static let size = CGSize(width: 1200, height: 1600)
    /// The inset: 30% of the width, 3:4, 4% margin, rounded, with a 1% border.
    static let insetWidthShare: CGFloat = 0.30
    static let marginShare: CGFloat = 0.04

    static func insetRect(in size: CGSize) -> CGRect {
        let w = size.width * insetWidthShare
        let m = size.width * marginShare
        return CGRect(x: m, y: m, width: w, height: w * 4 / 3)
    }

    /// `back` and `selfie` are drawn aspect-filled (centre crop) into their frames. A nil selfie gives the back photo alone.
    static func compose(back: UIImage, selfie: UIImage?, size: CGSize = size) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            draw(back, filling: CGRect(origin: .zero, size: size))
            guard let selfie else { return }
            let r = insetRect(in: size)
            let radius = r.width * 0.12
            let border = max(4, size.width * 0.01)
            let outer = UIBezierPath(roundedRect: r.insetBy(dx: -border, dy: -border), cornerRadius: radius + border)
            UIColor(red: 0.99, green: 0.96, blue: 0.90, alpha: 1).setFill()
            outer.fill()
            ctx.cgContext.saveGState()
            UIBezierPath(roundedRect: r, cornerRadius: radius).addClip()
            draw(selfie, filling: r)
            ctx.cgContext.restoreGState()
        }
    }

    /// Centre crop to fill `rect`.
    private static func draw(_ image: UIImage, filling rect: CGRect) {
        let s = image.size
        guard s.width > 0, s.height > 0 else { return }
        let scale = max(rect.width / s.width, rect.height / s.height)
        let w = s.width * scale, h = s.height * scale
        image.draw(in: CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h))
    }
}
