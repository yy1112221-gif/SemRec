// 녹화 창을 무는 강아지 그림 만들기: swift draw_dog.swift <출력 폴더>
// 옅은 바탕에 색연필을 슥슥 칠하고 삐뚤한 먹선을 얹는다. 부위별로 3장씩(손그림처럼 선이 살짝 떨리게) 그려 PNG + rig.json 으로 저장.
import AppKit
import CoreText

let S: CGFloat = 1.5            // 1단위 = 1.5픽셀
let W = 330, H = 330            // 단위. 머리 중심이 (165,150)
let OX: CGFloat = 165, OY: CGFloat = 150
let PW = Int(CGFloat(W) * S), PH = Int(CGFloat(H) * S)

struct RNG { var s: UInt64
    mutating func u() -> CGFloat { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return CGFloat(s % 1_000_003) / 1_000_003 }
    mutating func r(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * u() }
    mutating func n() -> CGFloat { (u() + u() + u() - 1.5) / 1.5 } }

typealias P = CGPoint
func rgb(_ h: Int) -> [CGFloat] { [CGFloat(h >> 16 & 255) / 255, CGFloat(h >> 8 & 255) / 255, CGFloat(h & 255) / 255] }
func col(_ c: [CGFloat], _ a: CGFloat) -> CGColor { CGColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: a) }
// 밝은 크림 → 노랑 → 꿀색 → 황토 → 갈색
let ramp = [0xFFFDF4, 0xFFF3D2, 0xFBE2A6, 0xF0C878, 0xDDA654, 0xB97C3A, 0x8A5628].map(rgb)
let sepia = rgb(0x5A3A22)
func fur(_ t: CGFloat) -> [CGFloat] {
    let x = max(0, min(0.9999, t)) * CGFloat(ramp.count - 1); let i = Int(x), f = x - CGFloat(i)
    return (0..<3).map { ramp[i][$0] * (1 - f) + ramp[i + 1][$0] * f }
}

