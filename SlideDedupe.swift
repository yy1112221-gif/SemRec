import CoreGraphics
import Foundation
import ImageIO
import Vision

// 녹화 후 중복 슬라이드 정리: 같은 화면은 완성본 한 장만 slides/ 에 남긴다 (받아쓰기 단계에서 자동)
//   semrec notes <폴더> --keep-all-slides  → 이번에는 정리하지 않음
//   semrec dedupe <폴더>                   → 모의: 무엇이 중복인지 목록만 출력 (아무것도 바꾸지 않음)
// 대상(허용 목록): <폴더>/slides.tsv 에 적힌 slides/NNNN_HHMMSS.jpg 와 같은 이름의 slides/full/ 작은 그림만.
// 중복으로 보는 조건 (애매하면 남긴다. 2026-12-19 손으로 정리한 21개 기록 760장과 비교해 맞춘 값):
//   1) 얼굴 화면(갤러리·발표자 영상)끼리 글자(이름표)가 60% 이상 겹치고, 새로운 글줄이 없음 → 한 장
//   2) 글자의 90%(그림이 거의 같으면 80%) 이상이 다른 장에 들어 있고, 그 장의 그림에도 이 장의 내용이 남아 있음
//      (단계별로 채워진 화면·필기 과정). 글자가 적은 제목 화면은 글줄까지 같아야 하고, 글자가 거의 없으면 그림이 같아야 한다.
//   3) 참가자 목록 옆에 발표자 영상이 크게 나온 화면끼리 글자가 80% 이상 겹치고 새 글줄·구성 변화가 없음 (표정만 바뀜)
//   슬라이드만 잘라내지 못한 화면(참가자 이름이 섞임)은 더 엄격하게 본다.
// 안전: 지우지 않고 <폴더>/_backup_slides/ 로 옮긴다. 복사본의 지문(sha1)을 대조한 뒤에만 원래 자리에서 뺀다.
//       옮긴 파일은 <폴더>/slides_dup.tsv 에 남긴다. 다시 받아쓰기를 돌려도 번호와 「같은 화면」 표시가 유지된다.
//       남는 장에 없는 글자(떴다 사라진 채팅 등)는 노트에 글로 남긴다.

struct SlideDup {
    let file: String
    let t: Double
    let kept: String
    let extra: [String]
    let why: String
}

private struct Thumb { let w = 160, h = 90; var g: [Float] }

private func thumb(_ url: URL) -> (Thumb, Double)? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    var b = [UInt8](repeating: 0, count: 160 * 90)
    let ok = b.withUnsafeMutableBytes { p -> Bool in
        guard let c = CGContext(data: p.baseAddress, width: 160, height: 90, bitsPerComponent: 8, bytesPerRow: 160,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
        c.interpolationQuality = .high
        c.draw(img, in: CGRect(x: 0, y: 0, width: 160, height: 90))
        return true
    }
    return ok ? (Thumb(g: b.map(Float.init)), Double(img.width) / Double(max(1, img.height))) : nil
}

/// a 에서 내용이 있는 칸 중 b 에서 사라지거나 바뀐 칸의 비율 (0 = a 의 내용이 b 에 그대로 있음)
private func lost(_ a: Thumb, _ b: Thumb) -> Double {
    let cw = 8, ch = 6
    var n = 0, gone = 0
    for cy in 0..<(a.h / ch) { for cx in 0..<(a.w / cw) {
        var ma: Float = 0, mb: Float = 0
        for y in 0..<ch { for x in 0..<cw { let i = (cy * ch + y) * a.w + cx * cw + x; ma += a.g[i]; mb += b.g[i] } }
        ma /= Float(cw * ch); mb /= Float(cw * ch)
        var va: Float = 0, vb: Float = 0, cov: Float = 0
        for y in 0..<ch { for x in 0..<cw {
            let i = (cy * ch + y) * a.w + cx * cw + x
            let p = a.g[i] - ma, q = b.g[i] - mb
            va += p * p; vb += q * q; cov += p * q
        } }
        let sa = (va / Float(cw * ch)).squareRoot()
        if sa < 6 { continue }        // 빈 칸은 세지 않음 (나중에 채워지는 자리)
        n += 1
        if cov / max(1, (va * vb).squareRoot()) < 0.6 { gone += 1 }
    } }
    return n == 0 ? 0 : Double(gone) / Double(n)
}

