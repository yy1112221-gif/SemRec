import Foundation
import Vision
import CoreImage
import CoreMedia

// 반응 기록 P0 — 화면 속 얼굴을 찾아 사람별로 고개 각도만 숫자로 남긴다 (faces.tsv).
// 프레임·얼굴 그림은 저장하지 않는다. 신원 인식은 하지 않는다 (위치로만 같은 사람을 이어 붙임).
// 설계: REACTIONS.md

struct FaceRow {
    let t: Double, pid: Int
    let x: Double, y: Double, w: Double, h: Double   // 화면 비율 0~1, 왼쪽 아래 기준
    let roll: Double, yaw: Double, pitch: Double     // 도(°)
    let conf: Double
}

final class FaceTracker {
    let q = DispatchQueue(label: "semrec.faces", qos: .utility)
    var busy = false
    let out: FileHandle?
    var tracks: [(pid: Int, cx: Double, cy: Double, w: Double, last: Double)] = []
    var nextPid = 1
    var frames = 0, rows = 0, dropped = 0
    /// 최근 처리에 걸린 시간 (초)
    var lastCost = 0.0
    let minFace: Double

    init(url: URL?, minFace: Double = 0.02) {
        self.minFace = minFace
        if let u = url {
            FileManager.default.createFile(atPath: u.path, contents: "t\tpid\tx\ty\tw\th\troll\tyaw\tpitch\tconf\n".data(using: .utf8))
            out = try? FileHandle(forWritingTo: u)
            out?.seekToEndOfFile()
        } else { out = nil }
    }

    /// 녹화 큐에서 호출. 앞 프레임을 아직 처리 중이면 이번 프레임은 건너뛴다.
    func submit(_ pb: CVPixelBuffer, t: Double) {
        if busy { dropped += 1; return }
        busy = true
        q.async {
            let s = Date()
            let r = self.analyze(ci: CIImage(cvPixelBuffer: pb), t: t)
            self.write(r)
            self.lastCost = Date().timeIntervalSince(s)
            self.busy = false
        }
    }

    /// 사진 한 장 분석 (시험용)
    func analyze(cgImage: CGImage, t: Double) -> [FaceRow] {
        analyze(ci: CIImage(cgImage: cgImage), t: t)
    }

    /// 작은 얼굴(가로 refinePx 미만)은 그 부분만 잘라 키워서 각도를 다시 잰다 — 썸네일에서는 각도가 크게 틀리기 때문.
    var refine = true
    let refinePx = 220.0

    static func detect(_ img: CIImage) -> [VNFaceObservation] {
        let req = VNDetectFaceRectanglesRequest()
        req.revision = VNDetectFaceRectanglesRequestRevision3
        do { try VNImageRequestHandler(ciImage: img, options: [:]).perform([req]) } catch { return [] }
        return req.results ?? []
    }

    func analyze(ci: CIImage, t: Double) -> [FaceRow] {
        frames += 1
        let E = ci.extent
        let obs = FaceTracker.detect(ci).filter { $0.boundingBox.width >= minFace }
        var angles: [(roll: NSNumber?, yaw: NSNumber?, pitch: NSNumber?)] = obs.map { ($0.roll, $0.yaw, $0.pitch) }
        if refine {
            for (i, o) in obs.enumerated() {
                let b = o.boundingBox
                let fw = Double(b.width) * E.width
                guard fw < refinePx else { continue }
                let fh = Double(b.height) * E.height
                let box = CGRect(x: E.minX + Double(b.midX) * E.width - fw * 1.5, y: E.minY + Double(b.midY) * E.height - fh * 1.5,
                                 width: fw * 3, height: fh * 3).intersection(E)
                let k = refinePx / fw
                let crop = ci.cropped(to: box).transformed(by: CGAffineTransform(translationX: -box.minX, y: -box.minY))
                    .transformed(by: CGAffineTransform(scaleX: k, y: k))
                if let best = FaceTracker.detect(crop).max(by: { $0.boundingBox.width < $1.boundingBox.width }) {
                    angles[i] = (best.roll, best.yaw, best.pitch)
                }
            }
        }
        return assign(obs, angles: angles, t: t)
    }

