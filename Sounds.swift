import Foundation
import AVFoundation
import SoundAnalysis

// P2: 웃음·박수 — 녹음이 끝난 뒤 audio.m4a(상대 쪽 소리)와 mic.m4a(내 목소리)를
// Apple 내장 소리 분류기(약 300가지)로 훑어 웃음·박수 구간을 찾는다. 녹화 중에는 아무것도 하지 않는다.
// 남기는 것: sounds.tsv(0.75초마다 점수 몇 개), sounds.jsonl(찾은 구간). 소리 자체는 새로 저장하지 않는다.

let soundRuleVersion = "v1"
let laughIDs = ["laughter", "giggling", "snicker", "belly_laugh", "chuckle_chortle"]
let applauseIDs = ["applause", "clapping", "cheering"]

/// pid: 0 = audio.m4a(상대 쪽 소리), -1 = mic.m4a(나)
struct SoundRow { let t: Double, speech: Double, laugh: Double, applause: Double, top: String }

final class SoundCollector: NSObject, SNResultsObserving {
    var rows: [SoundRow] = []
    var error: Error?
    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let c = result as? SNClassificationResult else { return }
        func p(_ ids: [String]) -> (Double, String) {
            var best = (0.0, "")
            for id in ids { if let v = c.classification(forIdentifier: id)?.confidence, v > best.0 { best = (v, id) } }
            return best
        }
        let l = p(laughIDs), a = p(applauseIDs)
        let mid = c.timeRange.start.seconds + c.timeRange.duration.seconds / 2
        rows.append(SoundRow(t: mid, speech: c.classification(forIdentifier: "speech")?.confidence ?? 0,
                             laugh: l.0, applause: a.0, top: l.0 >= a.0 ? l.1 : a.1))
    }
    func request(_ request: SNRequest, didFailWithError error: Error) { self.error = error }
}

func scanSounds(_ url: URL) throws -> [SoundRow] {
    let analyzer = try SNAudioFileAnalyzer(url: url)
    let req = try SNClassifySoundRequest(classifierIdentifier: .version1)
    req.windowDuration = CMTime(seconds: 1.5, preferredTimescale: 48000)
    req.overlapFactor = 0.5
    let obs = SoundCollector()
    try analyzer.add(req, withObserver: obs)
    analyzer.analyze()   // 파일 끝까지 동기 처리
    if let e = obs.error { throw e }
    return obs.rows.sorted { $0.t < $1.t }
}

/// 점수가 on 이상이면 시작, off 아래로 떨어질 때까지 이어감, 1.5초 이하 틈은 합침
func soundEvents(_ rows: [SoundRow], pid: Int, on: Double = 0.5, off: Double = 0.3) -> [ReactionEvent] {
    var out: [ReactionEvent] = []
    for (type, label, key) in [("laugh", "웃음", \SoundRow.laugh), ("applause", "박수", \SoundRow.applause)] {
        var spans: [(s: Double, e: Double, peak: Double, tops: [String: Int])] = []
        var cur: (s: Double, e: Double, peak: Double, tops: [String: Int])?
        for r in rows {
            let v = r[keyPath: key]
            if var c = cur {
                if v >= off { c.e = r.t; c.peak = max(c.peak, v); if v >= on { c.tops[r.top, default: 0] += 1 }; cur = c }
                else { spans.append(c); cur = nil }
            } else if v >= on {
                cur = (s: r.t, e: r.t, peak: v, tops: [r.top: 1])
            }
        }
        if let c = cur { spans.append(c) }
        var merged: [(s: Double, e: Double, peak: Double, tops: [String: Int])] = []
        for sp in spans {
            if var m = merged.last, sp.s - m.e <= 1.5 {
                m.e = sp.e; m.peak = max(m.peak, sp.peak); m.tops.merge(sp.tops, uniquingKeysWith: +)
                merged[merged.count - 1] = m
            } else { merged.append(sp) }
        }
        for m in merged {
            let top = m.tops.max { $0.value < $1.value }?.key ?? ""
            // 창 하나가 1.5초라 구간 앞뒤로 0.75초씩 넓혀 잡는다
            let s = max(0, m.s - 0.75), dur = m.e - m.s + 1.5
            let lab = type == "applause" && top == "cheering" ? "환호" : label
            out.append(ReactionEvent(t: s, dur: dur, pid: pid, type: type, label: lab, count: 1,
                                     strength: m.peak, conf: m.peak, detail: top))
        }
    }
    return out.sorted { $0.t < $1.t }
}

