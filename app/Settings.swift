// 세세한 설정: 메뉴 막대 왼쪽 위 앱 이름 › 설정… (⌘,)
import SwiftUI

struct SettingsView: View {
    @AppStorage(UI.key) var look = "warm"
    @EnvironmentObject var c: Controller
    @ObservedObject var ui = LangStore.shared
    @AppStorage("words") var words = ""
    @AppStorage("silenceStop") var silenceStop = 20
    @AppStorage("welcomeDone") var welcomeDone = true
    @AppStorage("onbStep") var onbStep = 0
    var locked: Bool { c.busy || c.jobsRunning }

    var body: some View {
        TabView {
            Form {
                Section {
                    Picker(L("분위기"), selection: $look) {
                        Text(L("포근하게")).tag("warm"); Text(L("차분하게")).tag("calm")
                    }.pickerStyle(.segmented)
                } footer: { foot(L("포근하게는 강아지가 함께하는 밝은 화면, 차분하게는 어두운 화면이에요. 녹화 중에도 바꿀 수 있어요.")) }
                Section {
                    Picker(L("화면 언어"), selection: Binding(get: { ui.code }, set: { ui.set($0) })) {
                        Text(verbatim: "한국어").tag("ko"); Text(verbatim: "日本語").tag("ja"); Text(verbatim: "English").tag("en")
                    }.disabled(locked)
                } footer: { foot(L("앱 화면과 회의록에 쓰는 말이에요. 받아쓸 언어는 첫 화면에서 골라요.")) }
                Section {
                    LabeledContent(L("저장 폴더")) {
                        Text(verbatim: (c.outDir.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        Button(L("바꾸기…")) { c.chooseFolder() }.disabled(c.busy)
                    }
                } footer: { foot(L("이미 있는 기록은 옮기지 않아요.")) }
                Section { Button(L("처음 안내 다시 보기")) { onbStep = 0; welcomeDone = false; showMain() }.disabled(locked) }
            }.formStyle(.grouped).tabItem { Label(L("일반"), systemImage: "gearshape") }

            Form {
                Section {
                    TextField(L("자주 나오는 이름"), text: $words, prompt: Text(verbatim: "SemRec, 小澤, NEMIMI"), axis: .vertical).lineLimit(2...4)
                } footer: { foot(L("사람·회사·제품 이름을 쉼표로 나눠 적어 두면 더 정확하게 받아써요. 슬라이드에 적힌 말은 자동으로 들어가요.")) }
                Section {
                    Picker(L("소리가 없으면 자동 종료"), selection: $silenceStop) {
                        ForEach([10, 20, 40, 60], id: \.self) { Text(L("\($0)분 뒤")).tag($0) }
                        Text(L("안 함")).tag(0)
                    }
                } footer: { foot(L("종료를 깜빡했을 때 녹화를 끝내 줘요. 일시정지 중에는 끝내지 않아요.")) }
            }.formStyle(.grouped).tabItem { Label(L("녹화·받아쓰기"), systemImage: "waveform") }

            Form {
                Section {
                    LabeledContent(L("녹화가 잘 안 되나요?")) { Button(L("점검 시작")) { showMain(); c.showDiag = true; c.runDoctor() }.disabled(c.busy) }
                } footer: { foot(L("권한, 소리, 받아쓰기를 차례로 확인해요.")) }
                Section {
                    LabeledContent(L("화면과 소리")) { Button(L("Mac 설정 열기")) { openPrivacy("Privacy_ScreenCapture") } }
                    LabeledContent(L("마이크")) { Button(L("Mac 설정 열기")) { openPrivacy("Privacy_Microphone") } }
                } header: { Text(L("권한")) }
            }.formStyle(.grouped).tabItem { Label(L("문제 해결"), systemImage: "stethoscope") }
        }
        .frame(width: 520, height: 450).preferredColorScheme(UI.scheme).tint(UI.accent)
    }
    func foot(_ t: String) -> some View { Text(t).font(.system(size: 11)).foregroundStyle(.secondary) }
}

/// 기본 창을 앞으로
@MainActor func showMain() {
    NSApp.activate(ignoringOtherApps: true)
    NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }?.makeKeyAndOrderFront(nil)
}