    /// 앞 프레임의 얼굴과 가장 가까운 것끼리 같은 사람으로 잇는다 (얼굴 폭의 1배 이내).
    func assign(_ obsIn: [VNFaceObservation], angles anglesIn: [(roll: NSNumber?, yaw: NSNumber?, pitch: NSNumber?)], t: Double) -> [FaceRow] {
        tracks.removeAll { t - $0.last > 3 }
        var used = Set<Int>()
        var result: [FaceRow] = []
        let order = obsIn.indices.sorted { obsIn[$0].boundingBox.width > obsIn[$1].boundingBox.width }
        for j in order {
            let o = obsIn[j], a = anglesIn[j]
            let b = o.boundingBox
            let cx = Double(b.midX), cy = Double(b.midY), w = Double(b.width)
            var best: Int?
            var bestD = Double.infinity
            for (i, tr) in tracks.enumerated() where !used.contains(i) {
                let d = hypot(tr.cx - cx, tr.cy - cy)
                if d < max(w, tr.w) && d < bestD { best = i; bestD = d }
            }
            let pid: Int
            if let i = best {
                pid = tracks[i].pid
                tracks[i] = (pid, cx, cy, w, t)
                used.insert(i)
            } else {
                pid = nextPid; nextPid += 1
                tracks.append((pid, cx, cy, w, t))
                used.insert(tracks.count - 1)
            }
            func deg(_ n: NSNumber?) -> Double { (n?.doubleValue ?? .nan) * 180 / .pi }
            result.append(FaceRow(t: t, pid: pid, x: Double(b.minX), y: Double(b.minY), w: w, h: Double(b.height),
                                  roll: deg(a.roll), yaw: deg(a.yaw), pitch: deg(a.pitch), conf: Double(o.confidence)))
        }
        return result
    }

    func write(_ rs: [FaceRow]) {
        guard let out, !rs.isEmpty else { return }
        rows += rs.count
        var s = ""
        for r in rs {
            s += String(format: "%.2f\t%d\t%.4f\t%.4f\t%.4f\t%.4f\t%.1f\t%.1f\t%.1f\t%.2f\n",
                        r.t, r.pid, r.x, r.y, r.w, r.h, r.roll, r.yaw, r.pitch, r.conf)
        }
        out.write(s.data(using: .utf8)!)
    }

    func close() {
        q.sync { try? out?.close() }
    }
}

// MARK: - semrec reactions <폴더> : faces.tsv 요약 + 그래프(faces.svg)

func readFaces(_ url: URL) -> [FaceRow] {
    guard let s = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return s.split(separator: "\n").dropFirst().compactMap { line in
        let f = line.split(separator: "\t").map { Double($0) ?? .nan }
        guard f.count >= 10 else { return nil }
        return FaceRow(t: f[0], pid: Int(f[1]), x: f[2], y: f[3], w: f[4], h: f[5], roll: f[6], yaw: f[7], pitch: f[8], conf: f[9])
    }
}

func median(_ a: [Double]) -> Double {
    let s = a.filter { !$0.isNaN }.sorted()
    return s.isEmpty ? .nan : s[s.count / 2]
}

