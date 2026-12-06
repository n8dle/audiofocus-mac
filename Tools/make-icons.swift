// Renders the app and extension icons: two dancers (our own drawing, in the pose of the
// status-bar symbol, which SF Symbols' license doesn't allow in icons) in white on black. Usage: swift Tools/make-icons.swift  (writes Resources/AppIcon.icns
// and Extension/icons/*.png)
import AppKit

/// The dancers on a 100×100 grid (y down): heads, then stroked limbs.
let heads: [CGPoint] = [CGPoint(x: 31, y: 21), CGPoint(x: 70, y: 20)]
let limbs: [[CGPoint]] = [
    [(29, 34), (30, 55)], [(29, 35), (14, 35), (15, 19)], [(31, 36), (40, 41), (50, 42)],
    [(30, 55), (35, 68), (30, 85)], [(31, 55), (52, 84)],
    [(69, 34), (73, 55)], [(71, 35), (87, 39), (88, 23)], [(68, 36), (59, 42), (50, 42)],
    [(72, 55), (59, 57), (58, 71)], [(74, 56), (68, 69), (76, 86)],
].map { $0.map { CGPoint(x: $0.0, y: $0.1) } }

/// Draws the dancers in white, their 100-unit grid scaled to `side` and centred on `center`.
func drawDancers(_ cg: CGContext, center: CGPoint, side: CGFloat) {
    cg.saveGState()
    cg.translateBy(x: center.x - side / 2, y: center.y + side / 2)
    cg.scaleBy(x: side / 100, y: -side / 100)
    cg.setFillColor(.white)
    cg.setStrokeColor(.white)
    for h in heads { cg.fillEllipse(in: CGRect(x: h.x - 7.5, y: h.y - 7.5, width: 15, height: 15)) }
    cg.setLineWidth(7)
    cg.setLineCap(.round)
    cg.setLineJoin(.round)
    for l in limbs { cg.addLines(between: l); cg.strokePath() }
    cg.restoreGState()
}

func render(size: Int, inset: CGFloat, radius: CGFloat, symbolScale: CGFloat, alpha: CGFloat = 1) -> Data {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let box = NSRect(x: 0, y: 0, width: s, height: s).insetBy(dx: s * inset, dy: s * inset)
    NSGraphicsContext.current!.cgContext.setAlpha(alpha)
    NSGraphicsContext.current!.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
    NSColor.black.setFill()
    NSBezierPath(roundedRect: box, xRadius: box.width * radius, yRadius: box.width * radius).fill()

    drawDancers(NSGraphicsContext.current!.cgContext, center: CGPoint(x: box.midX, y: box.midY), side: box.width * symbolScale)
    NSGraphicsContext.current!.cgContext.endTransparencyLayer()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
// App icon: macOS grid (824 px squircle-ish square in a 1024 canvas).
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try render(size: base * scale, inset: 100.0 / 1024, radius: 0.225, symbolScale: 0.78)
            .write(to: iconset.appendingPathComponent(name))
    }
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try p.run(); p.waitUntilExit()

// Extension icon: fills its square (about:addons, extensions menu, toolbar).
// The "-off" toolbar variants are dimmed for when the extension's switch is off.
for size in [16, 32, 48, 96] {
    try render(size: size, inset: 0, radius: 0.2, symbolScale: size <= 32 ? 1.0 : 0.9)
        .write(to: URL(fileURLWithPath: "Extension/icons/icon-\(size).png"))
}
for size in [16, 32] {
    try render(size: size, inset: 0, radius: 0.2, symbolScale: 1.0, alpha: 0.4)
        .write(to: URL(fileURLWithPath: "Extension/icons/icon-off-\(size).png"))
}
print("icons written")
