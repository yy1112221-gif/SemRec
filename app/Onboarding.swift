// 처음 안내: 한 화면에 하나씩. 언어 → 분위기 → 받아쓸 언어 → 저장 폴더 → 장점 네 장 → 권한 → 시작
import AppKit
import AVFoundation
import SwiftUI

struct OnboardingView: View {
    @AppStorage(UI.key) var look = "warm"
    @EnvironmentObject var c: Controller
    @ObservedObject var ui = LangStore.shared
    @AppStorage("welcomeDone") var welcomeDone = false
    @AppStorage("onbStep") var step = 0          // 권한 때문에 앱을 다시 열어도 하던 단계부터
    @AppStorage("lang") var lang = "ja-JP"
    @AppStorage("askedScreen") var askedScreen = false
    @State var forward = true
    @State var screenOK = CGPreflightScreenCaptureAccess()
    @State var micState = AVCaptureDevice.authorizationStatus(for: .audio)
    let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    static let last = 9

    var body: some View {
        ZStack {
            Aurora(step: step)
            VStack(spacing: 0) {
                page
                    .id(step)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: forward ? 46 : -46)),
                                            removal: .opacity.combined(with: .offset(x: forward ? -46 : 46))))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                bar
            }
            .padding(.horizontal, 44).padding(.top, 40).padding(.bottom, 26)
        }
        .frame(width: 720, height: 520)
        .preferredColorScheme(UI.scheme).tint(UI.accent)
        .onReceive(tick) { _ in
            guard step == 8 else { return }
            screenOK = CGPreflightScreenCaptureAccess(); micState = AVCaptureDevice.authorizationStatus(for: .audio)
        }
    }

    func go(_ n: Int) {
        forward = n > step
        withAnimation(.spring(duration: 0.55, bounce: 0.12)) { step = min(Self.last, max(0, n)) }
    }
    func finish(check: Bool) {
        welcomeDone = true; step = 0
        if check { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { c.showDiag = true; c.runDoctor() } }
    }

    // MARK: 아래 줄 — 뒤로 · 점 · 다음

    var bar: some View {
        HStack {
            Button(action: { go(step - 1) }) {
                Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold)).foregroundStyle(UI.ink.opacity(UI.warm ? 0.82 : 0.7))
                    .frame(width: 34, height: 34).background(UI.pane(0.08), in: Circle()).contentShape(Circle())
            }.buttonStyle(.plain).opacity(step > 0 ? 1 : 0).disabled(step == 0).help(L("이전"))
                .frame(width: 170, alignment: .leading)
            Spacer()
            HStack(spacing: 7) {
                ForEach(0...Self.last, id: \.self) { i in
                    Capsule().fill(UI.ink.opacity(i == step ? 0.95 : 0.25)).frame(width: i == step ? 20 : 6, height: 6)
                }
            }
            Spacer()
            ZStack(alignment: .trailing) {
                Color.clear
                if step == Self.last {
                    pill(L("점검하고 시작"), primary: true) { finish(check: true) }
                } else if step > 0 {
                    pill(step == 8 && !screenOK ? L("나중에") : L("다음"), primary: step != 8 || screenOK) { go(step + 1) }
                }
            }.frame(width: 170, alignment: .trailing)
        }.frame(height: 40)
    }

    func pill(_ t: String, primary: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(t).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(primary ? (UI.warm ? Color.white : .black) : UI.ink.opacity(0.85))
                .padding(.horizontal, 22).padding(.vertical, 10)
                .background(primary ? (UI.warm ? UI.cocoa : Color.white) : UI.pane(0.12), in: Capsule()).contentShape(Capsule())
        }.buttonStyle(.plain).keyboardShortcut(primary ? KeyboardShortcut.defaultAction : nil)
    }

    // MARK: 화면들

    @ViewBuilder var page: some View {
        switch step {
        case 0:
            // 어느 언어 사용자든 읽게, 이 장만 번역하지 않고 세 언어를 함께
            VStack(spacing: 26) {
                if UI.warm { DogOnCard(mood: .peek) { Text(verbatim: "안녕 · やあ · Hi").font(UI.title(17)) } } else { BigGlyph() }
                VStack(spacing: 8) {
                    Text(verbatim: "Choose your language").font(UI.title(28)).foregroundStyle(UI.ink)
                    Text(verbatim: "言語を選んでください   ·   언어를 고르세요").font(.system(size: 14)).foregroundStyle(UI.ink.opacity(UI.warm ? 0.82 : 0.65))
                }
                HStack(spacing: 14) {
                    ForEach([("ja", "日本語", "セミナー記録"), ("en", "English", "Seminar Recorder"), ("ko", "한국어", "세미나 기록")], id: \.0) { l in
                        choice(title: l.1, sub: l.2, on: ui.code == l.0) {
                            ui.set(l.0)
                            // 받아쓸 언어의 처음 값. 이미 쓰던 사람이 안내를 다시 볼 때는 고른 값을 지킨다
                            if UserDefaults.standard.object(forKey: "outDir") == nil { lang = ["ko": "ko-KR", "ja": "ja-JP", "en": "en-US"][l.0] ?? lang }
                            go(1)
                        }
                    }
                }
            }
        case 1:
            words(L("어떤 분위기가 좋아요?"), L("고르면 바로 바뀌어요. 나중에 설정에서도 바꿀 수 있어요."), artHeight: 0) { EmptyView() } below: {
                HStack(spacing: 18) {
                    mood("warm", L("포근하게"), L("강아지가 함께해요"))
                    mood("calm", L("차분하게"), L("어두운 화면이에요"))
                }
            }
        case 2:
            words(L("주로 어떤 말을 듣나요?"), L("이 언어로 받아써요. 녹화할 때마다 바꿀 수 있어요.")) { Bubbles() } below: {
                HStack(spacing: 14) {
                    choice(title: L("일본어"), sub: "日本語", on: lang == "ja-JP") { lang = "ja-JP" }
                    choice(title: L("영어"), sub: "English", on: lang == "en-US") { lang = "en-US" }
                    choice(title: L("한국어"), sub: "한국어", on: lang == "ko-KR") { lang = "ko-KR" }
                }
            }
        case 3:
            words(L("회의록은 여기에 모여요"), L("날짜와 이름으로 폴더가 하나씩 생겨요.")) { FolderArt() } below: {
                HStack(spacing: 12) {
                    Image(systemName: "folder.fill").foregroundStyle(UI.accent)
                    Text(verbatim: (c.outDir.path as NSString).abbreviatingWithTildeInPath).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(L("바꾸기…")) { c.chooseFolder() }.buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(UI.ink)
                }.padding(.horizontal, 16).frame(width: 430, height: 48).background(UI.pane(0.08), in: RoundedRectangle(cornerRadius: 14))
            }
        case 4:
            words(UI.warm ? L("세미나, 제가 물어 올게요") : L("틀어 두기만 하세요"), L("소리와, 바뀐 슬라이드만 남겨요.\n영상을 통째로 찍지 않아 아주 가벼워요.")) { if UI.warm { DogOnCard(mood: .open) { HStack(spacing: 18) { Wave(bars: 9, width: 5, height: 34, color: UI.honey); Image(systemName: "rectangle.on.rectangle").font(.system(size: 26)) } } } else { CaptureArt() } } below: { EmptyView() }
        case 5:
            words(L("끝나면 회의록이 나와요"), L("슬라이드, 그때 한 말, 사람들의 반응이\n시간 순서로 PDF 하나에 모여요.")) { MinutesArt() } below: { EmptyView() }
        case 6:
            words(L("소리를 꺼도 녹음은 계속돼요"), L("「무음」으로 두면 나만 안 들려요.\n회의 앱을 골라 녹화하면 음악을 틀어도 섞이지 않아요.")) { MuteArt() } below: { EmptyView() }
        case 7:
            words(L("이 Mac 밖으로 나가지 않아요"), L("받아쓰기도 이 Mac 안에서 해요.\n녹음도 대본도 인터넷으로 보내지 않아요.")) { if UI.warm { DogLaptop() } else { PrivateArt() } } below: { EmptyView() }
        case 8:
            words(L("두 가지만 허용해 주세요"), L("Mac이 물어보면 「허용」을 눌러 주세요."), artHeight: 84) {
                Image(systemName: screenOK ? "checkmark.shield.fill" : "hand.raised.fill").font(.system(size: 52)).foregroundStyle(UI.ink)
                    .contentTransition(.symbolEffect(.replace))
            } below: {
                VStack(spacing: 10) {
                    permit("rectangle.dashed.badge.record", L("화면과 소리"), L("슬라이드와 소리를 남기려면 꼭 필요해요"), ok: screenOK, act: askScreen)
                    permit("mic.fill", L("마이크"), L("내 목소리도 남길 때만. 나중에 해도 돼요"), ok: micState == .authorized, act: askMic)
                    if askedScreen && !screenOK {
                        HStack(spacing: 6) {
                            Text(L("설정에서 켰는데 그대로인가요?")).foregroundStyle(UI.ink.opacity(UI.warm ? 0.82 : 0.6))
                            Button(L("앱 다시 열기")) { relaunchApp() }.buttonStyle(.plain).foregroundStyle(UI.ink).underline()
                        }.font(.system(size: 12))
                    }
                }
            }
        default:
            words(L("준비 끝!"), L("처음 한 번, 소리가 잘 들어오는지 10초쯤 점검해 볼게요.")) { if UI.warm { DogOnCard(mood: .smile) { Image(systemName: "checkmark").font(.system(size: 28, weight: .bold)) } } else { BigGlyph() } } below: {
                VStack(spacing: 14) {
                    Button(L("점검 없이 바로 시작")) { finish(check: false) }.buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(UI.ink.opacity(UI.warm ? 0.82 : 0.7)).underline()
                    if !isAppleChip {
                        Text(L("Intel Mac입니다. 녹화는 되지만 받아쓰기가 안 되거나 느릴 수 있습니다 (시험해 보지 않음)."))
                            .font(.system(size: 12)).foregroundStyle(UI.warn).multilineTextAlignment(.center)
                    }
                }
            }
        }
    }

    func words<A: View, B: View>(_ title: String, _ sub: String, artHeight: CGFloat = 190, @ViewBuilder _ art: () -> A, @ViewBuilder below: () -> B) -> some View {
        VStack(spacing: 0) {
            art().frame(height: artHeight).padding(.bottom, 24)
            Text(title).font(UI.title(28)).multilineTextAlignment(.center)
            Text(sub).font(.system(size: 14.5)).foregroundStyle(UI.ink.opacity(UI.warm ? 0.82 : 0.68)).multilineTextAlignment(.center).lineSpacing(4).padding(.top, 10)
            below().padding(.top, 22)
        }
        .foregroundStyle(UI.ink).fixedSize(horizontal: false, vertical: true)
    }

    func choice(title: String, sub: String, on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            VStack(spacing: 5) {
                Text(verbatim: title).font(.system(size: 17, weight: .semibold))
                Text(verbatim: sub).font(.system(size: 11.5)).foregroundStyle(UI.ink.opacity(UI.warm ? 0.82 : 0.55))
            }
            .foregroundStyle(UI.ink).frame(width: 150, height: 76)
            .background(UI.pane(on ? 0.2 : 0.07), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(UI.ink.opacity(on ? 0.75 : 0.12), lineWidth: on ? 1.5 : 1))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    /// 분위기 견본. 지금 분위기와 상관없이 늘 제 색으로 보인다
    func mood(_ id: String, _ title: String, _ sub: String) -> some View {
        let on = (look == "calm" ? "calm" : "warm") == id
        return Button(action: { withAnimation(.easeInOut(duration: 0.4)) { look = id } }) {
            VStack(spacing: 0) {
                Group {
                    if id == "warm" {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            DogFace(mood: .peek, width: 128)
                            Capsule().fill(UI.cocoa).frame(width: 150, height: 18).padding(.top, 8)
                                .frame(width: 186, height: 52).background(UI.paper, in: UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14))
                        }.frame(maxWidth: .infinity).background(UI.butter)
                    } else {
                        VStack(alignment: .leading, spacing: 14) {
                            Capsule().fill(.white.opacity(0.3)).frame(width: 96, height: 6)
                            Capsule().fill(Color(red: 0.24, green: 0.48, blue: 0.98)).frame(width: 150, height: 18)
                        }.padding(18).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(red: 0.055, green: 0.055, blue: 0.065))
                    }
                }.frame(height: 142).clipShape(RoundedRectangle(cornerRadius: 14))
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 15, weight: .semibold))
                        Text(sub).font(.system(size: 12)).foregroundStyle(UI.dim)
                    }
                    Spacer()
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 18)).opacity(on ? 1 : 0.4)
                }.padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 4)
            }
            .foregroundStyle(UI.ink).padding(8).frame(width: 256)
            .background(UI.pane(on ? 0.2 : 0.07), in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(UI.ink.opacity(on ? 0.85 : 0.12), lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }

    func permit(_ icon: String, _ title: String, _ sub: String, ok: Bool, act: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 17)).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(sub).font(.system(size: 12)).foregroundStyle(UI.ink.opacity(UI.warm ? 0.82 : 0.6))
            }
            Spacer()
            if ok { Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(UI.warm ? UI.c(0x3E7A3A) : .green) }
            else { Button(L("허용하기"), action: act).buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(UI.warm ? Color.white : .black)
                .padding(.horizontal, 14).padding(.vertical, 7).background(UI.warm ? UI.cocoa : .white, in: Capsule()) }
        }
        .padding(.horizontal, 18).frame(width: 500, height: 64).background(UI.pane(0.08), in: RoundedRectangle(cornerRadius: 16))
    }

    func askScreen() {
        // 시스템 창은 처음 한 번만 뜬다. 그 뒤로는 설정 화면을 연다
        if askedScreen { openPrivacy("Privacy_ScreenCapture") } else { askedScreen = true; screenOK = CGRequestScreenCaptureAccess() }
    }
    func askMic() {
        if micState == .notDetermined { AVCaptureDevice.requestAccess(for: .audio) { _ in } } else { openPrivacy("Privacy_Microphone") }
    }
    var isAppleChip: Bool {
        var r: Int32 = 0; var n = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &r, &n, nil, 0) == 0 && r == 1
    }
}

