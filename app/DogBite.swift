// 녹화 중인 창을 무는 강아지.
// 녹화하는 창 바로 위에 클릭이 통과되는 투명 창을 얹고, 그 창을 따라다닌다. 창 단위로 찍는 녹화에는 나오지 않는다.
// 그림은 dog/draw_dog.swift 가 만든 PNG (부위별 3장 — 번갈아 보여 손그림처럼 선이 떨린다).

import AppKit
import QuartzCore

/// y가 아래로 커지는 좌표 (AppKit이 레이어 방향을 뷰에 맞춰 되돌리므로 뷰도 뒤집혀 있어야 한다)
private final class FlippedView: NSView { override var isFlipped: Bool { true } }

@MainActor
final class DogBite {
    static let shared = DogBite()
    static var enabled: Bool { UserDefaults.standard.object(forKey: "dogBite") as? Bool ?? true }

    // 한 순간의 자세 (단위 좌표, y는 아래로 +, 0 = 창 윗변)
    struct Pose {
        var y: CGFloat = 95, rot: CGFloat = 0, squash: CGFloat = 1
        var jaw: CGFloat = 0, earL: CGFloat = 0, earR: CGFloat = 0
        var eye: CGFloat = 1, gazeX: CGFloat = 0, gazeY: CGFloat = 0
        var paws: CGFloat = 0, pawL: CGFloat = 0, pawR: CGFloat = 0
        var nose: CGFloat = 1, word: CGFloat = 0, wordAlpha: CGFloat = 0
        var smile = false     // 웃는 눈
        var zAlpha: CGFloat = 0, zTime = 0.0   // 잠꼬대 z z z
        var front = false     // 주둥이가 창 앞으로 나왔는가
    }
    enum Act { case hidden, enter, idle, leave }

    static let biteY: CGFloat = -40, left: CGFloat = 165, right: CGFloat = 275, top: CGFloat = 205, bottom: CGFloat = 72

    private(set) var act = Act.hidden
    private var actStart = 0.0
    private var target: CGWindowID = 0, next: CGWindowID?
    private var panel: NSPanel?
    private var timer: Timer?, fps = 0.0
    private var frame = CGRect.null, lastMove = 0.0, lastOrder = 0.0, lastBoil = 0.0, boil = 0
    private var hang = false, scale: CGFloat = 0.3
    private var imgs: [String: [CGImage]] = [:], parts: [String: CALayer] = [:]
    private var zs: [CALayer] = []
    let root = CALayer()
    private let stage = CALayer(), clip = CALayer(), back = CALayer(), fore = CALayer(), headG = CALayer(), muzzleG = CALayer()
    /// 그림체: retriever(벡터 리트리버, 기본) / pencil(손그림)
    static var style: String { UserDefaults.standard.string(forKey: "dogStyle") ?? "retriever" }
    var assetDir = Bundle.main.resourceURL?.appendingPathComponent(DogBite.style == "retriever" ? "dog/retriever" : "dog")

    // MARK: 밖에서 부르는 것

    func bite(_ id: CGWindowID) {
        guard DogBite.enabled, id != 0 else { return }
        if target == id && (act == .enter || act == .idle) { return }
        guard load() else { return }
        if act == .enter || act == .idle { next = id; begin(.leave); return }   // 다른 창으로 옮겨 물기
        if act == .leave { next = id; return }
        target = id; frame = .null; begin(.enter); run(60)
    }
    func release() {
        next = nil
        if act == .enter || act == .idle { begin(.leave) }
    }

    /// 일시정지: 창을 문 채로 잠든다. 끄면 깬다. 녹화 상태에 맞춰 켜고 끄기만 하면 된다 (물고 있지 않을 때 켜 두면, 문 다음에 잠든다)
    var nap = false { didSet { if nap != oldValue { napAt = CACurrentMediaTime(); if !nap && act == .idle { resetIdle(napAt) } } } }
    private var napAt = -100.0
    private var napEdge: Double { max(napAt, actStart) }

    // MARK: 준비

