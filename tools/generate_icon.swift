// Draws the 1024x1024 app icon (orange gradient, flame). No alpha channel, as App Store Connect requires.
// Run: swift tools/generate_icon.swift FunStreak/Assets.xcassets/AppIcon.appiconset/icon-1024.png
import AppKit

let size = 1024
let out = CommandLine.arguments.dropFirst().first ?? "icon-1024.png"
let space = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let colors = [CGColor(red: 1.0, green: 0.62, blue: 0.20, alpha: 1), CGColor(red: 1.0, green: 0.36, blue: 0.20, alpha: 1)] as CFArray
let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(size)), end: CGPoint(x: CGFloat(size), y: 0), options: [])

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
let flame = "🔥" as NSString
let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 640)]
let box = flame.size(withAttributes: attrs)
flame.draw(at: NSPoint(x: (CGFloat(size) - box.width) / 2, y: (CGFloat(size) - box.height) / 2 - 20), withAttributes: attrs)
NSGraphicsContext.restoreGraphicsState()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
