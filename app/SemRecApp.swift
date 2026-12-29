// 세미나 기록 — semrec 컨트롤러 앱
// 녹화 시작/일시정지/종료, 녹화 중 소리 켜기/끄기, 끝나면 받아쓰기, 자가 진단.
// 실제 녹화는 앱 안에 든 semrec 프로그램이 한다. 이 앱은 파일을 지우거나 옮기지 않는다.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum Phase { case idle, starting, recording, stopping, transcribing, done, failed }

struct WinItem: Identifiable, Hashable {
    let id: String      // 창 번호
    let app: String
    let size: String
    let title: String
    var label: String { "\(app) — " + (title.isEmpty ? L("(제목 없음)") : String(title.prefix(40))) + " · \(size)" }
}

struct DiagRow: Identifiable {
    let id: String
    var name: String
    var status: String   // OK WARN FAIL INFO RUN
    var msg: String
}

/// 기록 폴더 안의 뒤쪽 자료 폴더 이름 (엔진 Report.swift 와 같아야 함)
let resourcesName = "resources"

/// 녹화가 끝난 뒤 뒤에서 도는 정리(슬라이드 정리·받아쓰기) 한 건
@MainActor
final class Job: ObservableObject, Identifiable {
    enum State { case waiting, running, done, failed }
    let id = UUID()
    let folder: URL          // 사람이 여는 기록 폴더 (회의록 PDF)
    var work: URL { folder.appendingPathComponent(resourcesName) }   // 엔진이 쓰는 자료 폴더
    /// 가장 새 회의록 PDF. 없으면 노트
    var report: URL {
        let f = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        func made(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast }
        return f.filter { $0.pathExtension == "pdf" }.max { made($0) < made($1) } ?? work.appendingPathComponent("notes.md")
    }
    let title: String, lang: String, company: String, words: String
    var src: URL?            // 음성 파일 받아쓰기일 때 원본 (복사하지 않음)
    var tempSrc = false      // 끌어다 놓기로 받은 임시 사본이면 끝난 뒤 지움
    @Published var state: State = .waiting
    @Published var progress: Double = 0
    @Published var message = L("차례 기다리는 중")
    @Published var quality = ""
    @Published var qualityNote = ""
    @Published var checkSummary = ""
    @Published var step = 0  // 1 슬라이드 정리 · 2 받아쓰기 · 3 회의록
    var ended = ""           // 저절로 끝난 까닭 (직접 끝냈으면 빈 글)
    var proc: Process?
    init(folder: URL, title: String, lang: String, company: String, words: String) {
        self.folder = folder; self.title = title; self.lang = lang; self.company = company; self.words = words
    }
}

/// 지금 화면 언어 (ko/ja/en). 바꾸면 앱을 다시 열지 않고 바로 바뀐다. 엔진에도 이 값을 넘긴다
final class LangStore: ObservableObject {
    static let shared = LangStore()
    @Published private(set) var code: String
    private(set) var bundle: Bundle
    private init() {
        let l = Bundle.main.preferredLocalizations.first ?? "ko"
        code = l; bundle = Self.load(l)
    }
    private static func load(_ l: String) -> Bundle { Bundle.main.url(forResource: l, withExtension: "lproj").flatMap { Bundle(url: $0) } ?? .main }
    func set(_ l: String) {
        UserDefaults.standard.set([l], forKey: "AppleLanguages")   // 시스템 메뉴는 다음에 열 때부터 이 언어
        bundle = Self.load(l); code = l
    }
}
func L(_ s: String.LocalizationValue) -> String { String(localized: s, bundle: LangStore.shared.bundle) }
func LF(_ key: String) -> String { LangStore.shared.bundle.localizedString(forKey: key, value: key, table: nil) }
var uiLang: String { LangStore.shared.code }

/// 소리 크기만 따로 — 자주 바뀌어도 이 값을 보는 막대만 다시 그려진다
@MainActor final class LevelMeter: ObservableObject { @Published var v: Double = 0 }

struct LevelBar: View {
    @AppStorage(UI.key) var look = "warm"
    @ObservedObject var meter: LevelMeter
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(UI.warm ? UI.line : Color.white.opacity(0.08))
                Capsule().fill(UI.wave).frame(width: g.size.width * min(1, pow(meter.v * 3, 0.6)))
                    .animation(.linear(duration: 0.1), value: meter.v)
            }
        }
    }
}

@MainActor
final class Controller: ObservableObject {
    let meter = LevelMeter()
    init() { signal(SIGPIPE, SIG_IGN); _ = outDir }   // 엔진이 먼저 끝난 뒤 전환 명령을 써도 앱이 꺼지지 않게
    @Published var phase: Phase = .idle
    @Published var elapsed: Double = 0
    @Published var level: Double = 0
    @Published var slides = 0
    @Published var bytes: Double = 0
    @Published var muted = false
    @Published var message = ""
    @Published var progress: Double = 0
    @Published var folder: URL?
    @Published var quality = ""        // ok / warn / fail
    @Published var qualityNote = ""
    @Published var checkSummary = ""

    @Published var scriptOnly = false   // 지금 녹화가 대본만인지 (화면 표시용)
    @Published var jobs: [Job] = []
    // 녹화 중 실제로 켜져 있는 것 (엔진의 MODE 줄로 확인)
    @Published var liveMic = false
    @Published var liveFaces = false
    @Published var liveSlides = true
    @Published var livePending: Set<String> = []   // 바꾸는 중
    /// 일시정지 (phase 는 .recording 그대로). 그동안 강아지는 창을 문 채 잔다
    @Published var paused = false { didSet { DogBite.shared.nap = paused } }
    @Published var pausedSince = Date()
    private var endNote = ""

    func setPause(_ on: Bool) {
        guard phase == .recording, on != paused, !livePending.contains("pause") else { return }
        setLive("pause", on)
    }
    private var ctl: FileHandle?
    private(set) var biteWindow: CGWindowID = 0   // 지금 찍는 창 (강아지가 무는 창). 0 = 없음

    /// 녹화 중 켜기·끄기 (mic / faces / slides)
    func setLive(_ kind: String, _ on: Bool) {
        guard phase == .recording, let h = ctl else { return }
        livePending.insert(kind)
        try? h.write(contentsOf: Data("\(kind) \(on ? "on" : "off")\n".utf8))
    }
    @Published var windows: [WinItem] = []
    @Published var windowsLoading = false

    /// 지금 화면에 보이는 창 목록 (녹화 엔진에게 물어봄)
    func loadWindows() {
        guard !windowsLoading else { return }
        windowsLoading = true
        var found: [WinItem] = []
        _ = launch(["windows", "-"], onLine: { l in
            let p = l.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if p.count >= 5, p[0] == "WIN" { found.append(WinItem(id: p[1], app: p[2], size: p[3], title: p[4])) }
        }) { [weak self] _ in
            self?.windows = found
            self?.windowsLoading = false
        }
    }    // 정리 대기·진행·완료 목록 (새 것이 위)

    @Published var showDiag = false
    @Published var diagRunning = false
    @Published var diagRows: [DiagRow] = []
    @Published var diagSummary = ""

    private var proc: Process?
    private var diagProc: Process?
    private var buf = ""
    private var diagBuf = ""
    private var lang = "ja-JP"
    private var title = ""
    private var company = ""
    private var words = ""

    var busy: Bool { [.starting, .recording, .stopping].contains(phase) }
    var jobsRunning: Bool { jobs.contains { $0.state == .running || $0.state == .waiting } }

    var bin: String {
        Bundle.main.path(forResource: "semrec", ofType: nil) ?? "semrec"
    }

