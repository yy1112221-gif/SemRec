// 사람이 보는 회의록 PDF: 슬라이드 · 대사 · 반응을 시간 순서로 한 파일에 모은다 (Mac 기본 앱 「미리보기」로 열림)
// 읽는 것: 자료 폴더(resources)의 transcript.txt, slides.tsv, slides_dup.tsv, slides_text.tsv, meta.json, notes.md
// 만드는 것: 기록 폴더 바로 아래 <기록 폴더 이름>.pdf 하나. 같은 이름이 있으면 덮어쓰지 않고 번호를 붙인다. 지우는 것 없음.
import AppKit
import CoreText
import Foundation
import ImageIO

/// 뒤쪽 자료 폴더 이름 (화면 언어와 상관없이 같게)
let resourcesName = "resources"
/// 사람이 여는 기록 폴더. 예전 기록처럼 자료 폴더가 따로 없으면 그 폴더 자체
func recordRoot(_ dir: URL) -> URL { dir.lastPathComponent == resourcesName ? dir.deletingLastPathComponent() : dir }

private struct Row { var t: Double; var end: Double; var who: String?; var text: String; var react: String }
private struct Screen { let t: Double; let file: String; let num: Int; let first: Bool }

private let meNames: Set<String> = ["나", "自分", "Me"], themNames: Set<String> = ["상대", "相手", "Them"]

/// 「얼굴7: 끄덕임×3 · 얼굴10: 끄덕임×4 · 나: 웃음」 → 「끄덕임 ×7 / 나 웃음」 (얼굴 번호는 사람에게 뜻이 없어 합친다)
private func tidyReaction(_ s: String) -> String {
    var order: [String] = [], cnt: [String: Int] = [:]
    for g in s.components(separatedBy: " · ") {
        guard let c = g.range(of: ": ") else { continue }
        let mine = meNames.contains(String(g[..<c.lowerBound]))
        for item in g[c.upperBound...].components(separatedBy: ", ") {
            let p = item.components(separatedBy: "×")
            let k = (mine ? LF("나") + " " : "") + p[0]
            if cnt[k] == nil { order.append(k) }
            cnt[k, default: 0] += p.count > 1 ? Int(p[1]) ?? 1 : 1
        }
    }
    return order.map { cnt[$0]! > 1 ? "\($0) ×\(cnt[$0]!)" : $0 }.joined(separator: "\n")
}

