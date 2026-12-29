// semrec — 줌·세미나 초경량 기록기
//   semrec rec   <출력폴더> [--app zoom] [--display] [--interval 2] [--silence-stop 20] [--max-minutes 300]
//   semrec notes <출력폴더> [--lang ja-JP] [--title 제목]
// rec  : 앱 소리 → audio.m4a (16kHz 모노 AAC, 1시간 ≈ 15MB), 화면이 바뀔 때만 slides/*.jpg
// notes: macOS 내장 음성인식으로 받아쓰기 → transcript.txt, notes.md (슬라이드별 대본)
// 이 프로그램은 파일을 지우거나 옮기지 않는다. 새 파일만 만든다.

import AppKit
import AVFoundation
import CoreImage
import Foundation
import ImageIO
import ScreenCaptureKit
import Speech
import UniformTypeIdentifiers

setvbuf(stdout, nil, _IONBF, 0)

func hms(_ t: Double) -> String {
    let s = max(0, Int(t))
    return String(format: "%02d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
}

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(("\n[오류] " + msg + "\n").data(using: .utf8)!)
    exit(1)
}

struct Args {
    var cmd = ""
    var dir = ""
    var opts: [String: String] = [:]
    init() {
        var a = Array(CommandLine.arguments.dropFirst())
        if a == ["doctor"] { a.append("-") }
        guard a.count >= 2 else { return }
        cmd = a.removeFirst()
        dir = a.removeFirst()
        var i = 0
        while i < a.count {
            if a[i].hasPrefix("--") {
                let k = String(a[i].dropFirst(2))
                if i + 1 < a.count, !a[i + 1].hasPrefix("--") { opts[k] = a[i + 1]; i += 2 } else { opts[k] = "1"; i += 1 }
            } else { i += 1 }
        }
    }
    func num(_ k: String, _ d: Double) -> Double { Double(opts[k] ?? "") ?? d }
}

// MARK: - 녹화