    private func load() -> Bool {
        if !parts.isEmpty { return true }
        guard let d = assetDir, let data = try? Data(contentsOf: d.appendingPathComponent("rig.json")),
              let rig = try? JSONSerialization.jsonObject(with: data) as? [String: [Double]] else { return false }
        let lang = Bundle.main.preferredLocalizations.first ?? "ko"
        let word = "word_" + (["ko", "ja"].contains(lang) ? lang : "en")
        let pivot: [String: CGPoint] = ["earL": CGPoint(x: -60, y: -38), "earR": CGPoint(x: 60, y: -38), "jaw": CGPoint(x: 0, y: 46), "muzzle": CGPoint(x: 0, y: 28), "eyes": CGPoint(x: 0, y: 7),
                                        "pawL": CGPoint(x: -76, y: 0), "pawR": CGPoint(x: 76, y: 0)]
        for (name, r) in rig where !name.hasPrefix("word_") || name == word {
            let v = (0..<3).compactMap { FileManager.default.fileExists(atPath: d.appendingPathComponent("\(name)_\($0).png").path) ? NSImage(contentsOf: d.appendingPathComponent("\(name)_\($0).png"))?.cgImage(forProposedRect: nil, context: nil, hints: nil) : nil }
            guard !v.isEmpty, r.count == 4 else { return false }
            let key = name.hasPrefix("word_") ? "word" : name, l = CALayer()
            let p = pivot[key] ?? CGPoint(x: key == "word" ? r[0] + r[2] / 2 : 0, y: key == "word" ? r[1] + r[3] / 2 : 0)
            l.bounds = CGRect(x: 0, y: 0, width: r[2], height: r[3])
            l.anchorPoint = CGPoint(x: (p.x - r[0]) / r[2], y: (p.y - r[1]) / r[3])
            l.position = key == "word" ? CGPoint(x: 128, y: -118) : p
            l.minificationFilter = .trilinear; l.contents = v[0]
            imgs[key] = v; parts[key] = l
        }
        root.isGeometryFlipped = true
        root.addSublayer(stage)
        clip.masksToBounds = true
        clip.anchorPoint = .zero
        clip.bounds = CGRect(x: -400, y: -400, width: 800, height: 400); clip.position = CGPoint(x: -400, y: -400)
        for g in [clip, fore] { stage.addSublayer(g) }
        clip.addSublayer(back); back.addSublayer(parts["neck"]!); back.addSublayer(headG)
        for n in ["head", "jaw", "earL", "earR", "eyes", "closed", "smile"] { if let l = parts[n] { headG.addSublayer(l) } }
        fore.addSublayer(muzzleG)
        for n in ["pawL", "pawR", "word"] { fore.addSublayer(parts[n]!) }
        for _ in 0..<3 {   // z: 크림색 테두리를 두른 손글씨
            let g = CALayer()
            for (w, c) in [(15.0, CGColor(srgbRed: 1, green: 0.98, blue: 0.93, alpha: 1)), (6.0, CGColor(srgbRed: 0.42, green: 0.31, blue: 0.24, alpha: 1))] {
                let m = CGMutablePath(), l = CAShapeLayer()
                m.addLines(between: [CGPoint(x: -12, y: -13), CGPoint(x: 12, y: -14), CGPoint(x: -12, y: 13), CGPoint(x: 13, y: 12)])
                l.path = m; l.lineWidth = w; l.strokeColor = c; l.fillColor = nil; l.lineCap = .round; l.lineJoin = .round; g.addSublayer(l)
            }
            g.opacity = 0; fore.addSublayer(g); zs.append(g)
        }
        return true
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.ignoresMouseEvents = true; p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
        p.sharingType = ProcessInfo.processInfo.environment["SEMREC_DOG_VISIBLE"] == nil ? .none : .readOnly;   // 어떤 화면 캡처에도 안 나오게 (시험할 때만 보이게)
        p.isExcludedFromWindowsMenu = true
        p.animationBehavior = .none
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        p.setAccessibilityElement(false)
        let v = FlippedView(); v.layer = root; v.wantsLayer = true; p.contentView = v
        return p
    }

    // MARK: 시계 — 움직일 때만 60번, 꼼지락댈 때는 손그림처럼 12번