func runReactions(dir: URL) -> Never {
    let rows = readFaces(dir.appendingPathComponent("faces.tsv"))
    guard !rows.isEmpty else { fail("faces.tsv 가 없거나 비어 있습니다 — `semrec rec … --reactions` 로 녹화한 폴더인지 확인해 주세요") }
    let end = rows.map(\.t).max() ?? 0
    let byPid = Dictionary(grouping: rows, by: \.pid)
    // 잠깐 잡혔다 사라진 것(오검출)은 빼고, 오래 보인 사람 순
    let people = byPid.filter { $0.value.count >= 20 }.sorted { $0.value.count > $1.value.count }
    print("얼굴 기록: \(rows.count)줄, 길이 \(hms(end)), 사람 \(people.count)명 (짧게 잡힌 \(byPid.count - people.count)개 제외)")
    var allEvents: [ReactionEvent] = []
    var svg = ""
    let W = 1200.0, rowH = 220.0
    let H = rowH * Double(max(1, people.count)) + 30
    svg += "<svg xmlns='http://www.w3.org/2000/svg' width='\(Int(W))' height='\(Int(H))' font-family='sans-serif' font-size='12'>\n"
    svg += "<rect width='100%' height='100%' fill='white'/>\n"
    svg += "<text x='10' y='18'>pitch(끄덕임) 파랑 · yaw(도리질) 초록 · roll(갸우뚱) 빨강 — 기준값(중앙값)에서 벗어난 정도, 눈금 ±20°</text>\n"
    let span = max(1, end)
    for (k, (pid, rs)) in people.enumerated() {
        let rs = rs.sorted { $0.t < $1.t }
        let first = rs.first!.t, last = rs.last!.t
        let fps = Double(rs.count) / max(1, last - first)
        let base = (pitch: median(rs.map(\.pitch)), yaw: median(rs.map(\.yaw)), roll: median(rs.map(\.roll)))
        let pos = String(format: "x%.2f y%.2f 폭%.2f", median(rs.map(\.x)), median(rs.map(\.y)), median(rs.map(\.w)))
        print(String(format: "  #%d  %@~%@  %d줄 (초당 %.1f)  위치 %@  기준 pitch %.0f° yaw %.0f° roll %.0f°",
                     pid, hms(first), hms(last), rs.count, fps, pos, base.pitch, base.yaw, base.roll))
        let top = 30 + rowH * Double(k), mid = top + rowH / 2
        let evs = detectEvents(pid: pid, rows: rs)
        allEvents += evs
        let colors = ["nod": "#2563eb", "shake": "#16a34a", "tilt": "#dc2626", "look_away": "#a3a3a3", "big_move": "#f59e0b", "face_lost": "#e5e5e5"]
        for e in evs {
            let x = e.t / span * W, w = max(2, e.dur / span * W)
            svg += "<rect x='\(x)' y='\(top + 20)' width='\(w)' height='\(rowH - 30)' fill='\(colors[e.type] ?? "#ccc")' opacity='0.15'/>\n"
            svg += "<text x='\(x)' y='\(top + rowH - 4)' font-size='10' fill='\(colors[e.type] ?? "#999")'>\(e.label)\(e.count > 1 ? "×\(e.count)" : "")</text>\n"
        }
        for e in evs {
            print(String(format: "      %@  %-6@ %@  (확신 %.2f)", hms(e.t), e.label + (e.count > 1 ? "×\(e.count)" : ""), e.detail, e.conf))
        }
        svg += "<text x='10' y='\(Int(top + 14))'>#\(pid)  \(hms(first))~\(hms(last))  초당 \(String(format: "%.1f", fps))</text>\n"
        for dy in [-20.0, 0, 20] {
            let y = mid - dy * (rowH / 2 - 20) / 25
            svg += "<line x1='0' x2='\(Int(W))' y1='\(y)' y2='\(y)' stroke='#ddd'/>\n"
        }
        for (key, color, b) in [("pitch", "#2563eb", base.pitch), ("yaw", "#16a34a", base.yaw), ("roll", "#dc2626", base.roll)] {
            var pts: [String] = []
            for r in rs {
                let v = key == "pitch" ? r.pitch : key == "yaw" ? r.yaw : r.roll
                guard !v.isNaN else { continue }
                let d = max(-25, min(25, v - b))
                pts.append(String(format: "%.1f,%.1f", r.t / span * W, mid - d * (rowH / 2 - 20) / 25))
            }
            svg += "<polyline fill='none' stroke='\(color)' stroke-width='1' points='\(pts.joined(separator: " "))'/>\n"
        }
    }
    svg += "</svg>\n"
    let jl = allEvents.sorted { $0.t < $1.t }.map(eventJSON).joined(separator: "\n") + (allEvents.isEmpty ? "" : "\n")
    let jurl = dir.appendingPathComponent("reactions.jsonl")
    do { try jl.write(to: jurl, atomically: true, encoding: .utf8) } catch { fail("reactions.jsonl 저장 실패: \(error.localizedDescription)") }
    let cnt = Dictionary(grouping: allEvents, by: \.label).map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", ")
    print("동작: \(allEvents.count)개" + (cnt.isEmpty ? "" : " (\(cnt))") + " → \(jurl.path)")
    let out = dir.appendingPathComponent("faces.svg")
    do { try svg.write(to: out, atomically: true, encoding: .utf8) } catch { fail("그래프 저장 실패: \(error.localizedDescription)") }
    print("그래프: \(out.path)")
    exit(0)
}