    var outDir: URL {
        let s = UserDefaults.standard.string(forKey: "outDir") ?? ""
        if !s.isEmpty { return URL(fileURLWithPath: (s as NSString).expandingTildeInPath) }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let old = docs.appendingPathComponent("세미나기록")
        let u = FileManager.default.fileExists(atPath: old.path) ? old : docs.appendingPathComponent(L("세미나기록"))
        // 처음 정한 곳을 기억해 두어, 화면 언어를 바꿔도 폴더가 갈라지지 않게 한다
        // (처음 안내에서 언어를 고르기 전에는 정하지 않는다)
        if UserDefaults.standard.bool(forKey: "welcomeDone") { UserDefaults.standard.set(u.path, forKey: "outDir") }
        return u
    }

    func start(name: String, target: String, mute: Bool, lang: String, company: String = "", words: String = "", mic: Bool = false, reactions: Bool = false, scriptOnly: Bool = false, material: String = "", windowID: String = "") {
        guard !busy else { return }
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmm"
        var safe = name.trimmingCharacters(in: .whitespacesAndNewlines)
        for c in ["/", ":", " ", "\\"] { safe = safe.replacingOccurrences(of: c, with: "_") }
        let stem = f.string(from: Date()) + "_" + (safe.isEmpty ? L("세미나") : safe)
        var dir = outDir.appendingPathComponent(stem)
        var n = 2
        while FileManager.default.fileExists(atPath: dir.path) {
            dir = outDir.appendingPathComponent("\(stem)_\(n)"); n += 1
        }
        do { try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true) }
        catch { fail(L("저장 폴더를 만들 수 없습니다: \(error.localizedDescription)")); return }