    private func run(_ f: Double) {
        guard f != fps else { return }
        fps = f; timer?.invalidate(); timer = nil
        guard f > 0 else { return }
        let t = Timer(timeInterval: 1 / f, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        t.tolerance = f > 30 ? 0 : 0.01
        RunLoop.main.add(t, forMode: .common); timer = t
    }
    private func begin(_ a: Act) { act = a; actStart = CACurrentMediaTime(); if a == .idle { resetIdle(actStart) } else { run(60) } }

    private func tick() {
        let now = CACurrentMediaTime()
        guard follow(now) else {   // 창이 안 보임 (최소화·다른 데스크톱·닫힘)
            panel?.orderOut(nil); frame = .null
            if act == .leave { finish() } else { run(4) }
            return
        }
        let t = now - actStart
        if act == .enter && t > 2.7 { begin(.idle) }
        if act == .leave && t > 0.75 { finish(); return }
        run(act != .idle || now - lastMove < 0.5 || now - napEdge < 2.4 ? 60 : 12)
        apply(pose(now), now)
    }
    private func finish() {
        act = .hidden; run(0); panel?.orderOut(nil); target = 0
        if let n = next { next = nil; bite(n) }
    }

    /// 녹화 중인 창의 자리를 따라간다. 창이 안 보이면 false
    private func follow(_ now: Double) -> Bool {
        guard let i = (CGWindowListCopyWindowInfo(.optionIncludingWindow, target) as? [[String: Any]])?.first,
              i[kCGWindowIsOnscreen as String] as? Bool == true, let bd = i[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: bd) else { return false }
        let p = panel ?? makePanel(); panel = p
        if r != frame {
            let wasHidden = frame.isNull
            frame = r; if !wasHidden { lastMove = now }
            place(p, r)
        }
        if !p.isVisible || now - lastOrder > 0.3 {
            lastOrder = now
            // 대상 창 바로 위에만 놓는다 → 다른 창이 대상을 가리면 강아지도 같이 가려진다
            let above = (CGWindowListCopyWindowInfo(.optionOnScreenAboveWindow, target) as? [[String: Any]])?.last
            if !p.isVisible || above?[kCGWindowNumber as String] as? Int != p.windowNumber { p.order(.above, relativeTo: Int(target)) }
        }
        return true
    }

    private func place(_ p: NSPanel, _ r: CGRect) {
        guard let main = NSScreen.screens.first else { return }
        let winTop = main.frame.maxY - r.minY
        let probe = CGPoint(x: r.minX + 60, y: winTop - 5)
        let scr = NSScreen.screens.first { $0.frame.contains(probe) } ?? NSScreen.screens.first { $0.frame.intersects(CGRect(x: r.minX, y: winTop - r.height, width: r.width, height: r.height)) } ?? main
        let room = scr.visibleFrame.maxY - winTop
        hang = room < (hang ? 42 : 36)
        scale = hang ? 0.25 : 0.3
        // 보통: 창 단추(원래 녹화 표시가 뜨는 자리) 바로 오른쪽 윗변. 단추는 절대 가리지 않는다. 위에 틈이 없으면(최대화·전체 화면): 윗변에 거꾸로 매달린다
        let half = 116 * scale
        let cx = min(max(r.minX + (hang ? 88 : 78) + half, scr.frame.minX + half), scr.frame.maxX - half)
        let edge = hang ? winTop - 16 * scale : winTop   // 매달릴 때는 메뉴 막대에 주둥이·앞발이 가리지 않을 만큼 내린다
        let L = (hang ? DogBite.right : DogBite.left) * scale, under = (hang ? DogBite.top : DogBite.bottom) * scale
        p.setFrame(CGRect(x: cx - L, y: edge - under, width: L + DogBite.right * scale, height: (DogBite.top + DogBite.bottom) * scale), display: false)
        layout()
    }
    private func layout() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let L = hang ? DogBite.right : DogBite.left
        root.frame = CGRect(x: 0, y: 0, width: (L + DogBite.right) * scale, height: (DogBite.top + DogBite.bottom) * scale)
        stage.position = CGPoint(x: L * scale, y: (hang ? DogBite.bottom : DogBite.top) * scale)
        stage.setAffineTransform(CGAffineTransform(rotationAngle: hang ? .pi : 0).scaledBy(x: scale, y: scale))
        parts["word"]?.position = CGPoint(x: hang ? -128 : 128, y: hang ? -100 : -118)   // 글씨는 늘 바로 서서 오른쪽에
        CATransaction.commit()
    }

    // MARK: 연기

    private func key(_ t: Double, _ k: [(Double, CGFloat)]) -> CGFloat {
        if t <= k[0].0 { return k[0].1 }
        for i in 1..<k.count where t < k[i].0 {
            let u = CGFloat((t - k[i-1].0) / (k[i].0 - k[i-1].0)), e = u * u * (3 - 2 * u)
            return k[i-1].1 + (k[i].1 - k[i-1].1) * e
        }
        return k.last!.1
    }

