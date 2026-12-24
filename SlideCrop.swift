import Foundation
import CoreGraphics
import ImageIO
import Vision
import UniformTypeIdentifiers
import CryptoKit

// 슬라이드 그림에서 쓸데없는 부분 빼기
//  1단계 (항상): 그림 가장자리의 완전히 검은 띠(창 바깥)를 잘라낸다.
//  2단계 (확실할 때만): 회의 앱 안에서 슬라이드 직사각형만 잘라낸다. 아래 조건을 모두 만족해야 하고,
//        하나라도 어긋나면 1단계 결과(창 전체)를 그대로 쓴다.
//    - 창 테두리 색(회의 앱 배경)과 뚜렷이 다른 한 덩어리이고, 창 넓이의 15% 이상
//    - 덩어리가 상자를 75% 이상 채움 (직사각형다움)
//    - 가로:세로 1.25~1.85 (4:3 ~ 16:9 근처)
//    - 안에 큰 얼굴이 없음 (얼굴 폭이 상자 폭의 12% 이상이면 영상 칸으로 봄)

struct CropResult {
    let rect: CGRect        // 원본 픽셀 좌표 (왼쪽 위 기준)
    let kind: String        // "slide" = 슬라이드만, "window" = 검은 띠만 뺌, "none" = 그대로
    let reason: String
    var faces = false       // 얼굴 화면(갤러리·발표자 영상) → 글자가 없으니 작게 줄여도 됨
}

let cropRuleVersion = "c1"

