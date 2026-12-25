import Foundation
import AVFoundation
import Speech
import NaturalLanguage

// 여러 언어가 섞인 말 받아쓰기 (--lang auto, 또는 --lang ja-JP,en-US 처럼 쉼표로)
//  1) 같은 음성을 언어마다 따로 받아쓴다. 맞는 언어는 글자 신뢰도가 0.9쯤, 틀린 언어는 0.3~0.6이다.
//  2) 구간마다 점수가 높은 언어를 고른다. 언어를 바꿀 때마다 벌점을 줘서 자잘하게 흔들리지 않게 한다.
//  3) 언어가 둘 이상이면 말이 끊긴 곳에서 잘라, 구간마다 그 언어로 다시 받아쓴다.
//  언어가 하나뿐이면 1)의 결과를 그대로 쓴다 → 그 언어를 직접 골랐을 때와 같은 대본.

struct Tok { var start: Double, end: Double, conf: Double, text: String }
struct LangSpan { var lang: Int, start: Double, end: Double }

private func isLatin(_ s: String) -> Bool { s.unicodeScalars.contains { $0.properties.isAlphabetic } && !s.unicodeScalars.contains { $0.properties.isAlphabetic && $0.value > 0x24F } }
/// 원래 알파벳으로 적는 언어 (영어·스페인어)
private func latinLang(_ code: String) -> Bool { !code.hasPrefix("ja") && !code.hasPrefix("ko") }
/// 영어와 스페인어를 함께 쓸 때: 받아쓴 글이 정말 그 언어인 낱말만 점수를 살린다.
/// 스페인어 인식기는 억양 있는 영어를 영어 낱말 그대로, 높은 신뢰도로 적는다 (2026-12-24 영어 강의에서 확인)
private func checkLatin(_ toks: [[Tok]], _ codes: [String]) -> [[Tok]] {
    let latin = codes.indices.filter { latinLang(codes[$0]) }
    guard latin.count > 1 else { return toks }
    let langs = latin.map { NLLanguage(String(codes[$0].prefix(2))) }
    var out = toks
    for (k, l) in latin.enumerated() {
        let ts = toks[l]
        for i in ts.indices {
            // 앞뒤 4낱말, 1.5초 넘게 끊긴 곳은 넘지 않는다
            var a = i, b = i
            while a > 0, i - a < 4, ts[a].start - ts[a - 1].end < 1.5 { a -= 1 }
            while b < ts.count - 1, b - i < 4, ts[b + 1].start - ts[b].end < 1.5 { b += 1 }
            let nl = NLLanguageRecognizer()
            nl.languageConstraints = langs
            nl.processString(ts[a...b].map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: " "))
            if let p = nl.languageHypotheses(withMaximum: langs.count)[langs[k]], p >= 0.5 { continue }
            out[l][i].conf = min(ts[i].conf, 0.3)
        }
    }
    return out
}
private func hasWord(_ s: String) -> Bool { s.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) } }

/// 언어 코드에 맞는 음성인식 언어. 없으면 nil
func speechLocale(_ code: String, _ supported: [Locale]) -> Locale? {
    let want = Locale(identifier: code)
    return supported.first { $0.identifier(.bcp47) == want.identifier(.bcp47) } ?? supported.first { $0.language.languageCode == want.language.languageCode }
}

func makeTranscriber(_ l: Locale) -> SpeechTranscriber {
    SpeechTranscriber(locale: l, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange, .transcriptionConfidence])
}

/// 한 언어로 받아쓰기. 문장 단위(Seg)와 낱말 단위(Tok)를 함께 돌려준다
func recognize(_ url: URL, locale: Locale, vocab: [String], progress: ((Double) -> Void)?) async throws -> ([Seg], [Tok]) {
    let tr = makeTranscriber(locale)
    let f = try AVAudioFile(forReading: url)
    let analyzer = SpeechAnalyzer(modules: [tr])
    if !vocab.isEmpty {
        let ctx = AnalysisContext()
        ctx.contextualStrings[.general] = vocab
        try? await analyzer.setContext(ctx)
    }
    let collector = Task { () -> ([Seg], [Tok]) in
        var segs: [Seg] = [], toks: [Tok] = []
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
                    if tr.end.seconds.isFinite {
                        curEnd = tr.end.seconds
                        if hasWord(piece) { toks.append(Tok(start: tr.start.seconds, end: tr.end.seconds, conf: run.transcriptionConfidence ?? 0.5, text: piece)) }
                    }
                }
                if let c = run.transcriptionConfidence { let w = Double(max(1, piece.count)); cs += c * w; cn += w }
                cur += piece
                if let last = piece.trimmingCharacters(in: .whitespaces).last, "。？！?!".contains(last) { flush() }
            }
            flush()
            progress?(r.range.end.seconds)
        }
        return (segs, toks)
    }
    if let last = try await analyzer.analyzeSequence(from: f) {
        try await analyzer.finalizeAndFinish(through: last)
    } else {
        await analyzer.cancelAndFinishNow()
    }
    return try await collector.value
}