        folder = dir
        self.lang = lang
        self.company = company.trimmingCharacters(in: .whitespaces)
        self.words = words
        quality = ""; qualityNote = ""; checkSummary = ""
        title = safe.isEmpty ? L("세미나") : name
        var args = ["rec", dir.appendingPathComponent(resourcesName).path]   // 녹음·그림·대본은 뒤쪽 자료 폴더로, 앞에는 회의록 PDF만
        switch target {
        case "teams": args += ["--app", "teams"]
        case "zoom": args += ["--app", "zoom"]
        case "browser": args += ["--app", "browser"]
        case "window" where !windowID.isEmpty: args += ["--window", windowID]
        default: args += ["--display"]
        }
        if !mute { args.append("--keep-sound") }
        if mic { args.append("--mic") }
        if reactions { args.append("--reactions") }
        if scriptOnly { args.append("--no-slides") }
        args += ["--silence-stop", String(UserDefaults.standard.object(forKey: "silenceStop") as? Int ?? 20)]
        if !material.isEmpty { args += ["--material", material] }
        self.scriptOnly = scriptOnly
        muted = mute
        elapsed = 0; level = 0; meter.v = 0; slides = 0; bytes = 0; message = ""; progress = 0
        phase = .starting
        paused = false; endNote = ""
        liveMic = mic; liveFaces = reactions; liveSlides = !scriptOnly; livePending = []
        let inPipe = Pipe()
        ctl = inPipe.fileHandleForWriting
        proc = launch(args, input: inPipe, onLine: { [weak self] in self?.handle($0) }) { [weak self] code in
            guard let self else { return }
            try? self.ctl?.close(); self.ctl = nil
            self.biteWindow = 0; self.paused = false; DogBite.shared.release()
            if code == 0 { self.enqueue() }
            else if self.phase != .failed {
                self.fail(self.message.isEmpty ? L("녹화가 정상적으로 끝나지 않았습니다 (코드 \(code)). 진단을 돌려 보세요.") : self.message)
            }
        }
    }

    func stop() {
        guard phase == .recording || phase == .starting, let p = proc else { return }
        phase = .stopping
        paused = false; biteWindow = 0; DogBite.shared.release()
        p.interrupt()
    }

    func setMute(_ m: Bool) {
        guard phase == .recording, let p = proc else { muted = m; return }
        kill(p.processIdentifier, m ? SIGUSR1 : SIGUSR2)
        muted = m
    }

    /// 방금 끝난 녹화를 정리 목록에 넣고, 화면은 바로 다음 녹화를 할 수 있게 되돌린다
    private func enqueue() {
        guard let d = folder else { return }
        let j = Job(folder: d, title: title, lang: lang, company: company, words: words)
        j.ended = endNote
        jobs.insert(j, at: 0)
        phase = .idle
        message = UI.warm ? "" : L("녹화는 끝났어요. 회의록을 만드는 동안 새로 녹화해도 됩니다.")
        // 끝난 것은 최근 6개만 남긴다 (목록에서만 빼고 파일은 그대로)
        let finished = jobs.filter { $0.state == .done || $0.state == .failed }
        if finished.count > 6 { let drop = Set(finished.dropFirst(6).map(\.id)); jobs.removeAll { drop.contains($0.id) } }
        runNextJob()
    }

    /// 한 번에 하나씩, 오래된 것부터
    private func runNextJob() {
        // Job의 상태만 바뀌면 이 화면은 모른다. 정리의 시작·끝마다 여기를 지나므로 제목과 상태 표시를 다시 그리게 한다
        defer {
            if !jobsRunning, message == L("녹화는 끝났어요. 회의록을 만드는 동안 새로 녹화해도 됩니다.") { message = "" }
            objectWillChange.send()
        }
        guard !jobs.contains(where: { $0.state == .running }), let j = jobs.last(where: { $0.state == .waiting }) else { return }
        j.state = .running
        j.message = L("정리 시작…")
        var a = j.src.map { ["file", j.work.path, "--src", $0.path, "--lang", j.lang, "--title", j.title] }
            ?? ["notes", j.work.path, "--lang", j.lang, "--title", j.title]
        if !j.company.isEmpty { a += ["--company", j.company] }
        if !j.words.trimmingCharacters(in: .whitespaces).isEmpty { a += ["--words", j.words] }
        j.proc = launch(a, background: true, onLine: { [weak j] l in j.map { Controller.handleJob($0, l) } }) { [weak self, weak j] code in
            guard let self, let j else { return }
            j.proc = nil
            // 끌어다 놓기 때 앱이 만든 임시 사본만 지운다 (임시 폴더 안인지 확인)
            if j.tempSrc, let u = j.src, u.path.hasPrefix(Controller.dropDir.path) { try? FileManager.default.removeItem(at: u) }
            if code == 0 { j.state = .done; j.progress = 1; j.message = "" }
            else { j.state = .failed; j.message = L("받아쓰기에 실패했습니다. 녹음 파일(audio.m4a)은 폴더 안 resources에 남아 있습니다.") }
            self.runNextJob()
        }
        if j.proc == nil { j.state = .failed; j.message = L("실행 실패"); runNextJob() }
    }

    private static func handleJob(_ j: Job, _ line: String) {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return }
        if t.hasPrefix("QUALITY\t") {
            let p = t.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            j.quality = p.count > 1 ? p[1] : ""
            j.qualityNote = p.count > 2 ? p[2] : ""
            return
        }
        if t.hasPrefix("CHECK\t") { j.checkSummary = String(t.dropFirst(6)); return }
        if t.hasPrefix("PHASE\t") {
            switch t.dropFirst(6) {
            case "crop", "ocr": j.step = 1
            case "lang", "asr": j.step = 2
            case "pdf", "react": j.step = 3
            default: break
            }
            switch t.dropFirst(6) {
            case "crop": j.message = L("슬라이드 정리 중…")
            case "ocr": j.message = L("슬라이드 글자 읽는 중…")
            case "lang": j.message = L("받아쓰기 언어 자료 내려받는 중… (처음 한 번만)")
            case "asr": j.message = L("받아쓰기 중…"); j.progress = 0
            case "pdf": j.message = L("회의록 만드는 중…")
            case "react": j.message = L("반응 정리 중…")
            default: break
            }
            return
        }
        if let r = t.range(of: #"(\d\d):(\d\d):(\d\d) / (\d\d):(\d\d):(\d\d)"#, options: .regularExpression) {
            let nums = t[r].split(whereSeparator: { !$0.isNumber }).compactMap { Double($0) }
            if nums.count == 6 {
                let a = nums[0] * 3600 + nums[1] * 60 + nums[2], b = nums[3] * 3600 + nums[4] * 60 + nums[5]
                if b > 0 { j.progress = min(1, a / b) }
            }
        }
    }

    static let dropDir = FileManager.default.temporaryDirectory.appendingPathComponent("semrec_drop")

    /// 음성 파일들을 받아쓰기 목록에 넣는다. 결과는 기록 폴더/날짜_메모_파일이름/ 에 대본만.
    func addFiles(_ urls: [URL], lang: String, temp: Bool = false) {
        let fm = FileManager.default
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd_HHmm"
        for u in urls {
            let date = (try? fm.attributesOfItem(atPath: u.path)[.creationDate] as? Date) ?? Date()
            let base = u.deletingPathExtension().lastPathComponent
            let safe = String(base.map { "/:\\?*\"<>|".contains($0) ? "_" : $0 }.prefix(40))
            var dir = outDir.appendingPathComponent(L("\(f.string(from: date))_메모_\(safe)"))
            var n = 2
            while fm.fileExists(atPath: dir.path) { dir = outDir.appendingPathComponent(L("\(f.string(from: date))_메모_\(safe)_\(n)")); n += 1 }
            let j = Job(folder: dir, title: base, lang: lang, company: "", words: "")
            j.src = u; j.tempSrc = temp
            jobs.insert(j, at: 0)
        }
        runNextJob()
    }

    /// 끌어다 놓은 항목 처리: 파일이면 그대로, 음성 메모 앱처럼 파일을 「약속」으로 주면 임시 사본을 받아 처리
    func handleDrop(_ providers: [NSItemProvider], lang: String) -> Bool {
        var any = false
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                any = true
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in self.addFiles([url], lang: lang) }
                }
            } else if p.hasItemConformingToTypeIdentifier(UTType.audio.identifier) {
                any = true
                p.loadFileRepresentation(forTypeIdentifier: UTType.audio.identifier) { url, _ in
                    guard let url else { return }
                    let fm = FileManager.default
                    try? fm.createDirectory(at: Controller.dropDir, withIntermediateDirectories: true)
                    let dst = Controller.dropDir.appendingPathComponent(UUID().uuidString + "_" + url.lastPathComponent)
                    guard (try? fm.copyItem(at: url, to: dst)) != nil else { return }
                    Task { @MainActor in self.addFiles([dst], lang: lang, temp: true) }
                }
            }
        }
        return any
    }

    func openRecords() {
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true); NSWorkspace.shared.open(outDir)
    }
    func chooseAudioFiles() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = false
        p.allowsMultipleSelection = true
        p.allowedContentTypes = [.audio, .movie]
        p.prompt = L("받아쓰기")
        if p.runModal() == .OK { addFiles(p.urls, lang: UserDefaults.standard.string(forKey: "lang") ?? "auto") }
    }
    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = L("여기에 저장")
        p.directoryURL = outDir.deletingLastPathComponent()
        if p.runModal() == .OK, let u = p.url { UserDefaults.standard.set(u.path, forKey: "outDir"); objectWillChange.send() }
    }

    func dismiss(_ j: Job) { if j.state == .done || j.state == .failed { jobs.removeAll { $0.id == j.id } } }

    private func fail(_ m: String) { phase = .failed; message = m }

    private func handle(_ line: String) {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return }
        if t.hasPrefix("LEVEL\t") { meter.v = Double(t.dropFirst(6)) ?? 0; return }
        if t.hasPrefix("TARGET\t") { if phase == .starting || phase == .recording { biteWindow = CGWindowID(t.dropFirst(7)) ?? 0; if biteWindow == 0 { DogBite.shared.release() } else { DogBite.shared.bite(biteWindow) } }; return }
        if t.hasPrefix("STAT\t") {
            let p = t.split(separator: "\t")
            if p.count >= 6 {
                elapsed = Double(p[1]) ?? 0
                level = Double(p[2]) ?? 0
                slides = Int(p[3]) ?? 0
                bytes = Double(p[4]) ?? 0
                if phase == .starting { phase = .recording }
            }
            return
        }
        if t.hasPrefix("MODE\t") {
            for kv in t.split(separator: "\t").dropFirst() {
                let p = kv.split(separator: "=")
                guard p.count == 2 else { continue }
                let on = p[1] == "1"
                switch p[0] {
                case "mic": liveMic = on
                case "faces": liveFaces = on
                case "slides": liveSlides = on; scriptOnly = !on
                case "paused" where on != paused:
                    paused = on
                    if on { pausedSince = Date(); meter.v = 0; message = "" }
                default: break
                }
            }
            livePending = []
            return
        }
        if t.hasPrefix("ENDED\t") { endNote = String(t.dropFirst(6)); return }
        if t.hasPrefix("QUALITY\t") {
            let p = t.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            quality = p.count > 1 ? p[1] : ""
            qualityNote = p.count > 2 ? p[2] : ""
            return
        }
        if let r = t.range(of: #"(\d\d):(\d\d):(\d\d) / (\d\d):(\d\d):(\d\d)"#, options: .regularExpression) {
            let nums = t[r].split(whereSeparator: { !$0.isNumber }).compactMap { Double($0) }
            if nums.count == 6 {
                let a = nums[0] * 3600 + nums[1] * 60 + nums[2], b = nums[3] * 3600 + nums[4] * 60 + nums[5]
                if b > 0 { progress = min(1, a / b) }
            }
            return
        }
        // 앞 꼬리표가 붙은 줄만 사람에게 보인다 (꼬리표는 언어와 무관한 약속)
        for m in ["[오류] ", "[주의] ", "[알림] "] where t.hasPrefix(m) { message = String(t.dropFirst(m.count)) }
    }

    // MARK: 진단

    func runDoctor() {
        guard !diagRunning else { return }
        diagRunning = true
        diagRows = []
        diagSummary = ""
        diagProc = launch(["doctor", outDir.path], onLine: { [weak self] in self?.handleDiag($0) }) { [weak self] code in
            guard let self else { return }
            self.diagRunning = false
            if self.diagSummary.isEmpty { self.diagSummary = code == 0 ? L("모두 정상") : L("진단이 중간에 멈췄습니다 (코드 \(code))") }
            self.diagRows.removeAll { $0.status == "RUN" }
        }
    }

    private func handleDiag(_ line: String) {
        let p = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        if p.first == "DIAG", p.count >= 5 {
            let row = DiagRow(id: p[1], name: p[3], status: p[2], msg: p[4])
            if let i = diagRows.firstIndex(where: { $0.id == row.id }) { diagRows[i] = row } else { diagRows.append(row) }
        } else if p.first == "DONE", p.count >= 4 {
            diagSummary = p[3]
        }
    }

    var diagText: String {
        let v = ProcessInfo.processInfo.operatingSystemVersionString
        return L("세미나 기록 진단 (\(v))\n") + diagRows.map { "[\($0.status)] \($0.name): \($0.msg)" }.joined(separator: "\n") + ("\n" + L("결과: \(diagSummary)"))
    }

    // MARK: 실행 도우미

    private func launch(_ args: [String], background: Bool = false, input: Pipe? = nil, onLine: @escaping (String) -> Void, onExit: @escaping (Int32) -> Void) -> Process? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = args
        if background { p.qualityOfService = .utility }   // 녹화가 먼저
        var env = ProcessInfo.processInfo.environment
        env["SEMREC_MACHINE"] = "1"
        env["SEMREC_UI"] = uiLang
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        if let i = input { p.standardInput = i } else { p.standardInput = FileHandle.nullDevice }
        var pending = ""
        let feed: (String) -> Void = { s in
            pending += s.replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\u{1B}[K", with: "")
            while let r = pending.range(of: "\n") {
                let line = String(pending[..<r.lowerBound])
                pending.removeSubrange(..<r.upperBound)
                onLine(line)
            }
        }
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty, let s = String(data: d, encoding: .utf8) else { return }
            Task { @MainActor in feed(s) }
        }
        p.terminationHandler = { p in
            let code = p.terminationStatus
            Task { @MainActor in
                pipe.fileHandleForReading.readabilityHandler = nil
                if let rest = try? pipe.fileHandleForReading.readToEnd(), let s = String(data: rest, encoding: .utf8) { feed(s + "\n") }
                onExit(code)
            }
        }
        do { try p.run(); return p }
        catch { fail(L("실행 실패: \(error.localizedDescription)")); return nil }
    }

    /// 앱을 끌 때 녹화 중이면 정상 종료시켜 파일이 깨지지 않게 한다
    func shutdown() {
        for p in ([proc, diagProc] + jobs.map(\.proc)).compactMap({ $0 }) where p.isRunning {
            p.interrupt()
            let until = Date().addingTimeInterval(6)
            while p.isRunning && Date() < until { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        }
    }

    /// AI용 압축본(ai_pack.md: 슬라이드 글자 + 대본 + 확인 필요 목록) 복사. 없으면 대본.
    func copyTranscript(_ d: URL) {
        let r = d.appendingPathComponent(resourcesName), d = FileManager.default.fileExists(atPath: r.path) ? r : d
        let pack = d.appendingPathComponent("ai_pack.md"), tr = d.appendingPathComponent("transcript.txt")
        guard let t = (try? String(contentsOf: pack, encoding: .utf8)) ?? (try? String(contentsOf: tr, encoding: .utf8)) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(t, forType: .string)
        message = L("AI용 정리본을 복사했습니다 (\(t.count / 1000)천 자) — AI 채팅에 붙여넣으면 됩니다")
    }
}