final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate {
    let dir: URL
    let slidesDir: URL
    let q = DispatchQueue(label: "semrec")
    let ci = CIContext()
    var stream: SCStream?
    var audioStream: SCStream?
    let useTap: Bool
    var muteOutput: Bool
    var tap: SystemTap?
    var audioFile: AVAudioFile?
    var converter: AVAudioConverter?
    var framesWritten: Int64 = 0
    var tapGen = 0
    var useMic = false
    /// 반응 기록(얼굴·고개 각도). 켜면 화면을 초당 10장 받고, 슬라이드 감지는 원래 간격으로만 한다.
    var wantFaces = false
    var faces: FaceTracker?
    var lastSlideCheck = Date.distantPast
    var mic: MicRecorder?
    /// 소리를 받을 앱 (번들 ID 앞부분). nil 이면 Mac 전체 소리.
    var tapPrefixes: [String]?
    var extraSoundPrefixes: [String] = []
    var facesPaused = false        // 녹화 중 반응 기록 끔
    var captureSize = CGSize(width: 1920, height: 1080)   // 지금 찍는 창 크기 (설정 바꿀 때 씀)
    var fixedWindowID: CGWindowID?   // 사용자가 고른 창 (자동으로 다른 창으로 바꾸지 않음)
    var tapIDs: [AudioObjectID] = []
    var soundAll = false
    var maxPeak: Float = 0
    var postSwapPeak: Float = 0
    var dbgFrames = 0
    var dbgCalls = 0

    var writer: AVAssetWriter!
    var input: AVAssetWriterInput!
    var t0: CMTime?            // 오디오 시작 시각 (모든 타임스탬프의 기준)
    var lastAudioPTS = CMTime.zero
    var level: Float = 0
    var levelTimer: DispatchSourceTimer?
    var lastSoundWall = Date()
    let startWall = Date()

    // 슬라이드 변화 감지
    let threshold: Double
    let settle: Double
    var lastSavedSig: [UInt8]?
    var pending: (img: CGImage, sig: [UInt8], t: Double)?
    var pendingStableSince = Date()
    var pendingFirst = Date()
    var slideCount = 0
    var slidesLog: FileHandle!

    var silenceStopMin: Double
    var maxMin: Double
    var stopping = false
    var note = ""

    // 일시정지: 소리·화면·마이크를 모두 기록하지 않고, 쉰 시간은 기록에서 뺀다 (t0 를 그만큼 뒤로 민다)
    var pausedAt: CMTime?                   // nil = 녹화 중
    var pausedWall = Date()
    var resumedAt = CMTime.zero             // 이보다 먼저 들어온 소리는 버린다
    var micBack = false                     // 이어서 녹화할 때 마이크를 다시 켤지
    var held: CGImage?                      // 쉬는 동안의 마지막 화면 (메모리에만. 이어서 녹화할 때 아직 떠 있는 화면이라 그때부터 쓴다)
    var pauses: [[String: Any]] = []
    let pauseMaxMin = Double(ProcessInfo.processInfo.environment["SEMREC_PAUSE_MAX"] ?? "") ?? 180
    func hostNow() -> CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }
    /// 기록 속 시각(초). 쉰 시간은 세지 않는다
    func recT() -> Double { t0.map { ((pausedAt ?? hostNow()) - $0).seconds } ?? 0 }

    /// q 위에서 호출
    func setPause(_ on: Bool) {
        guard !stopping, on != (pausedAt != nil) else { printMode(); return }
        guard useTap, t0 != nil else { print("[주의] " + L("지금은 일시정지할 수 없습니다")); printMode(); return }
        if on {
            if let p = pending { save(p.img, p.sig, p.t) }    // 바뀌는 중이던 화면은 남긴다
            pausedAt = hostNow(); pausedWall = Date()
            padSilence(to: recT())
            if let m = mic { micBack = !m.paused; m.pad(to: recT()); m.hold = true; m.pause() } else { micBack = false }
            latest = nil; held = nil; level = 0
            print("\n일시정지 \(hms(recT()))")
        } else {
            if micBack, let m = mic {
                do { try m.resume() } catch { print("[주의] " + L("마이크 다시 켜기 실패: \(error.localizedDescription)")) }
            }
            let now = hostNow(), at = recT()
            // 1초는 무음으로 남긴다 (쉬기 전과 뒤의 말이 한 문장으로 붙지 않게)
            t0 = t0! + CMTime(seconds: max(0, (now - pausedAt!).seconds - 1), preferredTimescale: 1_000_000_000)
            pausedAt = nil; resumedAt = now
            if let m = mic { m.t0 = t0!; m.from = now; m.hold = false }
            pauses.append(["t": Int(at), "sec": Int(Date().timeIntervalSince(pausedWall).rounded())])
            let d = Date()
            lastSoundWall = d; lastSaveWall = d; audioSeen = d
            if lostAt != nil { lostAt = d }                   // 쉬는 동안 닫힌 창: 이제부터 다시 기다린다
            prevSig = nil; act = [Float](repeating: 0, count: act.count)
            if let i = held { held = nil; seen(i, recT()) }
            print("\n이어서 녹화 \(hms(recT()))")
        }
        reconfigure()
        printMode()
    }

    init(dir: URL, interval: Double, threshold: Double, silenceStopMin: Double, maxMin: Double, useTap: Bool, muteOutput: Bool) {
        self.useTap = useTap
        self.muteOutput = muteOutput
        self.dir = dir
        self.slidesDir = dir.appendingPathComponent("slides")
        self.threshold = threshold
        self.settle = interval + 0.7
        self.silenceStopMin = silenceStopMin
        self.maxMin = maxMin
    }

    func start(appKey: String?, interval: Double, windowID: CGWindowID? = nil) async throws {
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) }
        catch {
            fail(L("화면 기록 권한이 없습니다. 시스템 설정 > 개인정보 보호 및 보안 > '화면 및 시스템 오디오 기록'에서 이 앱(터미널에서 돌렸으면 터미널)을 켠 뒤 완전히 끄고 다시 실행해 주세요.\n(\(error.localizedDescription))"))
        }
        let fm = FileManager.default
        try fm.createDirectory(at: slidesDir, withIntermediateDirectories: true)
        let audioURL = dir.appendingPathComponent("audio.m4a")
        if fm.fileExists(atPath: audioURL.path) { fail(L("이미 녹음 파일이 있는 폴더입니다: \(dir.path)")) }
        let logURL = dir.appendingPathComponent("slides.tsv")
        fm.createFile(atPath: logURL.path, contents: nil)
        slidesLog = try FileHandle(forWritingTo: logURL)
        if !wantSlides { print("슬라이드: 찍지 않음 (대본만)") }
        if let m = materialPath { saveMaterial(m, into: dir) }
        if wantFaces {
            faces = FaceTracker(url: dir.appendingPathComponent("faces.tsv"))
            print("반응 기록: 화면 속 얼굴의 고개 각도를 숫자로만 기록 (영상·얼굴 그림은 저장 안 함)")
        }

        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else { fail(L("디스플레이를 찾지 못했습니다.")) }

        var filter: SCContentFilter?
        var apps: [SCRunningApplication] = []
        var soundKey = appKey?.lowercased()
        if let id = windowID {
            guard let w = content.windows.first(where: { $0.windowID == id }), let owner = w.owningApplication else {
                fail(L("고른 창을 찾지 못했습니다 (창이 닫혔을 수 있음). 창 목록을 새로 고친 뒤 다시 골라 주세요."))
            }
            apps = [owner]
            fixedWindowID = id
            let b = owner.bundleIdentifier.lowercased()
            let test = ProcessInfo.processInfo.environment["SEMREC_MEETING_PREFIX"]?.lowercased()
            soundKey = b.hasPrefix("us.zoom") || test.map { b.hasPrefix($0) } ?? false ? "zoom" : b.hasPrefix("com.microsoft.teams") ? "teams"
                : soundPrefixes("browser").contains(where: { b.hasPrefix($0) }) ? "browser" : ""
            // 같은 회사 보조 프로세스(소리를 내는 쪽)도 잡히게 앞 3마디만 (com.google.chrome.app.xxx → com.google.chrome)
            let base = b.split(separator: ".").prefix(3).joined(separator: ".")
            extraSoundPrefixes = [base]
        } else if let key = appKey?.lowercased() {
            // browser = 실행 중인 웹 브라우저 창 (유튜브·릴스·인스타·X 스레드 등)
            let keys = key == "browser" ? ["google chrome", "safari", "arc", "microsoft edge", "firefox", "brave", "whale", "opera", "vivaldi", "ego"] : [key]
            let test = ProcessInfo.processInfo.environment["SEMREC_MEETING_PREFIX"]
            apps = content.applications.filter { a in
                if let t = test { return a.bundleIdentifier.lowercased().hasPrefix(t.lowercased()) }
                let n = a.applicationName.lowercased(), b = a.bundleIdentifier.lowercased()
                return keys.contains { k in key == "browser" ? (n == k || n.hasPrefix(k)) : (n.contains(k) || b.contains(k)) }
            }
        }
        // 시험 중 시험용 앱을 못 찾으면 절대 화면 전체·모든 소리로 넘어가지 않는다
        if ProcessInfo.processInfo.environment["SEMREC_MEETING_PREFIX"] != nil, apps.isEmpty { fail("시험용 앱을 찾지 못해 멈춥니다") }
        targetApps = apps
        if useTap, let k = soundKey, ["zoom", "teams", "browser"].contains(k), !apps.isEmpty { meetingApp = k; picker = MeetingPicker(app: k) }
        if ProcessInfo.processInfo.environment["SEMREC_MEETING_PREFIX"] != nil { tapOverride = meetingPrefixes("zoom") }
        frameInterval = interval
        baseCapturesAudio = !useTap && apps.isEmpty
        var firstWindow: SCWindow?
        if !apps.isEmpty {
            firstWindow = pickWindow(content, current: nil)
            if let w = firstWindow {
                filter = SCContentFilter(desktopIndependentWindow: w)
                print("[알림] " + L("화면: \(apps.map { $0.applicationName }.joined(separator: ", ")) 「\(w.title ?? "?")」 창만 (창을 옮기거나 전체 화면으로 바꿔도 따라감)"))
            } else {
                if !followsMeeting { filter = SCContentFilter(display: display, including: apps, exceptingWindows: []) }
                if followsMeeting { print("[알림] " + L("회의 창을 기다리는 중 — 회의에 들어가면 자동으로 찍기 시작합니다")) }
                else { print("[알림] " + L("화면: \(apps.map { $0.applicationName }.joined(separator: ", ")) 창 (회의 창이 보이면 그 창만 찍음)")) }
            }
        } else {
            filter = SCContentFilter(display: display, excludingWindows: [])
            if let k = appKey { print("[알림] " + L("'\(k)' 앱이 실행 중이 아니라서 화면 전체 + 모든 소리를 기록합니다.")) }
            else { print("[알림] " + L("대상: 화면 전체 + 모든 소리")) }
        }

        let cfg = config(for: firstWindow?.frame.size ?? CGSize(width: display.width, height: display.height))

        if !useTap {
        writer = try AVAssetWriter(outputURL: audioURL, fileType: .m4a)
        input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32000,
        ])
        input.expectsMediaDataInRealTime = true
        writer.add(input)
        }

        if let filter {
            let s = SCStream(filter: filter, configuration: cfg, delegate: self)
            try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: q)
            if !useTap && apps.isEmpty { try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: q) }
            try await s.startCapture()
            stream = s
        }
        if !apps.isEmpty { followWindows(startWith: firstWindow) }
        tellTarget(firstWindow?.windowID)
        if useTap {
            if !apps.isEmpty, !soundAll, let key = soundKey {
                tapPrefixes = tapOverride ?? (soundPrefixes(key) + apps.map { $0.bundleIdentifier } + extraSoundPrefixes)
            }
            try startTap(audioURL)
            let who = tapPrefixes == nil ? "Mac의 모든 소리" : apps.map { $0.applicationName }.joined(separator: ", ") + " 소리만 (다른 앱 소리는 녹음 안 됨)"
            print("소리: " + who + (muteOutput ? (tapPrefixes == nil ? " · 녹화 중 스피커 무음" : " · 녹화 중 이 앱만 무음") : " · 스피커 소리 유지"))
            if tapPrefixes != nil && tapIDs.isEmpty { print(("[주의] " + L("아직 이 앱에서 소리가 나지 않습니다 — 소리가 나기 시작하면 자동으로 잡습니다"))) }
            if useMic { await startMic() }
        } else if !apps.isEmpty {
            // 앱 창만 찍더라도 소리는 Mac 전체에서 받는다 (Teams는 보조 프로세스가 소리를 냄)
            let acfg = SCStreamConfiguration()
            acfg.width = 2
            acfg.height = 2
            acfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            acfg.capturesAudio = true
            acfg.sampleRate = 16000
            acfg.channelCount = 1
            acfg.excludesCurrentProcessAudio = true
            let a = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: acfg, delegate: self)
            try a.addStreamOutput(self, type: .audio, sampleHandlerQueue: q)
            try await a.startCapture()
            audioStream = a
        }

        let timer = DispatchSource.makeTimerSource(queue: q)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [unowned self] in self.tick() }
        // 앱의 소리 막대용: 크기 숫자 하나만 0.08초마다 (바뀌었을 때만). 화면 갱신은 막대만 하므로 가볍다
        if ProcessInfo.processInfo.environment["SEMREC_MACHINE"] != nil {
            let lt = DispatchSource.makeTimerSource(queue: q)
            lt.schedule(deadline: .now() + 0.08, repeating: 0.08, leeway: .milliseconds(20))
            var last: Float = -1
            lt.setEventHandler { [unowned self] in
                guard !self.stopping else { return }
                let v = self.level < 0.001 ? 0 : self.level
                if abs(v - last) < 0.002 { return }
                last = v
                print(String(format: "LEVEL\t%.3f", v))
            }
            lt.resume()
            levelTimer = lt
        }
        timer.resume()
        self.timer = timer
    }
    var timer: DispatchSourceTimer?
    var materialPath: String?   // 강의 자료 파일 → material.txt (받아쓰기 힌트)
    var wantSlides = true   // false = 대본만 (자료가 있는 강의: 슬라이드 그림을 찍지 않음)

    // 화면 변화 감지: 96x54 흑백 지문 + 「계속 움직이는 칸」(참가자 영상 등) 가리기
    static let sigW = 96, sigH = 54
    var act = [Float](repeating: 0, count: Recorder.sigW * Recorder.sigH)
    var prevSig: [UInt8]?
    var latest: (img: CGImage, sig: [UInt8], t: Double)?
    var lastSaveWall = Date()

    // 대상 앱의 회의 창 따라가기
    var targetApps: [SCRunningApplication] = []
    var frameInterval = 2.0
    var baseCapturesAudio = false

    /// 앱에 지금 찍는 창 번호를 알린다 (앱이 그 창에 강아지를 얹는다)
    func tellTarget(_ id: CGWindowID?) {
        if let id, ProcessInfo.processInfo.environment["SEMREC_MACHINE"] != nil { print("\nTARGET\t\(id)") }
    }

    func windowScore(_ w: SCWindow, current: CGWindowID?) -> Double {
        var sc = Double(w.frame.width * w.frame.height)
        let t = (w.title ?? "").lowercased()
        if ["meeting", "ミーティング", "회의", "会議", "webinar", "ウェビナー", "共有", "share", "通話", "call"].contains(where: { t.contains($0) }) { sc *= 3 }
        if w.windowID == current { sc *= 1.3 }
        return sc
    }

    func pickWindow(_ content: SCShareableContent, current: CGWindowID?) -> SCWindow? {
        if let fid = fixedWindowID {
            // 고른 창만. 잠깐 안 보이면(최소화·다른 데스크톱) nil → 그대로 기다림
            return content.windows.first { $0.windowID == fid && $0.isOnScreen }
        }
        if followsMeeting { return pickMeeting(content, current: current) }
        let pids = Set(targetApps.map { $0.processID })
        return content.windows.filter { w in
            guard let a = w.owningApplication, pids.contains(a.processID) else { return false }
            return w.isOnScreen && w.windowLayer == 0 && w.frame.width >= 300 && w.frame.height >= 200
        }.max { windowScore($0, current: current) < windowScore($1, current: current) }
    }

    func config(for size: CGSize) -> SCStreamConfiguration {
        let cfg = SCStreamConfiguration()
        // 대본만: 화면은 거의 안 받는다 (작게, 5초에 한 장 — 창 따라가기용)
        captureSize = size
        let facesOn = faces != nil && !facesPaused && pausedAt == nil
        let tiny = !wantSlides && !facesOn
        let w = tiny ? 320 : min(1920, Int(size.width * 2))
        cfg.width = max(320, w)
        cfg.height = max(180, Int(Double(cfg.width) * Double(size.height) / Double(max(1, size.width))))
        cfg.minimumFrameInterval = CMTime(seconds: facesOn ? 0.1 : (tiny ? 5 : frameInterval), preferredTimescale: 600)
        cfg.queueDepth = facesOn ? 5 : 3
        // 창을 그림 크기에 맞춰 늘려 그린다 (기본값이면 레티나에서 창이 왼쪽 위 절반 크기로만 그려지고 나머지가 검은 여백이 됨)
        cfg.scalesToFit = true
        cfg.preservesAspectRatio = true
        cfg.showsCursor = false
        cfg.capturesAudio = baseCapturesAudio
        cfg.sampleRate = 16000
        cfg.channelCount = 1
        cfg.excludesCurrentProcessAudio = true
        return cfg
    }

    // MARK: 회의 창 따라가기 (판단은 MeetingWatch.swift)
    var meetingApp: String?                 // zoom · teams · browser
    var picker = MeetingPicker(app: "")
    var tapOverride: [String]?              // 시험용
    var lostAt: Date?                       // 찍던 창이 사라진 때 (nil = 찍는 중)
    var hadWindow = false                   // 한 번이라도 창을 찍었나 (회의 시작 전에는 자동으로 끝내지 않는다)
    var lastKind = WinKind.other            // 마지막으로 찍던 창이 회의 창이었나
    var audioSeen = Date()                  // 회의 앱이 마지막으로 소리 장치를 쓰던 때
    var moves: [[String: Any]] = []
    /// Zoom·Teams 를 골랐을 때: 회의 창만 찍고 기본 화면은 찍지 않는다
    var followsMeeting: Bool { fixedWindowID == nil && (meetingApp == "zoom" || meetingApp == "teams") }

    func info(_ w: SCWindow) -> WinInfo {
        WinInfo(id: w.windowID, title: w.title ?? "", layer: w.windowLayer, onScreen: w.isOnScreen, w: w.frame.width, h: w.frame.height)
    }
    func pickMeeting(_ content: SCShareableContent, current: CGWindowID?) -> SCWindow? {
        guard let app = meetingApp else { return nil }
        let pre = meetingPrefixes(app)
        let mine = content.windows.filter { w in w.owningApplication.map { a in pre.contains { a.bundleIdentifier.lowercased().hasPrefix($0) } } ?? false }
        // 브라우저는 다른 탭 소리와 구별할 수 없으니 이름이 확실한 창만
        let on = app != "browser" && SystemTap.audioInUse(prefixes: pre)
        guard let p = picker.pick(mine.map(info), current: current, audioOn: on) else { return nil }
        return mine.first { $0.windowID == p.id }
    }

    /// 창 목록. macOS 화면 캡처가 답하지 않을 때가 있어 6초만 기다린다 (nil → 다음 번에 다시)
    func shareable(onScreenOnly: Bool) async -> SCShareableContent? {
        await withCheckedContinuation { (k: CheckedContinuation<SCShareableContent?, Never>) in
            let once = Once()
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: onScreenOnly) { c, _ in if once.first() { k.resume(returning: c) } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 6) { if once.first() { k.resume(returning: nil) } }
        }
    }

    /// 창을 찾아 (다시) 찍기 시작
    func openStream(_ w: SCWindow) async throws {
        let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: w), configuration: config(for: w.frame.size), delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: q)
        // 8초 안에 시작되지 않으면 포기하고 다시 시도한다. 늦게라도 시작된 것은 멈춘다
        let once = Once()
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            s.startCapture { err in
                if once.first() { if let err { k.resume(throwing: err) } else { k.resume() } }
                else if err == nil { s.stopCapture { _ in } }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) { if once.first() { k.resume(throwing: TapError(msg: "timeout")) } }
        }
        let late = q.sync { () -> Bool in if stopping { return true }; stream = s; lostAt = nil; return false }
        if late { try? await s.stopCapture() }
    }

    /// 찍던 창이 사라짐 (q 위에서). 소리는 그대로 녹음하면서 새 회의 창을 기다린다
    func loseWindow() {
        guard lostAt == nil, !stopping else { return }
        lostAt = Date(); audioSeen = Date()
        stream = nil
        if let p = pending { save(p.img, p.sig, p.t) }   // 바뀌는 중이던 마지막 화면은 남긴다
        latest = nil; prevSig = nil
        if fixedWindowID != nil { fixedWindowID = nil }  // 고른 창이 회의 창이었음 → 이제부터 회의 창을 따라간다
        if machine { print("\nTARGET\t0") }
        if pausedAt == nil { print("\n[알림] " + L("회의 창이 닫혔습니다 — 소리는 계속 녹음하면서 새 회의 창(소회의실 등)을 기다립니다")) }
    }

    /// 몇 초마다 찍을 창을 다시 찾는다. 전체 화면 켜기/끄기·창 이동·소회의실 이동에도 따라간다.
    func followWindows(startWith first: SCWindow?) {
        if let w = first { hadWindow = true; lastKind = picker.kind(info(w)) }
        if first == nil && followsMeeting { lostAt = Date() }
        Task {
            var cur = first?.windowID
            var curSize = first?.frame.size ?? .zero
            while !self.stopping {
                let lost = self.q.sync { self.lostAt }
                try? await Task.sleep(nanoseconds: lost != nil ? 1_000_000_000 : (self.followsMeeting ? 3_000_000_000 : 5_000_000_000))
                let app = self.meetingApp
                let found = await self.shareable(onScreenOnly: app == nil)
                guard !self.stopping else { return }
                if let since = self.q.sync(execute: { self.lostAt }), let app {
                    // 기다리는 중: 새 회의 창이 있으면 이어서 찍고, 회의가 끝났으면 마친다
                    if let content = found, let w = self.pickMeeting(content, current: nil) {
                        do {
                            try await self.openStream(w)
                            cur = w.windowID; curSize = w.frame.size
                            self.arrived(w, app)
                        } catch { print("\n[주의] " + L("창 전환 실패: \(error.localizedDescription)")) }
                        continue
                    }
                    guard self.hadWindow else { continue }
                    if self.q.sync(execute: { self.pausedAt != nil }) { self.audioSeen = Date(); continue }   // 쉬는 시간에 회의를 나갔다 와도 끝내지 않는다
                    let pre = meetingPrefixes(app)
                    if app != "browser", SystemTap.audioInUse(prefixes: pre) { self.audioSeen = Date() }
                    let now = Date()
                    let silent = self.q.sync { now.timeIntervalSince(self.lastSoundWall) }
                    if let why = endReason(app: app, appAlive: meetingAppAlive(pre), lost: now.timeIntervalSince(since), audioOff: now.timeIntervalSince(self.audioSeen), silent: silent) {
                        self.q.async { self.note = why == "app" ? L("회의 앱이 꺼짐 → 자동 종료") : L("회의가 끝남 → 자동 종료"); self.finish() }
                        return
                    }
                    continue
                }
                guard let content = found, let s = self.stream else { continue }
                // 회의 창 이름은 들어간 뒤에 바뀌기도 한다 → 지금 창의 종류를 계속 새로 본다
                if app != nil, let c = content.windows.first(where: { $0.windowID == cur }) {
                    let k = self.picker.kind(self.info(c)); self.q.async { self.lastKind = k }
                }
                // 창은 없어졌는데 멈췄다는 신호가 오지 않은 경우
                if app != nil, let c = cur, !content.windows.contains(where: { $0.windowID == c }), self.q.sync(execute: { self.lastKind }) != .other {
                    self.q.async { if self.stream === s { self.loseWindow() } }
                    try? await s.stopCapture()
                    continue
                }
                guard let w = self.pickWindow(content, current: cur) else { continue }
                let resized = abs(w.frame.width - curSize.width) > curSize.width * 0.05 || abs(w.frame.height - curSize.height) > curSize.height * 0.05
                if w.windowID == cur && !resized { continue }
                do {
                    try await s.updateConfiguration(self.config(for: w.frame.size))
                    try await s.updateContentFilter(SCContentFilter(desktopIndependentWindow: w))
                    if w.windowID != cur { self.arrived(w, app) }
                    cur = w.windowID
                    curSize = w.frame.size
                    self.q.async { self.prevSig = nil; self.act = [Float](repeating: 0, count: self.act.count) }
                } catch {
                    if self.q.sync(execute: { self.lostAt }) == nil { print(("\n[주의] " + L("창 전환 실패: \(error.localizedDescription)"))) }
                }
            }
        }
    }

    /// 새 창을 찍기 시작했다고 알리고 기록한다
    func arrived(_ w: SCWindow, _ app: String?) {
        tellTarget(w.windowID)
        print("\n[알림] " + L("화면 대상: 「\(w.title ?? "?")」 창"))
        let k = picker.kind(info(w))
        q.async {
            if self.hadWindow { self.moves.append(["t": Int(self.recT()), "window": w.title ?? ""]) }
            self.hadWindow = true; self.lastKind = k
            self.prevSig = nil; self.act = [Float](repeating: 0, count: self.act.count)
        }
    }
    var tickN = 0

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !stopping, sb.isValid else { return }
        switch type {
        case .audio: handleAudio(sb)
        case .screen: handleFrame(sb)
        default: break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        q.async {
            guard !self.stopping, stream === self.stream || stream === self.audioStream else { return }   // 이미 갈아 끼운 예전 것
            let byUser = (error as NSError).domain == SCStreamErrorDomain && (error as NSError).code == SCStreamError.Code.userStopped.rawValue
            // 회의 창이 닫힌 것이면 끝내지 않고 기다린다. 메뉴 막대에서 직접 멈췄거나 회의 창이 아니면 그대로 끝
            if !byUser, stream === self.stream, self.meetingApp != nil, self.lastKind != .other { self.loseWindow(); return }
            self.note = L("캡처가 중단됨: \(error.localizedDescription)"); self.finish()
        }
    }

    /// 내 마이크도 녹음 (mic.m4a). 실패해도 녹화는 계속한다.
    // MARK: 녹화 중 전환 (앱이 표준입력으로 「mic on」 등을 보냄)

    /// 지금 실제 상태를 앱에 알린다
    func printMode() {
        let m = (mic != nil && !(mic?.paused ?? true)) ? 1 : 0
        let f = (faces != nil && !facesPaused) ? 1 : 0
        print("MODE\tmic=\(m)\tfaces=\(f)\tslides=\(wantSlides ? 1 : 0)\tpaused=\(pausedAt != nil ? 1 : 0)")
    }

    func reconfigure() {
        guard let s = stream else { return }
        let c = config(for: captureSize)
        Task { try? await s.updateConfiguration(c) }
    }

    func control(_ line: String) {
        let p = line.lowercased().split(separator: " ").map(String.init)
        guard p.count == 2, !stopping else { return }
        let on = p[1] == "on"
        if p[0] == "pause" { q.async { self.setPause(on) }; return }
        if q.sync(execute: { pausedAt != nil }) { q.async { self.printMode() }; return }   // 쉬는 동안에는 다른 전환을 받지 않는다
        switch p[0] {
        case "mic":
            if on {
                if let m = mic {
                    q.async { do { try m.resume(); print(L("마이크: 다시 켬")) } catch { print(("[주의] " + L("마이크 다시 켜기 실패: \(error.localizedDescription)"))) }; self.printMode() }
                } else {
                    Task { await self.startMic(); self.q.async { self.printMode() } }
                }
            } else {
                q.async { self.mic?.pause(); print("마이크: 잠깐 끔 (그 사이는 무음으로 채움)"); self.printMode() }
            }
        case "faces":
            q.async {
                if on {
                    if self.faces == nil {
                        self.faces = FaceTracker(url: self.dir.appendingPathComponent("faces.tsv"))
                        self.wantFaces = true
                    }
                    self.facesPaused = false
                    print("반응 기록: 켬 (고개 각도만 숫자로)")
                } else {
                    self.facesPaused = true
                    print("반응 기록: 끔")
                }
                self.reconfigure()
                self.printMode()
            }
        case "slides":
            q.async {
                self.wantSlides = on
                if on { self.lastSavedSig = nil; self.prevSig = nil }   // 다시 켠 순간 화면을 한 장 남김
                print(on ? "슬라이드: 다시 찍음" : "슬라이드: 찍지 않음 (대본만)")
                self.reconfigure()
                self.printMode()
            }
        default: break
        }
    }

    func startMic() async {
        guard t0 != nil else { return }
        guard await MicRecorder.requestAccess() else {
            print(("[주의] " + L("마이크 권한이 없어 내 목소리는 녹음하지 않습니다 — 시스템 설정 › 개인정보 보호 및 보안 › 마이크에서 이 앱을 켜 주세요")))
            return
        }
        guard let z = q.sync(execute: { t0 }) else { return }
        let m = MicRecorder(url: dir.appendingPathComponent("mic.m4a"), t0: z, queue: q) { [unowned self] peak in
            self.level = max(peak, self.level * 0.7)
            if peak > 0.01 { self.lastSoundWall = Date() }
        }
        do {
            try m.start()
            q.sync { mic = m; m.t0 = t0 ?? z; if pausedAt != nil { micBack = true; m.hold = true; m.pause() } }   // 켜는 사이에 일시정지한 경우
            print("마이크: 내 목소리도 녹음 (mic.m4a) — 받아쓰기에서 「나」로 표시")
        }
        catch { print(("[주의] " + L("마이크 녹음 실패: \(error.localizedDescription)"))) }
    }

    func startTap(_ url: URL) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        audioFile = file
        t0 = CMClockGetTime(CMClockGetHostTimeClock())   // 녹화 시작 = 0초 (소리가 없어도 시계는 흐름)
        if let p = tapPrefixes {
            tapIDs = SystemTap.audioProcesses(prefixes: p).map { $0.id }
            if tapIDs.isEmpty { return }                  // 아직 그 앱이 소리를 안 냄 → tick 에서 다시 찾음
        }
        let t = SystemTap()
        try t.create(mute: muteOutput, include: tapPrefixes == nil ? nil : tapIDs)
        guard let conv = AVAudioConverter(from: t.format, to: file.processingFormat) else {
            t.stop(); throw TapError(msg: L("소리 변환기를 만들지 못했습니다 (\(t.format!))"))
        }
        converter = conv
        tap = t
        try t.start(queue: q) { [unowned self] buf, host in self.handleTap(buf, host) }
    }

    /// 진단용: 프로그램을 끝내지 않고 소리 받기만 멈추고 파일을 닫는다. q 밖에서 호출.
    func stopTapOnly() {
        q.sync { stopping = true }
        tap?.stop()
        q.sync {
            tap = nil
            if let z = t0 { padSilence(to: (CMClockGetTime(CMClockGetHostTimeClock()) - z).seconds) }
            audioFile?.close()
            audioFile = nil
        }
    }

    func padSilence(to sec: Double) {
        guard let file = audioFile, sec.isFinite else { return }
        var gap = Int64(sec * 16000) - framesWritten
        guard gap > 1600 else { return }          // 0.1초 이하는 무시
        while gap > 0 {
            let n = AVAudioFrameCount(min(gap, 16000))
            guard let z = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: n) else { return }
            z.frameLength = n                      // 새 버퍼는 0으로 채워져 있음
            do { try file.write(from: z) } catch { return }
            framesWritten += Int64(n)
            gap -= Int64(n)
        }
    }

    func handleTap(_ buf: AVAudioPCMBuffer, _ host: UInt64) {
        guard !stopping, pausedAt == nil, let file = audioFile, let conv = converter else { return }
        if CMClockMakeHostTimeFromSystemUnits(host) < resumedAt { return }
        if t0 == nil { t0 = CMClockMakeHostTimeFromSystemUnits(host) }
        // 아무 앱도 소리를 내지 않으면 탭이 버퍼를 안 보낸다 → 빈 시간만큼 무음을 채워 시각을 맞춘다
        if let z = t0 { padSilence(to: (CMClockMakeHostTimeFromSystemUnits(host) - z).seconds) }
        if ProcessInfo.processInfo.environment["SEMREC_DEBUG"] != nil {
            dbgFrames += Int(buf.frameLength); dbgCalls += 1
            if dbgCalls % 50 == 1 { FileHandle.standardError.write("\n[dbg] fmt=\(buf.format) frames=\(buf.frameLength) total=\(dbgFrames) calls=\(dbgCalls) wall=\(Date().timeIntervalSince(startWall))\n".data(using: .utf8)!) }
        }
        if let ch = buf.floatChannelData {
            var peak: Float = 0
            let n = Int(buf.frameLength)
            for c in 0..<Int(buf.format.channelCount) { for i in 0..<n { peak = max(peak, abs(ch[c][i])) } }
            maxPeak = max(maxPeak, peak)
            if tapGen > 0 { postSwapPeak = max(postSwapPeak, peak) }
            level = max(peak, level * 0.7)
            if peak > 0.003 { lastSoundWall = Date() }
        }
        let cap = AVAudioFrameCount(Double(buf.frameLength) * 16000 / buf.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: cap) else { return }
        var given = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buf
        }
        if out.frameLength > 0 {
            do { try file.write(from: out); framesWritten += Int64(out.frameLength) }
            catch { note = L("오디오 기록 실패: \(error.localizedDescription)"); finish() }
        }
    }

    func handleAudio(_ sb: CMSampleBuffer) {
        let pts = sb.presentationTimeStamp
        if t0 == nil {
            guard writer.startWriting() else { fail(L("오디오 파일을 만들 수 없습니다: \(writer.error?.localizedDescription ?? "?")")) }
            writer.startSession(atSourceTime: pts)
            t0 = pts
        }
        if input.isReadyForMoreMediaData {
            if !input.append(sb), writer.status == .failed {
                note = L("오디오 기록 실패: \(writer.error?.localizedDescription ?? "?")"); finish(); return
            }
            lastAudioPTS = pts + sb.duration
        }
        // 소리 크기 (표시·무음 자동 종료용)
        var abl = AudioBufferList()
        var bb: CMBlockBuffer?
        let st = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sb, bufferListSizeNeededOut: nil, bufferListOut: &abl, bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: &bb)
        if st == noErr, let p = abl.mBuffers.mData {
            let n = Int(abl.mBuffers.mDataByteSize) / 4
            let f = p.bindMemory(to: Float32.self, capacity: n)
            var peak: Float = 0
            for i in 0..<n { peak = max(peak, abs(f[i])) }
            level = max(peak, level * 0.7)
            if peak > 0.003 { lastSoundWall = Date() }
        }
    }

    func signature(_ img: CGImage) -> [UInt8] {
        let w = Recorder.sigW, h = Recorder.sigH
        var buf = [UInt8](repeating: 0, count: w * h)
        buf.withUnsafeMutableBytes { p in
            if let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) {
                ctx.interpolationQuality = .medium
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        return buf
    }

    /// 계속 움직이는 칸(영상)은 빼고, 나머지 칸 중 바뀐 비율
    func diff(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count else { return 1 }
        var n = 0, m = 0
        for i in 0..<a.count where i >= act.count || act[i] < 0.25 {
            m += 1
            if abs(Int(a[i]) - Int(b[i])) > 12 { n += 1 }
        }
        return m < a.count / 10 ? 0 : Double(n) / Double(m)
    }

    func rawDiff(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count else { return 1 }
        var n = 0
        for i in 0..<a.count where abs(Int(a[i]) - Int(b[i])) > 12 { n += 1 }
        return Double(n) / Double(a.count)
    }

    func handleFrame(_ sb: CMSampleBuffer) {
        guard let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = arr.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pb = sb.imageBuffer else { return }
        if pausedAt != nil {                                   // 쉬는 동안: 저장하지 않고 마지막 화면만 기억
            if wantSlides { let c = CIImage(cvPixelBuffer: pb); held = ci.createCGImage(c, from: c.extent) }
            return
        }
        if let f = faces, !facesPaused, let z = t0 {
            f.submit(pb, t: max(0, (sb.presentationTimeStamp - z).seconds))
            // 슬라이드 감지는 원래 간격으로만 (매 프레임 그림을 만들면 무거움)
            if Date().timeIntervalSince(lastSlideCheck) < frameInterval * 0.9 { return }
            lastSlideCheck = Date()
        }
        if !wantSlides { return }
        let cimg = CIImage(cvPixelBuffer: pb)
        guard let img = ci.createCGImage(cimg, from: cimg.extent) else { return }
        seen(img, t0.map { max(0, (max(sb.presentationTimeStamp, resumedAt) - $0).seconds) } ?? 0)
    }

    /// 화면 한 장을 보고 슬라이드가 바뀌었는지 정한다
    func seen(_ img: CGImage, _ t: Double) {
        let sig = signature(img)
        // 완전히 검은 화면(대상 창이 없음)은 건너뜀
        if (sig.max() ?? 0) < 12 { return }
        if let p = prevSig, p.count == sig.count {
            for i in act.indices {
                let ch: Float = abs(Int(sig[i]) - Int(p[i])) > 12 ? 1 : 0
                act[i] = act[i] * 0.85 + ch * 0.15
            }
        }
        prevSig = sig
        latest = (img, sig, t)

        guard let saved = lastSavedSig else { save(img, sig, t); return }
        if diff(sig, saved) < threshold { pending = nil; return }
        let now = Date()
        if let p = pending {
            if diff(sig, p.sig) >= threshold / 2 { pendingStableSince = now }
            pending = (img, sig, p.t)       // 그림은 최신, 시각은 바뀌기 시작한 때
        } else {
            pending = (img, sig, t)
            pendingStableSince = now
            pendingFirst = now
        }
    }

    func save(_ img: CGImage, _ sig: [UInt8], _ t: Double) {
        slideCount += 1
        let s = Int(t)
        let name = String(format: "%04d_%02d%02d%02d.jpg", slideCount, s / 3600, (s % 3600) / 60, s % 60)
        let url = slidesDir.appendingPathComponent(name)
        if let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
            CGImageDestinationFinalize(d)
        }
        slidesLog.write(String(format: "%.1f\t%@\n", t, name).data(using: .utf8)!)
        lastSavedSig = sig
        lastSaveWall = Date()
        pending = nil
    }

    let machine = ProcessInfo.processInfo.environment["SEMREC_MACHINE"] != nil

    /// q 위에서 호출. 녹화 중에 스피커 소리를 끄거나 켠다.
    func setMute(_ m: Bool) {
        guard m != muteOutput else { return }
        swapTap(mute: m)
    }

    /// 탭을 새로 만들어 갈아 끼운다 (진단에서도 사용)
    func swapTap(mute m: Bool) {
        guard useTap, !stopping, audioFile != nil else { return }
        if tap == nil && tapPrefixes == nil { return }
        let include: [AudioObjectID]? = tapPrefixes == nil ? nil : tapIDs
        if let inc = include, inc.isEmpty {              // 대상 앱의 소리 프로세스가 사라짐
            muteOutput = m
            let old = tap; tap = nil; tapGen += 1
            DispatchQueue.global().async { old?.stop() }
            return
        }
        // 실행 중인 탭은 설정을 못 바꾼다 → 새 탭을 만들어 갈아 끼운다 (끊긴 순간은 무음으로 채워짐)
        DispatchQueue.global().async {
            let nt = SystemTap()
            do { try nt.create(mute: m, include: include) } catch { print(("\n[주의] " + L("소리 전환 실패: \(error.localizedDescription)"))); return }
            var old: SystemTap?
            var gen = 0
            var ok = true
            self.q.sync {
                guard !self.stopping, let file = self.audioFile,
                      let conv = AVAudioConverter(from: nt.format, to: file.processingFormat) else { ok = false; return }
                old = self.tap
                self.tap = nt
                self.converter = conv
                self.tapGen += 1
                gen = self.tapGen
                self.muteOutput = m
            }
            guard ok else { nt.stop(); return }
            old?.stop()
            do { try nt.start(queue: self.q) { [unowned self] buf, host in if gen == self.tapGen { self.handleTap(buf, host) } } }
            catch { print(("\n[주의] " + L("소리 다시 받기 실패: \(error.localizedDescription)"))) }
        }
    }

    func tick() {
        guard !stopping else { return }
        let now = Date()
        if let p = pending, now.timeIntervalSince(pendingStableSince) >= settle || now.timeIntervalSince(pendingFirst) >= 30 {
            save(p.img, p.sig, p.t)
        } else if pending == nil, now.timeIntervalSince(lastSaveWall) >= 60, let l = latest, let sv = lastSavedSig, rawDiff(l.sig, sv) > 0.25 {
            save(l.img, l.sig, l.t)     // 영상 재생처럼 화면 전체가 계속 움직일 때
        }
        tickN += 1
        if tickN % 8 == 0, useTap, let p = tapPrefixes {
            let now = SystemTap.audioProcesses(prefixes: p).map { $0.id }
            if Set(now) != Set(tapIDs) {
                tapIDs = now
                swapTap(mute: muteOutput)
            }
        }
        if tickN % 2 == 0 {
            let el = useTap && t0 != nil ? recT() : now.timeIntervalSince(startWall)
            let bars = min(10, Int((Double(level) * 40).rounded(.up)))
            let meter = String(repeating: "█", count: bars) + String(repeating: "·", count: 10 - bars)
            let size = ((try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("audio.m4a").path)[.size]) as? NSNumber)?.doubleValue ?? 0
            let warn = (t0 == nil && el > 5) ? "  ⚠︎ 소리 신호 없음" : ""
            if machine {
                print(String(format: "STAT\t%.0f\t%.3f\t%d\t%.0f\t%d", el, level, slideCount, size, muteOutput ? 1 : 0))
            } else {
            let fs = faces.map { String(format: "  얼굴 %d줄(%.0fms)", $0.rows, $0.lastCost * 1000) } ?? ""
            print(String(format: "\r\u{1B}[K● %@  소리 [%@]  슬라이드 %d장  음성 %.1fMB%@%@", hms(el), meter, slideCount, size / 1e6, fs, warn), terminator: "")
            }
            if pausedAt != nil {
                if now.timeIntervalSince(pausedWall) > pauseMaxMin * 60 { note = L("일시정지 \(Int(pauseMaxMin / 60))시간 → 자동 종료"); finish() }
            } else if silenceStopMin > 0, now.timeIntervalSince(lastSoundWall) > silenceStopMin * 60 {
                note = L("무음 \(Int(silenceStopMin))분 → 자동 종료"); finish()
            } else if maxMin > 0, el > maxMin * 60 {
                note = L("최대 시간 \(Int(maxMin))분 → 자동 종료"); finish()
            }
        }
    }

    /// q 위에서 호출
    func finish() {
        guard !stopping else { return }
        stopping = true
        timer?.cancel()
        if let p = pending { save(p.img, p.sig, p.t) }
        try? slidesLog.close()
        faces?.close()
        let dur = useTap ? Double(framesWritten) / 16000 : (t0.map { (lastAudioPTS - $0).seconds } ?? 0)
        let done: () -> Void = {
            let dur = self.useTap ? Double(self.framesWritten) / 16000 : dur
            let meta: [String: Any] = [
                "started": ISO8601DateFormatter().string(from: self.startWall),
                "duration_sec": Int(dur), "slides": self.slideCount, "note": self.note, "window_moves": self.moves, "pauses": self.pauses,
            ].merging(self.faces.map { f in ["faces": ["frames": f.frames, "rows": f.rows, "dropped_frames": f.dropped]] } ?? [:]) { a, _ in a }
            if let d = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]) {
                try? d.write(to: self.dir.appendingPathComponent("meta.json"))
            }
            if self.machine { print("\nENDED\t\(self.note)") }
            print("\n■ 녹화 끝. 길이 \(hms(dur)), 슬라이드 \(self.slideCount)장" + (self.note.isEmpty ? "" : " (\(self.note))"))
            exit(self.t0 == nil ? 2 : 0)
        }
        Task {
            try? await self.audioStream?.stopCapture()
            try? await self.stream?.stopCapture()
            self.tap?.stop()
            self.mic?.stop()
            self.q.async {
                if self.useTap {
                    self.tap = nil
                    if self.t0 != nil {
                        let end = self.recT()
                        self.padSilence(to: end)
                        self.mic?.finish(at: end)
                    }
                    self.audioFile?.close()
                    self.audioFile = nil
                    if self.t0 == nil { print(("\n[주의] " + L("소리가 한 번도 들어오지 않았습니다."))) }
                    done()
                    return
                }
                if self.t0 != nil {
                    self.input.markAsFinished()
                    self.writer.finishWriting(completionHandler: done)
                } else {
                    print(("\n[주의] " + L("소리가 한 번도 들어오지 않았습니다.")))
                    done()
                }
            }
        }
    }
}