func openPrivacy(_ anchor: String) {
    if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") { NSWorkspace.shared.open(u) }
}

/// 앱을 다시 연다 (권한은 다시 열어야 적용됨). 녹화·정리 중에는 부르지 않는다
func relaunchApp() {
    let cfg = NSWorkspace.OpenConfiguration(); cfg.createsNewApplicationInstance = true
    NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg) { _, err in
        guard err == nil else { return }
        DispatchQueue.main.async {
            for w in NSApp.windows { if let sh = w.attachedSheet { w.endSheet(sh) } }   // 시트가 있으면 종료가 막힌다
            NSApp.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { exit(0) }
        }
    }
}

// MARK: - 배경과 그림 (안내가 떠 있는 동안만 움직인다)

/// 천천히 흐르는 어두운 빛. 단계마다 빛깔이 조금씩 바뀐다
struct Aurora: View {
    let step: Int
    @Environment(\.accessibilityReduceMotion) var still
    static let tones: [(Color, Color)] = [
        (c(0.13, 0.33, 0.95), c(0.02, 0.55, 0.72)), (c(0.12, 0.36, 0.93), c(0.02, 0.58, 0.64)), (c(0.10, 0.42, 0.90), c(0.00, 0.60, 0.55)), (c(0.05, 0.45, 0.75), c(0.10, 0.62, 0.45)),
        (c(0.12, 0.32, 0.95), c(0.00, 0.55, 0.80)), (c(0.85, 0.42, 0.18), c(0.22, 0.30, 0.90)), (c(0.45, 0.22, 0.85), c(0.10, 0.35, 0.95)),
        (c(0.02, 0.50, 0.48), c(0.08, 0.28, 0.70)), (c(0.13, 0.33, 0.95), c(0.02, 0.50, 0.65)), (c(0.16, 0.42, 1.00), c(0.90, 0.48, 0.22))]
    static func c(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r, green: g, blue: b) }
    var body: some View {
        if UI.warm { (step == 7 ? UI.sky : UI.butter).animation(.easeInOut(duration: 0.6), value: step).ignoresSafeArea() } else { flow }
    }
    @ViewBuilder var flow: some View {
        let (a, b) = Self.tones[min(step, Self.tones.count - 1)]
        TimelineView(.animation(minimumInterval: 1 / 20, paused: still)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            GeometryReader { g in
                let w = g.size.width, h = g.size.height
                ZStack {
                    Color(red: 0.025, green: 0.03, blue: 0.06)
                    glow(a, 520).position(x: w * (0.25 + 0.10 * sin(t * 0.23)), y: h * (0.12 + 0.10 * cos(t * 0.19)))
                    glow(b, 460).position(x: w * (0.82 + 0.08 * cos(t * 0.17)), y: h * (0.34 + 0.12 * sin(t * 0.21)))
                    glow(a.opacity(0.7), 420).position(x: w * (0.55 + 0.14 * sin(t * 0.13 + 2)), y: h * (1.05 + 0.05 * cos(t * 0.2)))
                    LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .center, endPoint: .bottom)
                }
            }
        }
        .animation(.easeInOut(duration: 1.2), value: step)
        .clipped().ignoresSafeArea()
    }
    func glow(_ col: Color, _ d: CGFloat) -> some View {
        Circle().fill(RadialGradient(colors: [col.opacity(0.62), col.opacity(0.22), .clear], center: .center, startRadius: 0, endRadius: d / 2)).frame(width: d, height: d)
    }
}

