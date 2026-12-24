// 앱 아이콘: 소리 막대(왼쪽)가 글줄(오른쪽)이 되는 그림. 사용: swift make_icon.swift out.png
import AppKit
let S = 1024.0
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> NSColor { NSColor(deviceRed: r, green: g, blue: b, alpha: a) }
let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
NSGradient(colors: [rgb(0.15, 0.16, 0.21), rgb(0.045, 0.047, 0.065)])!.draw(in: plate, angle: -90)
rgb(1, 1, 1, 0.10).setStroke(); plate.lineWidth = 4; plate.stroke()
func bar(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: min(w, h) / 2, yRadius: min(w, h) / 2)
}
// 소리 막대
for (i, h) in [170.0, 400, 260].enumerated() {
    let p = bar(246 + Double(i) * 92, 512 - h / 2, 52, h)
    NSGradient(colors: [rgb(0.45, 0.68, 1.0), rgb(0.20, 0.42, 0.97)])!.draw(in: p, angle: -90)
}
// 글줄
for (i, w) in [250.0, 190, 226].enumerated() {
    rgb(1, 1, 1, [0.95, 0.72, 0.5][i]).setFill()
    bar(534, 512 + 110 - Double(i) * 110 - 26, w, 52).fill()
}
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