func hms(_ t: Double) -> String {
    let s = max(0, Int(t))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
}

// MARK: - 화면

/// 앱 표시 — 소리 막대가 글줄이 되는 모양 (아이콘과 같음)
struct AppGlyph: View {
    @AppStorage(UI.key) var look = "warm"
    var body: some View {
        HStack(spacing: 2.5) {
            HStack(spacing: 2) {
                ForEach([6.0, 14, 9], id: \.self) { h in Capsule().fill(UI.accent).frame(width: 2.2, height: h) }
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach([8.0, 6, 7], id: \.self) { w in Capsule().fill(UI.ink.opacity(0.85)).frame(width: w, height: 2.2) }
            }
        }
    }
}

struct ContentView: View {
    @AppStorage(UI.key) var look = "warm"     // 바뀌면 화면을 새 색으로 다시 그린다
    @EnvironmentObject var c: Controller
    @AppStorage("target") var target = "teams"
    @AppStorage("mute") var mute = true
    @AppStorage("lang") var lang = "auto"
    @State var name = ""
    @AppStorage("company") var company = ""
    @AppStorage("words") var words = ""
    @AppStorage("mic") var mic = false
    @State var reactions = false   // 매번 꺼진 상태로 시작 (다른 사람 얼굴 분석이라 기본 꺼짐)
    @State var scriptOnly = false  // 매번 꺼진 상태로 시작 (켜 둔 채 잊으면 다음 설명회 슬라이드가 안 남으므로)
    @State var material = ""       // 강의 자료 파일 경로 (녹화를 시작하면 비움)
    @State var dropTarget = false
    @State var windowID = ""       // 「창 고르기」로 고른 창 번호 (창 번호는 앱을 다시 켜면 바뀌므로 저장 안 함)
    @State var showMore = false

    // MARK: 화면 — 어두운 바탕, 선 아이콘, 둥근 카드 하나에 입력을 모은다