/// 움직이는 소리 막대
struct Wave: View {
    var bars = 9, width: CGFloat = 6, height: CGFloat = 70, color: Color = UI.ink
    @Environment(\.accessibilityReduceMotion) var still
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(spacing: width * 0.8) {
                ForEach(0..<bars, id: \.self) { i in
                    let v = 0.5 + 0.5 * sin(t * 3.1 + Double(i) * 1.7) * cos(t * 1.3 + Double(i) * 0.9)
                    Capsule().fill(color).frame(width: width, height: height * (0.18 + 0.82 * v))
                }
            }.frame(height: height)
        }
    }
}

struct BigGlyph: View {
    @State var on = false
    var body: some View {
        HStack(spacing: 14) {
            Wave(bars: 3, width: 10, height: 74, color: UI.accent)
            VStack(alignment: .leading, spacing: 11) {
                ForEach(Array([52.0, 36, 45].enumerated()), id: \.0) { i, w in
                    Capsule().fill(.white).frame(width: on ? w : 8, height: 10).animation(.spring(duration: 0.8).delay(0.15 * Double(i)), value: on)
                }
            }.frame(width: 54, alignment: .leading)
        }
        .frame(width: 150, height: 130)
        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 34))
        .overlay(RoundedRectangle(cornerRadius: 34).strokeBorder(.white.opacity(0.16)))
        .shadow(color: UI.accent.opacity(0.5), radius: 34)
        .onAppear { on = true }
    }
}