// MARK: - semrec facetest <사진...> : 사진을 돌려 가며 각도가 맞게 나오는지 확인 (녹화 없음)

func runFaceTest(_ paths: [String]) -> Never {
    let tr = FaceTracker(url: nil, minFace: 0.01)
    tr.refine = ProcessInfo.processInfo.environment["SEMREC_NO_REFINE"] == nil
    print(tr.refine ? "(작은 얼굴 확대 재측정 켬)" : "(확대 재측정 끔)")
    let ctx = CIContext()
    var ok = true
    for p in paths {
        guard let src = CIImage(contentsOf: URL(fileURLWithPath: p)) else { print("읽기 실패: \(p)"); continue }
        print("■ \(p)")
        for angle in [0.0, 10, 20, -15] {
            let rot = src.transformed(by: CGAffineTransform(rotationAngle: angle * .pi / 180))
            let img = rot.transformed(by: CGAffineTransform(translationX: -rot.extent.minX, y: -rot.extent.minY))
            guard let cg = ctx.createCGImage(img, from: img.extent) else { continue }
            let t0 = Date()
            let rs = tr.analyze(cgImage: cg, t: angle)
            let ms = Date().timeIntervalSince(t0) * 1000
            let desc = rs.prefix(4).map { String(format: "#%d 폭%.2f roll %.0f° yaw %.0f° pitch %.0f°", $0.pid, $0.w, $0.roll, $0.yaw, $0.pitch) }
            print(String(format: "  돌림 %+.0f°: 얼굴 %d개 (%.0fms)  ", angle, rs.count, ms) + desc.joined(separator: " | "))
            if rs.isEmpty && angle == 0 { ok = false }
        }
    }
    exit(ok ? 0 : 1)
}

// MARK: - P1 동작 판정 (faces.tsv → reactions.jsonl)
// 규칙 버전 v1. 각도는 그 사람의 「최근 몇 초 중앙값」에서 벗어난 정도로 본다 (자세가 천천히 바뀌어도 괜찮도록).

struct ReactionEvent {
    let t: Double, dur: Double, pid: Int, type: String, label: String
    let count: Int, strength: Double, conf: Double, detail: String
}

let reactionRuleVersion = "v1"

/// 가운데 기준 ±half 초 안의 중앙값 (자세 기준선)
func rollingMedian(_ t: [Double], _ v: [Double], half: Double) -> [Double] {
    var out = [Double](repeating: .nan, count: v.count)
    var lo = 0, hi = 0
    for i in v.indices {
        while lo < i && t[lo] < t[i] - half { lo += 1 }
        while hi < v.count && t[hi] <= t[i] + half { hi += 1 }
        out[i] = median(Array(v[lo..<hi]))
    }
    return out
}