    var targetIcon: String {
        ["teams": "person.2", "zoom": "video", "browser": "globe", "window": "macwindow", "display": "display"][target] ?? "display"
    }
    var targetTitle: Text {
        switch target {
        case "teams": return Text("Teams")
        case "zoom": return Text("Zoom")
        case "browser": return Text(L("브라우저"))
        case "window": return Text(L("창 고르기"))
        default: return Text(L("화면 전체"))
        }
    }
    var langTitle: Text {
        switch lang { case "auto": return Text(L("자동")); case "auto+es": return Text(L("자동 + 스페인어")); case "es-ES": return Text(L("스페인어")); case "ko-KR": return Text(L("한국어")); case "en-US": return Text(L("영어")); default: return Text(L("일본어")) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: UI.warm ? 12 : 16) {
            header
            if UI.warm { greeting }
            if UI.warm && idle { jobList }

            if c.phase == .recording || c.phase == .starting || c.phase == .stopping {
                recordingPanel
            } else {
                inputCard
                optionList
            }
            mainButton

            if !c.message.isEmpty && c.phase != .recording {
                Text(c.message).font(.system(size: 12))
                    .foregroundStyle(c.phase == .failed ? UI.bad : UI.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !(UI.warm && idle) { jobList }

            footer
        }
        .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 14)
        .frame(width: 400)
        .background(UI.bg)
        .preferredColorScheme(UI.scheme)
        .tint(UI.accent)
        .onDrop(of: [.fileURL, .audio], isTargeted: $dropTarget) { c.handleDrop($0, lang: lang) }
        .overlay { if dropTarget { RoundedRectangle(cornerRadius: 12).stroke(UI.accent, lineWidth: 2).padding(6) } }
        .sheet(isPresented: $c.showDiag) { DiagView().environmentObject(c) }
    }

    @ViewBuilder var jobList: some View {
        if !c.jobs.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if !UI.warm { sectionTitle(L("정리")) }
                ForEach(c.jobs) { j in JobRow(job: j).environmentObject(c) }
            }
        }
    }

    var idle: Bool { ![.recording, .starting, .stopping].contains(c.phase) }

    /// 포근한 화면: 인사말과, 바로 아래 카드를 물고 있는 강아지
    var greeting: some View {
        let got = c.jobs.contains { $0.state == .done }
        let (t, sub, mood): (String, String, DogFace.Mood) = {
            switch c.phase {
            case .starting: return (L("물러 가는 중이에요"), "", .open)
            case .recording where c.paused: return (L("잠깐 쉬고 있어요"), L("쉬는 동안은 녹음도 촬영도 하지 않아요"), .sleep)
            case .recording: return (L("꼭 물고 있어요"), L("다른 일을 하셔도 괜찮아요"), .smile)
            case .stopping: return (L("내려놓는 중이에요"), "", .smile)
            case .failed: return (L("앗, 놓쳤어요"), "", .peek)
            default:
                if c.jobsRunning { return (L("회의록을 만들고 있어요"), L("녹화는 끝났어요. 새로 녹화해도 돼요"), .smile) }
                return got ? (L("물어 왔어요!"), L("회의록으로 정리해 뒀어요"), .open) : (L("오늘은 뭘 물어 올까요?"), "", .peek)
            }
        }()
        return VStack(spacing: 4) {
            Text(t).font(UI.title(24)).foregroundStyle(UI.ink).multilineTextAlignment(.center)
            if !sub.isEmpty { Text(sub).font(.system(size: 13)).foregroundStyle(UI.dim) }
            DogFace(mood: mood).padding(.top, 10)
        }
        .frame(maxWidth: .infinity).padding(.top, 4).padding(.bottom, -12).zIndex(1)
    }

    var header: some View {
        HStack(spacing: 8) {
            AppGlyph().frame(width: 22, height: 18)
            Text(L("세미나 기록")).font(UI.title(14, .semibold)).foregroundStyle(UI.ink)
            Spacer()
            statusPill
            SettingsLink { Image(systemName: "gearshape").font(.system(size: 13)).foregroundStyle(UI.dim).contentShape(Rectangle()) }
                .buttonStyle(.plain).help(L("설정 (⌘,)"))
        }
    }

    func sectionTitle(_ t: String) -> some View {
        Text(t).font(.system(size: 11, weight: .medium)).foregroundStyle(UI.faint).padding(.leading, 2)
    }

    /// 이름 + 화면·언어·소리 고르기를 한 카드에
    var inputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(L("이름 (예: SGS 설명회) — 비워도 됨"), text: $name)
                .textFieldStyle(.plain).font(.system(size: 14))
                .help(L("기록 폴더 이름과 노트 제목이 됩니다. 비우면 「세미나」로 저장됩니다."))
            if target == "window" {
                HStack(spacing: 6) {
                    Picker("", selection: $windowID) {
                        Text(c.windows.isEmpty ? (c.windowsLoading ? L("창 찾는 중…") : L("보이는 창이 없음")) : L("창을 고르세요")).tag("")
                        ForEach(c.windows) { w in Text(verbatim: w.label).tag(w.id) }
                    }.labelsHidden().controlSize(.small)
                    .help(L("「앱 — 창 제목」으로 보입니다. 브라우저면 지금 앞에 열린 탭 제목이 나옵니다 (예: Meet - …). 최소화한 창은 목록에 없습니다."))
                    Button(action: { c.loadWindows() }) { Image(systemName: "arrow.clockwise").font(.system(size: 11)) }
                        .buttonStyle(.borderless).help(L("창 목록 새로 고침"))
                }
                .onAppear { c.loadWindows() }
            }
            Divider().overlay(UI.line)
            HStack(spacing: 4) {
                Menu {
                    Picker("", selection: $target) {
                        Label("Teams", systemImage: "person.2").tag("teams")
                        Label("Zoom", systemImage: "video").tag("zoom")
                        Label(L("브라우저"), systemImage: "globe").tag("browser")
                        Label(L("창 고르기"), systemImage: "macwindow").tag("window")
                        Label(L("화면 전체"), systemImage: "display").tag("display")
                    }.pickerStyle(.inline).labelsHidden()
                } label: { chip(targetIcon) { targetTitle } }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help(L("""
                무엇을 찍고, 어떤 소리를 녹음하나요?
                • Teams·Zoom·브라우저: 그 앱의 회의 창을 알아서 찾아 찍고, 소리도 그 앱 것만 녹음합니다.
                • 창 고르기: 목록에서 고른 창만 찍고, 소리는 그 창의 앱 것만 녹음합니다. (Google Meet 등 자동으로 못 찾을 때)
                • 화면 전체: 화면 전체를 찍고, Mac에서 나는 모든 소리를 녹음합니다.

                녹화하면서 음악·영상 같은 다른 소리를 틀어도 될까?
                • 화면 전체가 아니면 다른 앱 소리는 녹음되지 않습니다.
                • 단, 같은 앱 안의 소리는 나누지 못합니다. 세미나를 Chrome으로 보면서 Chrome 다른 탭에서 YouTube를 틀면 같이 녹음됩니다 → 다른 소리는 다른 브라우저나 다른 앱에서 트세요.
                """))

                Menu {
                    Picker("", selection: $lang) {
                        Text(L("자동 (여러 언어)")).tag("auto")
                        Text(L("자동 + 스페인어")).tag("auto+es")
                        Text(L("일본어")).tag("ja-JP")
                        Text(L("한국어")).tag("ko-KR")
                        Text(L("영어")).tag("en-US")
                        Text(L("스페인어")).tag("es-ES")
                    }.pickerStyle(.inline).labelsHidden()
                } label: { chip("character.bubble") { langTitle } }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help(L("말하는 사람의 언어를 고르세요. 「자동」은 일본어·영어·한국어를 구간마다 알아서 구분합니다. 말이 섞이거나 무슨 언어일지 모를 때 고르세요. 정리 시간은 두 배쯤 걸립니다. 한 언어만 나오면 그 언어를 고르는 것이 빠릅니다. 스페인어가 섞이는 수업은 「자동 + 스페인어」를 고르세요."))

                Menu {
                    Picker("", selection: Binding(get: { mute }, set: { v in mute = v; c.setMute(v) })) {
                        Label(L("들으면서"), systemImage: "speaker.wave.2").tag(false)
                        Label(L("무음 (수업 중)"), systemImage: "speaker.slash").tag(true)
                    }.pickerStyle(.inline).labelsHidden()
                } label: { chip(mute ? "speaker.slash" : "speaker.wave.2") { mute ? Text(L("무음")) : Text(L("들으면서")) } }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help(L("""
                • 들으면서: 녹음하면서 스피커·이어폰으로도 들립니다. 면접·면담·회의는 이쪽.
                • 무음: 녹음은 그대로 되고 내 귀에만 안 들립니다. 수업을 틀어 두고 다른 일을 할 때.
                  Teams·Zoom·브라우저·창 고르기에서는 그 앱만 조용해지고, 화면 전체에서는 Mac 전체가 조용해집니다.
                • 녹화 중에도 바꿀 수 있습니다.
                """))
                Spacer(minLength: 0)
                Button(action: { showMore.toggle() }) {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 12)).foregroundStyle(scriptOnly || !material.isEmpty || !company.isEmpty ? UI.accent : UI.dim)
                        .padding(6).background(UI.chip, in: Circle()).contentShape(Circle())
                }.buttonStyle(.plain).help(L("이번 녹화만 다르게 — 대본만, 강의 자료, 회사 이름"))
                .popover(isPresented: $showMore, arrowEdge: .bottom) { morePanel }
            }
        }
        .padding(UI.warm ? 16 : 12).padding(.top, UI.warm ? 8 : 0)
        .background(UI.card, in: RoundedRectangle(cornerRadius: UI.radius))
        .overlay { if !UI.warm { RoundedRectangle(cornerRadius: 14).strokeBorder(UI.line) } }
    }

    func chip<T: View>(_ icon: String, @ViewBuilder _ title: () -> T) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 11))
            title().font(.system(size: 12))
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(UI.faint)
        }
        .foregroundStyle(UI.dim)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(UI.chip, in: Capsule())
    }

    /// 켜고 끄는 것들 — 왼쪽 선 아이콘, 오른쪽 스위치
    var optionList: some View {
        VStack(alignment: .leading, spacing: 0) {
            optionRow("mic", L("내 마이크도 녹음"), L("면접·면담·회의"), isOn: $mic,
                      help: L("내 목소리를 mic.m4a 로 따로 녹음하고, 대본에 「나」「상대」로 나눠 적습니다."))
            if mic && mute {
                note(L("무음이면 상대 목소리가 안 들립니다. 면접·면담에는 「들으면서」를 고르세요."), warn: true)
            } else if mic {
                note(L("이어폰을 쓰면 상대 목소리가 마이크에 다시 들어가지 않아 대본이 더 깔끔합니다."), warn: false)
            }
            optionRow("face.smiling", L("반응 기록"), L("끄덕임·갸우뚱·웃음·박수"), isOn: $reactions,
                      help: L("화면 속 얼굴의 고개 각도만 숫자로 남기고, 대본의 발화마다 그 뒤에 나온 끄덕임·도리질·갸우뚱과, 녹음에서 찾은 웃음·박수를 붙입니다. 영상·얼굴 그림은 저장하지 않고, 누구인지도 알아보지 않습니다."))
            if reactions {
                note(L("상대의 얼굴을 분석합니다. 상대가 동의한 경우에만 켜세요. 감정 판정이 아니며, 일본어 대화의 끄덕임은 대개 「듣고 있다」는 신호입니다. 앱을 다시 열면 꺼집니다."), warn: true)
            }
        }
        .padding(.horizontal, UI.warm ? 16 : 4).padding(.vertical, UI.warm ? 6 : 0)
        .background { if UI.warm { RoundedRectangle(cornerRadius: UI.radius).fill(UI.card) } }
    }

    /// 가끔 쓰는 것 — 이번 녹화에만 해당
    var morePanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("이번 녹화만")).font(.system(size: 11, weight: .medium)).foregroundStyle(UI.faint)
            optionRow("doc.text", L("대본만"), L("슬라이드 안 찍음 — 자료가 있는 강의"), isOn: $scriptOnly,
                      help: L("소리만 녹음해 대본을 만듭니다. 화면 그림은 저장하지 않아 기록이 가볍습니다. 앱을 다시 열면 꺼집니다."))
            HStack(spacing: 10) {
                Image(systemName: "paperclip").frame(width: 18).foregroundStyle(UI.dim)
                if material.isEmpty {
                    Button(L("강의 자료 고르기")) { chooseMaterial() }.buttonStyle(.plain).font(.system(size: 13))
                    Text(L("선택")).font(.system(size: 11)).foregroundStyle(UI.faint)
                } else {
                    Text(verbatim: (material as NSString).lastPathComponent).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                    Button(action: { material = "" }) { Image(systemName: "xmark.circle.fill").foregroundStyle(UI.faint) }.buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(.vertical, 7)
            .help(L("PDF·PowerPoint·Word·텍스트 파일의 글자를 받아쓰기 힌트로 씁니다. 자료 용어와 발음이 비슷하게 잘못 받아쓴 곳은 〔→용어?〕로 표시합니다. 파일은 복사하지 않고 글자만 남깁니다."))
            HStack(spacing: 10) {
                Image(systemName: "building.2").frame(width: 18).foregroundStyle(UI.dim)
                TextField(L("회사 (선택)"), text: $company).textFieldStyle(.plain).font(.system(size: 13))
            }.padding(.vertical, 6)
            .help(L("받아쓰기가 회사 이름·제품 이름을 더 잘 알아듣게 하는 힌트입니다. 슬라이드에 적힌 단어는 자동으로 들어갑니다."))
        }
        .padding(16).frame(width: 340).background(UI.bg).preferredColorScheme(UI.scheme).tint(UI.accent)
    }

    func optionRow(_ icon: String, _ title: String, _ sub: String, isOn: Binding<Bool>, help: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 18).foregroundStyle(isOn.wrappedValue ? UI.accent : UI.dim)
            Text(title).font(.system(size: 13))
            Text(sub).font(.system(size: 11)).foregroundStyle(UI.faint).lineLimit(1)
            Spacer(minLength: 4)
            Toggle("", isOn: isOn).toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .help(help)
    }

    func note(_ t: String, warn: Bool) -> some View {
        Text(t).font(.system(size: 11)).foregroundStyle(warn ? UI.warn : UI.faint)
            .fixedSize(horizontal: false, vertical: true).padding(.leading, 28).padding(.bottom, 4)
    }

    var footer: some View {
        HStack(spacing: 14) {
            footButton("folder", L("기록 폴더")) { c.openRecords() }
                .help(L("녹화·받아쓰기 결과가 모인 폴더를 Finder로 엽니다."))
            Spacer()
            footButton("waveform", L("음성 파일 받아쓰기…")) { c.chooseAudioFiles() }
                .help(L("맥북·아이폰 음성 메모나 음성 파일을 대본으로 만듭니다. 원본은 복사하지 않고 대본만 기록 폴더에 남습니다. 녹화 중에도 됩니다. 언어는 위 「언어」 설정을 따릅니다."))
        }
    }

    func footButton(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) { Image(systemName: icon).font(.system(size: 11)); Text(title) }
                .font(.system(size: 12)).foregroundStyle(UI.dim).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    var statusPill: some View {
        let (t, col): (String, Color) = {
            switch c.phase {
            case .starting: return (L("시작 중"), UI.warn)
            case .recording: return c.paused ? (L("일시정지 중"), UI.warn) : (L("녹화 중"), UI.bad)
            case .stopping: return (L("녹화 마무리 중"), UI.warn)
            case .idle, .transcribing, .done: return (c.jobsRunning ? L("회의록 만드는 중") : L("대기"), c.jobsRunning ? UI.accent : UI.faint)
            case .failed: return (L("문제 발생"), UI.bad)
            }
        }()
        return HStack(spacing: 5) {
            Circle().fill(col).frame(width: 6, height: 6)
            Text(t).font(.system(size: 11, weight: .medium)).foregroundStyle(UI.dim)
        }
    }

    func liveChip(_ icon: String, _ label: String, key: String, on: Bool) -> some View {
        let wait = c.livePending.contains(key)
        return Button(action: { c.setLive(key, !on) }) {
            HStack(spacing: 5) {
                if wait { ProgressView().controlSize(.mini) } else { Image(systemName: icon).font(.system(size: 11)) }
                Text(label)
            }
            .font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).padding(.vertical, 5)
            .foregroundStyle(on ? UI.ink : UI.faint)
            .background(on ? (UI.warm ? UI.sky : UI.accent.opacity(0.28)) : UI.warm ? UI.chip : Color.clear, in: Capsule())
            .overlay(Capsule().strokeBorder(UI.warm ? Color.clear : on ? UI.accent.opacity(0.6) : UI.line))
        }
        .buttonStyle(.plain).disabled(wait)
        .help(key == "mic" ? L("누르면 내 목소리 녹음을 켜거나 잠깐 끕니다. 끈 동안은 무음으로 채워 시각이 맞습니다.")
              : key == "slides" ? L("누르면 슬라이드 찍기를 켜거나 끕니다. 소리는 계속 녹음됩니다.")
              : L("누르면 고개 움직임 기록을 켜거나 끕니다. 상대가 동의한 경우에만 켜세요."))
    }

    var recordingPanel: some View {
        VStack(alignment: .center, spacing: 12) {
            Text(hms(c.elapsed)).font(.system(size: 46, weight: UI.warm ? .bold : .light, design: .rounded)).monospacedDigit()
                .foregroundStyle(c.paused ? UI.faint : UI.ink).padding(.top, 6)
            if c.paused {
                TimelineView(.periodic(from: .now, by: 1)) { x in
                    Text(L("일시정지한 지 \(hms(x.date.timeIntervalSince(c.pausedSince)))")).font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(UI.warn)
                }
            }
            LevelBar(meter: c.meter).frame(height: 4).padding(.horizontal, 30)
            .help(L("소리 크기. 상대가 말할 때 움직이면 녹음되고 있는 것입니다."))
            (c.scriptOnly ? Text(L("대본만")) : Text(L("슬라이드 \(c.slides)장")))
                .font(.system(size: 12)).foregroundStyle(UI.dim)
            + Text(verbatim: "  ·  " + String(format: "%.1f MB", c.bytes / 1e6)).font(.system(size: 12)).foregroundStyle(UI.dim)
            if c.phase == .recording {
                HStack(spacing: 6) {
                    liveChip("mic", L("내 마이크"), key: "mic", on: c.liveMic)
                    liveChip("rectangle.on.rectangle", L("슬라이드"), key: "slides", on: c.liveSlides)
                    liveChip("face.smiling", L("반응"), key: "faces", on: c.liveFaces)
                }.disabled(c.paused).opacity(c.paused ? 0.45 : 1)
                Picker("", selection: Binding(get: { c.muted }, set: { c.setMute($0) })) {
                    Label(L("들으면서"), systemImage: "speaker.wave.2").tag(false)
                    Label(L("무음"), systemImage: "speaker.slash").tag(true)
                }.pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(width: 200)
                .help(L("녹화를 멈추지 않고 내 귀에 들리게 할지 바꿉니다. 녹음은 그대로 됩니다."))
                if c.liveFaces {
                    Text(L("반응 기록 켜짐: 상대가 동의한 경우에만 쓰세요.")).font(.system(size: 11)).foregroundStyle(UI.faint)
                }
            }
            if c.phase == .recording, !c.paused, c.elapsed > 20, c.level < 0.002 {
                Text(L("소리가 안 들어오고 있어요. 상대가 말하는 중인데도 이러면 종료한 뒤 점검을 돌려 보세요."))
                    .font(.system(size: 11)).foregroundStyle(UI.warn).multilineTextAlignment(.center)
            }
            if !c.message.isEmpty {
                Text(verbatim: c.message).font(.system(size: 11)).foregroundStyle(UI.faint).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14).padding(.top, UI.warm ? 8 : 0)
        .background(UI.card, in: RoundedRectangle(cornerRadius: UI.radius))
        .overlay { if !UI.warm { RoundedRectangle(cornerRadius: 14).strokeBorder(UI.line) } }
    }

    @ViewBuilder var mainButton: some View {
        if c.phase == .recording || c.phase == .starting {
            let wait = c.livePending.contains("pause")
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    // 왼쪽은 늘 일시정지·이어서, 오른쪽은 늘 종료 (자리가 바뀌면 잘못 누르기 쉽다)
                    Button(action: { c.setPause(!c.paused) }) {
                        bigLabel(c.paused ? "play.fill" : "pause.fill", c.paused ? L("이어서 녹화") : L("일시정지"), strong: c.paused)
                    }.buttonStyle(.plain).disabled(c.phase == .starting || wait).opacity(c.phase == .starting || wait ? 0.5 : 1)
                    .help(c.paused ? L("같은 기록에 이어서 녹화합니다.") : L("쉬는 시간에 잠깐 멈춥니다. 소리·슬라이드·마이크를 모두 기록하지 않고, 쉰 시간은 길이에 넣지 않습니다. 「이어서 녹화」를 누르면 같은 기록에 이어집니다. 3시간이 지나면 저절로 종료됩니다."))
                    Button(action: { c.stop() }) { bigLabel("stop.fill", L("녹화 종료"), strong: !c.paused) }.buttonStyle(.plain)
                    .help(L("세미나가 끝났을 때 누릅니다. 녹화를 끝내고 회의록을 만들기 시작합니다. 회의록을 만드는 동안 새로 녹화해도 됩니다."))
                }
                Text(c.paused ? L("쉬는 시간이 끝나면 「이어서 녹화」를 누르세요.") : L("쉬는 시간엔 일시정지, 세미나가 끝나면 종료. 종료하면 회의록을 만들어요."))
                    .font(.system(size: 11)).foregroundStyle(UI.dim).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
        } else if !c.busy {
            let blocked = target == "window" && windowID.isEmpty
            Button(action: { c.start(name: name, target: target, mute: mute, lang: lang, company: company, words: words, mic: mic, reactions: reactions, scriptOnly: scriptOnly, material: material, windowID: windowID); material = "" }) {
                HStack(spacing: 8) { Circle().fill(Color.white).frame(width: 8, height: 8); Text(L("녹화 시작")); Image(systemName: "arrow.right").font(.system(size: 11, weight: .semibold)) }
                    .font(UI.title(UI.warm ? 15 : 13, .semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, UI.warm ? 14 : 10)
                    .background((UI.warm ? UI.cocoa : UI.accent).opacity(blocked ? (UI.warm ? 0.5 : 0.35) : 1), in: Capsule())
            }.buttonStyle(.plain)
            .disabled(blocked)
            .keyboardShortcut(.defaultAction)
            .help(blocked ? L("먼저 위 목록에서 찍을 창을 고르세요.") : L("녹화를 시작합니다. 쉴 때는 「일시정지」, 끝나면 「종료」를 누르세요. 소리가 20분 넘게 안 나면 알아서 멈춥니다."))
        }
    }

    /// 녹화 중의 큰 버튼. strong = 지금 주로 누를 쪽
    func bigLabel(_ icon: String, _ t: String, strong: Bool) -> some View {
        HStack(spacing: 7) { Image(systemName: icon).font(.system(size: 12)); Text(t).lineLimit(1).minimumScaleFactor(0.8) }
            .font(UI.title(UI.warm ? 15 : 13, .semibold))
            .foregroundStyle(strong ? (UI.warm ? Color.white : .black) : UI.ink)
            .frame(maxWidth: .infinity).padding(.vertical, UI.warm ? 14 : 10).padding(.horizontal, 8)
            .background(strong ? (UI.warm ? UI.cocoa : Color.white.opacity(0.92)) : UI.warm ? UI.card : UI.chip, in: Capsule())
            .overlay { if !strong { Capsule().strokeBorder(UI.line) } }
            .contentShape(Capsule())
    }

    func chooseMaterial() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = false
        p.allowedContentTypes = [.pdf, .plainText, .text] + ["pptx", "docx", "xlsx", "md"].compactMap { UTType(filenameExtension: $0) }
        p.prompt = L("자료로 쓰기")
        if p.runModal() == .OK, let u = p.url { material = u.path }
    }

}