/// 언어별 낱말 점수로 어느 구간이 어느 언어인지 정한다
func languageSpans(_ raw: [[Tok]], codes: [String], total: Double) -> [LangSpan] {
    let toks = checkLatin(raw, codes)
    let B = 0.1, floor = 0.35, penalty = 0.3
    let n = max(1, Int(total / B) + 1), K = toks.count
    var score = [[Float]](repeating: [Float](repeating: 0, count: n), count: K)
    for l in 0..<K {
        for t in toks[l] {
            // 일본어·한국어 받아쓰기가 알파벳으로 적은 것은 다른 언어를 흉내 낸 것일 때가 많다 (AI·IT 같은 말은 앞뒤 글자가 지켜 준다)
            let c = (!latinLang(codes[l]) && isLatin(t.text)) ? t.conf * 0.6 : t.conf
            let v = Float((c - floor) / (1 - floor) * B)
            let a = max(0, min(n - 1, Int(t.start / B))), b = min(n, max(a + 1, Int((min(t.end, t.start + 1.5) / B).rounded(.up))))
            for i in a..<b { score[l][i] = max(score[l][i], v) }
        }
    }
    var cur = [Float](repeating: 0, count: K), back = [[Int]]()
    back.reserveCapacity(n)
    for i in 0..<n {
        let best = (0..<K).max { cur[$0] < cur[$1] }!
        var nw = cur, from = Array(0..<K)
        for l in 0..<K {
            if cur[best] - Float(penalty) > cur[l] { nw[l] = cur[best] - Float(penalty); from[l] = best }
            nw[l] += score[l][i]
        }
        back.append(from); cur = nw
    }
    var path = [Int](repeating: 0, count: n), l = (0..<K).max { cur[$0] < cur[$1] }!
    for i in stride(from: n - 1, through: 0, by: -1) { path[i] = l; l = back[i][l] }
    let main = (0..<K).max { a, b in path.lazy.filter { $0 == a }.count < path.lazy.filter { $0 == b }.count }!

    func spans() -> [LangSpan] {
        var out: [LangSpan] = [], s = 0
        for i in 1...n where i == n || path[i] != path[s] { out.append(LangSpan(lang: path[s], start: Double(s) * B, end: Double(i) * B)); s = i }
        return out
    }
    // 맞장구(응·うん·Hmm)나 확실하지 않은 짧은 구간은 주된 언어로 되돌린다
    for s in spans() where s.lang != main {
        let tk = toks[s.lang].filter { let m = ($0.start + $0.end) / 2; return m >= s.start && m < s.end }
        let sure = tk.filter { $0.conf >= 0.5 }
        let latin = latinLang(codes[s.lang])
        let kinds = latin
            ? Set(sure.map { $0.text.lowercased().filter(\.isLetter) }.filter { !["", "oh", "hi", "hmm", "um", "uh", "yeah", "mm", "ah", "okay", "ok", "so", "sí", "si", "no", "eh", "ay", "vale", "bueno"].contains($0) }).count
            : Set(sure.flatMap { Array($0.text.unicodeScalars.filter { $0.properties.isAlphabetic && $0.value > 0x24F }) }).count
        let len = tk.reduce(0) { $0 + $1.text.count }
        let conf = len > 0 ? tk.reduce(0) { $0 + $1.conf * Double($1.text.count) } / Double(len) : 0
        if kinds < (latin ? 2 : 5) || conf < 0.6 {
            for i in Int((s.start / B).rounded())..<min(n, Int((s.end / B).rounded())) { path[i] = main }
        }
    }
    return spans()
}