/// 흔들림 꼭짓점 찾기: 반대 방향으로 amp 이상 돌아오면 앞의 최고·최저점을 꼭짓점으로 확정
func turningPoints(_ t: [Double], _ v: [Double], amp: Double) -> [(t: Double, v: Double, i: Int)] {
    var pts: [(t: Double, v: Double, i: Int)] = []
    let idx = v.indices.filter { !v[$0].isNaN }
    guard let f = idx.first else { return [] }
    var hi = f, lo = f, dir = 0          // dir 1 = 오르는 중(꼭대기 찾기), -1 = 내리는 중(바닥 찾기)
    for i in idx {
        if v[i] > v[hi] { hi = i }
        if v[i] < v[lo] { lo = i }
        if dir >= 0 && v[hi] - v[i] >= amp {
            if dir == 1 || hi < lo || dir == 0 { pts.append((t[hi], v[hi], hi)) }
            dir = -1; lo = i
        } else if dir <= 0 && v[i] - v[lo] >= amp {
            pts.append((t[lo], v[lo], lo))
            dir = 1; hi = i
        }
    }
    return pts
}

/// 꼭짓점이 0.08~1.2초 간격으로 minPts개 이상 이어진 구간 = 왕복 동작 (약 0.4~5Hz).
/// 반 왕복마다 이 축의 움직임이 다른 축의 움직임보다 확실히 커야 이어진다 (끄덕임·도리질·옆 보기가 섞이지 않도록).
func oscillations(_ pts: [(t: Double, v: Double, i: Int)], other: [Double], minPts: Int) -> [(from: Int, to: Int)] {
    var res: [(Int, Int)] = []
    var s = 0
    func ok(_ k: Int) -> Bool {
        let dt = pts[k].t - pts[k - 1].t
        guard dt >= 0.08 && dt <= 1.2 else { return false }
        let a = pts[k - 1].i, b = pts[k].i
        let o = other[min(a, b)...max(a, b)]
        let oRange = (o.max() ?? 0) - (o.min() ?? 0)
        return abs(pts[k].v - pts[k - 1].v) >= oRange * 1.3
    }
    var k = 1
    while k <= pts.count {
        if k == pts.count || !ok(k) {
            if k - s >= minPts { res.append((s, k - 1)) }
            s = k
        }
        k += 1
    }
    return res.map { (from: $0.0, to: $0.1) }
}