    func pose(_ now: Double) -> Pose {
        let t = now - actStart
        var p = Pose()
        switch act {
        case .hidden: break
        case .enter:
            // 빼꼼 → 두리번 → 웅크렸다가 → 입 벌리고 솟아 → 왕!
            p.y = key(t, [(0, 95), (0.32, -40), (0.42, -35), (0.98, -35), (1.14, -8), (1.32, -90), (1.44, -86), (1.51, -29), (1.60, -40), (1.72, DogBite.biteY)])
            p.jaw = key(t, [(1.14, 0), (1.30, 1), (1.45, 1), (1.51, 0)])
            p.paws = key(t, [(0.48, 0), (0.62, 1.12), (0.70, 1)])
            p.squash = key(t, [(1.0, 1), (1.14, 0.93), (1.30, 1.06), (1.45, 1.03), (1.52, 0.86), (1.62, 1.04), (1.74, 1)])
            let fl = key(t, [(0, 0.1), (0.4, 0), (1.14, -0.05), (1.30, -0.12), (1.52, 0.75), (1.68, -0.12), (1.84, 0.08), (2.0, 0)])
            p.earL = fl; p.earR = fl
            p.gazeX = key(t, [(0.42, 0), (0.50, -3.5), (0.68, -3.5), (0.76, 3.5), (0.94, 3.5), (1.02, 0)])
            p.rot = key(t, [(0.42, 0), (0.52, -0.05), (0.68, -0.05), (0.78, 0.05), (0.94, 0.05), (1.06, 0), (1.52, 0), (1.62, 0.05), (1.72, -0.05), (1.82, 0.03), (1.92, 0)])
            p.smile = t > 1.47 && t < 2.6   // 물고 나서 흐뭇
            p.word = key(t, [(1.49, 0.3), (1.58, 1.18), (1.68, 1)]); p.wordAlpha = key(t, [(1.48, 0), (1.52, 1), (2.35, 1), (2.65, 0)])
            p.front = t > 1.34
        case .idle: p = idle(now)
        case .leave:
            p.y = key(t, [(0, DogBite.biteY), (0.20, -88), (0.30, -86), (0.60, 95)])
            p.jaw = key(t, [(0, 0), (0.16, 1), (0.34, 1), (0.48, 0.2)])
            p.paws = key(t, [(0.28, 1), (0.44, 0)])
            p.earL = key(t, [(0.2, 0), (0.42, 0.5), (0.6, 0.2)]); p.earR = p.earL
            p.front = t < 0.24
        }
        return p
    }