struct Bubbles: View {
    @State var on = false
    var body: some View {
        ZStack {
            bubble("こんにちは", .white, .black).offset(x: on ? -120 : -60, y: -34).opacity(on ? 1 : 0)
            bubble("Hello", UI.accent, .white).offset(x: on ? 96 : 40, y: -8).opacity(on ? 1 : 0)
            bubble("안녕하세요", UI.warm ? UI.sky : .white.opacity(0.2), UI.ink).offset(x: on ? -30 : 0, y: 48).opacity(on ? 1 : 0)
        }.onAppear { withAnimation(.spring(duration: 0.9, bounce: 0.35)) { on = true } }
    }
    func bubble(_ t: String, _ bg: Color, _ fg: Color) -> some View {
        Text(verbatim: t).font(.system(size: 21, weight: .semibold)).foregroundStyle(fg).padding(.horizontal, 24).padding(.vertical, 14)
            .background(bg, in: RoundedRectangle(cornerRadius: 24)).shadow(color: UI.warm ? UI.cocoa.opacity(0.14) : .black.opacity(0.3), radius: 14, y: 8)
    }
}

/// 흰 종이 한 장 (회의록 모양)
struct Sheet: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RoundedRectangle(cornerRadius: 4).fill(UI.accent.opacity(0.85)).frame(height: 40)
            ForEach([1.0, 0.85, 0.95, 0.6], id: \.self) { w in GeometryReader { g in Capsule().fill(.black.opacity(0.18)).frame(width: g.size.width * w, height: 5) }.frame(height: 5) }
        }
        .padding(10).frame(width: 92, height: 116, alignment: .top).background(.white, in: RoundedRectangle(cornerRadius: 9)).compositingGroup().shadow(color: UI.warm ? UI.cocoa.opacity(0.14) : .black.opacity(0.35), radius: 14, y: 8)
    }
}

