import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// P9 (docs/PUBLIC_DB_PLAN.md 14.0 #8): a picked or taken image becomes a small photo with no metadata.
/// Decode with ImageIO's thumbnail path (bounded memory, orientation applied), redraw into sRGB, encode with no
/// properties copied: no EXIF, GPS, TIFF, IPTC, maker data, depth or Live Photo parts.
enum PhotoPrep {
    static let maxBytes = 150_000
    static let thumbPixels = 160
    /// A picked source over these is refused before decoding (code review #18).
    static let maxSourceBytes = 30_000_000
    static let maxSourceArea = 40_000_000

    enum PrepError: Error, Equatable { case notAnImage, tooBig }

    struct Prepared: Equatable {
        var photo: Data       // HEIC (or JPEG), <= maxBytes
        var thumb: Data       // JPEG, 160 px long edge
    }

    static func prepare(_ source: Data, allowHEIC: Bool = true) throws -> Prepared {
        guard source.count <= maxSourceBytes else { throw PrepError.tooBig }
        guard let src = CGImageSourceCreateWithData(source as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(src) > 0, let (w, h) = SafeImage.size(src) else { throw PrepError.notAnImage }
        guard w * h <= maxSourceArea else { throw PrepError.tooBig }
        let heic = allowHEIC && canEncode(.heic)
        for edge in [1600, 1280, 1024, 800] {
            guard let image = redraw(src, maxPixels: edge) else { throw PrepError.notAnImage }
            for q in [0.8, 0.7, 0.6, 0.5, 0.4] {
                guard let data = encode(image, type: heic ? .heic : .jpeg, quality: q) else { continue }
                if data.count <= maxBytes {
                    guard let small = redraw(src, maxPixels: thumbPixels), let thumb = encode(small, type: .jpeg, quality: 0.7) else {
                        throw PrepError.notAnImage
                    }
                    return Prepared(photo: data, thumb: thumb)
                }
            }
        }
        throw PrepError.tooBig
    }

    static func canEncode(_ type: UTType) -> Bool {
        let types = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        return types.contains(type.identifier)
    }

    /// A bounded decode with the orientation applied, then drawn again into a plain sRGB bitmap (no alpha), so nothing
    /// of the source but the pixels survives.
    static func redraw(_ src: CGImageSource, maxPixels: Int) -> CGImage? {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: decoded.width, height: decoded.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(decoded, in: CGRect(x: 0, y: 0, width: decoded.width, height: decoded.height))
        return ctx.makeImage()
    }

    /// Only the quality key goes in: no metadata dictionary at all.
    static func encode(_ image: CGImage, type: UTType, quality: Double) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}

/// Decoding another person's image bytes safely (code review #3): only JPEG or HEIC, the declared size checked
/// before any pixel is decoded, and a bounded decode.
enum SafeImage {
    static let allowedTypes: Set<String> = [UTType.jpeg.identifier, UTType.heic.identifier]

    static func size(_ src: CGImageSource) -> (Int, Int)? {
        guard let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        return (w, h)
    }

    static func isSafe(_ data: Data, maxSide: Int, maxArea: Int) -> Bool {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(src) as String?, allowedTypes.contains(type),
              CGImageSourceGetCount(src) == 1, let (w, h) = size(src) else { return false }
        return w <= maxSide && h <= maxSide && w * h <= maxArea
    }

    static func decode(_ data: Data, maxSide: Int, maxArea: Int, displayPixels: Int) -> CGImage? {
        guard isSafe(data, maxSide: maxSide, maxArea: maxArea),
              let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: displayPixels]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}