func slideCrop(_ img: CGImage) -> CropResult {
    let W = img.width, H = img.height
    let full = CGRect(x: 0, y: 0, width: W, height: H)
    let sw = 640, sh = max(1, Int(Double(H) * 640 / Double(W)))
    var g = [UInt8](repeating: 0, count: sw * sh)
    g.withUnsafeMutableBytes { p in
        if let ctx = CGContext(data: p.baseAddress, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: sw,
                               space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) {
            ctx.interpolationQuality = .low
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: sw, height: sh))
        }
    }
    // 비트맵 메모리는 첫 줄이 그림의 맨 위
    @inline(__always) func px(_ x: Int, _ y: Int) -> Int { Int(g[y * sw + x]) }

    // 1단계: 가장자리 검은 띠
    func rowBlack(_ y: Int, _ x0: Int, _ x1: Int) -> Bool { for x in x0..<x1 where px(x, y) > 6 { return false }; return true }
    func colBlack(_ x: Int, _ y0: Int, _ y1: Int) -> Bool { for y in y0..<y1 where px(x, y) > 6 { return false }; return true }
    var top = 0, bot = sh, lef = 0, rig = sw
    while top < bot - 10 && rowBlack(top, 0, sw) { top += 1 }
    while bot > top + 10 && rowBlack(bot - 1, 0, sw) { bot -= 1 }
    while lef < rig - 10 && colBlack(lef, top, bot) { lef += 1 }
    while rig > lef + 10 && colBlack(rig - 1, top, bot) { rig -= 1 }
    let sx = Double(W) / Double(sw), sy = Double(H) / Double(sh)
    func toFull(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, pad: Int = 0) -> CGRect {
        let a = max(0, Double(x0 - pad) * sx), b = max(0, Double(y0 - pad) * sy)
        let c = min(Double(W), Double(x1 + pad) * sx), d = min(Double(H), Double(y1 + pad) * sy)
        return CGRect(x: a.rounded(), y: b.rounded(), width: (c - a).rounded(), height: (d - b).rounded())
    }
    let trimmed = (top > 2 || lef > 2 || sh - bot > 2 || sw - rig > 2)
    let window = trimmed ? toFull(lef, top, rig, bot) : full
    let fallback = { (why: String) in CropResult(rect: window, kind: trimmed ? "window" : "none", reason: why) }
    let ww = rig - lef, wh = bot - top
    guard ww > 60, wh > 40 else { return fallback("창이 너무 작음") }

    // 2단계: 영역 테두리 색(회의 앱 배경)과 다른 가장 큰 덩어리를 찾는다. 찾은 상자 안에서 다시 반복해
    //        (창 → 회의 앱의 화면 공유 칸 → 슬라이드) 더 좁힐 수 없을 때까지 들어간다.
    struct Box { var x0: Int, y0: Int, x1: Int, y1: Int; var w: Int { x1 - x0 }; var h: Int { y1 - y0 } }
    func largest(in r: Box) -> (box: Box, fill: Double)? {
        let rw = r.w, rh = r.h
        var hist = [Int](repeating: 0, count: 256)
        let ring = max(2, min(rw, rh) * 3 / 100)
        for y in r.y0..<r.y1 { for x in r.x0..<r.x1 where y < r.y0 + ring || y >= r.y1 - ring || x < r.x0 + ring || x >= r.x1 - ring { hist[px(x, y)] += 1 } }
        let bg = hist.indices.max { hist[$0] < hist[$1] } ?? 0
        // 틈 메우기는 하지 않는다: 슬라이드와 옆 참가자 칸 사이 틈이 몇 픽셀뿐이라 붙어 버림
        var m = [Bool](repeating: false, count: rw * rh)
        for y in 0..<rh { for x in 0..<rw { m[y * rw + x] = abs(px(x + r.x0, y + r.y0) - bg) > 18 } }
        var seen = [Bool](repeating: false, count: rw * rh)
        var best: (n: Int, b: Box)?
        var stack: [Int] = []
        for s0 in 0..<(rw * rh) where m[s0] && !seen[s0] {
            seen[s0] = true; stack.append(s0)
            var n = 0, x0 = rw, y0 = rh, x1 = 0, y1 = 0
            while let i = stack.popLast() {
                n += 1
                let x = i % rw, y = i / rw
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                for j in [x > 0 ? i - 1 : -1, x < rw - 1 ? i + 1 : -1, y > 0 ? i - rw : -1, y < rh - 1 ? i + rw : -1]
                where j >= 0 && m[j] && !seen[j] { seen[j] = true; stack.append(j) }
            }
            if n > (best?.n ?? 0) { best = (n, Box(x0: x0 + r.x0, y0: y0 + r.y0, x1: x1 + 1 + r.x0, y1: y1 + 1 + r.y0)) }
        }
        guard let b = best else { return nil }
        return (b.b, Double(b.n) / Double(b.b.w * b.b.h))
    }
    func contrast(_ r: Box) -> Double {
        var s = 0.0, s2 = 0.0, n = 0.0
        for y in stride(from: r.y0, to: r.y1, by: 2) { for x in stride(from: r.x0, to: r.x1, by: 2) { let v = Double(px(x, y)); s += v; s2 += v * v; n += 1 } }
        return n > 0 ? (s2 / n - (s / n) * (s / n)).squareRoot() : 0
    }
    var region = Box(x0: lef, y0: top, x1: rig, y1: bot)
    var accepted: (box: Box, why: String)?
    var lastWhy = ""
    for _ in 0..<4 {
        guard region.w > 40, region.h > 30, let c = largest(in: region) else { lastWhy = "배경과 다른 덩어리 없음"; break }
        let area = Double(c.box.w * c.box.h), rarea = Double(region.w * region.h)
        if area < rarea * 0.15 { lastWhy = String(format: "덩어리가 작음 %.0f%%", area / rarea * 100); break }
        if area > rarea * 0.92 { lastWhy = "더 좁힐 수 없음"; break }
        if c.fill < 0.75 { lastWhy = String(format: "직사각형 아님 (채움 %.0f%%)", c.fill * 100); break }
        region = c.box
        if ProcessInfo.processInfo.environment["SEMREC_CROPDEBUG"] != nil { print("  단계: \(c.box) 채움 \(c.fill)") }
        let aspect = (Double(c.box.w) * sx) / (Double(c.box.h) * sy)
        if aspect < 1.25 || aspect > 1.85 { lastWhy = String(format: "비율 %.2f", aspect); continue }
        if contrast(c.box) < 12 { lastWhy = "거의 한 가지 색 (빈 화면)"; continue }
        accepted = (c.box, String(format: "채움 %.0f%% 비율 %.2f", c.fill * 100, aspect))
    }
    if ProcessInfo.processInfo.environment["SEMREC_CROPDEBUG"] != nil { print("  멈춤: \(lastWhy) 영역 \(region)") }
    guard let acc = accepted else { return fallback(lastWhy) }
    let rect = toFull(acc.box.x0, acc.box.y0, acc.box.x1, acc.box.y1, pad: 1)
    // 얼굴: 큰 얼굴 하나 또는 작은 얼굴 여러 개(갤러리)면 영상 칸
    if let sub = img.cropping(to: rect) {
        let req = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: sub, options: [:]).perform([req])
        let fs = req.results ?? []
        if let f = fs.max(by: { $0.boundingBox.width < $1.boundingBox.width }), f.boundingBox.width >= 0.12 {
            var r = fallback(String(format: "큰 얼굴 있음 (폭 %.0f%%)", f.boundingBox.width * 100)); r.faces = true; return r
        }
        let mid = fs.filter { $0.boundingBox.width >= 0.04 }.count
        if mid >= 3 { var r = fallback("얼굴 \(mid)개 (갤러리)"); r.faces = true; return r }
    }
    return CropResult(rect: rect, kind: "slide", reason: acc.why)
}