func detectEvents(pid: Int, rows rsIn: [FaceRow]) -> [ReactionEvent] {
    let rs = rsIn.filter { !$0.pitch.isNaN && !$0.yaw.isNaN && !$0.roll.isNaN }.sorted { $0.t < $1.t }
    guard rs.count >= 20 else { return [] }
    let t = rs.map(\.t)
    let fw = median(rs.map(\.w))
    func dev(_ v: [Double], _ half: Double) -> [Double] { zip(v, rollingMedian(t, v, half: half)).map { $0 - $1 } }
    let p = dev(rs.map(\.pitch), 4), y = dev(rs.map(\.yaw), 4), r = dev(rs.map(\.roll), 6)
    let cy = dev(rs.map { $0.y + $0.h / 2 }, 4).map { $0 / fw }
    var ev: [ReactionEvent] = []
    func range(_ v: [Double], _ a: Int, _ b: Int) -> Double { let s = v[a...b]; return (s.max() ?? 0) - (s.min() ?? 0) }
    func idx(_ tt: Double) -> Int { t.firstIndex { $0 >= tt } ?? t.count - 1 }

    // 1) 큰 움직임: 1초 안에 세 축이 모두 크게 흔들림 → 이 구간의 다른 판정은 믿지 않음
    var big: [(Double, Double)] = []
    var i0 = 0
    for i in t.indices {
        while t[i] - t[i0] > 1.0 { i0 += 1 }
        if range(p, i0, i) > 30 && range(y, i0, i) > 25 && range(r, i0, i) > 25 {
            if let l = big.last, t[i0] - l.1 < 1.0 { big[big.count - 1].1 = t[i] } else { big.append((t[i0], t[i])) }
        }
    }
    func inBig(_ a: Double, _ b: Double) -> Bool { big.contains { $0.0 < b + 0.5 && a - 0.5 < $0.1 } }
    for b in big {
        ev.append(.init(t: b.0, dur: b.1 - b.0, pid: pid, type: "big_move", label: "큰 움직임", count: 1, strength: 0, conf: 0.5, detail: "세 축이 모두 크게 흔들림 — 각도 판정 보류"))
    }

    // 2) 끄덕임(pitch 왕복) · 도리질(yaw 왕복)
    for (axis, sig, other, amp, type, label) in [("pitch", p, y, 6.0, "nod", "끄덕임"), ("yaw", y, p, 10.0, "shake", "도리질")] {
        let pts = turningPoints(t, sig, amp: amp)
        for o in oscillations(pts, other: other, minPts: 4) {
            let a = pts[o.from].i, b = pts[o.to].i
            let ta = t[a], tb = t[b]
            if inBig(ta, tb) { continue }
            let main = range(sig, a, b), oth = range(other, a, b)
            let n = (o.to - o.from + 1) / 2                     // 왕복 횟수
            var conf = 0.5 + min(0.3, Double(n) * 0.1)
            var detail = String(format: "%@ 폭 %.0f°, %d회, %.1f초", axis, main, n, tb - ta)
            if type == "nod" {
                let m = range(cy, a, b)
                if m > 0.08 { conf += 0.15; detail += String(format: ", 얼굴 위아래 %.0f%%", m * 100) }
            }
            if oth < main * 0.4 { conf += 0.05 }
            ev.append(.init(t: ta, dur: tb - ta, pid: pid, type: type, label: label, count: max(1, n),
                            strength: main, conf: min(0.95, conf), detail: detail))
        }
    }

    // 3) 갸우뚱: roll이 기준에서 8° 이상 기운 채 0.4초 이상 (yaw는 크지 않을 때)
    // 4) 옆 보기: yaw가 기준에서 25° 이상 벗어난 채 1.5초 이상
    func sustained(_ ok: (Int) -> Bool, minDur: Double) -> [(Int, Int)] {
        var res: [(Int, Int)] = []
        var s: Int?
        for i in t.indices {
            if ok(i) { if s == nil { s = i } }
            else if let a = s { if t[i - 1] - t[a] >= minDur { res.append((a, i - 1)) }; s = nil }
        }
        if let a = s, t[t.count - 1] - t[a] >= minDur { res.append((a, t.count - 1)) }
        return res
    }
    for (a, b) in sustained({ abs(r[$0]) >= 8 && abs(y[$0]) < 20 }, minDur: 0.4) where !inBig(t[a], t[b]) {
        let peak = r[a...b].max { abs($0) < abs($1) } ?? 0
        ev.append(.init(t: t[a], dur: t[b] - t[a], pid: pid, type: "tilt", label: "갸우뚱", count: 1, strength: abs(peak),
                        conf: min(0.9, 0.5 + abs(peak) / 60), detail: String(format: "roll %+.0f°, %.1f초", peak, t[b] - t[a])))
    }
    for (a, b) in sustained({ abs(y[$0]) >= 25 }, minDur: 1.5) where !inBig(t[a], t[b]) {
        let peak = y[a...b].max { abs($0) < abs($1) } ?? 0
        ev.append(.init(t: t[a], dur: t[b] - t[a], pid: pid, type: "look_away", label: "옆 보기", count: 1, strength: abs(peak),
                        conf: 0.6, detail: String(format: "yaw %+.0f°, %.1f초", peak, t[b] - t[a])))
    }

    // 5) 얼굴 안 보임 2초 이상
    for k in 1..<t.count where t[k] - t[k - 1] >= 2 {
        ev.append(.init(t: t[k - 1], dur: t[k] - t[k - 1], pid: pid, type: "face_lost", label: "얼굴 안 보임", count: 1, strength: 0, conf: 0.9,
                        detail: String(format: "%.1f초", t[k] - t[k - 1])))
    }
    return ev.sorted { $0.t < $1.t }
}