    // 문 채로 꼼지락: 저마다 다른 때에 일어나는 작은 동작들
    private var ev: [String: (at: Double, len: Double, v: CGFloat)] = [:]
    private func resetIdle(_ now: Double) {
        ev = [:]
        for (k, a, b) in [("blink", 0.8, 2.5), ("earL", 1.0, 4), ("earR", 2.0, 5), ("look", 2, 5), ("tilt", 4, 9), ("chew", 5, 10), ("sniff", 3, 8), ("paw", 4, 10), ("smile", 4, 8)] { ev[k] = (now + .random(in: a...b), 0, 0) }
    }
    /// k 동작의 진행(0~1). 끝나면 다음 때를 정한다
    private func go(_ k: String, _ now: Double, len: ClosedRange<Double>, gap: ClosedRange<Double>) -> (Double, CGFloat)? {
        guard var e = ev[k], now >= e.at else { return nil }
        if e.len == 0 { e.len = .random(in: len); e.v = Bool.random() ? 1 : -1; ev[k] = e }
        let u = (now - e.at) / e.len
        if u >= 1 { ev[k] = (now + .random(in: gap), 0, 0); return nil }
        return (u, e.v)
    }
    private func idle(_ now: Double) -> Pose {
        if nap { return napping(now) }
        var p = Pose(); let t = now - actStart
        p.y = DogBite.biteY + CGFloat(sin(t * 2.1)) * 1.1; p.squash = 1 + CGFloat(sin(t * 2.1 + 0.6)) * 0.008   // 숨쉬기
        p.paws = 1; p.front = true
        if let (u, v) = go("blink", now, len: 0.26...0.30, gap: 1.8...5.5) {
            p.eye = u < 0.25 || u > 0.8 ? 0.45 : 0
            if v > 0, u > 0.75, ev["blink"]?.len != 0, .random(in: 0..<1) < 0.12 { ev["blink"] = (now + 0.2, 0, 0) }   // 가끔 두 번
        }
        func twitch(_ u: Double, _ n: Double) -> CGFloat { CGFloat(sin(u * .pi * n) * (1 - u)) }
        if let (u, v) = go("earL", now, len: 0.45...0.8, gap: 2.5...7) { p.earL = twitch(u, v > 0 ? 3 : 5) * 0.15 }
        if let (u, v) = go("earR", now, len: 0.45...0.8, gap: 2.5...7) { p.earR = twitch(u, v > 0 ? 3 : 5) * 0.15 }
        if let (u, v) = go("look", now, len: 1.2...2.4, gap: 3...8) { let e = CGFloat(min(1, min(u, 1 - u) * 8)); p.gazeX = v * 3.4 * e; p.gazeY = 0.8 * e }
        if let (u, v) = go("tilt", now, len: 1.8...3.2, gap: 7...16) { let e = CGFloat(min(1, min(u, 1 - u) * 6)); p.rot += v * 0.10 * e; p.earL += v * 0.05 * e; p.earR -= v * 0.05 * e }
        if let (u, _) = go("chew", now, len: 0.9...1.4, gap: 8...18) {   // 앙앙 잡아당기기
            let s = CGFloat(sin(u * .pi * 7)), e = CGFloat(sin(u * .pi)); p.rot += s * 0.055 * e; p.y += abs(s) * -3 * e; p.earL += s * 0.14 * e; p.earR -= s * 0.14 * e
            if u > 0.1 && u < 0.9 { p.smile = true }
        }
        if go("smile", now, len: 2.5...5, gap: 7...16) != nil { p.smile = true }   // 점눈 ↔ 웃는 눈. 깜빡임과 따로
        if let (u, _) = go("sniff", now, len: 0.5...0.8, gap: 5...12) { p.nose = 1 + CGFloat(sin(u * .pi * 6)) * 0.03 }
        if let (u, v) = go("paw", now, len: 0.5...0.7, gap: 6...14) { let a = CGFloat(abs(sin(u * .pi * 2))) * -5; if v > 0 { p.pawR = a } else { p.pawL = a } }
        let w = now - napAt   // 막 깼을 때: 고개를 들고, 두 번 깜빡이고, 귀를 털고, 웃는다
        if napAt > actStart, w < 2.2 {
            let k = key(w, [(0, 1), (0.3, 0)])
            p.y += (DogBite.napY - DogBite.biteY) * k; p.rot = DogBite.napTilt * k
            p.eye = key(w, [(0, 0), (0.14, 0), (0.24, 0.8), (0.34, 0), (0.44, 0), (0.54, 1)])
            p.earL = CGFloat(sin(w * 22)) * key(w, [(0.3, 0), (0.45, 0.3), (0.95, 0)]) + 0.28 * k; p.earR = p.earL
            p.smile = w > 0.9
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { let e = p.eye, sm = p.smile; p = Pose(); p.smile = sm; p.y = DogBite.biteY; p.paws = 1; p.front = true; p.eye = e }
        return p
    }

    static let napY: CGFloat = -31, napTilt: CGFloat = 0.13
    /// 자는 중: 꾸벅, 꾸벅 하다가 고개를 떨구고 천천히 숨쉰다
    private func napping(_ now: Double) -> Pose {
        var p = Pose(); let t = now - napEdge
        p.paws = 1; p.front = true
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let k = still ? 1 : key(t, [(0.1, 0), (0.7, 0.55), (0.85, 0.1), (1.2, 0.1), (2.1, 1)])
        p.eye = still ? 0 : key(t, [(0, 1), (0.6, 0.3), (0.75, 0.3), (0.85, 0.9), (1.2, 0.9), (1.7, 0)])
        let b = still ? 0 : CGFloat(sin((t - 2.1) * 1.5)) * key(t, [(2.0, 0), (3.0, 1)])
        p.y = DogBite.biteY + (DogBite.napY - DogBite.biteY) * k + b * 2.4
        p.squash = 1 - 0.02 * k - b * 0.018
        p.rot = DogBite.napTilt * k + b * 0.012
        p.earL = 0.28 * k + b * 0.03; p.earR = p.earL
        if !still, t > 3, let (u, v) = go("earL", now, len: 0.45...0.8, gap: 6...14) { let e = CGFloat(sin(u * .pi * 5) * (1 - u)) * 0.13; if v > 0 { p.earL += e } else { p.earR += e } }   // 자면서 귀만 쫑긋
        p.zAlpha = still ? 1 : key(t, [(2.2, 0), (2.8, 1)]); p.zTime = still ? 2.2 : max(0, t - 2.2)
        return p
    }

    func apply(_ p: Pose, _ now: Double) {
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        if now - lastBoil > 0.26 { lastBoil = now; boil = (boil + 1) % 3; for (n, l) in parts { let v = imgs[n]!; if v.count > 1 { l.contents = v[boil % v.count] } } }
        let m = CGAffineTransform(rotationAngle: p.rot).scaledBy(x: 1 + (1 - p.squash) * 0.6, y: p.squash)
        for g in [headG, muzzleG] { g.position = CGPoint(x: 0, y: p.y); g.setAffineTransform(m) }
        parts["neck"]!.position = CGPoint(x: 0, y: p.y + 4)
        // 주둥이: 숨어 있을 때는 창 뒤, 물 때는 창 앞
        let mz = parts["muzzle"]!, home = p.front ? muzzleG : headG
        if mz.superlayer !== home { mz.removeFromSuperlayer(); if p.front { home.addSublayer(mz) } else { home.insertSublayer(mz, above: parts["jaw"]!) } }
        mz.setAffineTransform(CGAffineTransform(scaleX: p.nose, y: 2 - p.nose))
        parts["jaw"]!.isHidden = p.jaw < 0.05
        parts["jaw"]!.setAffineTransform(CGAffineTransform(scaleX: 1, y: 0.2 + 0.8 * p.jaw))
        parts["earL"]!.setAffineTransform(CGAffineTransform(rotationAngle: p.earL))
        parts["earR"]!.setAffineTransform(CGAffineTransform(rotationAngle: -p.earR))
        let smile = p.smile && parts["smile"] != nil, shut = p.eye < 0.1 || (p.smile && !smile)
        parts["smile"]?.isHidden = !smile; parts["eyes"]!.isHidden = smile || shut; parts["closed"]!.isHidden = smile || !shut
        parts["eyes"]!.setAffineTransform(CGAffineTransform(translationX: p.gazeX, y: p.gazeY).scaledBy(x: 1, y: p.eye))
        for (n, dy) in [("pawL", p.pawL), ("pawR", p.pawR)] {
            parts[n]!.isHidden = p.paws < 0.05
            parts[n]!.setAffineTransform(CGAffineTransform(translationX: 0, y: dy).scaledBy(x: 1, y: max(0.01, p.paws)))
        }
        for (i, z) in zs.enumerated() {   // 차례로 떠오르며 커지고 옅어진다. 늘 바로 서서 위로
            let c = p.zTime / 3.6 - Double(i) / 3, u = CGFloat(c - floor(c)), s: CGFloat = 0.5 + 0.6 * u
            z.opacity = p.zAlpha < 0.01 || c < 0 ? 0 : Float(p.zAlpha * min(1, min(u * 6, (1 - u) * 3)))
            let x = (hang ? 116 : 80) + 104 * u + sin(u * 7) * 4, y = hang ? 116 - 92 * u : -92 - 92 * u
            z.position = hang ? CGPoint(x: -x, y: -y) : CGPoint(x: x, y: y)
            z.setAffineTransform(CGAffineTransform(rotationAngle: (hang ? .pi : 0) + sin(u * 6) * 0.18).scaledBy(x: s, y: s))
        }
        parts["word"]!.opacity = Float(p.wordAlpha); parts["word"]!.setAffineTransform(CGAffineTransform(rotationAngle: hang ? .pi : 0).scaledBy(x: max(0.01, p.word * 1.4), y: max(0.01, p.word * 1.4)))
    }

    /// 확인용: 정해진 순간의 그림
    func still(_ a: Act, at t: Double, hang h: Bool, scale s: CGFloat, nap n: Bool = false, napFrom f: Double = 0, tweak: (inout Pose) -> Void = { _ in }) -> CGImage? {
        guard load() else { return nil }
        nap = n; act = a; actStart = 1000; napAt = n || f > 0 ? 1000 + f : 0; ev = [:]; hang = h; scale = s; layout()
        var p = pose(1000 + t); tweak(&p); apply(p, 1000 + t)
        let w = Int(root.bounds.width * 2), h = Int(root.bounds.height * 2)
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 2, y: -2); root.render(in: c); act = .hidden
        return c.makeImage()
    }
}