func writeJPEG(_ img: CGImage, _ url: URL, quality: Double = 0.6) {
    if let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        CGImageDestinationFinalize(d)
    }
}

func scaled(_ img: CGImage, maxW: Int) -> CGImage? {
    guard img.width > maxW else { return img }
    let w = maxW, h = max(1, img.height * maxW / img.width)
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    ctx.interpolationQuality = .medium
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    return ctx.makeImage()
}

/// semrec croptest <출력폴더> <그림...>  — 원본은 건드리지 않고 잘린 결과만 출력폴더에 쓴다
func runCropTest(_ args: [String]) {
    guard args.count >= 2 else { print("semrec croptest <출력폴더> <그림...>"); exit(1) }
    let out = URL(fileURLWithPath: args[0])
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    var tsv = "file\tkind\tw\th\tcw\tch\treason\n"
    var cnt: [String: Int] = [:]
    var bytesBefore = 0, bytesAfter = 0
    for (i, p) in args.dropFirst().enumerated() {
        let u = URL(fileURLWithPath: p)
        guard let src = CGImageSourceCreateWithURL(u as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
        let r = slideCrop(img)
        cnt[r.kind, default: 0] += 1
        let name = String(format: "%04d_%@_%@", i + 1, r.kind, u.lastPathComponent)
        if let c = img.cropping(to: r.rect) { writeJPEG(c, out.appendingPathComponent(name)) }
        bytesBefore += (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        bytesAfter += (try? out.appendingPathComponent(name).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        tsv += "\(u.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent)/\(u.lastPathComponent)\t\(r.kind)\t\(img.width)\t\(img.height)\t\(Int(r.rect.width))\t\(Int(r.rect.height))\t\(r.reason)\n"
    }
    try? tsv.write(to: out.appendingPathComponent("croptest.tsv"), atomically: true, encoding: .utf8)
    print(cnt.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)장" }.joined(separator: " · "))
    print("용량 \(bytesBefore / 1024)KB → \(bytesAfter / 1024)KB")
}

// MARK: - 녹화 후 슬라이드 정리 (받아쓰기 단계에서 자동, 또는 semrec crop <폴더> [--dry])
// 대상(허용 목록): <폴더>/slides.tsv 에 적힌 slides/NNNN_HHMMSS.jpg 만. 그 밖의 파일은 건드리지 않는다.
// 바꾸는 것: 원본 그림을 잘린 그림으로 바꿔 쓴다.
//   - slide: 슬라이드만 남김. 원래 화면은 slides/full/ 에 작은 그림(폭 480)으로 남겨 잘못 잘렸는지 볼 수 있게 함
//   - window: 바깥 검은 띠만 뺌 (잃는 정보 없음)
//   - 얼굴 화면: 폭 960으로 줄임 (글자가 없으므로)
// 안전: 새 그림을 다시 열어 크기가 맞는지 확인한 뒤에만 바꿔 쓴다. 바꾼 파일마다 원본 지문(sha1)·크기를 slides/crop.tsv 에 남긴다.
//       crop.tsv 에 이미 있는 파일은 다시 자르지 않는다.

func sha1Hex(_ d: Data) -> String { Insecure.SHA1.hash(data: d).map { String(format: "%02x", $0) }.joined() }

func jpegData(_ img: CGImage, quality: Double = 0.6) -> Data? {
    let out = NSMutableData()
    guard let d = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    return CGImageDestinationFinalize(d) ? out as Data : nil
}

func imageSize(_ d: Data) -> (Int, Int)? {
    guard let s = CGImageSourceCreateWithData(d as CFData, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return nil }
    return (i.width, i.height)
}

@discardableResult
func cropSlides(dir: URL, dry: Bool = false) -> (slide: Int, window: Int, faces: Int, before: Int, after: Int) {
    let fm = FileManager.default
    let sdir = dir.appendingPathComponent("slides")
    let logURL = sdir.appendingPathComponent("crop.tsv")
    var res = (slide: 0, window: 0, faces: 0, before: 0, after: 0)
    guard let tsv = try? String(contentsOf: dir.appendingPathComponent("slides.tsv"), encoding: .utf8) else { return res }
    let done = Set(((try? String(contentsOf: logURL, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { $0.split(separator: "\t").first.map(String.init) })
    let names = tsv.split(separator: "\n").compactMap { l -> String? in
        let p = l.split(separator: "\t"); return p.count >= 2 ? String(p[1]) : nil
    }.filter { $0.range(of: #"^\d{4}_\d{6}\.jpg$"#, options: .regularExpression) != nil && !done.contains($0) }
    guard !names.isEmpty else { return res }
    if !dry { phaseLine("crop"); print("슬라이드 정리 중 (\(names.count)장)…") }
    var log = fm.fileExists(atPath: logURL.path) ? "" : "file\tkind\tx\ty\tw\th\torig_sha1\torig_bytes\tnew_sha1\tnew_bytes\tdate\trule\n"
    let fullDir = sdir.appendingPathComponent("full")
    let stamp = ISO8601DateFormatter().string(from: Date())
    for (k, name) in names.enumerated() {
        let url = sdir.appendingPathComponent(name)
        guard let orig = try? Data(contentsOf: url), let src = CGImageSourceCreateWithData(orig as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
        let r = slideCrop(img)
        if r.kind == "none" && !r.faces { log += "\(name)\tnone\t0\t0\t\(img.width)\t\(img.height)\t\(sha1Hex(orig))\t\(orig.count)\t\(sha1Hex(orig))\t\(orig.count)\t\(stamp)\t\(cropRuleVersion)\n"; continue }
        guard var out = img.cropping(to: r.rect) else { continue }
        if r.faces, let sm = scaled(out, maxW: 960) { out = sm }
        guard let nd = jpegData(out), let sz = imageSize(nd), sz.0 == out.width, sz.1 == out.height else {
            print("\n  \(name): 새 그림 확인 실패 → 원본 유지"); continue
        }
        let kind = r.faces ? "faces" : r.kind
        res.before += orig.count; res.after += nd.count
        switch kind { case "slide": res.slide += 1; case "faces": res.faces += 1; default: res.window += 1 }
        if dry {
            print("\(name)\t\(kind)\t\(img.width)x\(img.height) → \(out.width)x\(out.height)\t\(orig.count / 1024)KB → \(nd.count / 1024)KB\t\(r.reason)")
            continue
        }
        if kind == "slide" {
            try? fm.createDirectory(at: fullDir, withIntermediateDirectories: true)
            guard let th = scaled(img, maxW: 480), let td = jpegData(th, quality: 0.5), imageSize(td) != nil,
                  (try? td.write(to: fullDir.appendingPathComponent(name), options: .atomic)) != nil else {
                print("\n  \(name): 원래 화면 작은 그림 저장 실패 → 원본 유지"); continue
            }
        }
        do { try nd.write(to: url, options: .atomic) } catch { print("\n  \(name): 저장 실패 → 원본 유지"); continue }
        log += "\(name)\t\(kind)\t\(Int(r.rect.minX))\t\(Int(r.rect.minY))\t\(Int(r.rect.width))\t\(Int(r.rect.height))\t\(sha1Hex(orig))\t\(orig.count)\t\(sha1Hex(nd))\t\(nd.count)\t\(stamp)\t\(cropRuleVersion)\n"
        print(String(format: "\r\u{1B}[K  %d / %d", k + 1, names.count), terminator: "")
    }
    if !dry {
        if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write(log.data(using: .utf8)!); try? h.close() }
        else { try? log.write(to: logURL, atomically: true, encoding: .utf8) }
        print("")
    }
    print("슬라이드 정리\(dry ? " (모의)" : ""): 슬라이드만 \(res.slide)장 · 검은 띠만 \(res.window)장 · 얼굴 화면 줄임 \(res.faces)장 · \(res.before / 1024)KB → \(res.after / 1024)KB")
    return res
}