private func readRows(_ dir: URL) -> [Row] {
    guard let s = try? String(contentsOf: dir.appendingPathComponent("transcript.txt"), encoding: .utf8),
          let re = try? NSRegularExpression(pattern: #"^\[(\d+):(\d\d):(\d\d)\] (?:(나|상대|自分|相手|Me|Them): )?(.*)$"#) else { return [] }
    var out: [Row] = []
    for l in s.components(separatedBy: "\n") {
        let ns = l as NSString
        if let m = re.firstMatch(in: l, range: NSRange(location: 0, length: ns.length)) {
            func g(_ i: Int) -> String { m.range(at: i).location == NSNotFound ? "" : ns.substring(with: m.range(at: i)) }
            let hh = Int(g(1)) ?? 0, mm = Int(g(2)) ?? 0, ss = Int(g(3)) ?? 0
            let t = Double(hh * 3600 + mm * 60 + ss)
            out.append(Row(t: t, end: t, who: g(4).isEmpty ? nil : meNames.contains(g(4)) ? "나" : "상대", text: g(5), react: ""))
        } else if let r = l.range(of: "↳ "), !out.isEmpty, l[..<r.lowerBound].allSatisfy({ $0 == " " }) {
            let body = String(l[r.upperBound...])
            out[out.count - 1].react = tidyReaction(body.firstIndex(of: " ").map { String(body[body.index(after: $0)...]) } ?? body)
        }
    }
    return out
}

/// 같은 사람이 이어서 한 말은 한 문단으로. 반응이 붙은 말에서는 끊어, 반응이 그 말 바로 옆에 오게 한다
private func paragraphs(_ rows: [Row], breaks: [Double]) -> [Row] {
    func spaced(_ a: String, _ b: String) -> Bool {   // 일본어·중국어는 붙여 쓰고, 한국어·영어는 띄운다
        guard let x = a.unicodeScalars.last?.value, let y = b.unicodeScalars.first?.value else { return false }
        func cjk(_ v: UInt32) -> Bool { (0x3000...0x30FF).contains(v) || (0x4E00...0x9FFF).contains(v) || (0xFF00...0xFFEF).contains(v) }
        return !(cjk(x) || cjk(y))
    }
    var out: [Row] = []
    for var r in rows {
        r.text = stripFillers(r.text).trimmingCharacters(in: .whitespaces)
        if r.text.isEmpty { if r.react.isEmpty { continue }; r.text = "…" }
        if var p = out.last, p.who == r.who, p.react.isEmpty, r.react.isEmpty, r.t - p.end < 12, r.t - p.t < 40, p.text.count < 160,
           !breaks.contains(where: { $0 > p.t + 1 && $0 <= r.t + 1 }) {
            p.text += (spaced(p.text, r.text) ? " " : "") + r.text; p.end = r.t
            out[out.count - 1] = p
        } else { out.append(r) }
    }
    return out
}

private func readScreens(_ dir: URL) -> (list: [Screen], plain: Set<String>) {
    func tsv(_ n: String) -> [[String]] {
        ((try? String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8)) ?? "").split(separator: "\n")
            .map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
    }
    var ev: [(t: Double, file: String)] = [], num: [String: Int] = [:]
    for (i, p) in tsv("slides.tsv").enumerated() where p.count >= 2 {
        guard let t = Double(p[0]) else { continue }
        ev.append((t, p[1])); num[p[1]] = p[1].range(of: #"^\d{4}_"#, options: .regularExpression) != nil ? Int(p[1].prefix(4)) : i + 1
    }
    let kept = Set(ev.map(\.file))
    var to: [String: String] = [:]
    let dups = tsv("slides_dup.tsv").dropFirst().filter { $0.count >= 3 }
    for p in dups { to[p[0]] = p[2] }
    for p in dups where !kept.contains(p[0]) {
        guard let t = Double(p[1]) else { continue }
        var k = p[2], hop = 0
        while !kept.contains(k), hop < 5, let n = to[k] { k = n; hop += 1 }
        if kept.contains(k) { ev.append((t, k)) }
    }
    ev.sort { $0.t < $1.t }
    var list: [Screen] = [], seen = Set<String>()
    for e in ev where list.last?.file != e.file { list.append(Screen(t: e.t, file: e.file, num: num[e.file] ?? 0, first: seen.insert(e.file).inserted)) }
    let plain = Set(tsv("slides_text.tsv").dropFirst().filter { $0.count >= 3 && $0[2] == "0" }.map { $0[1] })   // 글자가 거의 없는 화면
    return (list, plain)
}

/// PDF에 넣을 그림. 긴 변을 1400으로 줄여 다시 저장한 것이 원래 파일보다 작을 때만 그쪽을 쓴다 (원본 파일은 그대로)
private func compactImage(_ url: URL) -> CGImage? {
    guard let raw = try? Data(contentsOf: url) else { return nil }
    var data = raw
    if let src = CGImageSourceCreateWithData(raw as CFData, nil),
       let small = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1400] as CFDictionary) {
        let d = NSMutableData()
        if let dst = CGImageDestinationCreateWithData(d, "public.jpeg" as CFString, 1, nil) {
            CGImageDestinationAddImage(dst, small, [kCGImageDestinationLossyCompressionQuality: 0.55] as CFDictionary)
            if CGImageDestinationFinalize(dst), d.length < raw.count { data = d as Data }
        }
    }
    // jpg 그대로 PDF에 들어가게 (풀어서 넣으면 몇 배로 커짐)
    if let p = CGDataProvider(data: data as CFData), let i = CGImage(jpegDataProviderSource: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent) { return i }
    return CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
}