private func grams(_ s: String) -> Set<String> {
    let a = Array(s.filter { !$0.isWhitespace && !$0.isPunctuation })
    return a.count < 2 ? [] : Set((0..<(a.count - 1)).map { String(a[$0...$0 + 1]) })
}

/// 자르기 단계(crop.tsv)의 판정: 파일 이름 → slide / window / faces / none
private func cropKinds(_ dir: URL) -> [String: String] {
    let s = (try? String(contentsOf: dir.appendingPathComponent("slides/crop.tsv"), encoding: .utf8)) ?? ""
    var out: [String: String] = [:]
    for l in s.split(separator: "\n") {
        let p = l.split(separator: "\t", omittingEmptySubsequences: false)
        if p.count > 1 { out[String(p[0])] = String(p[1]) }
    }
    return out
}

/// 얼굴이 화면에서 차지하는 정도: 2 = 얼굴 화면, 1 = 참가자 목록 등과 함께 발표자 영상이 크게 보임, 0 = 아님
/// (사진이 든 슬라이드를 얼굴 화면으로 보지 않게 넓이도 본다)
private func faceLevel(_ url: URL) -> Int {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return 0 }
    let req = VNDetectFaceRectanglesRequest()
    try? VNImageRequestHandler(cgImage: img, options: [:]).perform([req])
    let b = (req.results ?? []).map(\.boundingBox)
    let area = b.reduce(0) { $0 + $1.width * $1.height }, big = b.map(\.width).max() ?? 0
    if area >= 0.04, big >= 0.12 || b.filter({ $0.width >= 0.04 }).count >= 3 { return 2 }
    return area >= 0.014 && big >= 0.08 ? 1 : 0
}

/// 무엇이 중복인지 고르기만 한다 (파일은 바꾸지 않음). slides 의 lines 는 걸러내기 전 글자.
func findDuplicateSlides(dir: URL, slides: [SlideInfo]) -> [SlideDup] {
    let sdir = dir.appendingPathComponent("slides")
    let kinds = cropKinds(dir)
    struct Item { let i: Int; let g: Set<String>; let lines: [(n: Int, g: Set<String>)]; let th: Thumb; let ratio: Double; let cropped: Bool; let face: Bool; let video: Bool }
    var items: [Item] = []
    for (i, s) in slides.enumerated() where s.file.range(of: #"^\d{4}_\d{6}\.jpg$"#, options: .regularExpression) != nil {
        let url = sdir.appendingPathComponent(s.file)
        guard let (th, r) = thumb(url) else { continue }
        let g = grams(s.lines.joined()), kind = kinds[s.file]
        let level = kind == "faces" ? 2 : kind == "slide" ? 0 : faceLevel(url)
        let face = level == 2 && g.count < 220
        items.append(Item(i: i, g: g, lines: s.lines.map { ($0.count, grams($0)) }, th: th, ratio: r, cropped: kind == "slide", face: face, video: level > 0 && !face))
    }
    // 내용이 많은 것부터(같으면 나중 것부터) 남기고, 나머지는 이미 남긴 장에 그대로 들어 있을 때만 뺀다
    let order = items.sorted { $0.g.count != $1.g.count ? $0.g.count > $1.g.count : $0.i > $1.i }
    var kept: [Item] = []
    var out: [SlideDup] = []
    func inside(_ a: Item, _ b: Item) -> Double { a.g.isEmpty ? 0 : Double(a.g.intersection(b.g).count) / Double(a.g.count) }
    // a 에만 있는 글줄이 있는가 (minLen 글자 이상, 겹침이 share 미만)
    func newLine(_ a: Item, _ b: Item, _ minLen: Int, _ share: Double) -> Bool {
        a.lines.contains { $0.n >= minLen && $0.g.count >= 3 && Double($0.g.intersection(b.g).count) < share * Double($0.g.count) }
    }
    func extras(_ a: Item, _ b: Item) -> [String] {
        zip(slides[a.i].lines, a.lines).filter { $0.1.n >= 12 && Double($0.1.g.intersection(b.g).count) < 0.3 * Double($0.1.g.count) }.map(\.0)
    }
    for a in order {
        var best: (k: Item, score: Double, why: String)?
        for k in kept where k.face == a.face {
            let c = inside(a, k)
            if a.face {
                if (c >= 0.6 || a.g.count < 15) && !newLine(a, k, 4, 0.4), c > (best?.score ?? -1) { best = (k, c, "얼굴 화면") }
                continue
            }
            guard abs(k.ratio - a.ratio) < 0.06 else { continue }
            let l = lost(a.th, k.th)
            var ok = false
            // 참가자 목록이 함께 보이는 발표자 영상끼리: 새 글줄(채팅 등)이 없고 화면 구성이 같으면 표정 차이로 본다
            if a.video && k.video && c >= 0.8 && l < 0.3 && !newLine(a, k, 6, 0.4) { ok = true }
            else if !a.cropped && l >= 0.05 { continue }
            else if a.g.count < 15 { ok = l < 0.03 && lost(k.th, a.th) < 0.03 && a.lines.allSatisfy { $0.g.subtracting(k.g).count <= 1 } }
            else if a.g.count < 60 { ok = (c >= 0.9 && l < 0.14 || c >= 0.8 && l < 0.09) && a.lines.allSatisfy { $0.g.subtracting(k.g).count <= 1 } }
            else { ok = (c >= 0.9 && l < 0.14 || c >= 0.8 && l < 0.09) && (a.cropped || !newLine(a, k, 6, 0.3)) }
            let near = -Double(abs(k.i - a.i))
            if ok, best == nil || near > best!.score { best = (k, near, String(format: "글자 %.0f%% 포함, 그림 차이 %.0f%%", c * 100, l * 100)) }
        }
        if let b = best { out.append(SlideDup(file: slides[a.i].file, t: slides[a.i].t, kept: slides[b.k.i].file, extra: extras(a, b.k), why: b.why)) }
        else { kept.append(a) }
    }
    return out.sorted { $0.t < $1.t }
}

