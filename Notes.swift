// 받아쓰기 + 노트 + 자동 점검
// 만드는 파일 (모두 새로 쓰기만 함, 지우지 않음):
//   transcript.txt  대본 (문장마다 시각)
//   slides_text.tsv 슬라이드별 글자(OCR)·QR
//   notes.md        슬라이드 그림 + 글자 + 그때 한 말 (사람이 보는 노트)
//   ai_pack.md      AI에 넣을 압축본 (정보 있는 슬라이드 글자 + 대본 + 확인 필요 목록)
//   quality.json    품질 판정 (ok / warn / fail) — 지우지는 않고 표시만

import AVFoundation
import CoreMedia
import Foundation
import ImageIO
import Speech
import Vision

/// 녹음 맨 앞이 완전히 조용할 때(마이크 끔·재생 전) 받아쓰기가 지어낸 한두 글자(「あ」)를 뺀다.
/// 조용한 구간의 긴 문장은 시각이 어긋난 진짜 말일 수 있어서(예전 기록 43건에서 확인) 건드리지 않는다.
/// 그 문장 앞뒤 0.3초까지 봐서 가장 큰 0.1초가 -75dB 아래일 때만 뺀다 (사람 말은 작아도 -60dB 위). 읽지 못하면 그대로 둔다.
func dropSilent(_ segs: [Seg], url: URL) -> [Seg] {
    guard segs.contains(where: { $0.start < 3 && $0.text.count <= 2 }), let f = try? AVAudioFile(forReading: url) else { return segs }
    let rate = f.processingFormat.sampleRate, win = AVAudioFrameCount(rate / 10)
    guard win > 0, let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: win * 100) else { return segs }
    var loud: [Float] = []          // 0.1초마다의 크기
    while f.framePosition < min(f.length, AVAudioFramePosition(rate * 10)) {   // 맨 앞 10초만 보면 된다
        guard (try? f.read(into: buf, frameCount: win * 100)) != nil, buf.frameLength > 0, let ch = buf.floatChannelData else { return segs }
        var i = 0
        let n = Int(buf.frameLength), w = Int(win), chans = Int(buf.format.channelCount)
        while i < n {
            let e = min(n, i + w)
            var best: Float = 0
            for c in 0..<chans { var s: Float = 0; for k in i..<e { let v = ch[c][k]; s += v * v }; best = max(best, s / Float(e - i)) }
            loud.append(best.squareRoot()); i = e
        }
    }
    let floor: Float = 0.000178     // -75dB
    return segs.filter { s in
        guard s.start < 3, s.text.count <= 2 else { return true }
        let a = max(0, Int((s.start - 0.3) * 10)), b = min(loud.count, Int((s.end + 0.3) * 10) + 1)
        return a >= b || loud[a..<b].max()! >= floor
    }
}

struct Seg {
    var start: Double
    var end: Double
    var text: String
    var conf: Double?
    var who: String? = nil   // 마이크도 녹음했을 때: "나" / "상대"
}

struct SlideInfo {
    let t: Double
    let file: String
    var lines: [String] = []
    var qr: [String] = []
    var text: String { lines.joined(separator: " / ") }
    var informative = true
    var dupOf: String? = nil   // 중복이라 _backup_slides 로 옮긴 장이면, 대신 남긴 그림의 파일 이름
    var num = 0                // 노트에 쓰는 번호 (중복을 빼도 바뀌지 않게 파일 이름의 번호를 쓴다)
}

// MARK: 슬라이드 글자 읽기 (macOS Vision, 인터넷 안 씀)

func ocrSlide(_ url: URL) -> (lines: [String], qr: [String]) {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return ([], []) }
    let text = VNRecognizeTextRequest()
    text.recognitionLevel = .accurate
    text.recognitionLanguages = ["ja-JP", "ko-KR", "en-US"]
    text.usesLanguageCorrection = true
    let qr = VNDetectBarcodesRequest()
    qr.symbologies = [.qr]
    let h = VNImageRequestHandler(cgImage: img, options: [:])
    try? h.perform([text, qr])
    // 위→아래, 왼→오른 순서
    let obs = (text.results ?? []).sorted {
        abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.015 ? $0.boundingBox.midY > $1.boundingBox.midY : $0.boundingBox.minX < $1.boundingBox.minX
    }
    let lines = obs.compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    let codes = (qr.results ?? []).compactMap { $0.payloadStringValue }
    return (lines, Array(Set(codes)))
}

// MARK: 숫자 뽑기 (12兆4796億円, 15,000講座, 700名 …)

struct Num {
    let value: Double
    let text: String
    let counter: String
}

