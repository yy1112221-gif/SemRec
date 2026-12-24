import AppKit
import CoreAudio
import Foundation

// 회의 앱(Zoom·Teams) 창 따라가기 — 판단만 모아 둔 곳 (화면을 찍는 일은 main.swift 의 Recorder)
//  · 소회의실로 옮기면 Zoom은 회의 창이 닫혔다 새로 열리고, Teams는 새 창이 더 열리고 본 회의 창은 「보류」로 남는다.
//  · 창이 사라져도 바로 끝내지 않는다. 소리는 계속 녹음하면서 새 회의 창을 기다린다.
//  · 진짜 끝: 앱이 꺼졌거나, 회의 창이 없고 앱이 마이크·스피커도 쓰지 않는 상태가 30초 이어질 때.
//  · 앱의 기본 화면(홈·채팅·일정)은 회의 창으로 보지 않는다.

enum WinKind: Int { case other = 0, maybe = 1, meeting = 2 }
struct WinInfo { var id: UInt32, title: String, layer: Int, onScreen: Bool, w: Double, h: Double }

let meetingWords = ["meeting", "ミーティング", "회의", "会議", "webinar", "ウェビナー", "웨비나", "breakout", "ブレイクアウト", "소회의실"]

/// 창 이름으로 회의 창인지 본다. maybe = 이름만으로는 모름 (소회의실 이름은 주최자가 마음대로 정한다)
func classifyWindow(_ app: String, _ title: String) -> WinKind {
    let t = title.precomposedStringWithCanonicalMapping.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    if t.isEmpty { return .other }
    switch app {
    case "zoom":
        let exact: Set<String> = ["zoom", "zoom workplace", "zoom.us", "zoom client healthcheck", "window", "rename", "settings", "設定", "설정",
            "meeting chat", "chat", "チャット", "ミーティング チャット", "ミーティングチャット", "채팅", "회의 채팅", "video preview", "join meeting", "schedule meeting",
            "ミーティングに参加", "ミーティングをスケジュール", "회의 참가", "회의 예약"]
        if exact.contains(t) || t.hasPrefix("zoom - ") || t.hasPrefix("select a window") || t.hasPrefix("participants") || t.hasPrefix("参加者") || t.hasPrefix("참가자") { return .other }
        return meetingWords.contains { t.contains($0) } ? .meeting : .maybe
    case "teams":
        let parts = t.components(separatedBy: " | ").map { $0.trimmingCharacters(in: .whitespaces) }
        let home: Set<String> = ["microsoft teams", "chat", "チャット", "채팅", "calendar", "予定表", "カレンダー", "일정", "캘린더", "달력", "activity", "アクティビティ", "최신 정보", "활동",
            "teams", "チーム", "팀", "teams and channels", "チームとチャネル", "팀 및 채널", "calls", "通話", "통화", "files", "ファイル", "파일", "onedrive", "apps", "アプリ", "앱", "settings", "設定", "설정",
            "people", "contacts", "連絡先", "연락처", "search", "検索", "검색", "assignments", "課題", "과제", "copilot", "help", "ヘルプ", "도움말", "home", "ホーム", "홈"]
        guard let f = parts.first, !f.isEmpty, !home.contains(f), !t.contains("compact view"), !t.contains("コンパクト") else { return .other }
        return meetingWords.contains { t.contains($0) } ? .meeting : .maybe
    default:   // 브라우저: Google Meet 등 웹 회의
        return t.hasPrefix("meet - ") || t.hasPrefix("meet – ") || t.hasPrefix("google meet") || t.contains(" - google meet") || t.contains("zoom meeting") || t.contains("zoom ミーティング") ? .meeting : .other
    }
}

/// 어느 창을 찍을지. 상태(기본 창 번호, 처음 본 때)를 기억한다
struct MeetingPicker {
    let app: String
    var homes = Set<UInt32>()                 // Teams: 한 번이라도 홈·채팅·일정이었던 창 (이름이 채널 이름으로 바뀌어도 회의 창이 아님)
    var firstSeen: [UInt32: Int] = [:]
    var round = 0
    init(app: String) { self.app = app }

    func kind(_ w: WinInfo) -> WinKind { homes.contains(w.id) ? .other : classifyWindow(app, w.title) }