/// audio.m4a·mic.m4a 를 훑어 sounds.tsv·sounds.jsonl 을 다시 쓴다. audio.m4a 가 없으면 nil
func computeSounds(dir: URL, verbose: Bool = false) -> [ReactionEvent]? {
    let fm = FileManager.default
    let audio = dir.appendingPathComponent("audio.m4a"), mic = dir.appendingPathComponent("mic.m4a")
    guard fm.fileExists(atPath: audio.path) else { return nil }
    var tsv = "src\tt\tspeech\tlaugh\tapplause\n"
    var events: [ReactionEvent] = []
    let started = Date()
    for (url, pid, src) in [(audio, 0, "audio"), (mic, -1, "mic")] where fm.fileExists(atPath: url.path) {
        do {
            let rows = try scanSounds(url)
            for r in rows { tsv += String(format: "%@\t%.2f\t%.2f\t%.2f\t%.2f\n", src, r.t, r.speech, r.laugh, r.applause) }
            events += soundEvents(rows, pid: pid)
            if verbose {
                let topL = rows.sorted { $0.laugh > $1.laugh }.prefix(3).map { String(format: "%@ %.2f", hms($0.t), $0.laugh) }
                let topA = rows.sorted { $0.applause > $1.applause }.prefix(3).map { String(format: "%@ %.2f", hms($0.t), $0.applause) }
                print("\(src): 창 \(rows.count)개 · 웃음 점수 상위 \(topL.joined(separator: ", ")) · 박수 상위 \(topA.joined(separator: ", "))")
            }
        } catch {
            print("소리 분석 실패(\(src)): \(error.localizedDescription)")
        }
    }
    // 스피커로 들으면 상대 쪽 웃음·박수가 마이크에도 들어간다 → 1초 안에 겹치는 「나」 쪽 같은 종류는 뺀다
    let others = events.filter { $0.pid == 0 }
    events = events.filter { e in
        e.pid != -1 || !others.contains { o in o.type == e.type && e.t < o.t + o.dur + 1 && o.t < e.t + e.dur + 1 }
    }
    try? tsv.write(to: dir.appendingPathComponent("sounds.tsv"), atomically: true, encoding: .utf8)
    let jl = events.map { eventJSON($0).replacingOccurrences(of: "\"rule\":\"\(reactionRuleVersion)\"", with: "\"rule\":\"s\(soundRuleVersion)\"") }
    try? (jl.joined(separator: "\n") + (jl.isEmpty ? "" : "\n")).write(to: dir.appendingPathComponent("sounds.jsonl"), atomically: true, encoding: .utf8)
    if verbose { print(String(format: "분석 %.1f초", Date().timeIntervalSince(started))) }
    return events
}

/// semrec sounds <폴더>
func runSounds(dir: URL) {
    guard let ev = computeSounds(dir: dir, verbose: true) else { print("audio.m4a 가 없습니다: \(dir.path)"); exit(1) }
    if ev.isEmpty { print("웃음·박수를 찾지 못했습니다") }
    for e in ev {
        print(String(format: "[%@] %@ %@ %.1f초 (최고 %.2f, %@)", hms(e.t), e.pid == -1 ? "나" : "소리", e.label, e.dur, e.strength, e.detail))
    }
    print("→ sounds.jsonl · sounds.tsv  (다음 받아쓰기부터 대본에 붙음)")
}