func eventJSON(_ e: ReactionEvent) -> String {
    func q(_ x: String) -> String {
        let d = (try? JSONSerialization.data(withJSONObject: [x], options: [])) ?? Data()
        return String((String(data: d, encoding: .utf8) ?? "[\"\"]").dropFirst().dropLast())
    }
    return String(format: "{\"t\":%.1f,\"dur\":%.1f,\"pid\":%d,\"type\":%@,\"label\":%@,\"count\":%d,\"strength\":%.1f,\"conf\":%.2f,\"detail\":%@,\"rule\":%@}",
                  e.t, e.dur, e.pid, q(e.type), q(e.label), e.count, e.strength, e.conf, q(e.detail), q(reactionRuleVersion))
}

// MARK: - P3 대본에 반응 붙이기

/// faces.tsv 가 있으면 동작을 다시 계산해 reactions.jsonl 을 새로 쓰고 돌려준다. 없으면 nil.
func computeReactions(dir: URL) -> [ReactionEvent]? {
    let rows = readFaces(dir.appendingPathComponent("faces.tsv"))
    guard !rows.isEmpty else { return nil }
    let people = Dictionary(grouping: rows, by: \.pid).filter { $0.value.count >= 20 }
    let evs = people.flatMap { detectEvents(pid: $0.key, rows: $0.value) }.sorted { $0.t < $1.t }
    let jl = evs.map(eventJSON).joined(separator: "\n") + (evs.isEmpty ? "" : "\n")
    try? jl.write(to: dir.appendingPathComponent("reactions.jsonl"), atomically: true, encoding: .utf8)
    return evs
}

/// 대본에 붙일 동작만 (큰 움직임·얼굴 안 보임은 「반응」이 아니므로 뺀다)
let attachableTypes: Set<String> = ["nod", "shake", "tilt", "look_away", "laugh", "applause"]

/// 각 동작을 「그 동작이 시작되기 직전에 시작한 발화」에 붙인다 (발화가 끝나고 4초 안까지 — 말이 끝난 뒤 생각하며 끄덕이는 것도 포함).
/// 반환: 발화 번호 → 그 발화 동안·직후의 동작들
func assignReactions(_ evs: [ReactionEvent], starts: [Double], ends: [Double], tail: Double = 4) -> [Int: [ReactionEvent]] {
    var out: [Int: [ReactionEvent]] = [:]
    for e in evs where attachableTypes.contains(e.type) {
        guard let i = starts.lastIndex(where: { $0 <= e.t + 0.3 }), e.t <= ends[i] + tail else { continue }
        out[i, default: []].append(e)
    }
    return out
}

/// "얼굴1: 끄덕임×3, 갸우뚱 · 얼굴2: 도리질×2 · 소리: 웃음"  (pid 0 = audio.m4a 소리, -1 = 내 마이크)
func reactionText(_ evs: [ReactionEvent]) -> String {
    let byPid = Dictionary(grouping: evs, by: \.pid).sorted { $0.key < $1.key }
    return byPid.map { pid, es -> String in
        var order: [String] = []
        var cnt: [String: Int] = [:]
        for e in es.sorted(by: { $0.t < $1.t }) {
            if cnt[e.label] == nil { order.append(e.label) }
            cnt[e.label, default: 0] += e.type == "nod" || e.type == "shake" ? e.count : 1
        }
        let who = pid > 0 ? L("얼굴\(pid)") : LF(pid == 0 ? "소리" : "나")
        return "\(who): " + order.map { cnt[$0]! > 1 ? "\(LF($0))×\(cnt[$0]!)" : LF($0) }.joined(separator: ", ")
    }.joined(separator: " · ")
}
