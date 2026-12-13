// Draws the app icon. Run from `apple/`:  swift Tools/make-icon.swift
// Writes every size the asset catalog needs into Sula/Assets.xcassets/AppIcon.appiconset.
import AppKit
import CoreGraphics

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a])!
}
func gradient(_ colors: [CGColor], _ stops: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: stops)!
}
func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func draw(_ g: CGContext) {
    // Plate: the standard macOS icon shape, 824 pt on a 1024 pt canvas.
    let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
    let platePath = rounded(plate, 186)
    g.saveGState()
    g.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0, 0, 0, 0.45))
    g.addPath(platePath)
    g.setFillColor(rgb(0.09, 0.06, 0.04))
    g.fillPath()
    g.restoreGState()

    g.saveGState()
    g.addPath(platePath)
    g.clip()
    g.drawLinearGradient(
        gradient([rgb(0.36, 0.21, 0.12), rgb(0.17, 0.10, 0.06), rgb(0.07, 0.05, 0.035)], [0, 0.55, 1]),
        start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // Warm light from the top left, and a rust glow low on the right.
    g.drawRadialGradient(
        gradient([rgb(0.89, 0.52, 0.27, 0.55), rgb(0.89, 0.52, 0.27, 0)], [0, 1]),
        startCenter: CGPoint(x: 300, y: 860), startRadius: 0, endCenter: CGPoint(x: 300, y: 860), endRadius: 560, options: [])
    g.drawRadialGradient(
        gradient([rgb(0.72, 0.30, 0.20, 0.40), rgb(0.72, 0.30, 0.20, 0)], [0, 1]),
        startCenter: CGPoint(x: 860, y: 200), startRadius: 0, endCenter: CGPoint(x: 860, y: 200), endRadius: 480, options: [])
    g.restoreGState()

    // Rim light on the plate.
    g.saveGState()
    g.addPath(rounded(plate.insetBy(dx: 2, dy: 2), 184))
    g.replacePathWithStrokedPath()
    g.clip()
    g.drawLinearGradient(
        gradient([rgb(1, 1, 1, 0.38), rgb(1, 1, 1, 0.04)], [0, 1]),
        start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 500), options: [])
    g.restoreGState()
    g.setLineWidth(4)

    // Folder back, with its tab.
    let back = CGMutablePath()
    back.addPath(rounded(CGRect(x: 236, y: 330, width: 552, height: 360), 54))
    back.addPath(rounded(CGRect(x: 236, y: 610, width: 210, height: 124), 46))
    g.saveGState()
    g.setShadow(offset: CGSize(width: 0, height: -18), blur: 40, color: rgb(0, 0, 0, 0.5))
    g.addPath(back)
    g.setFillColor(rgb(0.50, 0.27, 0.14))
    g.fillPath()
    g.restoreGState()
    g.saveGState()
    g.addPath(back)
    g.clip()
    g.drawLinearGradient(
        gradient([rgb(0.66, 0.37, 0.19), rgb(0.40, 0.21, 0.11)], [0, 1]),
        start: CGPoint(x: 512, y: 740), end: CGPoint(x: 512, y: 330), options: [])
    g.restoreGState()

    // Two posters peeking out of the folder.
    func poster(_ rect: CGRect, angle: CGFloat, top: CGColor, bottom: CGColor) {
        g.saveGState()
        g.translateBy(x: rect.midX, y: rect.midY)
        g.rotate(by: angle * .pi / 180)
        let local = CGRect(x: -rect.width / 2, y: -rect.height / 2, width: rect.width, height: rect.height)
        g.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: rgb(0, 0, 0, 0.35))
        g.addPath(rounded(local, 30))
        g.setFillColor(bottom)
        g.fillPath()
        g.setShadow(offset: .zero, blur: 0, color: nil)
        g.addPath(rounded(local, 30))
        g.clip()
        g.drawLinearGradient(
            gradient([top, bottom], [0, 1]), start: CGPoint(x: 0, y: local.maxY), end: CGPoint(x: 0, y: local.minY), options: [])
        g.restoreGState()
    }
    poster(CGRect(x: 566, y: 430, width: 190, height: 280), angle: -9, top: rgb(0.62, 0.84, 0.92), bottom: rgb(0.36, 0.62, 0.74))
    poster(CGRect(x: 420, y: 440, width: 200, height: 296), angle: 5, top: rgb(1.0, 0.96, 0.88), bottom: rgb(0.93, 0.82, 0.66))

    // Folder front: amber glass.
    let front = CGRect(x: 212, y: 284, width: 600, height: 330)
    let frontPath = rounded(front, 62)
    g.saveGState()
    g.setShadow(offset: CGSize(width: 0, height: 14), blur: 30, color: rgb(0, 0, 0, 0.35))
    g.addPath(frontPath)
    g.setFillColor(rgb(0.89, 0.52, 0.27))
    g.fillPath()
    g.restoreGState()
    g.saveGState()
    g.addPath(frontPath)
    g.clip()
    g.drawLinearGradient(
        gradient([rgb(1.0, 0.80, 0.40), rgb(0.96, 0.62, 0.30), rgb(0.80, 0.42, 0.22)], [0, 0.5, 1]),
        start: CGPoint(x: front.minX, y: front.maxY), end: CGPoint(x: front.maxX, y: front.minY), options: [])
    // Sheen across the top half.
    g.drawLinearGradient(
        gradient([rgb(1, 1, 1, 0.42), rgb(1, 1, 1, 0)], [0, 1]),
        start: CGPoint(x: 512, y: front.maxY), end: CGPoint(x: 512, y: front.midY - 10), options: [])
    g.restoreGState()
    g.saveGState()
    g.addPath(rounded(front.insetBy(dx: 2.5, dy: 2.5), 60))
    g.replacePathWithStrokedPath()
    g.clip()
    g.drawLinearGradient(
        gradient([rgb(1, 1, 1, 0.85), rgb(1, 1, 1, 0.10)], [0, 1]),
        start: CGPoint(x: 512, y: front.maxY), end: CGPoint(x: 512, y: front.minY), options: [])
    g.restoreGState()

    // A play mark pressed into the front: this folder holds film.
    let mark = CGMutablePath()
    let c = CGPoint(x: 522, y: 440)
    mark.move(to: CGPoint(x: c.x - 44, y: c.y + 62))
    mark.addLine(to: CGPoint(x: c.x + 64, y: c.y))
    mark.addLine(to: CGPoint(x: c.x - 44, y: c.y - 62))
    mark.closeSubpath()
    g.saveGState()
    g.setLineJoin(.round)
    g.setLineWidth(34)
    g.setAlpha(0.85)
    g.beginTransparencyLayer(auxiliaryInfo: nil)
    g.setStrokeColor(rgb(0.36, 0.17, 0.07))
    g.setFillColor(rgb(0.36, 0.17, 0.07))
    g.addPath(mark)
    g.drawPath(using: .fillStroke)
    g.endTransparencyLayer()
    g.restoreGState()
}

func render(_ pixels: Int) -> Data {
    let g = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    g.interpolationQuality = .high
    g.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    draw(g)
    return NSBitmapImageRep(cgImage: g.makeImage()!).representation(using: .png, properties: [:])!
}

let folder = URL(fileURLWithPath: "Sula/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
var images: [String] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)@\(scale)x.png"
        try render(points * scale).write(to: folder.appendingPathComponent(name))
        images.append(#"{"filename":"\#(name)","idiom":"mac","scale":"\#(scale)x","size":"\#(points)x\#(points)"}"#)
    }
}
try #"{"images":[\#(images.joined(separator: ","))],"info":{"author":"xcode","version":1}}"#
    .write(to: folder.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
try #"{"info":{"author":"xcode","version":1}}"#
    .write(to: folder.deletingLastPathComponent().appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print("wrote \(images.count) images")