private final class Page {
    let W: CGFloat = 595, H: CGFloat = 842, M: CGFloat = 46
    let top: CGFloat = 46, bottom: CGFloat = 52
    let ctx: CGContext, footer: String, regular: String, bold: String
    var y: CGFloat = 0      // 위에서부터 잰 자리
    var n = 0
    static func gray(_ v: CGFloat) -> CGColor { CGColor(gray: v, alpha: 1) }
    static let accent = CGColor(red: 0.16, green: 0.38, blue: 0.85, alpha: 1)
    static let green = CGColor(red: 0.05, green: 0.47, blue: 0.40, alpha: 1)
    static let pill = CGColor(red: 1.0, green: 0.95, blue: 0.84, alpha: 1)
    static let pillText = CGColor(red: 0.55, green: 0.33, blue: 0.02, alpha: 1)

    init(ctx: CGContext, footer: String, regular: String, bold: String) { self.ctx = ctx; self.footer = footer; self.regular = regular; self.bold = bold }
    var width: CGFloat { W - 2 * M }
    var limit: CGFloat { H - bottom }

    func begin() {
        ctx.beginPDFPage(nil); n += 1; y = top
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        let num = lines("\(n)", 8, Page.gray(0.55), width: 60)
        draw(num, x: W - M - CGFloat(CTLineGetTypographicBounds(num[0], nil, nil, nil)), top: H - 34, size: 8)
        draw(Array(lines(footer, 8, Page.gray(0.55), width: width - 60).prefix(1)), x: M, top: H - 34, size: 8)
    }
    func next() { ctx.endPDFPage(); begin() }
    func need(_ h: CGFloat) { if y + h > limit, y > top { next() } }

    func lines(_ s: String, _ size: CGFloat, _ color: CGColor, bold b: Bool = false, width: CGFloat) -> [CTLine] {
        let f = CTFontCreateWithName((b ? bold : regular) as CFString, size, nil)
        var out: [CTLine] = []
        for part in s.components(separatedBy: "\n") {
            let a = NSAttributedString(string: part.isEmpty ? " " : part, attributes: [
                .init(kCTFontAttributeName as String): f, .init(kCTForegroundColorAttributeName as String): color])
            let ts = CTTypesetterCreateWithAttributedString(a)
            var i = 0
            while i < a.length {
                let c = max(1, CTTypesetterSuggestLineBreak(ts, i, Double(width)))
                out.append(CTTypesetterCreateLine(ts, CFRange(location: i, length: c))); i += c
            }
        }
        return out
    }
    func lead(_ size: CGFloat) -> CGFloat { (size * 1.6).rounded() }
    func draw(_ ls: [CTLine], x: CGFloat, top: CGFloat, size: CGFloat) {
        for (i, l) in ls.enumerated() {
            ctx.textPosition = CGPoint(x: x, y: H - top - CGFloat(i) * lead(size) - size * 1.18)
            CTLineDraw(l, ctx)
        }
    }
    /// 이어지는 글 (쪽을 넘으면 다음 쪽으로)
    func flow(_ s: String, _ size: CGFloat, _ color: CGColor, bold b: Bool = false, indent: CGFloat = 0) {
        for l in lines(s, size, color, bold: b, width: width - indent) { need(lead(size)); draw([l], x: M + indent, top: y, size: size); y += lead(size) }
    }
    func rect(_ x: CGFloat, _ top: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: H - top - h, width: w, height: h) }
}