// 받아쓰기 + 노트는 Notes.swift

/// 앱 종류 → 소리를 내는 프로세스의 번들 ID 앞부분 (보조 프로세스 포함)
func soundPrefixes(_ key: String) -> [String] {
    switch key {
    case "zoom": return ["us.zoom"]
    case "teams": return ["com.microsoft.teams"]
    case "browser": return ["com.google.chrome", "com.apple.safari", "com.apple.webkit", "company.thebrowser",
                            "com.microsoft.edgemac", "org.mozilla.firefox", "com.brave.browser", "com.naver.whale",
                            "com.operasoftware", "com.vivaldi", "com.citrolabs"]
    default: return []
    }
}

// MARK: - 자가 진단 (AI 없이 실행)

func runDoctor(outDir: URL?) async -> Never {
    let machine = ProcessInfo.processInfo.environment["SEMREC_MACHINE"] != nil
    var fails = 0, warns = 0
    func report(_ id: String, _ name: String, _ st: String, _ msg: String) {
        if st == "FAIL" { fails += 1 } else if st == "WARN" { warns += 1 }
        if machine { print("DIAG\t\(id)\t\(st)\t\(name)\t\(msg)") }
        else {
            let icon = ["OK": "✅", "WARN": "⚠️", "FAIL": "❌", "INFO": "ℹ️", "RUN": "…"][st] ?? "·"
            print("\(icon) \(name)" + (msg.isEmpty ? "" : ": \(msg)"))
        }
    }
    func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    // 1. macOS
    let v = ProcessInfo.processInfo.operatingSystemVersion
    let vs = "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    #if arch(arm64)
    let arch = "Apple Silicon"
    #else
    let arch = "Intel"
    #endif
    if v.majorVersion >= 26 { report("os", "macOS", "OK", "\(vs) (\(arch))") }
    else { report("os", "macOS", "FAIL", L("\(vs) — macOS 26 이상이 필요합니다")) }

    // 2. 화면 기록 권한
    report("screen", L("화면 기록 권한"), "RUN", "")
    do {
        let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let names = c.applications.map { $0.applicationName.lowercased() + " " + $0.bundleIdentifier.lowercased() }
        let running = [("Zoom", "zoom"), ("Teams", "teams")].filter { k in names.contains { $0.contains(k.1) } }.map { $0.0 }
        report("screen", L("화면 기록 권한"), "OK", L("허용됨") + (running.isEmpty ? "" : L(" · 실행 중: ") + running.joined(separator: ", ")))
    } catch {
        report("screen", L("화면 기록 권한"), "FAIL", L("허용 안 됨 — 시스템 설정 › 개인정보 보호 및 보안 › 화면 및 시스템 오디오 기록에서 이 앱(터미널이면 터미널)을 켠 뒤 앱을 완전히 끄고 다시 실행"))
    }

    // 마이크 권한 (면접·면담용 「내 마이크도 녹음」을 쓸 때만 필요)
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: report("mic", L("마이크 권한"), "OK", L("허용됨 (「내 마이크도 녹음」 사용 가능)"))
    case .notDetermined: report("mic", L("마이크 권한"), "INFO", L("아직 묻지 않음 — 「내 마이크도 녹음」을 처음 켤 때 물어봅니다"))
    default: report("mic", L("마이크 권한"), "WARN", L("허용 안 됨 — 「내 마이크도 녹음」을 쓰려면 시스템 설정 › 개인정보 보호 및 보안 › 마이크에서 이 앱을 켜세요"))
    }

    // 3. 저장 폴더
    if let out = outDir {
        do {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let free = (try? out.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? nil
            let gb = Double(free ?? 0) / 1e9
            if !FileManager.default.isWritableFile(atPath: out.path) { report("folder", L("저장 폴더"), "FAIL", L("쓸 수 없음: \(out.path)")) }
            else if gb > 0 && gb < 1 { report("folder", L("저장 폴더"), "WARN", String(format: LF("남은 공간 %.1fGB — 1시간 녹화에 약 25MB 필요"), gb)) }
            else { report("folder", L("저장 폴더"), "OK", String(format: LF("%@ (남은 공간 %.0fGB)"), out.path, gb)) }
        } catch { report("folder", L("저장 폴더"), "FAIL", L("만들 수 없음: \(error.localizedDescription)")) }
    }

    // 4. 소리 받기 (시험 음성은 무음 모드로 내보내므로 스피커로 들리지 않아야 정상)
    report("audio", L("소리 받기"), "RUN", "")
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("semrec-doctor-\(Int(Date().timeIntervalSince1970))")
    try? FileManager.default.createDirectory(at: tmp.appendingPathComponent("slides"), withIntermediateDirectories: true)
    // 일본어 목소리가 있으면 일본어, 없으면 영어로 시험
    var voice: String?
    if let out = try? runCapture("/usr/bin/say", ["-v", "?"]) {
        let lines = out.split(separator: "\n").map(String.init)
        let ja = lines.filter { $0.contains("ja_JP") }
        let pick = ja.first { $0.hasPrefix("Kyoko") } ?? ja.first
        if let l = pick, let r = l.range(of: #"\s{2,}ja_JP"#, options: .regularExpression) { voice = String(l[..<r.lowerBound]).trimmingCharacters(in: .whitespaces) }
    }
    let (text, lang, keyword) = voice != nil
        ? ("本日は会社説明会にご参加いただきありがとうございます。まず事業内容についてご説明します。", "ja-JP", "説明")
        : ("Thank you for joining our company information session today. Let me explain our business.", "en-US", "information")

    let rec = Recorder(dir: tmp, interval: 2, threshold: 0.03, silenceStopMin: 0, maxMin: 0, useTap: true, muteOutput: true)
    var tapOK = true
    do { try rec.q.sync { try rec.startTap(tmp.appendingPathComponent("audio.m4a")) } }
    catch { tapOK = false; report("audio", L("소리 받기"), "FAIL", L("시작 실패: \(error.localizedDescription)")) }
    if tapOK {
        let wallStart = Date()
        await sleep(1.0)
        let sp = Process()
        sp.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        sp.arguments = (voice.map { ["-v", $0] } ?? []) + [text]
        try? sp.run()
        await sleep(2.0)
        rec.swapTap(mute: true)                       // 녹음 중 전환 시험
        var waited = 0.0
        while sp.isRunning && waited < 25 { await sleep(0.2); waited += 0.2 }
        await sleep(2.5)                              // 끝부분 무음 (시각 맞춤 시험)
        rec.stopTapOnly()
        let wall = Date().timeIntervalSince(wallStart)
        let dur = Double(rec.framesWritten) / 16000
        let peak = rec.maxPeak, post = rec.postSwapPeak
        if peak > 0.01 { report("audio", L("소리 받기"), "OK", String(format: LF("시험 음성을 받았습니다 (최대 음량 %.2f)"), peak)) }
        else { report("audio", L("소리 받기"), "FAIL", L("시험 음성이 녹음되지 않았습니다 — 「화면 및 시스템 오디오 기록」 권한을 확인하세요")) }
        if abs(dur - wall) / max(wall, 1) < 0.1 { report("timing", L("녹음 시각"), "OK", String(format: LF("녹음 %.1f초 / 실제 %.1f초"), dur, wall)) }
        else { report("timing", L("녹음 시각"), "FAIL", String(format: LF("녹음 %.1f초 / 실제 %.1f초 — 대본과 슬라이드 시각이 어긋날 수 있음"), dur, wall)) }
        if peak > 0.01 {
            if post > 0.01 { report("switch", L("녹음 중 소리 켜기/끄기"), "OK", L("전환해도 녹음이 이어집니다")) }
            else { report("switch", L("녹음 중 소리 켜기/끄기"), "WARN", L("전환한 뒤 소리가 안 들어옴 — 녹음 중에는 전환하지 마세요")) }
        }
        report("mute", L("스피커 무음"), "INFO", L("방금 시험 음성이 스피커로 들렸다면 무음 기능이 이 Mac에서 안 되는 것입니다 (들리지 않았으면 정상)"))

        // 5. 받아쓰기
        if v.majorVersion >= 26 && peak > 0.01 {
            report("speech", L("받아쓰기"), "RUN", "")
            do {
                try await makeNotes(dir: tmp, lang: lang, title: "진단")
                let t = (try? String(contentsOf: tmp.appendingPathComponent("transcript.txt"), encoding: .utf8)) ?? ""
                let body = t.replacingOccurrences(of: #"\[\d\d:\d\d:\d\d\] "#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
                if body.contains(keyword) { report("speech", L("받아쓰기 (\(lang))"), "OK", "「\(body.prefix(40))」") }
                else if !body.isEmpty { report("speech", L("받아쓰기 (\(lang))"), "WARN", L("받아쓰기는 되지만 내용이 다름: 「\(body.prefix(40))」")) }
                else { report("speech", L("받아쓰기 (\(lang))"), "FAIL", L("아무 글자도 나오지 않았습니다")) }
            } catch { report("speech", L("받아쓰기"), "FAIL", error.localizedDescription) }
        }
    }

    let summary = fails > 0 ? L("문제 \(fails)개") : (warns > 0 ? L("주의 \(warns)개") : L("모두 정상"))
    if machine { print("DONE\t\(fails)\t\(warns)\t\(summary)") } else { print(("\n" + L("진단 결과: \(summary)"))) }
    exit(fails > 0 ? 1 : 0)
}

func runCapture(_ path: String, _ args: [String]) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    try p.run()
    let d = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(data: d, encoding: .utf8) ?? ""
}

// MARK: - main

let args = Args()
guard !args.cmd.isEmpty else {
    print("사용법:\n  semrec rec <폴더> [--app zoom|teams|browser | --display] [--interval 2] [--silence-stop 20] [--max-minutes 300]\n  semrec notes <폴더> [--lang ja-JP] [--title 제목] [--company 회사] [--words 고유명사1,고유명사2]\n  semrec doctor [저장폴더]   ← 자가 진단 (권한·소리·시각·받아쓰기)\n\n  rec 옵션: --keep-sound (스피커로도 들으며 녹음)  --sound all (앱을 골라도 Mac 전체 소리)  --mic (내 마이크도 녹음: 면접·면담)  --reactions (참가자 고개 움직임 기록)  --window <창번호> (semrec windows - 로 본 창만)  --no-slides (대본만: 슬라이드를 찍지 않음)  --material <PDF·pptx·docx·txt> (강의 자료 글자를 받아쓰기 힌트로)  --audio sck (예전 방식)\n  semrec file <출력폴더> --src <음성파일> [--lang ja-JP] ← 음성 메모·mp3 등 파일을 대본으로 (원본은 복사 안 함)\n  semrec reactions <폴더>   ← 반응 기록 요약 + 그래프(faces.svg)\n  semrec crop <폴더> [--dry] ← 슬라이드 그림에서 슬라이드만 잘라내기 (받아쓰기 때 자동)\n  semrec dedupe <폴더>      ← 중복 슬라이드 목록만 보기 (정리는 받아쓰기 때 자동, 끄기: notes --keep-all-slides)\n  semrec pdf <폴더>         ← 이미 있는 기록에서 보기용 회의록 PDF 만들기\n  semrec sounds <폴더>      ← 녹음에서 웃음·박수 찾기 (sounds.jsonl)")
    exit(64)
}
let dirURL = URL(fileURLWithPath: args.dir)

switch args.cmd {
case "rec":
    _ = NSApplication.shared
    let activity = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiated, .idleSystemSleepDisabled, .idleDisplaySleepDisabled], reason: "seminar recording")
    _ = activity
    let interval = max(0.5, args.num("interval", 2))
    let rec = Recorder(dir: dirURL, interval: interval, threshold: args.num("threshold", 0.02),
                       silenceStopMin: args.num("silence-stop", 20), maxMin: args.num("max-minutes", 300),
                       useTap: args.opts["audio"] != "sck", muteOutput: args.opts["keep-sound"] == nil)
    rec.soundAll = args.opts["sound"] == "all"
    rec.useMic = args.opts["mic"] != nil
    rec.wantFaces = args.opts["reactions"] != nil
    rec.wantSlides = args.opts["no-slides"] == nil
    rec.materialPath = args.opts["material"]
    signal(SIGINT, SIG_IGN); signal(SIGTERM, SIG_IGN)
    var sources: [DispatchSourceSignal] = []
    for sig in [SIGINT, SIGTERM] {
        let s = DispatchSource.makeSignalSource(signal: sig, queue: rec.q)
        s.setEventHandler { rec.finish() }
        s.resume()
        sources.append(s)
    }
    // SIGUSR1 = 스피커 끄기, SIGUSR2 = 스피커 켜기 (앱에서 녹화 중에 전환)
    signal(SIGUSR1, SIG_IGN); signal(SIGUSR2, SIG_IGN)
    for (sig, m) in [(SIGUSR1, true), (SIGUSR2, false)] {
        let s = DispatchSource.makeSignalSource(signal: sig, queue: rec.q)
        s.setEventHandler { rec.setMute(m) }
        s.resume()
        sources.append(s)
    }
    Task {
        do {
            try await rec.start(appKey: args.opts["display"] != nil ? nil : (args.opts["app"] ?? "zoom"), interval: interval,
                                windowID: args.opts["window"].flatMap { CGWindowID($0) })
            print("녹화 중 — 끝내려면 Enter 또는 Ctrl+C")
            rec.printMode()
            if isatty(0) != 0 {
                Thread.detachNewThread { _ = readLine(); rec.q.async { rec.finish() } }
            } else if ProcessInfo.processInfo.environment["SEMREC_MACHINE"] != nil {
                // 앱이 보내는 전환 명령: mic on|off, faces on|off, slides on|off, pause on|off
                Thread.detachNewThread { while let l = readLine() { rec.control(l.trimmingCharacters(in: .whitespaces)) } }
            }
        } catch { fail(L("녹화를 시작하지 못했습니다: \(error.localizedDescription)")) }
    }
    dispatchMain()