    /// audioOn: 회의 앱이 지금 마이크나 스피커를 쓰는 중인가. 이름이 애매한 창은 이때만 믿는다
    mutating func pick(_ all: [WinInfo], current: UInt32?, audioOn: Bool) -> WinInfo? {
        round += 1
        if app == "teams" { for w in all where w.layer == 0 && !w.title.isEmpty && classifyWindow(app, w.title) == .other && !w.title.lowercased().contains("compact") { homes.insert(w.id) } }
        let shown = all.filter { $0.layer == 0 && $0.onScreen && $0.w >= 300 && $0.h >= 200 }
        for w in shown where firstSeen[w.id] == nil { firstSeen[w.id] = round }
        let c = shown.filter { let k = kind($0); return k == .meeting || (k == .maybe && (audioOn || $0.id == current)) }
        func area(_ w: WinInfo) -> Double { w.w * w.h * (w.id == current ? 1.3 : 1) }
        if app == "teams" {
            // 나중에 열린 창이 소회의실 (본 회의 창은 보류로 남는다). 잠깐 뜨는 창이 아니게 두 번 이상 보인 큰 창만
            let cur = c.first { $0.id == current }
            let newer = c.filter { $0.id != current && $0.w >= 600 && $0.h >= 400 && (firstSeen[$0.id] ?? 0) > (firstSeen[current ?? 0] ?? 0) && round > (firstSeen[$0.id] ?? 0) }
            if let cur { return newer.max { (firstSeen[$0.id]!, area($0)) < (firstSeen[$1.id]!, area($1)) } ?? cur }
        }
        return c.max { (kind($0).rawValue, area($0)) < (kind($1).rawValue, area($1)) }
    }
}

/// 회의 창이 없을 때 끝낼지. nil = 계속 기다림. (초 단위: 창이 사라진 뒤, 앱이 소리 장치를 안 쓴 지, 실제 소리가 안 난 지)
func endReason(app: String, appAlive: Bool, lost: Double, audioOff: Double, silent: Double) -> String? {
    if !appAlive { return lost >= 5 ? "app" : nil }
    if app != "zoom" && app != "teams" { return lost >= 20 ? "end" : nil }   // 브라우저는 다른 탭 소리 때문에 소리로 판단하지 못한다
    if lost >= 30 && audioOff >= 30 { return "end" }
    if lost >= 600 && silent >= 120 { return "end" }
    return nil
}

/// 회의 앱의 번들 ID 앞부분 (시험할 때만 SEMREC_MEETING_PREFIX 로 바꾼다)
func meetingPrefixes(_ app: String) -> [String] {
    if let t = ProcessInfo.processInfo.environment["SEMREC_MEETING_PREFIX"] { return [t.lowercased()] }
    return soundPrefixes(app)
}
func meetingAppAlive(_ prefixes: [String]) -> Bool {
    // NSWorkspace 목록은 메인 루프가 돌아야 갱신된다 → 실행 중인지 pid 로 한 번 더 본다
    NSWorkspace.shared.runningApplications.contains { a in
        guard let b = a.bundleIdentifier?.lowercased(), prefixes.contains(where: { b.hasPrefix($0) }), a.activationPolicy != .prohibited else { return false }
        return kill(a.processIdentifier, 0) == 0
    }
}

