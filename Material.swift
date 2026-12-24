import Foundation
import PDFKit

// 강의 자료(PDF·PowerPoint·Word·텍스트)에서 글자만 뽑아 녹화 폴더의 material.txt 로 남긴다.
// 받아쓰기 때 이 글자 속 용어를 음성인식 힌트로 쓴다 (예: 均衡 을 銀行 으로 잘못 듣지 않게).
// 자료 파일 자체는 복사하지 않는다 (글자만, 보통 수십 KB).

func extractMaterialText(_ url: URL) -> String? {
    switch url.pathExtension.lowercased() {
    case "pdf":
        guard let doc = PDFDocument(url: url) else { return nil }
        return (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }.joined(separator: "\n")
    case "txt", "md", "csv", "tsv":
        return try? String(contentsOf: url, encoding: .utf8)
    case "pptx", "docx", "xlsx":
        // Office 파일은 zip 안의 xml. 글자 부분(<a:t>, <w:t>, <t>)만 꺼낸다
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        let inner = ["pptx": "ppt/slides/*.xml", "docx": "word/document.xml", "xlsx": "xl/sharedStrings.xml"][url.pathExtension.lowercased()]!
        p.arguments = ["-p", url.path, inner]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let xml = String(data: d, encoding: .utf8) else { return nil }
        let re = try! NSRegularExpression(pattern: #"<(?:a:|w:)?t(?:\s[^>]*)?>([^<]*)</(?:a:|w:)?t>"#)
        let ns = xml as NSString
        return re.matches(in: xml, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }.joined(separator: " ")
    default:
        return nil
    }
}

/// rec --material <파일> 일 때 녹화 시작 전에 부른다
func saveMaterial(_ path: String, into dir: URL) {
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    guard let t = extractMaterialText(url)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else {
        print(("[주의] " + L("자료에서 글자를 읽지 못했습니다 (\(url.lastPathComponent)) — 그림으로만 된 PDF일 수 있음. 녹화는 그대로 진행")))
        return
    }
    try? ("# 자료: \(url.lastPathComponent)\n" + t + "\n").write(to: dir.appendingPathComponent("material.txt"), atomically: true, encoding: .utf8)
    print(L("자료: \(url.lastPathComponent) 글자 \(t.count)자 → 받아쓰기 힌트로 사용"))
}

// MARK: 자료 용어와 발음이 거의 같은데 글자가 다른 받아쓰기 단어 찾기 (銀行 ↔ 均衡)

/// 일본어 문장을 낱말로 나누고 각 낱말의 로마자 읽기를 준다
func tokensWithReading(_ s: String) -> [(word: String, range: Range<String.Index>, roma: String)] {
    var out: [(String, Range<String.Index>, String)] = []
    let cf = s as CFString
    let tok = CFStringTokenizerCreate(nil, cf, CFRangeMake(0, CFStringGetLength(cf)), kCFStringTokenizerUnitWord, Locale(identifier: "ja") as CFLocale)
    while CFStringTokenizerAdvanceToNextToken(tok) != [] {
        let r = CFStringTokenizerGetCurrentTokenRange(tok)
        guard let rr = Range(NSRange(location: r.location, length: r.length), in: s) else { continue }
        let roma = (CFStringTokenizerCopyCurrentTokenAttribute(tok, kCFStringTokenizerAttributeLatinTranscription) as? String) ?? ""
        out.append((String(s[rr]), rr, roma.lowercased().replacingOccurrences(of: "[^a-z]", with: "", options: .regularExpression)))
    }
    return out
}

func editDistance(_ a: String, _ b: String) -> Int {
    let x = Array(a), y = Array(b)
    if x.isEmpty { return y.count }; if y.isEmpty { return x.count }
    var prev = Array(0...y.count)
    for i in 1...x.count {
        var cur = [i] + Array(repeating: 0, count: y.count)
        for j in 1...y.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1)) }
        prev = cur
    }
    return prev[y.count]
}

/// 자료 용어(한자 2자 이상, 자료에 2번 이상 나옴)의 읽기 사전
func materialTerms(_ material: String) -> [(term: String, roma: String)] {
    var cnt: [String: Int] = [:], roma: [String: String] = [:]
    for t in tokensWithReading(material) where t.word.range(of: #"^[一-龥々]{2,}$"#, options: .regularExpression) != nil && t.roma.count >= 4 {
        cnt[t.word, default: 0] += 1; roma[t.word] = t.roma
    }
    return cnt.filter { $0.value >= 2 }.keys.sorted().map { ($0, roma[$0]!) }
}

/// 받아쓰기가 흔히 헷갈리는 차이: 탁음·반탁음 하나만 다름 (ginkou ↔ kinkou, kazoku ↔ kasoku)
func voicingOnly(_ a: String, _ b: String) -> Bool {
    let x = Array(a), y = Array(b)
    guard x.count == y.count else { return false }
    let pairs: Set<String> = ["kg", "gk", "sz", "zs", "td", "dt", "hb", "bh", "hp", "ph", "bp", "pb", "jz", "zj"]
    var diff = 0
    for i in x.indices where x[i] != y[i] {
        diff += 1
        if diff > 1 || !pairs.contains(String([x[i], y[i]])) { return false }
    }
    return diff == 1
}

/// 받아쓰기 문장에서 「자료에 없는 한자 낱말인데 읽기가 자료 용어와 1글자만 다름」을 찾아 〔→용어?〕 를 붙인다
/// 자료에 한 번이라도 나온 낱말 (markMaterialSuspects 전에 설정)
var materialWordSet = Set<String>()
func setMaterialWords(_ material: String) { materialWordSet = Set(tokensWithReading(material).map(\.word)) }

func markMaterialSuspects(_ text: String, terms: [(term: String, roma: String)]) -> (String, [(String, String)]) {
    guard !terms.isEmpty else { return (text, []) }
    let termSet = Set(terms.map(\.term)), allMaterialWords = materialWordSet
    _ = allMaterialWords
    var hits: [(Range<String.Index>, String, String)] = []
    for t in tokensWithReading(text) where t.word.range(of: #"^[一-龥々]{2,}$"#, options: .regularExpression) != nil && !termSet.contains(t.word) && t.roma.count >= 4 {
        if materialWordSet.contains(t.word) { continue }   // 자료에도 나오는 낱말이면 맞게 들은 것
        if let m = terms.first(where: { voicingOnly($0.roma, t.roma) }) {
            hits.append((t.range, t.word, m.term))
        }
    }
    var s = text
    for h in hits.reversed() { s.insert(contentsOf: "〔→\(h.2)?〕", at: h.0.upperBound) }
    return (s, hits.map { ($0.1, $0.2) })
}