struct FolderArt: View {
    @State var on = false
    var body: some View {
        ZStack {
            Sheet().rotationEffect(.degrees(on ? -11 : 0)).offset(x: on ? -58 : 0, y: on ? -26 : 34)
            Sheet().rotationEffect(.degrees(on ? 10 : 0)).offset(x: on ? 58 : 0, y: on ? -26 : 34)
            Sheet().offset(y: on ? -36 : 34)
            UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: 20, bottomTrailingRadius: 20, topTrailingRadius: 12)
                .fill(LinearGradient(colors: UI.warm ? [UI.c(0xE3AC55), UI.honey] : [Color(red: 0.36, green: 0.60, blue: 1), UI.accent], startPoint: .top, endPoint: .bottom))
                .frame(width: 236, height: 96).offset(y: 46).shadow(color: UI.warm ? UI.cocoa.opacity(0.14) : .black.opacity(0.4), radius: 16, y: 8)
        }.onAppear { withAnimation(.spring(duration: 0.9, bounce: 0.35).delay(0.1)) { on = true } }
    }
}

struct CaptureArt: View {
    @State var n = 0
    let t = Timer.publish(every: 1.1, on: .main, in: .common).autoconnect()
    var body: some View {
        HStack(spacing: 34) {
            Wave(bars: 9, width: 7, height: 96)
            Image(systemName: "plus").font(.system(size: 20, weight: .bold)).foregroundStyle(.white.opacity(0.5))
            ZStack {
                ForEach(0..<3, id: \.self) { i in
                    let d = (i - n % 3 + 3) % 3      // 0 = 맨 앞
                    slide(i).scaleEffect(1 - 0.09 * CGFloat(d)).offset(x: CGFloat(d) * 24, y: CGFloat(d) * -13).opacity(1 - 0.28 * Double(d)).zIndex(Double(3 - d))
                }
            }.frame(width: 240)
        }
        .onReceive(t) { _ in withAnimation(.spring(duration: 0.6, bounce: 0.2)) { n += 1 } }
    }
    func slide(_ i: Int) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Capsule().fill([UI.accent, .orange, .teal][i]).frame(width: 74, height: 9)
            HStack(alignment: .bottom, spacing: 9) {
                ForEach(0..<4, id: \.self) { k in RoundedRectangle(cornerRadius: 3).fill([UI.accent, .orange, .teal][i].opacity(0.3 + 0.18 * Double(k))).frame(width: 24, height: CGFloat([[30, 48, 40, 62], [56, 34, 60, 44], [24, 38, 52, 66]][i][k])) }
            }
        }
        .padding(16).frame(width: 196, height: 126, alignment: .topLeading).background(.white, in: RoundedRectangle(cornerRadius: 12)).compositingGroup().shadow(color: UI.warm ? UI.cocoa.opacity(0.14) : .black.opacity(0.35), radius: 14, y: 8)
    }
}