/// 처음이면 단계별 안내, 아니면 녹화 화면
struct RootView: View {
    @EnvironmentObject var c: Controller
    @ObservedObject var ui = LangStore.shared
    @AppStorage("welcomeDone") var welcomeDone = false
    var body: some View {
        Group { if welcomeDone || c.busy { ContentView().id(ui.code) } else { OnboardingView() } }
            .onChange(of: ui.code) { if !c.busy { c.message = "" } }   // 이전 언어로 남은 안내 한 줄은 지운다
    }
}

struct JobRow: View {
    @AppStorage(UI.key) var look = "warm"
    @ObservedObject var job: Job
    @EnvironmentObject var c: Controller

    /// 「✓ 녹화 끝 › 슬라이드 › 받아쓰기 › 회의록」 — 무엇이 끝났고 지금 무엇을 하는지
    var steps: some View {
        let all: [(Int, String)] = job.src == nil ? [(0, L("녹화 끝")), (1, L("슬라이드")), (2, L("받아쓰기")), (3, L("회의록"))] : [(2, L("받아쓰기")), (3, L("회의록"))]
        let now = job.state == .running ? max(1, job.step) : 0
        return HStack(spacing: 5) {
            ForEach(all, id: \.0) { n, t in
                if n != all[0].0 { Image(systemName: "chevron.right").font(.system(size: 7, weight: .semibold)).foregroundStyle(UI.faint) }
                let past = n == 0 || n < now
                HStack(spacing: 3) {
                    if past { Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)) }
                    Text(t)
                }
                .font(.system(size: 11, weight: n == now && n > 0 ? .semibold : .regular))
                .foregroundStyle(past ? UI.accent : n == now ? UI.ink : UI.faint)
            }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: job.state == .done ? "checkmark.circle" : job.state == .failed ? "exclamationmark.circle" : job.state == .running ? "text.bubble" : "clock")
                    .font(.system(size: 12)).foregroundStyle(job.state == .failed ? UI.bad : job.state == .done ? UI.accent : UI.dim)
                Text(job.title.isEmpty ? job.folder.lastPathComponent : job.title).font(.callout).lineLimit(1)
                Spacer()
                if job.state == .done || job.state == .failed {
                    Button(action: { c.dismiss(job) }) { Image(systemName: "xmark").font(.system(size: 9)).foregroundStyle(UI.faint) }.buttonStyle(.plain).help(L("목록에서만 지웁니다 (파일은 그대로)"))
                }
            }
            if job.state == .running || job.state == .waiting {
                steps
                if !job.ended.isEmpty { Text(verbatim: job.ended).font(.caption).foregroundStyle(UI.faint) }
                ProgressView(value: job.progress).controlSize(.small)
                Text(verbatim: job.message + (job.step == 2 && job.progress > 0 ? " \(Int(job.progress * 100))%" : "")).font(.caption).monospacedDigit().foregroundStyle(UI.dim)
            }
            if job.state == .failed {
                Text(job.message).font(.caption).foregroundStyle(UI.bad).fixedSize(horizontal: false, vertical: true)
            }
            if job.state == .done {
                Text(L("회의록이 완성됐어요")).font(.caption).foregroundStyle(UI.dim)
                if job.quality == "warn" || job.quality == "fail" {
                    Text((job.quality == "fail" ? L("기록 실패 가능성: ") : L("주의: ")) + job.qualityNote)
                        .font(.caption).foregroundStyle(job.quality == "fail" ? UI.bad : UI.warn)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !job.checkSummary.isEmpty {
                    Text(job.checkSummary + L(" — 회의록 끝의 「확인할 곳」 참고")).font(.caption).foregroundStyle(UI.dim)
                }
                HStack {
                    Button(L("회의록 열기")) { NSWorkspace.shared.open(job.report) }
                        .help(L("슬라이드·대사·반응을 시간 순서로 모은 PDF를 엽니다. 이 파일 하나만 보내도 다른 사람이 볼 수 있습니다."))
                    Button(L("AI용 복사")) { c.copyTranscript(job.folder) }
                        .help(L("요약·질문용으로 줄인 기록(ai_pack.md)을 클립보드에 복사합니다. Claude 등에 그대로 붙여넣으세요."))
                    Button(L("폴더")) { NSWorkspace.shared.open(job.folder) }
                        .help(L("이 녹화의 폴더를 엽니다. 앞에 회의록 PDF가 있고, 음성·슬라이드·대본 원본은 그 안 resources 폴더에 있습니다."))
                }.controlSize(.small)
            }
        }
        .padding(UI.warm ? 16 : 10).padding(.top, UI.warm ? 6 : 0)
        .background(UI.card, in: RoundedRectangle(cornerRadius: UI.warm ? UI.radius : 10))
        .overlay { if !UI.warm { RoundedRectangle(cornerRadius: 10).strokeBorder(UI.line) } }
    }
}