func newCtx() -> CGContext {
    let c = CGContext(data: nil, width: PW, height: PH, bitsPerComponent: 8, bytesPerRow: PW * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.translateBy(x: 0, y: CGFloat(PH)); c.scaleBy(x: S, y: -S); c.translateBy(x: OX, y: OY)
    c.setLineCap(.round); c.setLineJoin(.round); return c
}
// 종이 결: 거친 잡음 두 겹
let grain: [Float] = { var r = RNG(s: 99991); var a = (0..<PW * PH).map { _ in Float(r.u()) }
    var b = a
    for y in 1..<PH - 1 { for x in 1..<PW - 1 { let i = y * PW + x; b[i] = (a[i] * 2 + a[i-1] + a[i+1] + a[i-PW] + a[i+PW]) / 6 } }
    a = b; return a }()
func tooth(_ c: CGContext, _ amount: Float) {
    let d = c.data!.assumingMemoryBound(to: UInt8.self)
    for i in 0..<PW * PH where d[i*4+3] > 0 {
        let g = max(0, min(1, (grain[i] - 0.28) / 0.34))
        let k = 1 - amount * (1 - g)
        for j in 0..<4 { d[i*4+j] = UInt8(Float(d[i*4+j]) * k) }
    }
}

final class Part {
    let base = newCtx(), pencil = newCtx(), line = newCtx(); var g: RNG
    init(_ seed: UInt64) { g = RNG(s: seed &* 7919 &+ 12345); for _ in 0..<5 { _ = g.u() } }
    func hair(_ c: CGContext, _ p: P, _ ang: CGFloat, _ len: CGFloat, _ bend: CGFloat, _ color: CGColor, _ w: CGFloat) {
        let e = P(x: p.x + cos(ang) * len, y: p.y + sin(ang) * len)
        let m = P(x: (p.x + e.x) / 2 - sin(ang) * bend, y: (p.y + e.y) / 2 + cos(ang) * bend)
        c.setStrokeColor(color); c.setLineWidth(w); c.move(to: p); c.addQuadCurve(to: e, control: m); c.strokePath()
    }
    /// 털 칠하기: tone = 밝기(0 밝음~1 어두움), dir = 결 방향
    func coat(_ path: CGPath, n: Int, len: CGFloat, curl: CGFloat, tone: (P) -> CGFloat, dir: (P) -> CGFloat) {
        base.addPath(path); base.setFillColor(col(rgb(0xFFF6E0), 1)); base.fillPath()
        let b = path.boundingBox
        for pass in 0..<4 {
            let cnt = [n / 3, n, n, n / 3][pass]
            for _ in 0..<cnt {
                let p = P(x: g.r(b.minX, b.maxX), y: g.r(b.minY, b.maxY)); guard path.contains(p) else { continue }
                let t = tone(p), a = dir(p) + g.n() * 0.5
                if !path.contains(P(x: p.x + cos(a) * len * 0.8, y: p.y + sin(a) * len * 0.8)) && (pass == 0 || g.u() < 0.95) { continue }
                switch pass {
                case 0: hair(pencil, p, a, len * 1.2, g.n() * curl, col(fur(t * 0.8), 0.4), 5)
                case 1: hair(pencil, p, a, len * g.r(0.6, 1.1), g.n() * curl, col(fur(t + g.n() * 0.16), 0.55), g.r(1.3, 2.4))
                case 2: if g.u() < 0.25 + t { hair(pencil, p, a, len * g.r(0.5, 1), g.n() * curl * 1.3, col(fur(t + 0.13 + g.n() * 0.14), 0.6), g.r(0.8, 1.5)) }
                default: if t < 0.5 { hair(pencil, p, a, len * g.r(0.5, 0.9), g.n() * curl, col(ramp[0], 0.8), g.r(1, 1.8)) }
                }
            }
        }
    }
    /// 복슬한 윤곽: 짧은 털 뭉치 선을 테두리를 따라 두 번
    func tufts(_ path: CGPath, step: CGFloat, len: CGFloat, out: CGFloat, skip: (P) -> Bool = { _ in false }, strength: CGFloat = 0.8) {
        let pts = sample(path, step)
        let c = path.boundingBox, area = signedArea(pts)
        for pass in 0..<2 { for i in 0..<pts.count {
            let p = pts[i], q = pts[(i + 1) % pts.count]; if skip(p) || hypot(q.x - p.x, q.y - p.y) > step * 3 { continue }
            var tan = atan2(q.y - p.y, q.x - p.x); if area < 0 { tan += .pi }
            // 결은 아래로 흐른다
            if sin(tan) < 0 && p.x != c.midX { tan += .pi }
            let outward = atan2(p.y - c.midY, p.x - c.midX)
            var d = outward - tan; while d > .pi { d -= 2 * .pi }; while d < -.pi { d += 2 * .pi }
            let a = tan + (d > 0 ? 1 : -1) * out + g.n() * 0.25
            let s = P(x: p.x + g.n() * 1.6, y: p.y + g.n() * 1.6), l = len * g.r(0.7, 1.25)
            hair(line, s, a, l, (d > 0 ? -1 : 1) * l * 0.2, col(pass == 0 ? sepia : rgb(0x7B5230), strength * g.r(0.55, 1)), pass == 0 ? g.r(1.3, 2.1) : g.r(0.7, 1.2))
        } }
    }
    /// 스케치 선: 같은 선을 조금씩 어긋나게 여러 번
    func sketch(_ pts: [P], _ w: CGFloat, _ c: [CGFloat] = sepia, times: Int = 2, wob: CGFloat = 0.8, a: CGFloat = 0.85) {
        for k in 0..<times {
            let q = pts.map { P(x: $0.x + g.n() * wob, y: $0.y + g.n() * wob) }
            line.setStrokeColor(col(c, k == 0 ? a : a * 0.55)); line.setLineWidth(k == 0 ? w : w * 0.6)
            line.addPath(smooth(q, closed: false)); line.strokePath()
        }
    }
    /// 단색 부분(코·혀 등)을 색연필 빗금으로 채우기
    func hatch(_ path: CGPath, _ bg: Int, _ cs: [Int], n: Int, ang: CGFloat, len: CGFloat = 9, w: CGFloat = 1.6) {
        line.addPath(path); line.setFillColor(col(rgb(bg), 1)); line.fillPath()
        line.saveGState(); line.addPath(path); line.clip()
        let b = path.boundingBox
        for _ in 0..<n { hair(line, P(x: g.r(b.minX - 3, b.maxX), y: g.r(b.minY - 3, b.maxY)), ang + g.n() * 0.25, len, g.n() * 2, col(rgb(cs[Int(g.u() * 0.999 * CGFloat(cs.count))]), 0.55), w) }
        line.restoreGState()
    }
    func image() -> CGImage {
        tooth(pencil, 0.55); tooth(line, 0.10)
        let o = newCtx(); let r = CGRect(x: -OX, y: -OY, width: CGFloat(W), height: CGFloat(H))
        for c in [base, pencil, line] { o.saveGState(); o.translateBy(x: 0, y: r.minY * 2 + r.height); o.scaleBy(x: 1, y: -1); o.draw(c.makeImage()!, in: r); o.restoreGState() }
        return o.makeImage()!
    }
}

func smooth(_ p: [P], closed: Bool) -> CGPath {
    let m = CGMutablePath(), n = p.count; m.move(to: p[0])
    func at(_ i: Int) -> P { closed ? p[(i + n) % n] : p[max(0, min(n - 1, i))] }
    for i in 0..<(closed ? n : n - 1) {
        let a = at(i - 1), b = at(i), c = at(i + 1), d = at(i + 2)
        m.addCurve(to: c, control1: P(x: b.x + (c.x - a.x) / 6, y: b.y + (c.y - a.y) / 6), control2: P(x: c.x - (d.x - b.x) / 6, y: c.y - (d.y - b.y) / 6))
    }
    if closed { m.closeSubpath() }; return m
}
func sample(_ path: CGPath, _ step: CGFloat) -> [P] {
    var out: [P] = []; let d = path.copy(dashingWithPhase: 0, lengths: [step, 0.001])
    d.applyWithBlock { if $0.pointee.type == .moveToPoint { out.append($0.pointee.points[0]) } }
    return out
}
func signedArea(_ p: [P]) -> CGFloat { var a: CGFloat = 0; for i in p.indices { let q = p[(i + 1) % p.count]; a += p[i].x * q.y - q.x * p[i].y }; return a }
func ell(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> CGPath { CGPath(ellipseIn: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2), transform: nil) }
func mirror(_ p: [P]) -> [P] { p + p.reversed().filter { abs($0.x) > 0.5 }.map { P(x: -$0.x, y: $0.y) } }
func flip(_ p: [P], _ s: CGFloat) -> [P] { p.map { P(x: $0.x * s, y: $0.y) } }

// MARK: 부위 — 힘 뺀 손그림: 삐뚤한 먹선, 점눈, 여백 많은 옅은 색연필
let inkC = rgb(0x2B2623)
extension Part {
    /// 붓펜 같은 먹선: 굵기가 천천히 변하고 살짝 떨린다
    func ink(_ pts: [P], _ w: CGFloat = 4.2, closed: Bool = false, color: [CGFloat] = inkC, wob: CGFloat = 0.7) {
        let s = sample(smooth(pts, closed: closed), 0.6), n = s.count; if n < 2 { return }
        let a = g.r(0, 6), b = g.r(0, 6), c = g.r(0, 6); line.setFillColor(col(color, 1))
        for (i, p) in s.enumerated() {
            let t = CGFloat(i) * 0.6, end = closed ? 1 : min(1, 0.72 + min(t, CGFloat(n - 1 - i) * 0.6) * 0.09)
            let r = w / 2 * end * (1 + 0.13 * sin(t * 0.11 + a) + 0.08 * sin(t * 0.31 + b)) + g.n() * 0.10
            let x = p.x + wob * sin(t * 0.17 + c) * 0.8 + g.n() * 0.08, y = p.y + wob * sin(t * 0.21 + a) * 0.8
            line.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        }
    }
    /// 한 방향으로 슥슥 칠한 색. 선과 조금 어긋나고 군데군데 덜 칠해진다
    func paint(_ path: CGPath, _ bg: Int, _ c: Int, density: CGFloat = 1, ang: CGFloat = -0.95, shift: CGFloat = 0) {
        var t = CGAffineTransform(translationX: shift, y: shift * 0.6); let q = path.copy(using: &t)!
        base.addPath(q); base.setFillColor(col(rgb(bg), 1)); base.fillPath()
        pencil.saveGState(); pencil.addPath(q); pencil.clip()
        let b = q.boundingBox, n = Int(b.width * b.height / 26 * density)
        for _ in 0..<n { hair(pencil, P(x: g.r(b.minX - 8, b.maxX), y: g.r(b.minY, b.maxY + 12)), ang + g.n() * 0.10, g.r(12, 26), g.n() * 1.5, col(rgb(c), 0.42), g.r(1.6, 2.8)) }
        pencil.restoreGState()
    }
}
func head(_ s: UInt64) -> Part {
    let k = Part(s)
    let o = [P(x: 0, y: -58), P(x: 32, y: -56), P(x: 62, y: -44), P(x: 83, y: -21), P(x: 91, y: 6), P(x: 87, y: 31), P(x: 70, y: 48), P(x: 38, y: 57), P(x: 0, y: 59), P(x: -38, y: 57), P(x: -71, y: 47), P(x: -88, y: 29), P(x: -91, y: 4), P(x: -82, y: -23), P(x: -60, y: -45), P(x: -30, y: -57)]
    k.paint(smooth(o, closed: true), 0xFBF1DC, 0xF0DBB2, density: 0.8, shift: 1)
    // 이마에 번진 베이지 얼룩 하나
    k.pencil.saveGState(); k.pencil.addPath(smooth(o, closed: true)); k.pencil.clip()
    for _ in 0..<170 { let a = k.g.r(0, 6.28), r = sqrt(k.g.u()); k.hair(k.pencil, P(x: 30 + cos(a) * r * 27, y: -30 + sin(a) * r * 22), -0.95, 13, 0.5, col(rgb(0xE0BD88), 0.4), 2.2) }
    k.pencil.restoreGState()
    // 정수리: 선이 끊기고 털이 삐죽
    k.ink([P(x: -68, y: -39), P(x: -52, y: -50), P(x: -32, y: -56), P(x: -12, y: -58)])
    k.ink([P(x: -17, y: -56), P(x: -9, y: -62), P(x: -4, y: -69)], 3.6)
    k.ink([P(x: -5, y: -56), P(x: 3, y: -63), P(x: 11, y: -67)], 3.6)
    k.ink([P(x: 6, y: -57), P(x: 31, y: -56), P(x: 52, y: -50), P(x: 68, y: -39)])
    k.ink([P(x: -8, y: -47), P(x: -2, y: -50)], 2.6); k.ink([P(x: 5, y: -46), P(x: 12, y: -49)], 2.6)
    // 볼: 복슬한 털을 세 번에 나눠 그은 선
    for sx in [CGFloat(-1), 1] {
        k.ink(flip([P(x: 82, y: -24), P(x: 91, y: -4), P(x: 92, y: 15)], sx)); k.ink(flip([P(x: 88, y: 12), P(x: 90, y: 25), P(x: 82, y: 36)], sx))
        k.ink(flip([P(x: 78, y: 33), P(x: 70, y: 48), P(x: 47, y: 56), P(x: 20, y: 59)], sx)) }
    return k
}
func ear(_ s: UInt64, _ sx: CGFloat) -> Part {
    let k = Part(s), d: CGFloat = sx < 0 ? 3 : 0     // 좌우가 똑같지 않게
    let o = flip([P(x: 61, y: -45), P(x: 72, y: -58 - d), P(x: 92, y: -59 - d), P(x: 108, y: -45), P(x: 112, y: -25), P(x: 104, y: -9 + d), P(x: 91, y: -9 + d), P(x: 82, y: -20), P(x: 77, y: -29)], sx)
    k.paint(smooth(o, closed: true), 0xE9CDA0, 0xD3A76C, density: 0.9, shift: 0.8)
    k.ink(o)
    return k
}
func muzzle(_ s: UInt64) -> Part {
    let k = Part(s)
    k.paint(smooth([P(x: 0, y: 26), P(x: 13.6, y: 29.2), P(x: 20, y: 38.8), P(x: 18.4, y: 48.4), P(x: 9.6, y: 52.4), P(x: 0, y: 48.4), P(x: -9.6, y: 52.4), P(x: -18.4, y: 48.4), P(x: -20, y: 38.8), P(x: -13.6, y: 29.2)], closed: true), 0xFFFBF1, 0xFBF1DC, density: 0.4)
    // 살짝 삐져나온 덧니 하나
    let t = smooth([P(x: 6.4, y: 50), P(x: 12, y: 50), P(x: 9.2, y: 56.4)], closed: true); k.line.addPath(t); k.line.setFillColor(col(rgb(0xFFFFFF), 1)); k.line.fillPath()
    k.ink([P(x: 6.4, y: 50.8), P(x: 9.2, y: 56.4), P(x: 12, y: 50.8)], 2.4, wob: 0.2)
    k.ink([P(x: -20, y: 40.4), P(x: -18.4, y: 48.4), P(x: -9.6, y: 52.4), P(x: -2.4, y: 49.2), P(x: 0, y: 44.4)], 3.8, wob: 0.4)
    k.ink([P(x: 0, y: 44.4), P(x: 2.4, y: 49.2), P(x: 9.6, y: 52.4), P(x: 18.4, y: 48.4), P(x: 20, y: 40.4)], 3.8, wob: 0.4)
    k.line.addPath(smooth([P(x: 0.4, y: 26.8), P(x: 5.6, y: 28.4), P(x: 5.6, y: 32.4), P(x: 0, y: 34.8), P(x: -5.6, y: 32.8), P(x: -5.6, y: 28.4)], closed: true)); k.line.setFillColor(col(inkC, 1)); k.line.fillPath()
    return k
}
func jaw(_ s: UInt64) -> Part {
    let k = Part(s), o = [P(x: -13.6, y: 47.6), P(x: -13.6, y: 58), P(x: -7.2, y: 67.6), P(x: 0.8, y: 70), P(x: 8.8, y: 66.8), P(x: 13.6, y: 58), P(x: 13.6, y: 47.6)], c = smooth(o, closed: true)
    k.line.addPath(c); k.line.setFillColor(col(rgb(0x9B4B46), 1)); k.line.fillPath()
    k.line.saveGState(); k.line.addPath(c); k.line.clip(); k.line.addPath(ell(1, 69, 10, 9)); k.line.setFillColor(col(rgb(0xEFA9A0), 1)); k.line.fillPath(); k.line.restoreGState()
    k.ink(o, 3.8, wob: 0.4); return k
}
func eyes(_ s: UInt64) -> Part {
    let k = Part(s)
    for sx in [CGFloat(-1), 1] { let x = sx * 39 + k.g.n() * 0.5; k.line.addPath(smooth([P(x: x, y: 9), P(x: x + 4.4, y: 13), P(x: x + 3.8, y: 18), P(x: x, y: 20.5), P(x: x - 4.2, y: 17.5), P(x: x - 4, y: 12)], closed: true)); k.line.setFillColor(col(inkC, 1)); k.line.fillPath() }
    return k
}
func closed(_ s: UInt64) -> Part {
    let k = Part(s)
    for sx in [CGFloat(-1), 1] { k.ink(flip([P(x: 31, y: 13), P(x: 35, y: 17), P(x: 41, y: 17.5), P(x: 47, y: 13)], sx), 3.6, wob: 0.3) }
    return k
}
func paw(_ s: UInt64, _ sx: CGFloat) -> Part {   // y=0 이 창 테두리
    let k = Part(s), o = flip([P(x: 60, y: -9), P(x: 58, y: 3), P(x: 62, y: 12), P(x: 71, y: 14), P(x: 81, y: 12), P(x: 85, y: 2), P(x: 82, y: -9), P(x: 72, y: -13)], sx)
    k.paint(smooth(o, closed: true), 0xFBF1DC, 0xF0DBB2, density: 0.6)
    k.ink(o + [flip([P(x: 64, y: -12)], sx)[0]], 3.9, wob: 0.4)
    k.ink(flip([P(x: 71, y: 6), P(x: 71, y: 11)], sx), 2.6, wob: 0.2)
    return k
}
func neck(_ s: UInt64) -> Part {
    let k = Part(s)
    k.paint(smooth([P(x: 0, y: 40), P(x: 46, y: 40), P(x: 54, y: 70), P(x: 60, y: 150), P(x: 0, y: 154), P(x: -60, y: 150), P(x: -54, y: 70), P(x: -46, y: 40)], closed: true), 0xFBF1DC, 0xF0DBB2)
    for sx in [CGFloat(-1), 1] { k.ink(flip([P(x: 46, y: 44), P(x: 52, y: 66), P(x: 57, y: 100), P(x: 60, y: 150)], sx)) }
    return k
}
/// 손글씨. 어떤 바탕에서도 읽히게 흰 테를 깐다
func hand(_ k: Part, _ strokes: [[P]], at o: P, _ z: CGFloat, _ w: CGFloat, halo: Bool = true, color: [CGFloat] = inkC) {
    let q = strokes.map { $0.map { P(x: o.x + $0.x * z, y: o.y + $0.y * z) } }
    if halo { for s in q { k.base.addPath(smooth(s, closed: false)); k.base.setStrokeColor(col([1, 1, 1], 1)); k.base.setLineWidth(w + 7); k.base.strokePath() } }
    for s in q { k.ink(s, w, color: color, wob: 0.4) }
}
func ring(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> [P] { (0..<10).map { let a = -1.8 - CGFloat($0) * 0.72; return P(x: x + cos(a) * r * 1.1, y: y + sin(a) * r) } }
func word(_ s: UInt64, _ lang: String) -> Part {
    let k = Part(s)
    switch lang {
    case "ko":   // 왕
        hand(k, [ring(-7, -13, 6), [P(x: -7, y: -5), P(x: -7, y: 1)], [P(x: -17, y: 3), P(x: 1, y: 0.5)], [P(x: 8, y: -21), P(x: 8.6, y: 5)], [P(x: 9, y: -8), P(x: 15, y: -8.6)], ring(-1, 13, 6.4)], at: P(x: 0, y: 0), 1.15, 4)
    case "ja":   // ガブ
        hand(k, [[P(x: -34, y: -8), P(x: -14, y: -10), P(x: -16, y: 8), P(x: -21, y: 12)], [P(x: -24, y: -17), P(x: -25, y: -2), P(x: -34, y: 12)], [P(x: -13, y: -18), P(x: -10, y: -13)], [P(x: -7, y: -20), P(x: -4, y: -15)],
                 [P(x: 4, y: -8), P(x: 23, y: -10), P(x: 20, y: 3), P(x: 9, y: 13)], [P(x: 23, y: -19), P(x: 26, y: -14)], [P(x: 29, y: -21), P(x: 32, y: -16)]], at: P(x: 0, y: 0), 1.1, 4)
    default:     // nom
        hand(k, [[P(x: -36, y: -5), P(x: -35, y: 10)], [P(x: -35, y: 0), P(x: -29, y: -6), P(x: -23, y: -2), P(x: -23, y: 10)], ring(-8, 2, 7.5), [P(x: 7, y: -5), P(x: 8, y: 10)], [P(x: 8, y: 0), P(x: 13, y: -6), P(x: 18, y: -1), P(x: 18, y: 10)], [P(x: 18, y: 0), P(x: 24, y: -6), P(x: 29, y: -1), P(x: 29, y: 10)]], at: P(x: 0, y: 0), 1.1, 4)
    }
    return k
}
// MARK: 벡터 리트리버 — 매끈한 선, 고른 굵기, 단색. 떨림 없이 한 장씩, SVG로도 저장한다
struct Shape { var path: CGPath; var fill: Int? = nil; var w: CGFloat = 4.6; var stroke: Int? = 0x33261F }
extension Shape { func tinted(_ c: Int) -> Shape { var t = self; t.stroke = c; return t } }
func vs(_ p: [P], _ fill: Int? = nil, closed: Bool = true, w: CGFloat = 4.6, line: Bool = true) -> Shape { Shape(path: smooth(p, closed: closed), fill: fill, w: w, stroke: line ? 0x33261F : nil) }
let gold = 0xF2CE90, furLine = 0xD9A763, lineW: CGFloat = 5.6
/// 길의 a~b 구간(0~1)을 결 방향으로 처진 털 뭉치로 바꾼 점들. 나머지는 매끈하게 둔다. 진행 방향의 왼쪽이 바깥
func fluffy(_ pts: [P], _ size: CGFloat, _ amp: CGFloat, _ a: CGFloat, _ b: CGFloat) -> [P] {
    let q = sample(smooth(pts, closed: false), 1), n = q.count, i0 = Int(CGFloat(n - 1) * a), i1 = Int(CGFloat(n - 1) * b)
    let k = max(1, Int((CGFloat(i1 - i0) / size).rounded())); var out = Array(q[0..<i0])
    for t in 0..<k {
        let s = i0 + (i1 - i0) * t / k, e = i0 + (i1 - i0) * (t + 1) / k, h = amp * (t % 2 == 0 ? 1 : 0.72)
        for i in s..<e { let u = CGFloat(i - s) / CGFloat(max(1, e - s)), p = q[i], m = q[min(n - 1, i + 2)], o = q[max(0, i - 2)], d = max(0.1, hypot(m.x - o.x, m.y - o.y))
            let f = h * sin(.pi * pow(u, 1.35))          // 끝 쪽으로 몰린 봉긋함 → 아래로 처진 털끝
            out.append(P(x: p.x + (m.y - o.y) / d * f, y: p.y - (m.x - o.x) / d * f)) }
    }
    return out + Array(q[i1...])
}
func poly(_ p: [P], _ fill: Int? = nil, closed: Bool, line: Bool = true) -> Shape { let m = CGMutablePath(); m.addLines(between: p); if closed { m.closeSubpath() }; return Shape(path: m, fill: fill, w: lineW, stroke: line ? 0x33261F : nil) }
/// 안쪽 털결: 짧게 휜 옅은 선
func furs(_ v: [(CGFloat, CGFloat, CGFloat, CGFloat)]) -> [Shape] { v.map { x, y, dx, dy in vs([P(x: x, y: y), P(x: x + dx * 0.65 - dy * 0.12, y: y + dy * 0.45), P(x: x + dx, y: y + dy)], closed: false, w: 3.8).tinted(furLine) } }
func both(_ v: [(CGFloat, CGFloat, CGFloat, CGFloat)]) -> [Shape] { furs(v) + furs(v.map { (-$0.0, $0.1, -$0.2, $0.3) }) }
// 정수리는 둥글고 볼로 갈수록 두툼한 머리. 귀까지 한 가지 색
let earPts = fluffy([P(x: 55, y: -48), P(x: 71, y: -51), P(x: 90, y: -37), P(x: 102, y: -12), P(x: 105, y: 12), P(x: 99, y: 30), P(x: 87, y: 35), P(x: 78, y: 25), P(x: 74, y: 6), P(x: 68, y: -10)], 25, 7, 0.20, 0.76)
func vEar(_ sx: CGFloat) -> [Shape] { let o = flip(earPts, sx)
    return [poly(o, gold, closed: true, line: false)] + furs([(84, -14, 5, 12), (92, 6, 3, 12), (82, 12, 4, 11)].map { ($0.0 * sx, $0.1, $0.2 * sx, $0.3) }) + [poly(o, closed: false)] }
func vPaw(_ sx: CGFloat) -> [Shape] { [vs(flip([P(x: 76, y: -13), P(x: 88, y: -9), P(x: 93, y: 2), P(x: 88, y: 12), P(x: 76, y: 15), P(x: 64, y: 12), P(x: 59, y: 2), P(x: 64, y: -9)], sx), gold, w: lineW),
    vs(flip([P(x: 71, y: 6), P(x: 71, y: 13)], sx), closed: false, w: 3.6), vs(flip([P(x: 81, y: 6), P(x: 81, y: 13)], sx), closed: false, w: 3.6)] }
let headHalf = fluffy([P(x: 0, y: -63), P(x: 31, y: -60), P(x: 57, y: -45), P(x: 74, y: -21), P(x: 85, y: 3), P(x: 92, y: 24), P(x: 89, y: 44), P(x: 68, y: 58), P(x: 34, y: 65), P(x: 0, y: 66)], 25, 7, 0.45, 0.88)
let lip = [P(x: -36, y: 32), P(x: -35, y: 44), P(x: -24, y: 53), P(x: -9, y: 51), P(x: 0, y: 41)]
let retriever: [(String, [Shape])] = [
    ("neck", [vs(mirror([P(x: 0, y: 30), P(x: 60, y: 40), P(x: 70, y: 80), P(x: 76, y: 150), P(x: 0, y: 156)]), gold, w: lineW)] + both([(14, 78, 4, 10), (32, 72, 4, 10)])),
    ("earL", vEar(-1)), ("earR", vEar(1)),
    ("head", [poly(headHalf + headHalf.reversed().map { P(x: -$0.x, y: $0.y) }, gold, closed: true)]
        + furs([(-11, -50, 3, 9), (0, -52, 0, 10), (11, -50, -3, 9)]) + both([(58, 12, 5, 9), (64, 26, 3, 9), (50, 26, 5, 8)])),
    ("jaw", { let o = [P(x: -22, y: 44), P(x: -21, y: 58), P(x: -12, y: 71), P(x: 0, y: 75), P(x: 12, y: 71), P(x: 21, y: 58), P(x: 22, y: 44)]
        return [vs(o, 0x5A2E2A, w: lineW), Shape(path: smooth(mirror([P(x: 0, y: 53), P(x: 9, y: 54), P(x: 13, y: 65), P(x: 9, y: 77), P(x: 0, y: 81)]), closed: true), fill: 0xF4A7A2, w: 4.2)] }()),
    // 작고 멀리 떨어진 점눈: 아무 생각 없는 얼굴
    ("eyes", [-1, 1].map { Shape(path: ell($0 * 36, 7, 5.2, 5.8), fill: 0x33261F, stroke: nil) }),
    ("closed", [CGFloat(-1), 1].map { vs(flip([P(x: 27, y: 9), P(x: 36, y: 6), P(x: 45, y: 9)], $0), closed: false, w: 5) }),
    ("muzzle", [vs(lip + [P(x: 9, y: 51), P(x: 24, y: 53), P(x: 35, y: 44), P(x: 36, y: 32), P(x: 20, y: 20), P(x: -20, y: 20)], gold, line: false),
        vs(lip, closed: false, w: lineW), vs(lip.map { P(x: -$0.x, y: $0.y) }, closed: false, w: lineW), vs([P(x: 0, y: 28), P(x: 0, y: 41)], closed: false, w: 4.6),
        Shape(path: smooth(mirror([P(x: 0, y: 11), P(x: 12, y: 12), P(x: 17, y: 19), P(x: 11, y: 28), P(x: 0, y: 31)]), closed: true), fill: 0x33261F, stroke: nil),
        vs([P(x: -8, y: 16.5), P(x: -2, y: 15.5)], closed: false, w: 3).tinted(0x8A746A)]),
    ("pawL", vPaw(-1)), ("pawR", vPaw(1))]
/// 얼굴 안: A 점눈 / B 왕코 / C 졸린 반눈 / D 웃상
let ink = 0x33261F
func nose(_ k: CGFloat, _ cy: CGFloat) -> [Shape] { [Shape(path: smooth(mirror([P(x: 0, y: -9.5), P(x: 12, y: -8.5), P(x: 17, y: -1), P(x: 11, y: 8), P(x: 0, y: 10.5)]).map { P(x: $0.x * k, y: cy + $0.y * k) }, closed: true), fill: ink, stroke: nil),
    vs([P(x: -8 * k, y: cy - 4 * k), P(x: -2 * k, y: cy - 5 * k)], closed: false, w: 3.4).tinted(0xB79A8C)] }
func faces(_ id: String) -> [String: [Shape]] {
    let base = Dictionary(uniqueKeysWithValues: retriever), lips = Array(base["muzzle"]!.dropLast(2))
    func two(_ f: (CGFloat) -> [Shape]) -> [Shape] { f(-1) + f(1) }
    switch id {
    case "B": return ["muzzle": lips + nose(1.5, 16), "eyes": two { [Shape(path: ell($0 * 45, 10, 4.6, 5.2), fill: ink, stroke: nil)] }, "closed": two { [vs(flip([P(x: 37, y: 12), P(x: 45, y: 9), P(x: 53, y: 12)], $0), closed: false, w: 5)] }]
    case "C": return ["eyes": two { sx in [Shape(path: smooth(flip([P(x: 30.5, y: 7), P(x: 36, y: 6.5), P(x: 41.5, y: 7), P(x: 41, y: 12), P(x: 36, y: 14.5), P(x: 31, y: 12)], sx), closed: true), fill: ink, stroke: nil), vs(flip([P(x: 27.5, y: 7.5), P(x: 36, y: 5), P(x: 44.5, y: 7.5)], sx), closed: false, w: 4.8)] },
        "closed": two { [vs(flip([P(x: 25, y: 9), P(x: 36, y: 11), P(x: 48, y: 9)], $0), closed: false, w: 5)] }]
    case "D": return ["eyes": two { [vs(flip([P(x: 26, y: 11), P(x: 31, y: 4.5), P(x: 38, y: 3.5), P(x: 46, y: 10)], $0), closed: false, w: 5.6)] }, "closed": two { [vs(flip([P(x: 27, y: 9), P(x: 36, y: 7), P(x: 46, y: 9)], $0), closed: false, w: 5)] }]
    default: return [:]
    }
}
// MARK: 파스텔 — 가루가 묻은 듯한 부드러운 갈색 선, 문질러 칠한 색
extension Part {
    func chalk(_ path: CGPath, _ w: CGFloat, _ c: [CGFloat]) {
        let a = g.r(0, 6), b = g.r(0, 6), q = sample(path, 0.8)
        for (i, p0) in q.enumerated() { let t = CGFloat(i) * 0.8, p = P(x: p0.x + 0.9 * sin(t * 0.13 + a), y: p0.y + 0.9 * sin(t * 0.16 + b)), h = w / 2 * (1 + 0.16 * sin(t * 0.09 + b))
            line.setFillColor(col(c, 0.55)); line.fillEllipse(in: CGRect(x: p.x - h * 0.72, y: p.y - h * 0.72, width: h * 1.44, height: h * 1.44))
            for _ in 0..<3 { let r = g.r(0.5, 1.2), x = p.x + g.n() * h * 1.15, y = p.y + g.n() * h * 1.15; line.setFillColor(col(c, 0.5)); line.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)) } }
    }
    func rub(_ path: CGPath, _ mid: [CGFloat], _ lo: [CGFloat], _ hi: [CGFloat]) {
        base.addPath(path); base.setFillColor(col(mid, 1)); base.fillPath()
        pencil.saveGState(); pencil.addPath(path); pencil.clip()
        let b = path.boundingBox
        for i in 0..<Int(b.width * b.height / 16) { let p = P(x: g.r(b.minX - 6, b.maxX), y: g.r(b.minY - 4, b.maxY + 6)), v = (p.y - b.minY) / max(1, b.height), e = abs(p.x - b.midX) / max(1, b.width / 2)
            let dark = g.u() < 0.12 + 0.42 * v * v + 0.22 * e * e
            hair(pencil, p, -0.85 + g.n() * 0.25, g.r(9, 20), g.n() * 2, col(dark ? lo : (i % 3 == 0 ? mid : hi), dark ? 0.26 : 0.34), g.r(3, 6)) }
        pencil.restoreGState()
    }
}
func pastel(_ ss: [Shape], _ seed: UInt64, blush: Bool = false) -> CGImage {
    let soft: [Int: Int] = [0x33261F: 0x76523F, gold: 0xF7DDAE, furLine: 0xE0B47C, 0x5A2E2A: 0x9A5F58, 0xF4A7A2: 0xF6B7B2]
    let o = newCtx(), full = CGRect(x: -OX, y: -OY, width: CGFloat(W), height: CGFloat(H))
    func lay(_ im: CGImage) { o.saveGState(); o.translateBy(x: 0, y: full.minY * 2 + full.height); o.scaleBy(x: 1, y: -1); o.draw(im, in: full); o.restoreGState() }
    for (n, sh) in ss.enumerated() {
        let k = Part(seed * 31 + UInt64(n))
        if let f = sh.fill { let feature = f == ink, m = rgb(feature ? 0x4B352B : soft[f] ?? f), d = m.map { $0 * (feature ? 0.8 : 0.9) }, h = m.map { min(1, $0 + (1 - $0) * (feature ? 0.12 : 0.55)) }
            k.rub(sh.path, m, f == gold ? rgb(0xE9BC80) : d, h); if feature { k.chalk(sh.path, 2, m) } }
        if let c = sh.stroke { let eyeLine = c == ink && (sh.w == 5 || sh.w == 4.8); k.chalk(sh.path, c == furLine ? 4.4 : sh.w, rgb(eyeLine ? 0x4B352B : soft[c] ?? c)) }
        if blush && n == 0 { k.pencil.saveGState(); k.pencil.addPath(sh.path); k.pencil.clip()
            for sx in [CGFloat(-1), 1] { for _ in 0..<70 { let a = k.g.r(0, 6.28), r = sqrt(k.g.u()); k.hair(k.pencil, P(x: sx * 55 + cos(a) * r * 11, y: 24 + sin(a) * r * 7), -0.85, 7, 0.5, col(rgb(0xF5A596), 0.2), 4) } }; k.pencil.restoreGState() }
        tooth(k.pencil, 0.6); tooth(k.line, 0.42)
        lay(k.base.makeImage()!); lay(k.pencil.makeImage()!); lay(k.line.makeImage()!)
    }
    return o.makeImage()!
}
func render(_ ss: [Shape]) -> CGImage { let c = newCtx()
    for s in ss { if let f = s.fill { c.addPath(s.path); c.setFillColor(col(rgb(f), 1)); c.fillPath() }
        if let k = s.stroke { c.addPath(s.path); c.setStrokeColor(col(rgb(k), 1)); c.setLineWidth(s.w); c.strokePath() } }
    return c.makeImage()! }