case "soundtest":
    // semrec soundtest <폴더> [--keep-sound] : 화면 없이 10초 소리만 녹음해 탭이 되는지 확인
    let rec = Recorder(dir: dirURL, interval: 2, threshold: 0.03, silenceStopMin: 0, maxMin: args.num("max-minutes", 10.0 / 60),
                       useTap: true, muteOutput: args.opts["keep-sound"] == nil)
    do {
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rec.slidesDir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: dirURL.appendingPathComponent("slides.tsv").path, contents: nil)
        rec.slidesLog = try FileHandle(forWritingTo: dirURL.appendingPathComponent("slides.tsv"))
        if let pre = ProcessInfo.processInfo.environment["SEMREC_TAP_PREFIX"] { rec.tapPrefixes = pre.split(separator: ",").map(String.init) }
        if ProcessInfo.processInfo.environment["SEMREC_LIST_AUDIO"] != nil {
            for p in SystemTap.audioProcesses(prefixes: [""]) { print("audio-process", p.id, p.bundle) }
        }
        try rec.q.sync { try rec.startTap(dirURL.appendingPathComponent("audio.m4a")) }
    } catch { fail(L("소리 시험 실패: \(error.localizedDescription)")) }
    print("소리 시험 중 (\(Int(args.num("max-minutes", 10.0 / 60) * 60))초) — Mac에서 소리를 내 보세요")
    signal(SIGUSR1, SIG_IGN); signal(SIGUSR2, SIG_IGN)
    var usr: [DispatchSourceSignal] = []
    for (sig, m) in [(SIGUSR1, true), (SIGUSR2, false)] {
        let s = DispatchSource.makeSignalSource(signal: sig, queue: rec.q)
        s.setEventHandler { rec.setMute(m) }
        s.resume()
        usr.append(s)
    }
    let tm = DispatchSource.makeTimerSource(queue: rec.q)
    tm.schedule(deadline: .now() + 0.5, repeating: 0.5)
    tm.setEventHandler { rec.tick() }
    tm.resume()
    dispatchMain()