func normalizeDigits(_ s: String) -> String {
    var out = ""
    for ch in s {
        if let v = ch.unicodeScalars.first?.value, (0xFF10...0xFF19).contains(v) {
            out.append(Character(UnicodeScalar(v - 0xFF10 + 0x30)!))
        } else if ch == "，" { out.append(",") } else if ch == "．" { out.append(".") } else { out.append(ch) }
    }
    // 숫자 사이의 쉼표, 「12兆 500億」의 단위 뒤 띄어쓰기 제거
    return out.replacingOccurrences(of: #"(?<=\d),(?=\d{3})"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #"(?<=[兆億万])\s+(?=\d)"#, with: "", options: .regularExpression)
}

func extractNumbers(_ raw: String) -> [Num] {
    let s = normalizeDigits(raw)
    let pattern = #"((?:\d+(?:\.\d+)?\s?[兆億万])+(?:\d+(?:\.\d+)?)?|\d+(?:\.\d+)?)"#
    guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
    let ns = s as NSString
    var out: [Num] = []
    for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
        let tok = ns.substring(with: m.range)
        var value = 0.0, cur = ""
        for ch in tok where ch != " " {
            // 주의: 兆·億·万 도 Character.isNumber 가 true 라서 단위를 먼저 본다
            if !"兆億万".contains(ch), ch.isASCII, ch.isNumber || ch == "." { cur.append(ch); continue }
            let mul: Double = ch == "兆" ? 1e12 : ch == "億" ? 1e8 : ch == "万" ? 1e4 : 1
            value += (Double(cur) ?? 0) * mul
            cur = ""
        }
        value += Double(cur) ?? 0
        // 숫자 뒤의 단위 글자 (円, 名, 講座, %, 人 …)
        let after = ns.substring(from: m.range.location + m.range.length).trimmingCharacters(in: .whitespaces)
        var counter = ""
        for ch in after {
            if (ch.isASCII && ch.isNumber) || ch.isWhitespace || ch.isPunctuation || counter.count >= 2 { break }
            counter.append(ch)
        }
        if value < 10 || counter.isEmpty { continue }
        out.append(Num(value: value, text: tok, counter: counter))
    }
    return out
}

// MARK: 고유명사 후보 (슬라이드 글자에서 뽑아 음성인식 힌트로)

func vocabulary(from texts: [String], extra: [String]) -> [String] {
    var count: [String: Int] = [:]
    let pats = [#"[ァ-ヴー・]{3,}"#, #"[A-Za-z][A-Za-z0-9&\.\-]{1,}"#, #"[一-龥々]{2,6}"#]
    for t in texts {
        for p in pats {
            guard let re = try? NSRegularExpression(pattern: p) else { continue }
            let ns = t as NSString
            for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                let w = ns.substring(with: m.range)
                count[w, default: 0] += 1
            }
        }
    }
    let common: Set<String> = ["The", "and", "for", "with", "of", "to", "in"]
    let ranked = count.filter { !common.contains($0.key) }.sorted { $0.value > $1.value }.map { $0.key }
    var seen = Set<String>()
    return (extra + ranked).filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(120).map { $0 }
}

// MARK: 날짜·마감 언급

func deadlineMentions(_ s: String) -> Bool {
    let date = #"(\d{1,2}\s?月\s?\d{0,2}\s?日?|\d{1,2}/\d{1,2}|上旬|中旬|下旬|月末|\d{1,2}\s?時|\d{1,2}:\d{2})"#
    let key = #"(締め?切|締切|期限|〆|まで|エントリー|応募|開始|予定|選考|面接|提出|案内|アンケート|마감|까지|deadline)"#
    return s.range(of: date, options: .regularExpression) != nil && s.range(of: key, options: .regularExpression) != nil
}

// MARK: 소리 크기 (받아쓰기가 빈 구간에 소리가 있었는지)

func rms(_ file: AVAudioFile, from: Double, to: Double) -> Float {
    let sr = file.processingFormat.sampleRate
    let start = AVAudioFramePosition(max(0, from) * sr)
    let n = AVAudioFrameCount(max(0, min(to - from, 120)) * sr)
    guard n > 0, start < file.length, let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: n) else { return 0 }
    file.framePosition = start
    try? file.read(into: buf, frameCount: n)
    guard let ch = buf.floatChannelData, buf.frameLength > 0 else { return 0 }
    var sum: Float = 0
    for i in 0..<Int(buf.frameLength) { sum += ch[0][i] * ch[0][i] }
    return (sum / Float(buf.frameLength)).squareRoot()
}

// MARK: 군말 빼기 (AI용 압축본에만 적용, 대본 원문은 그대로)