func svg(_ ss: [Shape], _ name: String, dy: CGFloat, extra: String = "") -> String {
    func f(_ p: P) -> String { String(format: "%.1f %.1f", p.x, p.y) }
    return "<g id=\"\(name)\" transform=\"translate(0 \(dy))\"\(extra)>" + ss.map { s in var d = ""
        s.path.applyWithBlock { let e = $0.pointee, q = e.points
            switch e.type { case .moveToPoint: d += "M" + f(q[0]); case .addLineToPoint: d += "L" + f(q[0]); case .addCurveToPoint: d += "C" + f(q[0]) + " " + f(q[1]) + " " + f(q[2])
                case .addQuadCurveToPoint: d += "Q" + f(q[0]) + " " + f(q[1]); default: d += "Z" } }
        let hex = { (h: Int?) in h.map { String(format: "#%06X", $0) } ?? "none" }
        return "<path d=\"\(d)\" fill=\"\(hex(s.fill))\" stroke=\"\(hex(s.stroke))\" stroke-width=\"\(s.w)\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>" }.joined() + "</g>\n" }

// MARK: 저장
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "png")
try! FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
func crop(_ im: CGImage) -> CGRect {
    let d = CFDataGetBytePtr(im.dataProvider!.data!)!; var a = PW, b = PH, c = 0, e = 0
    for y in 0..<PH { for x in 0..<PW where d[y * im.bytesPerRow + x * 4 + 3] > 2 { a = min(a, x); c = max(c, x); b = min(b, y); e = max(e, y) } }
    return CGRect(x: max(0, a - 2), y: max(0, b - 2), width: min(PW, c + 3) - max(0, a - 2), height: min(PH, e + 3) - max(0, b - 2))
}
let parts: [(String, (UInt64) -> Part)] = [("neck", neck), ("earL", { ear($0, -1) }), ("earR", { ear($0 + 50, 1) }), ("head", head), ("jaw", jaw), ("eyes", eyes), ("closed", closed), ("muzzle", muzzle), ("pawL", { paw($0, -1) }), ("pawR", { paw($0 + 50, 1) }),
    ("word_ko", { word($0, "ko") }), ("word_ja", { word($0, "ja") }), ("word_en", { word($0, "en") })]