struct MinutesArt: View {
    @State var k = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Capsule().fill(UI.accent).frame(width: 3, height: 13)
                Text(L("슬라이드 \(3)")).font(.system(size: 11, weight: .bold)).foregroundStyle(.black)
                Spacer(); Text(verbatim: "12:40 – 14:05").font(.system(size: 9)).foregroundStyle(.gray)
            }
            HStack(alignment: .bottom, spacing: 6) {
                ForEach([18.0, 30, 24, 40, 34], id: \.self) { h in RoundedRectangle(cornerRadius: 2).fill(UI.accent.opacity(0.35 + h / 80)).frame(width: 18, height: h) }
            }.frame(width: 190, height: 54, alignment: .bottom).padding(.bottom, 6).background(Color(white: 0.95), in: RoundedRectangle(cornerRadius: 5)).opacity(k > 0 ? 1 : 0)
            line("12:41", L("상대"), UI.accent, 210, L("끄덕임") + " ×3").opacity(k > 1 ? 1 : 0).offset(y: k > 1 ? 0 : 8)
            line("13:02", L("나"), .teal, 150, nil).opacity(k > 2 ? 1 : 0).offset(y: k > 2 ? 0 : 8)
            line("13:20", L("상대"), UI.accent, 180, L("웃음")).opacity(k > 3 ? 1 : 0).offset(y: k > 3 ? 0 : 8)
        }
        .padding(16).frame(width: 420, height: 190, alignment: .top).background(.white, in: RoundedRectangle(cornerRadius: 12)).compositingGroup().shadow(color: UI.warm ? UI.cocoa.opacity(0.14) : .black.opacity(0.4), radius: 24, y: 12)
        .onAppear { for i in 1...4 { withAnimation(.spring(duration: 0.5).delay(0.35 * Double(i))) { k = i } } }
    }
    func line(_ t: String, _ who: String, _ col: Color, _ w: CGFloat, _ r: String?) -> some View {
        HStack(spacing: 9) {
            Text(verbatim: t).font(.system(size: 9)).foregroundStyle(.gray)
            Text(verbatim: who).font(.system(size: 10, weight: .bold)).foregroundStyle(col).frame(width: 32, alignment: .leading)
            Capsule().fill(.black.opacity(0.2)).frame(width: w, height: 6)
            Spacer()
            if let r { Text(verbatim: r).font(.system(size: 9.5, weight: .medium)).foregroundStyle(Color(red: 0.55, green: 0.33, blue: 0.02)).padding(.horizontal, 7).padding(.vertical, 3).background(Color(red: 1, green: 0.93, blue: 0.78), in: Capsule()) }
        }.frame(height: 17)
    }
}