/// semrec followtest : 판단 규칙 시험 (창·소리 없이)
func runFollowTest() -> Never {
    var bad = 0, n = 0
    func eq<T: Equatable>(_ name: String, _ a: T, _ b: T) { n += 1; if a != b { bad += 1; print("틀림 \(name): \(a) ≠ \(b)") } }
    for (a, t, k) in [("zoom", "Zoom Meeting", WinKind.meeting), ("zoom", "Zoom Webinar", .meeting), ("zoom", "Zoom ミーティング", .meeting), ("zoom", "Zoom 회의", .meeting), ("zoom", "Breakout Room 1", .meeting),
                      ("zoom", "ブレイクアウト ルーム 3", .meeting), ("zoom", "소회의실 2", .meeting), ("zoom", "Group A", .maybe), ("zoom", "Zoom Workplace", .other), ("zoom", "Zoom", .other), ("zoom", "Zoom Client Healthcheck", .other),
                      ("zoom", "Meeting chat", .other), ("zoom", "Participants (32)", .other), ("zoom", "", .other), ("zoom", "Select a window or an application that you want to share", .other),
                      ("teams", "Microsoft Teams", .other), ("teams", "Calendar | Microsoft Teams", .other), ("teams", "チャット | 山田 | Microsoft Teams", .other), ("teams", "일정 | Microsoft Teams", .other),
                      ("teams", "会社説明会 | Microsoft Teams", .maybe), ("teams", "定例会議 | Microsoft Teams", .meeting), ("teams", "Room 1 | Microsoft Teams", .maybe), ("teams", "Meeting compact view | 定例会議 | Microsoft Teams", .other),
                      ("browser", "Meet - abc-defg-hij - Google Chrome", .meeting), ("browser", "YouTube", .other), ("browser", "Best meeting tips - Google Search", .other)] { eq("\(a)「\(t)」", classifyWindow(a, t), k) }
    func w(_ id: UInt32, _ t: String, _ on: Bool = true, _ s: Double = 1200, layer: Int = 0) -> WinInfo { WinInfo(id: id, title: t, layer: layer, onScreen: on, w: s, h: s * 0.65) }
    let home = w(1, "Zoom Workplace", true, 1900), zm = w(2, "Zoom Meeting"), bo = w(3, "Breakout Room 1"), ga = w(4, "グループA")
    var z = MeetingPicker(app: "zoom")
    eq("Zoom 홈이 더 커도 회의 창", z.pick([home, zm], current: nil, audioOn: true)?.id, 2)
    eq("Zoom 회의 창 최소화 → 홈으로 안 감", z.pick([home, w(2, "Zoom Meeting", false)], current: 2, audioOn: true)?.id, nil)
    eq("Zoom 이동 중 홈만", z.pick([home], current: 2, audioOn: true)?.id, nil)
    eq("Zoom 소회의실", z.pick([home, bo], current: 2, audioOn: true)?.id, 3)
    eq("Zoom 마음대로 지은 방 이름", z.pick([home, ga], current: 2, audioOn: true)?.id, 4)
    eq("Zoom 끝난 뒤 설문 창", z.pick([home, w(5, "Survey")], current: 2, audioOn: false)?.id, nil)
    eq("Zoom 회의 중 다른 창", z.pick([zm, w(5, "Whiteboard", true, 1800)], current: 2, audioOn: true)?.id, 2)
    eq("Zoom 본 회의 복귀", z.pick([home, w(6, "Zoom Meeting")], current: 3, audioOn: true)?.id, 6)
    var t = MeetingPicker(app: "teams")
    let th = w(1, "Calendar | Microsoft Teams", true, 1900), tm = w(2, "会社説明会 | Microsoft Teams"), tb = w(3, "Room 1 | Microsoft Teams")
    eq("Teams 회의 창", t.pick([th, tm], current: nil, audioOn: true)?.id, 2)
    eq("Teams 홈이 채널 이름으로 바뀜", t.pick([w(1, "General | 就活 | Microsoft Teams", true, 1900), tm], current: 2, audioOn: true)?.id, 2)
    _ = t.pick([th, tm, tb], current: 2, audioOn: true)
    eq("Teams 소회의실로 (본 회의 창은 남음)", t.pick([th, tm, tb], current: 2, audioOn: true)?.id, 3)
    eq("Teams 소회의실에 머묾", t.pick([th, tm, tb], current: 3, audioOn: true)?.id, 3)
    eq("Teams 복귀", t.pick([th, tm], current: 3, audioOn: true)?.id, 2)
    let pop = w(7, "Chat | 山田 | Microsoft Teams")
    _ = t.pick([tm, pop], current: 2, audioOn: true)
    eq("Teams 채팅 따로 띄우기", t.pick([tm, pop], current: 2, audioOn: true)?.id, 2)
    eq("끝: 앱 꺼짐", endReason(app: "zoom", appAlive: false, lost: 6, audioOff: 6, silent: 6), "app")
    eq("기다림: 이동 20초", endReason(app: "zoom", appAlive: true, lost: 20, audioOff: 20, silent: 20), nil)
    eq("기다림: 소리 장치 사용 중", endReason(app: "zoom", appAlive: true, lost: 200, audioOff: 0, silent: 90), nil)
    eq("끝: 30초", endReason(app: "teams", appAlive: true, lost: 31, audioOff: 31, silent: 31), "end")
    print(bad == 0 ? "판단 규칙 \(n)개 모두 맞음" : "틀린 것 \(bad)/\(n)"); exit(bad == 0 ? 0 : 1)
}

/// 둘 중 먼저 온 쪽만 쓰기 (응답과 시간 초과)
final class Once: @unchecked Sendable {
    private let l = NSLock(); private var used = false
    func first() -> Bool { l.lock(); defer { l.unlock() }; if used { return false }; used = true; return true }
}