func save(_ dir: URL, _ list: [(String, [CGImage])]) {
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var rig: [String: [CGFloat]] = [:]
    for (name, ims) in list {
        let r = ims.map(crop).reduce(CGRect.null) { $0.union($1) }
        rig[name] = [r.minX / S - OX, r.minY / S - OY, r.width / S, r.height / S]
        for (v, im) in ims.enumerated() { try! NSBitmapImageRep(cgImage: im.cropping(to: r)!).representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent("\(name)_\(v).png")) }
    }
    try! JSONSerialization.data(withJSONObject: rig, options: [.sortedKeys]).write(to: dir.appendingPathComponent("rig.json"))
}
let pencilSet = parts.enumerated().map { i, p in (p.0, (0..<3).map { p.1(UInt64(i * 100 + $0 + 1)).image() }) }
save(out, pencilSet)
let words = pencilSet.filter { $0.0.hasPrefix("word_") }
let drawn = Dictionary(uniqueKeysWithValues: retriever.enumerated().map { i, r in (r.0, (0..<3).map { pastel(r.1, UInt64(500 + i * 10 + $0), blush: r.0 == "head") }) })
for id in ["A", "B", "C", "D"] {
    var d = drawn; for (i, f) in faces(id).sorted(by: { $0.key < $1.key }).enumerated() { d[f.key] = (0..<3).map { pastel(f.value, UInt64(900 + i * 10 + $0)) } }
    if id == "A" { d["smile"] = (0..<3).map { pastel(faces("D")["eyes"]!, UInt64(980 + $0)) } }   // 가끔 나오는 웃는 눈
    let set = d.map { ($0.key, $0.value) } + words
    if id == "A" { save(out.appendingPathComponent("retriever"), set) }
    save(out.deletingLastPathComponent().appendingPathComponent("faces/\(id)"), set)
}
let R = Dictionary(uniqueKeysWithValues: retriever)
let doc = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"-125 -115 250 135\">\n" + "<clipPath id=\"edge\"><rect x=\"-125\" y=\"-115\" width=\"250\" height=\"115\"/></clipPath><g clip-path=\"url(#edge)\">"
    + ["head", "earL", "earR", "eyes"].map { svg(R[$0]!, $0, dy: -40) }.joined() + "</g>\n" + svg(R["muzzle"]!, "muzzle", dy: -40) + svg(R["pawL"]!, "pawL", dy: 0) + svg(R["pawR"]!, "pawR", dy: 0) + "</svg>\n"
try! doc.write(to: out.deletingLastPathComponent().appendingPathComponent("retriever.svg"), atomically: true, encoding: .utf8)
print("손그림 \(parts.count * 3)장 + 벡터 리트리버 → \(out.path)")
