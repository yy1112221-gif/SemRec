// 앱 분위기 두 가지: 포근하게(warm, 강아지) / 차분하게(calm, 어두운 화면). 설정 › 일반에서 고른다
import AppKit
import SwiftUI

enum UI {
    static let key = "look"
    static var warm: Bool { UserDefaults.standard.string(forKey: key) != "calm" }
    static func c(_ hex: UInt32, _ a: Double = 1) -> Color {
        Color(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, opacity: a)
    }
    static let cocoa = c(0x4B352B), butter = c(0xFFE3A0), paper = c(0xFFFDF8), honey = c(0xD99A3D), sky = c(0xD3E7EE)

    static var bg: Color { warm ? butter : Color(red: 0.055, green: 0.055, blue: 0.065) }
    static var card: Color { warm ? paper : .white.opacity(0.045) }
    static var line: Color { warm ? c(0xEAD9BD) : .white.opacity(0.09) }
    static var ink: Color { warm ? cocoa : .white }
    static var dim: Color { warm ? c(0x6A5043) : .white.opacity(0.62) }
    static var faint: Color { warm ? c(0x73584A) : .white.opacity(0.38) }
    static var accent: Color { warm ? c(0x9A5F22) : Color(red: 0.24, green: 0.48, blue: 0.98) }
    static var wave: Color { warm ? honey : accent }
    static var chip: Color { warm ? c(0xFBF0DA) : .white.opacity(0.05) }
    static var warn: Color { warm ? c(0x94480F) : .orange }
    static var bad: Color { warm ? c(0xB5331F) : .red }
    static var radius: CGFloat { warm ? 22 : 14 }
    static var scheme: ColorScheme { warm ? .light : .dark }
    /// 안내 화면의 반투명 흰 판. 포근한 화면에서는 종이색
    static func pane(_ o: Double) -> Color { warm ? paper.opacity(min(1, 0.5 + o * 2.5)) : .white.opacity(o) }
    /// 앱에 넣은 주아 글꼴 (fonts/Jua-Regular.ttf, OFL). 못 읽으면 시스템 둥근 글씨
    static let jua: Bool = {
        guard let u = Bundle.main.resourceURL?.appendingPathComponent("fonts/Jua-Regular.ttf") else { return false }
        return CTFontManagerRegisterFontsForURL(u as CFURL, .process, nil)
    }()
    /// 제목 글씨. 포근한 화면에서는 둥근 글씨 주아 (일본어는 글자가 없어 히라기노 마루고)
    static func title(_ s: CGFloat, _ w: Font.Weight = .bold) -> Font {
        guard warm else { return .system(size: s, weight: w) }
        return uiLang == "ja" ? .custom("HiraMaruProN-W4", size: s * 0.92).weight(.bold)
            : jua ? .custom("Jua-Regular", size: s * 1.06) : .system(size: s, weight: .heavy, design: .rounded)
    }
}

/// 카드 윗변을 물고 있는 강아지. 바로 아래에 카드를 붙여 쓴다 (앞발과 주둥이가 카드에 걸친다)
struct DogFace: View {
    enum Mood: String { case peek, smile, sleep, open }
    var mood: Mood, width: CGFloat = 190, lively = true
    @Environment(\.accessibilityReduceMotion) var still
    static let art: [Mood: NSImage] = {
        var d: [Mood: NSImage] = [:]
        for m in [Mood.peek, .smile, .sleep, .open] {
            if let u = Bundle.main.resourceURL?.appendingPathComponent("dog/ui/dog_\(m.rawValue).png"), let i = NSImage(contentsOf: u) { d[m] = i }
        }
        return d
    }()
    var body: some View {
        // 점눈 ↔ 웃는 눈: 13초마다 4초씩
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let t = Int(tl.date.timeIntervalSinceReferenceDate) % 13
            let m: Mood = !lively || still ? mood : mood == .peek ? (t < 4 ? .smile : .peek) : mood == .smile ? (t < 5 ? .peek : .smile) : mood
            if let i = Self.art[m] { Image(nsImage: i).resizable().interpolation(.high).frame(width: width, height: width * 190 / 260) }
        }
        .frame(width: width, height: width * 165 / 260 - topGap, alignment: .bottom)
        .offset(y: width * 25 / 260)
        .zIndex(1).allowsHitTesting(false).accessibilityHidden(true)
    }
    /// 그림 위쪽 빈 자리
    var topGap: CGFloat { width * (mood == .open ? 8 : 55) / 260 }
}

/// Dock 아이콘: 포근한 화면일 때만 강아지 (앱 파일의 아이콘은 그대로)
@MainActor func applyDockIcon() {
    guard UI.warm, let dog = DogFace.art[.smile] else { NSApp.applicationIconImage = nil; return }
    NSApp.applicationIconImage = NSImage(size: NSSize(width: 512, height: 512), flipped: false) { _ in
        let r = NSRect(x: 50, y: 50, width: 412, height: 412)
        NSBezierPath(roundedRect: r, xRadius: 92, yRadius: 92).addClip()
        NSColor(srgbRed: 1, green: 0.89, blue: 0.627, alpha: 1).setFill(); r.fill()
        NSColor(srgbRed: 1, green: 0.992, blue: 0.973, alpha: 1).setFill(); NSRect(x: 50, y: 50, width: 412, height: 126).fill()
        NSColor(srgbRed: 0.85, green: 0.604, blue: 0.239, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 146, y: 108, width: 220, height: 15), xRadius: 7, yRadius: 7).fill()
        NSBezierPath(roundedRect: NSRect(x: 146, y: 80, width: 130, height: 15), xRadius: 7, yRadius: 7).fill()
        let w: CGFloat = 400, h = w * 190 / 260
        dog.draw(in: NSRect(x: 256 - w / 2, y: 176 - w * 25 / 260, width: w, height: h))
        return true
    }
}