private func clean(_ s: String) -> String { s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }

func loadSlideDups(_ dir: URL) -> [SlideDup] {
    let s = (try? String(contentsOf: dir.appendingPathComponent("slides_dup.tsv"), encoding: .utf8)) ?? ""
    return s.split(separator: "\n").dropFirst().compactMap { l in
        let p = l.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard p.count >= 5, let t = Double(p[1]) else { return nil }
        return SlideDup(file: p[0], t: t, kept: p[2], extra: p[4].isEmpty ? [] : p[4].components(separatedBy: " ¦ "), why: p[3])
    }
}

/// 중복을 _backup_slides/ 로 옮긴다. 실제로 옮긴 것만 돌려준다.
func moveDuplicateSlides(dir: URL, dups: [SlideDup]) -> [SlideDup] {
    let fm = FileManager.default
    let logURL = dir.appendingPathComponent("slides_dup.tsv"), tsvURL = dir.appendingPathComponent("slides.tsv")
    let bdir = dir.appendingPathComponent("_backup_slides")
    guard !dups.isEmpty, let tsv = try? Data(contentsOf: tsvURL) else { return [] }
    // 사본을 만들고 지문 대조. 이미 사본이 있으면 같은 내용일 때만 통과 (덮어쓰지 않음)
    func backup(_ rel: String) -> (sha: String, bytes: Int)? {
        let a = dir.appendingPathComponent(rel), b = bdir.appendingPathComponent(rel)
        guard let d = try? Data(contentsOf: a) else { return nil }
        try? fm.createDirectory(at: b.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: b.path) { try? d.write(to: b, options: .atomic) }
        guard let c = try? Data(contentsOf: b), sha1Hex(c) == sha1Hex(d) else { return nil }
        return (sha1Hex(d), d.count)
    }
    // 처음 정리할 때의 목록 원본도 남긴다
    let t0 = bdir.appendingPathComponent("slides.tsv")
    try? fm.createDirectory(at: bdir, withIntermediateDirectories: true)
    if !fm.fileExists(atPath: t0.path) {
        guard (try? tsv.write(to: t0, options: .atomic)) != nil else { print("백업 실패 → 중복 정리 건너뜀"); return [] }
    }
    let gone = Set(dups.map(\.file))
    let stamp = ISO8601DateFormatter().string(from: Date())
    var ready: [(d: SlideDup, rels: [(String, String, Int)])] = []
    for d in dups {
        guard !gone.contains(d.kept), imageSize((try? Data(contentsOf: dir.appendingPathComponent("slides/\(d.kept)"))) ?? Data()) != nil else {
            print("  \(d.file): 남길 그림을 열 수 없음 → 그대로 둠"); continue
        }
        var rels: [(String, String, Int)] = [], ok = true
        for rel in ["slides/\(d.file)", "slides/full/\(d.file)"] where fm.fileExists(atPath: dir.appendingPathComponent(rel).path) {
            if let b = backup(rel) { rels.append((rel, b.sha, b.bytes)) } else { ok = false }
        }
        if ok, !rels.isEmpty { ready.append((d, rels)) } else { print("  \(d.file): 백업 대조 실패 → 그대로 둠") }
    }
    guard !ready.isEmpty else { return [] }
    // 기록을 먼저 쓰고, 목록을 고친 다음, 마지막에 원래 자리에서 뺀다 (중간에 멈춰도 잃는 것이 없게)
    let oldLog = (try? String(contentsOf: logURL, encoding: .utf8)) ?? "file\tt\tkept\treason\textra\tsha1\tbytes\tdate\n"
    let rows = ready.map { r in "\(r.d.file)\t\(r.d.t)\t\(r.d.kept)\t\(r.d.why)\t\(r.d.extra.map(clean).joined(separator: " ¦ "))\t\(r.rels[0].1)\t\(r.rels[0].2)\t\(stamp)" }
    let moved = Set(ready.map(\.d.file))
    let lines = String(decoding: tsv, as: UTF8.self).split(separator: "\n").filter { l in !moved.contains(l.split(separator: "\t").last.map(String.init) ?? "") }
    do {
        try (oldLog + rows.joined(separator: "\n") + "\n").write(to: logURL, atomically: true, encoding: .utf8)
        try (lines.joined(separator: "\n") + "\n").write(to: tsvURL, atomically: true, encoding: .utf8)
    } catch { print("기록 저장 실패 → 중복 정리 건너뜀"); try? oldLog.write(to: logURL, atomically: true, encoding: .utf8); return [] }
    for r in ready { for (rel, _, _) in r.rels {
        try? fm.removeItem(at: dir.appendingPathComponent(rel))
    } }
    return ready.map(\.d)
}