func stripFillers(_ t: String) -> String {
    var s = t
    for p in [#"(えーっと|えーと|えっと|えと|あのー|あのう|えー|うーん|んー)[、,\s]*"#, #"(?<=^|[、。\s])(あの|まあ|まぁ|なんか|その)[、\s]+"#] {
        s = s.replacingOccurrences(of: p, with: "", options: .regularExpression)
    }
    return s.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
}

// MARK: 본체

func makeNotes(dir: URL, lang: String, title: String?, company: String? = nil, words: [String] = [], audio: URL? = nil, keepAllSlides: Bool = false) async throws {
    let fm = FileManager.default
    // audio: 음성 파일 받아쓰기(semrec file)일 때 원본 파일. 없으면 녹화 폴더의 audio.m4a
    let audioURL = audio ?? dir.appendingPathComponent("audio.m4a")
    guard fm.fileExists(atPath: audioURL.path) else { fail(L("음성 파일이 없습니다: \(audioURL.path)")) }

    // 1) 슬라이드 글자부터 읽는다 (고유명사를 음성인식 힌트로 쓰기 위해)
    var slides: [SlideInfo] = []
    if let tsv = try? String(contentsOf: dir.appendingPathComponent("slides.tsv"), encoding: .utf8) {
        for line in tsv.split(separator: "\n") {
            let p = line.split(separator: "\t")
            if p.count >= 2, let t = Double(p[0]) { slides.append(SlideInfo(t: t, file: String(p[1]))) }
        }
    }
    // 글자를 읽기 전에 슬라이드만 잘라낸다 (회의 앱 메뉴·참가자 칸 글자가 섞이지 않게)
    if !slides.isEmpty { cropSlides(dir: dir) }
    if !slides.isEmpty { phaseLine("ocr"); print("슬라이드 글자 읽는 중 (\(slides.count)장)…") }
    for i in slides.indices {
        let r = ocrSlide(dir.appendingPathComponent("slides").appendingPathComponent(slides[i].file))
        slides[i].lines = r.lines
        slides[i].qr = r.qr
        print(String(format: "\r\u{1B}[K  슬라이드 %d / %d", i + 1, slides.count), terminator: "")
    }
    if !slides.isEmpty { print("") }
    // 중복 슬라이드: 완성본 한 장만 남기고 나머지는 _backup_slides 로 옮긴다 (SlideDedupe.swift). 번호는 그대로
    for i in slides.indices { slides[i].num = i + 1 }
    let byName = slides.allSatisfy { $0.file.range(of: #"^\d{4}_\d{6}\.jpg$"#, options: .regularExpression) != nil }
        && Set(slides.map { $0.file.prefix(4) }).count == slides.count
    if byName { for i in slides.indices { slides[i].num = Int(slides[i].file.prefix(4)) ?? i + 1 } }
    var dups = byName ? loadSlideDups(dir) : []
    if byName, !keepAllSlides {
        let moved = moveDuplicateSlides(dir: dir, dups: findDuplicateSlides(dir: dir, slides: slides))
        for d in moved {
            guard let i = slides.firstIndex(where: { $0.file == d.file }) else { continue }
            if let k = slides.firstIndex(where: { $0.file == d.kept }) { for q in slides[i].qr where !slides[k].qr.contains(q) { slides[k].qr.append(q) } }
            slides.remove(at: i)
        }
        dups += moved
        if !moved.isEmpty { print("중복 슬라이드 \(moved.count)장을 _backup_slides 로 옮김 → \(slides.count)장 남김") }
    }
    // 화면 테두리 글자 걸러내기: 여러 장에 반복되는 줄(회의 앱 메뉴·회사 로고·발표자 이름 등)과 시계·아이콘 조각
    if slides.count >= 3 {
        var freq: [String: Int] = [:]
        for s in slides { for l in Set(s.lines) { freq[l, default: 0] += 1 } }
        let limit = max(3, Int(Double(slides.count) * 0.3))
        for i in slides.indices {
            slides[i].lines = slides[i].lines.filter { l in
                (freq[l] ?? 0) < limit
                    && l.count > 2
                    && l.range(of: #"^[\d\s:/<>＜＞・…\.()（）]+$"#, options: .regularExpression) == nil
            }
        }
    }
    // 옮긴 장은 글자 없이 「같은 화면」 표시용으로만 다시 끼운다 (남은 장에 없던 글자는 함께)
    let files = Set(slides.map(\.file))
    for d in dups where !files.contains(d.file) {
        var k = d.kept, hop = 0
        while !files.contains(k), hop < 5, let n = dups.first(where: { $0.file == k }) { k = n.kept; hop += 1 }
        guard files.contains(k) else { continue }
        slides.append(SlideInfo(t: d.t, file: d.file, lines: d.extra, dupOf: k, num: Int(d.file.prefix(4)) ?? 0))
    }
    slides.sort { $0.t != $1.t ? $0.t < $1.t : $0.num < $1.num }
    let keptCount = slides.filter { $0.dupOf == nil }.count
    // 정보 없는 슬라이드 (글자 거의 없음 / 앞 장과 거의 같음)
    func bigrams(_ s: String) -> Set<String> {
        let a = Array(s.replacingOccurrences(of: " ", with: ""))
        return a.count < 2 ? [] : Set((0..<(a.count - 1)).map { String(a[$0...$0 + 1]) })
    }
    var prevGrams = Set<String>()
    for i in slides.indices {
        if slides[i].dupOf != nil { slides[i].informative = !slides[i].lines.isEmpty; continue }
        let g = bigrams(slides[i].text)
        let sim = g.isEmpty || prevGrams.isEmpty ? 0 : Double(g.intersection(prevGrams).count) / Double(g.union(prevGrams).count)
        slides[i].informative = slides[i].text.count >= 15 && sim < 0.85 || !slides[i].qr.isEmpty
        if slides[i].informative { prevGrams = g }
    }
    var st = "t\tfile\tinformative\ttext\tqr\n"
    for s in slides { st += "\(s.t)\t\(s.file)\t\(s.informative ? 1 : 0)\t\(s.text.replacingOccurrences(of: "\t", with: " "))\t\(s.qr.joined(separator: " "))\n" }
    try st.write(to: dir.appendingPathComponent("slides_text.tsv"), atomically: true, encoding: .utf8)

    // 2) 받아쓰기
    let want = Locale(identifier: lang)
    let supported = await SpeechTranscriber.supportedLocales
    guard let locale = supported.first(where: { $0.identifier(.bcp47) == want.identifier(.bcp47) })
        ?? supported.first(where: { $0.language.languageCode == want.language.languageCode }) else {
        fail(L("이 Mac의 음성인식이 '\(lang)'을 지원하지 않습니다. 지원: ") + supported.map { $0.identifier(.bcp47) }.sorted().joined(separator: " "))
    }
    let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                        attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    if let req = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
        phaseLine("lang"); print("음성인식 언어 데이터(\(locale.identifier(.bcp47))) 내려받는 중… (처음 한 번만)")
        try await req.downloadAndInstall()
    }
    let file = try AVAudioFile(forReading: audioURL)
    let total = Double(file.length) / file.fileFormat.sampleRate
    // 강의 자료(material.txt)가 있으면 그 글자도 힌트에 넣는다
    let material = (try? String(contentsOf: dir.appendingPathComponent("material.txt"), encoding: .utf8)) ?? ""
    let vocab = vocabulary(from: slides.map { $0.text } + (material.isEmpty ? [] : [material]), extra: ([company ?? ""] + words).filter { !$0.isEmpty })
    if !material.isEmpty { print("자료 글자를 받아쓰기 힌트로 사용 (용어 \(vocab.count)개)") }
    let micURL = dir.appendingPathComponent("mic.m4a")
    let hasMic = fm.fileExists(atPath: micURL.path)

    func transcribeFile(_ url: URL, label: String) async throws -> [Seg] {
        let tr = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                   attributeOptions: [.audioTimeRange, .transcriptionConfidence])
        let f = try AVAudioFile(forReading: url)
        let len = Double(f.length) / f.fileFormat.sampleRate
        phaseLine("asr"); print("받아쓰기 시작 (\(label), \(locale.identifier(.bcp47)), 음성 \(hms(len)))")
        let analyzer = SpeechAnalyzer(modules: [tr])
        if !vocab.isEmpty {
            let ctx = AnalysisContext()
            ctx.contextualStrings[.general] = vocab
            try? await analyzer.setContext(ctx)
        }
        let collector = Task { () -> [Seg] in
            var segs: [Seg] = []
            for try await r in tr.results {
                var cur = "", curStart: Double?, curEnd: Double = 0, cs = 0.0, cn = 0.0
                let fallback = r.range.start.seconds.isFinite ? r.range.start.seconds : 0
                func flush() {
                    let text = cur.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { segs.append(Seg(start: curStart ?? fallback, end: max(curEnd, curStart ?? fallback), text: text, conf: cn > 0 ? cs / cn : nil)) }
                    cur = ""; curStart = nil; cs = 0; cn = 0
                }
                for run in r.text.runs {
                    let piece = String(r.text[run.range].characters)
                    if let tr = run.audioTimeRange, tr.start.seconds.isFinite {
                        if curStart == nil { curStart = tr.start.seconds }
                        if tr.end.seconds.isFinite { curEnd = tr.end.seconds }
                    }
                    if let c = run.transcriptionConfidence { let w = Double(max(1, piece.count)); cs += c * w; cn += w }
                    cur += piece
                    if let last = piece.trimmingCharacters(in: .whitespaces).last, "。？！?!".contains(last) { flush() }
                }
                flush()
                print(String(format: "\r\u{1B}[K  %@ / %@", hms(r.range.end.seconds), hms(len)), terminator: "")
            }
            return segs
        }
        if let last = try await analyzer.analyzeSequence(from: f) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        print("")
        let segs = try await collector.value
        let kept = dropSilent(segs, url: url)
        if kept.count < segs.count { print("소리가 없는 구간의 헛글자 \(segs.count - kept.count)개를 뺐습니다") }
        return kept
    }

    var segs = try await transcribeFile(audioURL, label: hasMic ? "상대" : "음성")
    if hasMic {
        segs = segs.map { var x = $0; x.who = "상대"; return x }
        var mine = try await transcribeFile(micURL, label: "나")
        // 스피커로 들었으면 마이크에 상대 목소리가 다시 들어간다 → 상대 대본과 거의 같은 문장은 뺀다
        func grams(_ t: String) -> Set<String> {
            let a = Array(t.replacingOccurrences(of: " ", with: ""))
            return a.count < 2 ? [] : Set((0..<(a.count - 1)).map { String(a[$0...$0 + 1]) })
        }
        let before = mine.count
        mine = mine.filter { m in
            let g = grams(m.text)
            return !segs.contains { o in
                guard abs(o.start - m.start) < 5 else { return false }
                let og = grams(o.text)
                let u = g.union(og).count
                return u > 0 && Double(g.intersection(og).count) / Double(u) > 0.4
            }
        }.map { var x = $0; x.who = "나"; return x }
        if before > mine.count { print("마이크에 다시 들어간 상대 목소리 \(before - mine.count)문장은 뺐습니다 (이어폰을 쓰면 더 깔끔)") }
        segs += mine
    }
    segs.sort { $0.start < $1.start }
    // 자료 용어와 발음이 거의 같은데 글자가 다른 낱말 → 〔→용어?〕 표시 (바꾸지는 않음)
    var materialFlags: [String] = []
    if !material.isEmpty {
        let terms = materialTerms(material)
        setMaterialWords(material)
        for i in segs.indices {
            let (marked, hits) = markMaterialSuspects(segs[i].text, terms: terms)
            if !hits.isEmpty {
                segs[i].text = marked
                materialFlags += hits.map { L("[\(hms(segs[i].start))] 「\($0.0)」 → 자료 용어 「\($0.1)」일 수 있음") }
            }
        }
        if !materialFlags.isEmpty { print("자료 용어와 비슷하게 들린 낱말 \(materialFlags.count)곳 표시") }
    }
    print("받아쓰기 끝: \(segs.count)문단")

    // 반응 기록(faces.tsv)이 있으면 발화마다 그 동안·직후의 동작을 붙인다
    var reactionEvents = computeReactions(dir: dir)
    // 웃음·박수(P2): 반응 기록을 켠 녹화이거나 `semrec sounds` 를 돌린 폴더일 때만
    if reactionEvents != nil || fm.fileExists(atPath: dir.appendingPathComponent("sounds.jsonl").path),
       let snd = computeSounds(dir: dir) {
        let nl = snd.filter { $0.type == "laugh" }.count, na = snd.count - nl
        phaseLine("react"); print("소리: 웃음 \(nl)곳, 박수·환호 \(na)곳")
        reactionEvents = ((reactionEvents ?? []) + snd).sorted { $0.t < $1.t }
    }
    let reactAt = reactionEvents.map { assignReactions($0, starts: segs.map(\.start), ends: segs.map(\.end)) } ?? [:]
    func reactLine(_ i: Int) -> String? { reactAt[i].map { ("    " + L("↳ 반응 ")) + reactionText($0) } }
    if let ev = reactionEvents {
        let n = reactAt.values.reduce(0) { $0 + $1.count }
        phaseLine("react"); print("반응: 동작·소리 \(ev.count)개 중 \(n)개를 \(reactAt.count)개 발화에 붙였습니다")
    }

    func line(_ s: Seg) -> String { "[\(hms(s.start))] " + (s.who.map { "\(LF($0)): " } ?? "") + s.text }
    try (segs.indices.map { i in line(segs[i]) + (reactLine(i).map { "\n" + $0 } ?? "") }.joined(separator: "\n") + "\n")
        .write(to: dir.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)

    // 3) 자동 점검
    func slideIndex(at t: Double) -> Int? { slides.lastIndex { $0.t <= t + 1 } }

    // 3-1 숫자 대조: 대본 숫자가 근처 슬라이드(±1장)의 같은 단위 숫자와 다르면 표시
    var numFlags: [String] = []
    var seenNum = Set<String>()
    let slideNums = slides.map { s in
        extractNumbers(((s.dupOf.flatMap { k in slides.first { $0.file == k } }?.lines ?? []) + s.lines).joined(separator: "\n"))
    }
    for s in segs {
        guard let si = slideIndex(at: s.start) else { continue }
        let window = Array(max(0, si - 1)...min(slides.count - 1, si + 1))
        for n in extractNumbers(s.text) {
            let cands = window.flatMap { w in slideNums[w].filter { $0.counter.first == n.counter.first }.map { (w, $0) } }
            if cands.isEmpty {
                // 단위 글자가 잘못 받아써진 경우(講座→口座): 자릿수만 10배 다른 숫자가 근처 슬라이드에 있으면 표시
                let all = window.flatMap { w in slideNums[w].map { (w, $0) } }
                if let hit = all.first(where: { c in [10.0, 0.1].contains { r in abs(c.1.value / n.value - r) < r * 0.001 } }) {
                    let key = "\(n.text)\(n.counter)|\(hit.1.text)"
                    if seenNum.insert(key).inserted {
                        numFlags.append(L("[\(hms(s.start))] 대본 「\(n.text)\(n.counter)」 ↔ 슬라이드 \(slides[hit.0].num) 「\(hit.1.text)\(hit.1.counter)」 → 자릿수가 10배 다름"))
                    }
                }
                continue
            }
            if cands.contains(where: { abs($0.1.value - n.value) <= max(1, n.value * 0.001) }) { continue }
            guard let best = cands.min(by: { abs(log($0.1.value / n.value)) < abs(log($1.1.value / n.value)) }) else { continue }
            let ratio = best.1.value / n.value
            if ratio < 0.04 || ratio > 25 { continue }
            let key = "\(n.text)\(n.counter)|\(best.1.text)"
            if !seenNum.insert(key).inserted { continue }
            numFlags.append(L("[\(hms(s.start))] 대본 「\(n.text)\(n.counter)」 ↔ 슬라이드 \(slides[best.0].num) 「\(best.1.text)\(best.1.counter)」 → 슬라이드 쪽이 정확할 가능성 높음"))
        }
    }

    // 3-2 받아쓰기 빈 구간 (15초 이상 글자가 없는데 소리는 있었음)
    var gapFlags: [String] = []
    var prevEnd = 0.0
    for s in segs + [Seg(start: total, end: total, text: "", conf: nil)] {
        if s.start - prevEnd >= 15 {
            let level = rms(file, from: prevEnd, to: s.start)
            if level > 0.01 { gapFlags.append(L("\(hms(prevEnd))–\(hms(s.start)) 받아쓰기 없음 (소리는 있었음 → \(audio == nil ? "audio.m4a" : L("원본 음성"))로 다시 듣기)")) }
        }
        prevEnd = max(prevEnd, s.end)
    }

    // 3-3 알아듣기 어려웠던 문장
    let lowConf = segs.filter { ($0.conf ?? 1) < 0.5 && $0.text.count >= 8 }
        .sorted { ($0.conf ?? 1) < ($1.conf ?? 1) }.prefix(8)
        .map { L("[\(hms($0.start))] \($0.text.prefix(40)) (신뢰도 \(String(format: "%.0f", ($0.conf ?? 0) * 100))%)") }

    // 3-4 날짜·마감 언급 (대본 + 슬라이드)
    var dates: [String] = []
    for s in segs where deadlineMentions(s.text) { dates.append("[\(hms(s.start))] \(s.text)") }
    for s in slides { for l in s.lines where deadlineMentions(l) { dates.append(L("슬라이드 \(s.num): \(l)")) } }

    // 3-5 QR
    let qrs = slides.flatMap { s in s.qr.map { L("슬라이드 \(s.num): \($0)") } }

    // 3-6 품질 판정 (지우지 않고 표시만)
    let chars = segs.reduce(0) { $0 + $1.text.count }
    let minutes = max(total / 60, 0.1)
    var quality = "ok"
    var reasons: [String] = []
    if chars < 30 { quality = "fail"; reasons.append(L("대본이 거의 없음 (\(chars)자) — 소리가 녹음되지 않았거나 행사 전 대기만 녹화된 듯")) }
    else if Double(chars) / minutes < 60 { quality = "warn"; reasons.append(String(format: LF("말이 적음 (1분에 %.0f자)"), Double(chars) / minutes)) }
    if gapFlags.count >= 3 { if quality == "ok" { quality = "warn" }; reasons.append(L("받아쓰기 빈 구간 \(gapFlags.count)곳")) }
    let qj: [String: Any] = ["status": quality, "reasons": reasons, "chars": chars, "minutes": Int(minutes.rounded()),
                             "slides": keptCount, "informative_slides": slides.filter { $0.informative && $0.dupOf == nil }.count]
    if let d = try? JSONSerialization.data(withJSONObject: qj, options: [.prettyPrinted, .sortedKeys]) {
        try d.write(to: dir.appendingPathComponent("quality.json"))
    }
    print("QUALITY\t\(quality)\t\(reasons.joined(separator: " / "))")

    // 4) 행사 메타
    var startedJST = ""
    if let d = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
       let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let s = j["started"] as? String,
       let date = ISO8601DateFormatter().date(from: s) {
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "Asia/Tokyo")
        f.dateFormat = "yyyy-MM-dd(E) HH:mm"
        f.locale = Locale(identifier: "ja_JP")
        startedJST = f.string(from: date) + " JST"
    }
    let ttl = title ?? recordRoot(dir).lastPathComponent
    let metaLine = ([company.map { L("회사: \($0)") }, startedJST.isEmpty ? nil : L("일시: \(startedJST)"), L("길이: \(hms(total))"),
                     slides.isEmpty ? nil : L("슬라이드 \(keptCount)장(정보 있는 것 \(slides.filter { $0.informative && $0.dupOf == nil }.count)장\(slides.count > keptCount ? L(", 중복 \(slides.count - keptCount)장 정리") : ""))"), L("언어 \(locale.identifier(.bcp47))")]
        .compactMap { $0 }).joined(separator: " · ")

    var check = ""
    func section(_ name: String, _ items: [String]) { if !items.isEmpty { check += "\n**\(name)**\n" + items.map { "- \($0)" }.joined(separator: "\n") + "\n" } }
    if quality != "ok" { section(L("품질"), reasons) }
    section(L("숫자 확인 (대본 ↔ 슬라이드)"), numFlags)
    section(L("받아쓰기 빈 구간"), gapFlags)
    section(L("알아듣기 어려웠던 문장"), Array(lowConf))
    section(L("날짜·마감 언급"), dates)
    section(L("QR 코드"), qrs)
    section(L("자료 용어 확인 (발음이 비슷해 잘못 받아썼을 수 있음)"), materialFlags)

    // 반응 요약: 끄덕임이 많이 몰린 발화 / 갸우뚱·도리질이 나온 발화 (감정 판정이 아니라 동작만)
    var reactSummary = ""
    if !reactAt.isEmpty {
        func short(_ i: Int) -> String {
            let t = segs[i].text
            return "[\(hms(segs[i].start))] " + (segs[i].who.map { "\(LF($0)): " } ?? "") + (t.count > 40 ? String(t.prefix(40)) + "…" : t)
        }
        var nodCount: [(i: Int, n: Int)] = []
        for (i, es) in reactAt {
            var n = 0
            for e in es where e.type == "nod" { n += e.count }
            if n > 0 { nodCount.append((i: i, n: n)) }
        }
        nodCount.sort { a, b in a.n != b.n ? a.n > b.n : a.i < b.i }
        let nods = nodCount.prefix(3)
        var doubtIdx: [Int] = []
        for (i, es) in reactAt where es.contains(where: { e in e.type == "tilt" || e.type == "shake" }) { doubtIdx.append(i) }
        let doubts = doubtIdx.sorted().prefix(5)
        var soundIdx: [Int] = []
        for (i, es) in reactAt where es.contains(where: { e in e.type == "laugh" || e.type == "applause" }) { soundIdx.append(i) }
        let sounds = soundIdx.sorted().prefix(8)
        var items: [String] = []
        items += nods.map { L("끄덕임이 몰린 발화 — \(short($0.i))  ↳ \(reactionText(reactAt[$0.i]!))") }
        items += doubts.map { L("갸우뚱·도리질이 나온 발화 — \(short($0))  ↳ \(reactionText(reactAt[$0]!))") }
        items += sounds.map { L("웃음·박수가 나온 발화 — \(short($0))  ↳ \(reactionText(reactAt[$0]!.filter { e in e.type == "laugh" || e.type == "applause" }))") }
        reactSummary = ("\n## " + L("반응 요약\n※얼굴 동작·웃음·박수 소리만 기록(감정 판정 아님). 일본어 대화의 끄덕임은 대개 「듣고 있음」 신호.\n")) + items.map { "- \($0)" }.joined(separator: "\n") + "\n"
    }

    // 5) notes.md (사람용)
    var md = "# \(ttl)\n\n- \(metaLine)\n- " + (slides.isEmpty ? L("받아쓰기는 기계가 한 것 → 고유명사·숫자는 원래 소리로 확인\n") : L("받아쓰기·슬라이드 글자는 기계가 읽은 것 → 숫자는 슬라이드 그림으로 확인\n"))
    if !check.isEmpty { md += ("\n## " + L("확인 필요\n")) + check }
    md += reactSummary
    var si = 0
    func slideHeader(_ i: Int) -> String {
        if let k = slides[i].dupOf {
            var h = ("*" + L("슬라이드 \(slides[i].num) · \(hms(slides[i].t)) — [슬라이드 \(slides.first { $0.file == k }?.num ?? 0)](slides/\(k))와 같은 화면*\n\n"))
            if !slides[i].lines.isEmpty { h += ("> " + L("이때만 보인 글자: ")) + slides[i].lines.joined(separator: " / ") + "\n\n" }
            return h
        }
        var h = ("\n## " + L("슬라이드 \(slides[i].num) · \(hms(slides[i].t))\n\n![](slides/\(slides[i].file))\n\n"))
        if !slides[i].lines.isEmpty { h += "> " + slides[i].lines.joined(separator: "  \n> ") + "\n\n" }
        return h
    }
    if slides.isEmpty { md += "\n" }
    for (i, s) in segs.enumerated() {
        while si < slides.count, slides[si].t <= s.start + 1 { md += slideHeader(si); si += 1 }
        md += line(s) + (reactLine(i).map { "  \n" + $0 } ?? "") + "\n\n"
    }
    while si < slides.count { md += slideHeader(si); si += 1 }
    try md.write(to: dir.appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)

    // 6) ai_pack.md (AI용 압축본: 정보 있는 슬라이드 글자 + 슬라이드마다 이어 붙인 대본, 시각은 슬라이드 단위)
    var ai = ("# " + L("\(ttl)\n\(metaLine)\n※대본은 기계 받아쓰기.")) + (slides.isEmpty ? "" : L(" 숫자는 「슬라이드:」 줄이 더 정확.")) + "\n"
    if !check.isEmpty { ai += ("\n## " + L("확인 필요\n")) + check }
    ai += reactSummary
    ai += ("\n## " + L("본문\n"))
    var block = "", blockHead = L("[\(hms(0))] (시작)")
    var shownLines = Set<String>()
    var lastWho: String?
    func flushBlock() { if !block.isEmpty { ai += "\n### \(blockHead)\n" + block.trimmingCharacters(in: .whitespaces) + "\n" }; block = ""; lastWho = nil }
    si = 0
    for (segI, s) in segs.enumerated() {
        while si < slides.count, slides[si].t <= s.start + 1 {
            if slides[si].informative {
                flushBlock()
                blockHead = L("[\(hms(slides[si].t))] 슬라이드 \(slides[si].num)")
                let fresh = slides[si].lines.filter { !shownLines.contains($0) }
                fresh.forEach { shownLines.insert($0) }
                block = (fresh.isEmpty ? "" : L("슬라이드: ") + fresh.joined(separator: " / ") + "\n")
                    + (slides[si].qr.isEmpty ? "" : "QR: \(slides[si].qr.joined(separator: " "))\n")
            }
            si += 1
        }
        if let w = s.who, w != lastWho { block += (block.isEmpty || block.hasSuffix("\n") ? "" : "\n") + "\(LF(w)): "; lastWho = w }
        block += stripFillers(s.text)
        if let r = reactAt[segI] { block += ("〔" + L("반응 \(reactionText(r))〕")) }
    }
    flushBlock()
    try ai.write(to: dir.appendingPathComponent("ai_pack.md"), atomically: true, encoding: .utf8)

    print("만든 파일: notes.md (사람용), ai_pack.md (AI용 압축본), transcript.txt, slides_text.tsv, quality.json")
    if !check.isEmpty { print((ProcessInfo.processInfo.environment["SEMREC_MACHINE"] != nil ? "CHECK\t" : "") + L("확인 필요: 숫자 \(numFlags.count) · 빈 구간 \(gapFlags.count) · 어려운 문장 \(lowConf.count) · 날짜 \(dates.count) · QR \(qrs.count)")) }
}