case "followtest":
    runFollowTest()
case "reactions":
    runReactions(dir: dirURL)
case "croptest":
    runCropTest(Array(CommandLine.arguments.dropFirst(2)))
case "crop":
    cropSlides(dir: dirURL, dry: args.opts["dry"] != nil)
case "dedupe":
    runDedupeDry(dir: dirURL)
case "sounds":
    runSounds(dir: dirURL)
case "facetest":
    runFaceTest(Array(CommandLine.arguments.dropFirst(2)))
case "doctor":
    Task { await runDoctor(outDir: args.dir == "-" ? nil : dirURL) }
    dispatchMain()
case "windows":
    // 앱의 「창 고르기」 목록: WIN <id> <앱> <가로x세로> <제목>
    Task {
        do {
            let c = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let me = ProcessInfo.processInfo.processIdentifier
            let ws = c.windows.filter { w in
                guard let a = w.owningApplication else { return false }
                return w.isOnScreen && w.windowLayer == 0 && w.frame.width >= 300 && w.frame.height >= 200
                    && a.processID != me && a.bundleIdentifier != "local.semrec.app"
            }.sorted { ($0.owningApplication?.applicationName ?? "", $0.title ?? "") < ($1.owningApplication?.applicationName ?? "", $1.title ?? "") }
            for w in ws {
                let t = (w.title ?? "").replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
                print("WIN\t\(w.windowID)\t\(w.owningApplication?.applicationName ?? "?")\t\(Int(w.frame.width))x\(Int(w.frame.height))\t\(t)")
            }
            exit(0)
        } catch { fail(L("화면 기록 권한이 없어 창 목록을 읽지 못했습니다: \(error.localizedDescription)")) }
    }
    dispatchMain()
case "pdf":
    // 이미 있는 기록에서 회의록 PDF만 만든다 (받아쓰기는 다시 하지 않음)
    do { print(try makeReport(dir: dirURL).path) } catch { fail(L("회의록 PDF를 만들지 못했습니다: \(error.localizedDescription)")) }
case "file":
    Task {
        do { try await runFileTranscribe(dir: dirURL, args: args); exit(0) }
        catch { fail(L("받아쓰기 실패: \(error.localizedDescription)")) }
    }
    dispatchMain()
case "notes":
    Task {
        do {
            if let m = args.opts["material"] { saveMaterial(m, into: dirURL) }
            let words = (args.opts["words"] ?? "").split(whereSeparator: { ",、，\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }
            try await makeNotes(dir: dirURL, lang: args.opts["lang"] ?? "ja-JP", title: args.opts["title"], company: args.opts["company"], words: words, keepAllSlides: args.opts["keep-all-slides"] != nil)
            finishReport(dirURL)
            exit(0)
        }
        catch { fail(L("받아쓰기 실패: \(error.localizedDescription)")) }
    }
    dispatchMain()
default:
    fail("알 수 없는 명령: \(args.cmd)")
}