/// semrec dedupe <폴더> — 모의. 목록만 출력한다.
func runDedupeDry(dir: URL) {
    guard let tsv = try? String(contentsOf: dir.appendingPathComponent("slides.tsv"), encoding: .utf8) else { print("slides.tsv 없음"); exit(1) }
    var slides: [SlideInfo] = []
    for l in tsv.split(separator: "\n") {
        let p = l.split(separator: "\t")
        guard p.count >= 2, let t = Double(p[0]) else { continue }
        var s = SlideInfo(t: t, file: String(p[1]))
        let cache = ProcessInfo.processInfo.environment["SEMREC_OCRCACHE"].map { URL(fileURLWithPath: $0).appendingPathComponent(s.file + ".txt") }
        if let c = cache, let x = try? String(contentsOf: c, encoding: .utf8) { s.lines = x.components(separatedBy: "\n").filter { !$0.isEmpty } }
        else {
            let r = ocrSlide(dir.appendingPathComponent("slides/\(s.file)"))
            s.lines = r.lines; s.qr = r.qr
            if let c = cache { try? s.lines.joined(separator: "\n").write(to: c, atomically: true, encoding: .utf8) }
        }
        slides.append(s)
    }
    let dups = findDuplicateSlides(dir: dir, slides: slides)
    for d in dups { print("DUP\t\(d.file)\t\(d.kept)\t\(d.why)\t\(d.extra.joined(separator: " ¦ "))") }
    print("모의: \(slides.count)장 중 중복 \(dups.count)장 → 남는 것 \(slides.count - dups.count)장 (바꾼 것 없음)")
}
