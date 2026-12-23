// Draws the app icon. Run from the project folder:
//   swiftc -o build/make_icon scripts/make_icon.swift && build/make_icon
// Writes Resources/AppIcon.icns and docs/img/icon.png.
import AppKit

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

/// Designed on a 1024 point canvas with the margins of Apple's icon grid.
func draw(_ c: CGContext, small: Bool) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    func gradient(_ a: CGColor, _ b: CGColor, from: CGPoint, to: CGPoint) {
        c.drawLinearGradient(CGGradient(colorsSpace: space, colors: [a, b] as CFArray, locations: nil)!, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    let plate = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, 0.35))
    c.addPath(plate); c.setFillColor(color(0x15171F)); c.fillPath()
    c.restoreGState()

    c.saveGState()
    c.addPath(plate); c.clip()
    gradient(color(0x343B52), color(0x12141B), from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))
    c.addPath(plate); c.setStrokeColor(color(0xFFFFFF, 0.14)); c.setLineWidth(8); c.strokePath()
    c.restoreGState()

    // The bolt, with corners rounded by a stroke of its own color.
    let bolt = CGMutablePath()
    bolt.addLines(between: [(560, 800), (300, 478), (462, 478), (400, 236), (676, 578), (506, 578)].map { CGPoint(x: $0.0, y: $0.1) })
    bolt.closeSubpath()
    let shape = bolt.union(bolt.copy(strokingWithWidth: 34, lineCap: .round, lineJoin: .round, miterLimit: 10))
    c.saveGState()
    if !small { c.setShadow(offset: .zero, blur: 70, color: color(0xFFB62E, 0.45)) }
    c.addPath(shape); c.setFillColor(color(0xFFC24A)); c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(shape); c.clip()
    gradient(color(0xFFE08A), color(0xFFA51F), from: CGPoint(x: 512, y: 817), to: CGPoint(x: 512, y: 219))
    c.restoreGState()

    // The terminal cursor.
    c.addPath(CGPath(roundedRect: CGRect(x: 560, y: 219, width: small ? 190 : 176, height: small ? 64 : 50), cornerWidth: 14, cornerHeight: 14, transform: nil))
    c.setFillColor(color(0xE8ECF5)); c.fillPath()
}

func png(_ pixels: Int) -> Data {
    let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    c.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    draw(c, small: pixels <= 64)
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let set = FileManager.default.temporaryDirectory.appendingPathComponent("Bolt-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: set) }
for size in [16, 32, 128, 256, 512] {
    try png(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try png(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
try png(256).write(to: root.appendingPathComponent("docs/img/icon.png"))
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try tool.run(); tool.waitUntilExit()
guard tool.terminationStatus == 0 else { fatalError("iconutil failed") }
print("Resources/AppIcon.icns, docs/img/icon.png")