struct DiagView: View {
    @AppStorage(UI.key) var look = "warm"
    @EnvironmentObject var c: Controller
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("자가 진단")).font(.title3.bold())
            Text(L("권한 · 소리 받기 · 녹음 시각 · 소리 전환 · 받아쓰기를 차례로 확인합니다. 시험 음성은 무음 모드로 재생되므로 스피커로 들리지 않는 게 정상입니다."))
                .font(.callout).foregroundStyle(UI.dim).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(c.diagRows) { r in
                    HStack(alignment: .top, spacing: 8) {
                        Group {
                            if r.status == "RUN" { ProgressView().controlSize(.small) }
                            else { Text(["OK": "✅", "WARN": "⚠️", "FAIL": "❌", "INFO": "ℹ️"][r.status] ?? "·") }
                        }.frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.name).font(.callout.bold())
                            if !r.msg.isEmpty { Text(r.msg).font(.caption).foregroundStyle(UI.dim).fixedSize(horizontal: false, vertical: true) }
                        }
                    }
                }
                if c.diagRunning && c.diagRows.isEmpty { ProgressView().controlSize(.small) }
            }
            if !c.diagSummary.isEmpty {
                Text(L("결과: \(c.diagSummary)")).font(.headline)
            }
            HStack {
                Button(L("결과 복사")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(c.diagText, forType: .string)
                }.disabled(c.diagRunning)
                Button(L("다시 진단")) { c.runDoctor() }.disabled(c.diagRunning)
                Spacer()
                Button(L("닫기")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(UI.bg).preferredColorScheme(UI.scheme).tint(UI.accent)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var controller: Controller?
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let running = MainActor.assumeIsolated { controller?.jobsRunning ?? false }
        guard running else { return .terminateNow }
        let al = NSAlert()
        al.messageText = L("아직 정리 중인 기록이 있습니다")
        al.informativeText = L("지금 끄면 받아쓰기가 멈춥니다. 녹음·슬라이드 파일은 남지만 노트는 만들어지지 않습니다.")
        al.addButton(withTitle: L("기다리기"))
        al.addButton(withTitle: L("그래도 종료"))
        return al.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }
    func applicationWillTerminate(_ n: Notification) {
        MainActor.assumeIsolated { controller?.shutdown() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { true }
}

@main
struct SemRecApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject var c = Controller()
    @ObservedObject var ui = LangStore.shared
    @AppStorage("welcomeDone") var welcomeDone = false
    @AppStorage("onbStep") var onbStep = 0

    @AppStorage(UI.key) var look = "warm"

    var body: some Scene {
        WindowGroup(L("세미나 기록"), id: "main") {   // WindowGroup: 창을 닫아도 Dock 아이콘을 누르면 다시 열림
            RootView().environmentObject(c)
                .onAppear { delegate.controller = c; applyDockIcon() }
                .onChange(of: look) { applyDockIcon() }
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .appSettings) {
                Button(L("처음 안내 다시 보기")) { onbStep = 0; welcomeDone = false; showMain() }.disabled(c.busy || c.jobsRunning)
                Button(L("점검…")) { showMain(); c.showDiag = true; c.runDoctor() }.disabled(c.busy || !welcomeDone)
            }
            CommandGroup(replacing: .newItem) {
                Button(L("음성 파일 받아쓰기…")) { c.chooseAudioFiles() }.keyboardShortcut("o")
                Button(L("기록 폴더 열기")) { c.openRecords() }.keyboardShortcut("o", modifiers: [.command, .shift])
            }
        }

        Settings { SettingsView().environmentObject(c) }

        MenuBarExtra {
            MenuContent().environmentObject(c)
        } label: {
            if c.phase == .recording {
                Text(c.paused ? "❚❚ \(hms(c.elapsed))" : "● \(hms(c.elapsed))")
            } else if c.jobsRunning {
                Image(systemName: "text.bubble")
            } else {
                Image(systemName: "waveform")
            }
        }
    }
}

