import XCTest
import UIKit
@testable import FunStreak

/// Build B (docs/DUAL_CAMERA_POST_PLAN.md): the dual photo is one 3:4 image with the selfie top-left; the card's sub-line;
/// the poster's own streak on the chip.
final class FeedRestyleTests: XCTestCase {
    private func solid(_ color: UIColor, _ size: CGSize) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { ctx in color.setFill(); ctx.fill(CGRect(origin: .zero, size: size)) }
    }

    private func pixel(_ image: UIImage, _ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        let cg = image.cgImage!
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: -x, y: -(cg.height - 1 - y), width: cg.width, height: cg.height))
        return (px[0], px[1], px[2])
    }

    func testDualPhotoIsOnePortraitImageWithTheSelfieTopLeft() {
        let back = solid(.blue, CGSize(width: 4000, height: 3000))           // a landscape back photo: centre-cropped to 3:4
        let selfie = solid(.red, CGSize(width: 900, height: 1200))
        let out = DualPhotoCompositor.compose(back: back, selfie: selfie)
        XCTAssertEqual(out.cgImage?.width, 1200); XCTAssertEqual(out.cgImage?.height, 1600)
        let inset = DualPhotoCompositor.insetRect(in: DualPhotoCompositor.size)
        XCTAssertEqual(inset.width, 360, accuracy: 0.5); XCTAssertEqual(inset.height, 480, accuracy: 0.5)
        let inSelfie = pixel(out, Int(inset.midX), Int(inset.midY))
        XCTAssertGreaterThan(inSelfie.r, 200, "the selfie is inside the inset"); XCTAssertLessThan(inSelfie.b, 60)
        let inBack = pixel(out, 1000, 1400)
        XCTAssertGreaterThan(inBack.b, 200, "the back photo everywhere else"); XCTAssertLessThan(inBack.r, 60)
        let alone = DualPhotoCompositor.compose(back: back, selfie: nil)
        XCTAssertGreaterThan(pixel(alone, Int(inset.midX), Int(inset.midY)).b, 200, "no selfie: the back photo only")
    }

    func testTheComposedPhotoFitsThePostLimit() throws {
        // A busy image (noise) is the worst case for the 150 KB cap.
        let noise = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 1600)).image { ctx in
            for y in stride(from: 0, to: 1600, by: 8) { for x in stride(from: 0, to: 1200, by: 8) {
                UIColor(hue: CGFloat((x * 7 + y * 13) % 360) / 360, saturation: 0.8, brightness: 0.8, alpha: 1).setFill()
                ctx.fill(CGRect(x: x, y: y, width: 8, height: 8))
            } }
        }
        let out = DualPhotoCompositor.compose(back: noise, selfie: noise)
        let prepared = try PhotoPrep.prepare(try XCTUnwrap(out.jpegData(compressionQuality: 0.95)))
        XCTAssertLessThanOrEqual(prepared.photo.count, PhotoPrep.maxBytes)
    }

    func testSublineHasTimeAndGroup() {
        let s = SharedStreak(id: UUID(), goal: SharedStreakGoal(name: "Sleep Early", emoji: "🌙", schedule: .daily, startDay: LocalDay(year: 2026, month: 12, day: 1),
                                                                firstWeekday: 2), members: [], createdDay: LocalDay(year: 2026, month: 12, day: 1))
        let item = FeedItem(id: "x", kind: .checkin, streakID: s.id, userID: "_mia", name: "Mia", day: LocalDay(year: 2026, month: 12, day: 8), n: 0,
                            unit: .day, isMe: false)
        XCTAssertEqual(FeedText.subline(item, time: "9:41 AM", streak: s), "9:41 AM · 🌙 Sleep Early")
        XCTAssertEqual(FeedText.subline(item, time: nil, streak: s), "🌙 Sleep Early")
    }

    /// The selfie is mirrored like the front preview: left becomes right.
    func testTheSelfieIsMirrored() {
        let img = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100)).image { ctx in
            UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 50, height: 100))
            UIColor.blue.setFill(); ctx.fill(CGRect(x: 50, y: 0, width: 50, height: 100))
        }
        let m = DualPhotoCompositor.mirrored(img)
        XCTAssertGreaterThan(pixel(m, 10, 50).b, 200, "left is now blue")
        XCTAssertGreaterThan(pixel(m, 90, 50).r, 200, "right is now red")
    }
}