struct MuteArt: View {
    var body: some View {
        HStack(spacing: 26) {
            round("speaker.slash.fill", UI.pane(0.14), UI.ink)
            Wave(bars: 13, width: 6, height: 84)
            ZStack { round("record.circle", Color(red: 0.92, green: 0.22, blue: 0.25), .white) }
        }
    }
    func round(_ i: String, _ bg: Color, _ fg: Color) -> some View {
        Image(systemName: i).font(.system(size: 34)).foregroundStyle(fg).frame(width: 92, height: 92).background(bg, in: Circle()).shadow(color: UI.warm ? UI.cocoa.opacity(0.14) : .black.opacity(0.3), radius: 14, y: 8)
    }
}

struct PrivateArt: View {
    @State var on = false
    var body: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { i in
                Circle().strokeBorder(.white.opacity(0.20 - 0.05 * Double(i)), lineWidth: 1.5).frame(width: 110 + 52 * CGFloat(i)).scaleEffect(on ? 1 : 0.7)
                    .animation(.easeInOut(duration: 2).repeatForever(autoreverses: true).delay(0.2 * Double(i)), value: on)
            }
            Image(systemName: "laptopcomputer").font(.system(size: 92, weight: .light)).foregroundStyle(.white)
            Image(systemName: "lock.fill").font(.system(size: 26)).foregroundStyle(.white).offset(y: -8)
        }.onAppear { on = true }
    }
}

// MARK: - 포근한 화면의 그림

struct DogOnCard<V: View>: View {
    let mood: DogFace.Mood
    @ViewBuilder var inside: () -> V
    var body: some View {
        VStack(spacing: 0) {
            DogFace(mood: mood, width: mood == .open ? 190 : 210)
            inside().foregroundStyle(UI.cocoa).padding(.top, 14)
                .frame(width: 300, height: 72).background(UI.paper, in: RoundedRectangle(cornerRadius: 22))
        }
    }
}

struct DogLaptop: View {
    var body: some View {
        VStack(spacing: 0) {
            DogFace(mood: .sleep, width: 200)
            Image(systemName: "lock.fill").font(.system(size: 24)).foregroundStyle(UI.butter).padding(.top, 8)
                .frame(width: 270, height: 84).background(UI.cocoa, in: UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14))
            UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10).fill(UI.c(0x7A5140)).frame(width: 330, height: 10)
        }
    }
}