/// 자를 곳을 앞뒤 0.7초 안에서 가장 조용한 곳으로 옮긴다
private func snapCuts(_ spans: [LangSpan], _ file: AVAudioFile) -> [LangSpan] {
    var out = spans
    guard out.count > 1 else { return out }
    for i in 1..<out.count {
        let c = out[i].start
        let lo = max(out[i - 1].start + 0.1, c - 0.7), hi = min(out[i].end - 0.1, c + 0.7)
        guard lo < hi else { continue }
        let at = Array(stride(from: lo, through: hi, by: 0.05))
        // 0.2초 창으로 잰다. 똑같이 조용하면 가운데에 가까운 쪽
        let best = at.min { a, b in
            func cost(_ t: Double) -> Double { Double(rms(file, from: t - 0.1, to: t + 0.1)) + abs(t - c) * 0.0005 }
            return cost(a) < cost(b)
        } ?? c
        out[i - 1].end = best; out[i].start = best
    }
    return out
}

/// 음성의 한 구간을 임시 파일로 (다 쓰면 부른 쪽이 지운다)
private func cut(_ file: AVAudioFile, _ a: Double, _ b: Double) throws -> URL {
    let sr = file.processingFormat.sampleRate
    let from = AVAudioFramePosition(max(0, a) * sr), to = min(file.length, AVAudioFramePosition(b * sr))
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("semrec_\(UUID().uuidString).caf")
    let out = try AVAudioFile(forWriting: url, settings: file.processingFormat.settings, commonFormat: file.processingFormat.commonFormat, interleaved: file.processingFormat.isInterleaved)
    file.framePosition = from
    while file.framePosition < to {
        let n = AVAudioFrameCount(min(to - file.framePosition, AVAudioFramePosition(sr * 10)))
        guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: n) else { break }
        try file.read(into: buf, frameCount: n)
        if buf.frameLength == 0 { break }
        try out.write(from: buf)
    }
    return url
}

/// 여러 언어로 받아쓰기. 쓰인 언어(많이 쓰인 순)도 돌려준다
func recognizeMulti(_ url: URL, locales: [Locale], vocab: [String], progress: @escaping (Double) -> Void) async throws -> ([Seg], [Locale]) {
    let codes = locales.map { $0.identifier(.bcp47) }
    // 차례대로 돌린다. 동시에 돌리면 빠르지만 같은 음성도 글자가 조금씩(0.4%쯤) 달라진다
    var results: [([Seg], [Tok])] = []
    let len0 = (try? AVAudioFile(forReading: url)).map { Double($0.length) / $0.fileFormat.sampleRate } ?? 0
    for (i, l) in locales.enumerated() {
        results.append(try await recognize(url, locale: l, vocab: vocab, progress: { progress((Double(i) * len0 + $0) / Double(locales.count) * 0.85) }))
    }
    let file = try AVAudioFile(forReading: url)
    let total = Double(file.length) / file.fileFormat.sampleRate
    let raw = languageSpans(results.map(\.1), codes: codes, total: total)
    let used = Dictionary(grouping: raw, by: \.lang).mapValues { $0.reduce(0) { $0 + $1.end - $1.start } }.sorted { $0.value > $1.value }.map(\.key)
    guard used.count > 1 else { return (results[used[0]].0, [locales[used[0]]]) }

    let spans = snapCuts(raw, file)
    print("\n언어가 섞여 있음: \(spans.count)구간 → 구간마다 다시 받아씁니다")
    if ProcessInfo.processInfo.environment["SEMREC_DEBUG"] != nil { for s in spans { print(String(format: "  %@ %.1f–%.1f", codes[s.lang], s.start, s.end)) } }
    var segs: [Seg] = []
    for s in spans {
        // 처음 받아쓴 것 가운데 이 구간에 든 문장 (다시 받아쓴 것이 비면 이것을 쓴다)
        let first = results[s.lang].0.filter { let m = ($0.start + $0.end) / 2; return m >= s.start && m < s.end }
        let tmp = try cut(file, s.start, s.end)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let again = (try? await recognize(tmp, locale: locales[s.lang], vocab: vocab, progress: nil).0) ?? []
        segs += again.isEmpty ? first : again.map { var x = $0; x.start += s.start; x.end += s.start; return x }
        progress(total * 0.85 + s.end * 0.15)
    }
    return (segs, used.map { locales[$0] })
}
