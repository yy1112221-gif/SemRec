// 화면 언어: 앱이 SEMREC_UI(ko/ja/en)로 알려 준 언어의 번역 파일(앱 안 xx.lproj)을 쓴다.
// 한국어 문장이 곧 열쇠라서, 번역이 없거나 터미널에서 직접 돌리면 한국어가 그대로 나온다.
import Foundation

let uiBundle: Bundle = {
    // 한국어도 ko.lproj 를 직접 집는다. .main 에 맡기면 Mac 언어 순서에 따라 영어가 나올 수 있다
    let want = ProcessInfo.processInfo.environment["SEMREC_UI"] ?? "ko"
    let l = ["ko", "ja", "en"].contains(want) ? want : "ko"
    guard let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return .main }
    return Bundle(url: exe.deletingLastPathComponent().appendingPathComponent("\(l).lproj")) ?? .main
}()
func L(_ s: String.LocalizationValue) -> String { String(localized: s, bundle: uiBundle) }
/// String(format:) 용 틀이나, 실행 중에 정해지는 낱말(끄덕임·나·상대 …)
func LF(_ key: String) -> String { uiBundle.localizedString(forKey: key, value: key, table: nil) }

/// 앱에 진행 단계를 알리는 줄 (언어와 무관)
func phaseLine(_ p: String) {
    if ProcessInfo.processInfo.environment["SEMREC_MACHINE"] != nil { print("PHASE\t\(p)") }
}