struct MenuContent: View {
    @EnvironmentObject var c: Controller
    @Environment(\.openWindow) var openWindow
    @AppStorage("dogBite") private var dogBite = true

    var body: some View {
        if c.phase == .recording {
            Text(c.paused ? L("일시정지 · \(hms(c.elapsed))까지 녹화") : L("녹화 중 \(hms(c.elapsed)) · 슬라이드 \(c.slides)장"))
            Button(c.paused ? L("▶ 이어서 녹화") : L("❚❚ 일시정지 (쉬는 시간)")) { c.setPause(!c.paused) }
            Button(c.muted ? L("🔈 소리 켜기 (들으면서)") : L("🔇 소리 끄기 (수업 중)")) { c.setMute(!c.muted) }
            Button(L("■ 녹화 종료 (회의록 만들기)")) { c.stop() }
        } else if c.jobsRunning {
            Text(L("녹화 끝 · 회의록 만드는 중 (\(c.jobs.filter { $0.state == .running || $0.state == .waiting }.count)건)"))
        } else {
            Text(L("대기 중"))
        }
        Divider()
        Toggle(L("녹화 창을 무는 강아지"), isOn: Binding(get: { dogBite }, set: { v in
            dogBite = v
            if v { DogBite.shared.bite(c.biteWindow) } else { DogBite.shared.release() }
        }))
        Button(L("창 열기")) { NSApp.activate(ignoringOtherApps: true); openWindow(id: "main") }
        Button(L("앱 끄기")) { NSApp.terminate(nil) }
    }
}