/// 회의록 PDF 만들기. 만든 파일 경로를 돌려준다
@discardableResult
func makeReport(dir: URL) throws -> URL {
    func problem(_ m: String) -> NSError { NSError(domain: "semrec", code: 1, userInfo: [NSLocalizedDescriptionKey: m]) }
    let root = recordRoot(dir), fm = FileManager.default
    let raw = readRows(dir)
    let (screens, plain) = readScreens(dir)
    guard !raw.isEmpty || !screens.isEmpty else { throw problem(L("대본도 슬라이드도 없습니다")) }
    let notes = ((try? String(contentsOf: dir.appendingPathComponent("notes.md"), encoding: .utf8)) ?? "").components(separatedBy: "\n")
    let title = notes.first.flatMap { $0.hasPrefix("# ") ? String($0.dropFirst(2)) : nil } ?? root.lastPathComponent

    // 머리 정보
    let meta = (try? Data(contentsOf: dir.appendingPathComponent("meta.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    let ui = ProcessInfo.processInfo.environment["SEMREC_UI"] ?? "ko"
    // 일시정지한 곳 (쉰 시간은 녹음에 없다)
    let pauses = (meta["pauses"] as? [[String: Any]] ?? []).compactMap { p -> (t: Double, sec: Int)? in
        guard let t = (p["t"] as? NSNumber)?.doubleValue, let s = (p["sec"] as? NSNumber)?.intValue else { return nil }
        return (t, s)
    }
    let rows = paragraphs(raw, breaks: screens.map(\.t) + pauses.map(\.t))
    var info: [String] = []
    if let s = meta["started"] as? String, let d = ISO8601DateFormatter().date(from: s) {
        let f = DateFormatter(); f.locale = Locale(identifier: ["ja": "ja_JP", "en": "en_US"][ui] ?? "ko_KR")
        if ui == "en" { f.setLocalizedDateFormatFromTemplate("yMMMdEjmm") } else { f.dateFormat = ui == "ja" ? "y年M月d日 (E) HH:mm" : "y년 M월 d일 (E) HH:mm" }
        info.append(f.string(from: d))
    }
    let total = max((meta["duration_sec"] as? NSNumber)?.doubleValue ?? (meta["duration"] as? NSNumber)?.doubleValue ?? 0, raw.last?.t ?? 0, screens.last?.t ?? 0)
    let long = total >= 3600
    func clock(_ t: Double) -> String {
        let s = Int(max(0, t))
        return long ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }
    info.append(L("\(max(1, Int((total / 60).rounded())))분"))
    let shown = Set(screens.map(\.file)).count
    if shown > 0 { info.append(L("슬라이드 \(shown)장")) }
    let withReact = rows.filter { !$0.react.isEmpty }.count
    if withReact > 0 { info.append(L("반응 \(withReact)곳")) }

    // 글꼴: 대본에 가장 많은 글자에 맞춘다 (모두 Mac에 기본으로 있고, 쓰인 글자만 PDF에 들어감)
    let sample = raw.map(\.text).joined().unicodeScalars
    let kana = sample.filter { (0x3040...0x30FF).contains($0.value) }.count, hangul = sample.filter { (0xAC00...0xD7A3).contains($0.value) }.count
    let fonts = kana > hangul ? ("HiraginoSans-W3", "HiraginoSans-W6") : ("AppleSDGothicNeo-Regular", "AppleSDGothicNeo-Bold")

    // 덮어쓰지 않는다 (미리보기에서 적은 메모가 있을 수 있음)
    var out = root.appendingPathComponent(root.lastPathComponent + ".pdf"), k = 2
    while fm.fileExists(atPath: out.path) { out = root.appendingPathComponent("\(root.lastPathComponent) (\(k)).pdf"); k += 1 }
    let tmp = dir.appendingPathComponent(".report-\(ProcessInfo.processInfo.processIdentifier).pdf")
    var box = CGRect(x: 0, y: 0, width: 595, height: 842)
    guard let ctx = CGContext(tmp as CFURL, mediaBox: &box, [kCGPDFContextTitle: title, kCGPDFContextCreator: "SemRec"] as CFDictionary) else { throw problem(L("PDF를 만들 수 없습니다")) }
    let p = Page(ctx: ctx, footer: title, regular: fonts.0, bold: fonts.1)
    var outline: [[String: Any]] = []
    func mark(_ name: String) { outline.append([kCGPDFOutlineTitle as String: name, kCGPDFOutlineDestination as String: p.n]) }

    p.begin()
    p.flow(title, 20, Page.gray(0.08), bold: true)
    p.y += 4
    p.flow(info.joined(separator: "  ·  "), 10, Page.gray(0.35))
    if let q = (try? Data(contentsOf: dir.appendingPathComponent("quality.json"))).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
       q["status"] as? String != "ok", let r = q["reasons"] as? [String], !r.isEmpty { p.flow(r.joined(separator: " / "), 9, Page.pillText) }
    p.flow(L("받아쓰기는 기계가 한 것이라 틀린 곳이 있을 수 있습니다. 녹음과 원본 자료는 함께 있는 resources 폴더에 있습니다."), 8, Page.gray(0.55))
    p.y += 8

    var images: [String: CGImage] = [:]
    let tw: CGFloat = long ? 50 : 40, ww: CGFloat = rows.contains { $0.who != nil } ? (ui == "en" ? 36 : 32) : 0, rw: CGFloat = withReact > 0 ? 92 : 0
    let tx = p.M + tw + ww, textW = p.width - tw - ww - (rw > 0 ? rw + 12 : 0), S: CGFloat = 10

    func drawScreen(_ i: Int) {
        let s = screens[i]
        if images[s.file] == nil { images[s.file] = compactImage(dir.appendingPathComponent("slides").appendingPathComponent(s.file)) }
        let img = images[s.file]
        var w: CGFloat = 0, h: CGFloat = 0
        if let g = img {
            let r = CGFloat(g.width) / CGFloat(max(1, g.height))
            let maxW: CGFloat = !s.first ? 120 : plain.contains(s.file) ? 210 : min(410, max(210, CGFloat(g.width) * 0.6))
            let maxH: CGFloat = !s.first ? 72 : 265
            w = min(maxW, maxH * r); h = w / r
        }
        p.y += p.y > p.top ? 12 : 0
        p.need(24 + h + 40)     // 제목·그림·첫 줄은 같은 쪽에
        ctx.setFillColor(Page.accent); ctx.fill(p.rect(p.M, p.y + 2, 3, 13))
        let name = L("슬라이드 \(s.num)") + (s.first ? "" : L(" (다시)"))
        let head = p.lines(name, 11, Page.gray(0.1), bold: true, width: 260)
        p.draw(head, x: p.M + 10, top: p.y, size: 11)
        let end = i + 1 < screens.count ? screens[i + 1].t : total
        let range = p.lines("\(clock(s.t)) – \(clock(max(end, s.t)))", 9, Page.gray(0.45), width: 160)
        p.draw(range, x: p.W - p.M - CGFloat(CTLineGetTypographicBounds(range[0], nil, nil, nil)), top: p.y + 1.5, size: 9)
        if s.first { mark("\(clock(s.t))  \(name)"); ctx.addDestination("s\(s.num)" as CFString, at: CGPoint(x: 0, y: p.H - p.y + 10)) }
        p.y += 24
        if let g = img {
            let r = p.rect(p.M + 10, p.y, w, h)
            ctx.interpolationQuality = .high
            ctx.draw(g, in: r)
            ctx.setStrokeColor(Page.gray(0.85)); ctx.setLineWidth(0.5); ctx.stroke(r)
            if !s.first { ctx.setDestination("s\(s.num)" as CFString, for: r) }   // 누르면 큰 그림으로
            p.y += h + 10
        }
    }
    func drawRow(_ r: Row) {
        let ls = p.lines(r.text, S, Page.gray(0.12), width: textW)
        let rl = r.react.isEmpty ? [] : p.lines(r.react, 8.5, Page.pillText, width: rw - 12)
        let rh = rl.isEmpty ? 0 : CGFloat(rl.count) * p.lead(8.5) + 4
        p.need(max(p.lead(S) * CGFloat(min(ls.count, 3)), rh))
        p.draw(p.lines(clock(r.t), 8.5, Page.gray(0.5), width: tw), x: p.M, top: p.y + 1.5, size: 8.5)
        if let w = r.who { p.draw(p.lines(LF(w), 9, w == "나" ? Page.green : Page.accent, bold: true, width: ww + 10), x: p.M + tw, top: p.y + 1, size: 9) }
        let n0 = p.n, y0 = p.y
        if !rl.isEmpty {
            ctx.setFillColor(Page.pill)
            ctx.addPath(CGPath(roundedRect: p.rect(p.W - p.M - rw, p.y, rw, rh), cornerWidth: 5, cornerHeight: 5, transform: nil)); ctx.fillPath()
            p.draw(rl, x: p.W - p.M - rw + 6, top: p.y + 2, size: 8.5)
        }
        for l in ls { p.need(p.lead(S)); p.draw([l], x: tx, top: p.y, size: S); p.y += p.lead(S) }
        if p.n == n0 { p.y = max(p.y, y0 + rh) }
        p.y += 5
    }

    func drawPause(_ x: (t: Double, sec: Int)) {
        let s = x.sec < 60 ? L("일시정지 · \(x.sec)초 쉼") : L("일시정지 · \(Int((Double(x.sec) / 60).rounded()))분 쉼")
        p.need(26); p.y += 4
        let l = p.lines(s, 9, Page.gray(0.45), width: p.width), w = CGFloat(CTLineGetTypographicBounds(l[0], nil, nil, nil)), x0 = (p.W - w) / 2
        ctx.setFillColor(Page.gray(0.85))
        ctx.fill(p.rect(p.M, p.y + 7, x0 - 10 - p.M, 0.7)); ctx.fill(p.rect(x0 + w + 10, p.y + 7, x0 - 10 - p.M, 0.7))
        p.draw(l, x: x0, top: p.y, size: 9)
        p.y += 20
    }
    var si = 0, pi = 0, lastMark = -600.0
    /// t 까지의 슬라이드와 쉰 곳을 시간 순서로 그린다
    func drawUntil(_ t: Double) {
        while true {
            let s = si < screens.count ? screens[si].t : .infinity, q = pi < pauses.count ? pauses[pi].t : .infinity
            if q <= s, q <= t { drawPause(pauses[pi]); pi += 1 }
            else if s < .infinity, s <= t { drawScreen(si); si += 1 }
            else { return }
        }
    }
    for r in rows {
        drawUntil(r.t + 1)
        if screens.count < 3, r.t - lastMark >= 300 { mark(clock(r.t)); lastMark = r.t }   // 슬라이드가 거의 없으면 5분마다 책갈피
        drawRow(r)
    }
    drawUntil(.greatestFiniteMagnitude)

    // 확인할 곳 (notes.md 의 첫 「확인 필요」 부분)
    let heads: Set<String> = ["## 확인 필요", "## 要確認", "## To check"]
    if let a = notes.firstIndex(where: { heads.contains($0.trimmingCharacters(in: .whitespaces)) }) {
        let body = notes[(a + 1)...].prefix { !$0.hasPrefix("## ") && !$0.hasPrefix("[") }
        p.y += 18; p.need(90)
        mark(L("확인할 곳"))
        p.flow(L("확인할 곳"), 14, Page.gray(0.08), bold: true)
        for l in body where !l.trimmingCharacters(in: .whitespaces).isEmpty {
            if l.hasPrefix("**") { p.y += 6; p.need(40); p.flow(l.replacingOccurrences(of: "**", with: ""), 10, Page.gray(0.2), bold: true) }
            else { p.flow(l.hasPrefix("- ") ? "・" + l.dropFirst(2) : l, 9, Page.gray(0.25), indent: 6) }
        }
    }
    ctx.endPDFPage()
    if !outline.isEmpty { CGPDFContextSetOutline(ctx, [kCGPDFOutlineChildren as String: outline] as CFDictionary) }
    ctx.closePDF()
    guard let made = CGPDFDocument(tmp as CFURL), made.numberOfPages == p.n else { throw problem(L("PDF를 만들 수 없습니다")) }
    try fm.moveItem(at: tmp, to: out)
    return out
}

/// 받아쓰기 뒤에 부른다. PDF가 실패해도 대본·노트는 이미 있으므로 멈추지 않고 알리기만 한다
func finishReport(_ dir: URL) {
    phaseLine("pdf")
    do { print("만든 파일: \(try makeReport(dir: dir).lastPathComponent) (보기용 회의록)") }
    catch { print("[주의] " + L("회의록 PDF를 만들지 못했습니다: \(error.localizedDescription)")) }
}
