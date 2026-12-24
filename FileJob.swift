import Foundation
import AVFoundation

// 음성 파일 받아쓰기: semrec file <출력폴더> --src <음성파일> [--lang ja-JP] [--title 제목] [--material 자료]
// 맥북·아이폰 음성 메모(m4a·qta), mp3, wav 등을 대본으로 만든다.
// 원본은 읽기만 하고 복사하지 않는다. 출력폴더에는 대본·노트·meta.json 만 생긴다 (수십 KB).
// 원본을 바로 읽지 못하는 형식이면 임시 폴더에 m4a로 바꿔 읽고, 끝나면 그 임시 파일만 지운다.

func runFileTranscribe(dir: URL, args: Args) async throws {
    let fm = FileManager.default
    guard let srcPath = args.opts["src"] else { fail(L("--src <음성파일> 이 필요합니다")) }
    let src = URL(fileURLWithPath: (srcPath as NSString).expandingTildeInPath)
    guard fm.fileExists(atPath: src.path) else { fail(L("음성 파일이 없습니다: \(src.path)")) }
    if fm.fileExists(atPath: dir.appendingPathComponent("transcript.txt").path) { fail(L("이미 대본이 있는 폴더입니다: \(dir.path)")) }
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)

    // 녹음한 때: 파일 안의 기록 날짜 → 없으면 파일 만든 날짜
    let asset = AVURLAsset(url: src)
    var started = (try? fm.attributesOfItem(atPath: src.path)[.creationDate] as? Date) ?? Date()
    if let items = try? await asset.load(.commonMetadata) {
        for it in items where it.commonKey == .commonKeyCreationDate {
            if let d = try? await it.load(.dateValue) { started = d }
            else if let s = try? await it.load(.stringValue), let d = ISO8601DateFormatter().date(from: s) { started = d }
        }
    }
    let dur = (try? await asset.load(.duration).seconds) ?? 0
    let meta: [String: Any] = ["kind": "file", "source": src.path, "started": ISO8601DateFormatter().string(from: started),
                               "duration": dur.isFinite ? Int(dur) : 0]
    try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]).write(to: dir.appendingPathComponent("meta.json"))
    if !fm.fileExists(atPath: dir.appendingPathComponent("slides.tsv").path) {
        fm.createFile(atPath: dir.appendingPathComponent("slides.tsv").path, contents: Data())
    }
    if let m = args.opts["material"] { saveMaterial(m, into: dir) }

    // 원본을 그대로 읽을 수 있으면 그대로 (가장 정확), 아니면 임시 m4a로
    var audio = src
    var tmp: URL?
    if (try? AVAudioFile(forReading: src)) == nil {
        let t = fm.temporaryDirectory.appendingPathComponent("semrec_\(UUID().uuidString).m4a")
        guard let ex = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { fail(L("이 형식은 읽을 수 없습니다: \(src.lastPathComponent)")) }
        print(L("형식 바꾸는 중 (\(src.pathExtension))…"))
        do { try await ex.export(to: t, as: .m4a) } catch { fail(L("형식 바꾸기 실패: \(error.localizedDescription)")) }
        audio = t; tmp = t
    }
    defer { if let t = tmp, t.path.hasPrefix(fm.temporaryDirectory.path) { try? fm.removeItem(at: t) } }
    let words = (args.opts["words"] ?? "").split(whereSeparator: { ",、，\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }
    try await makeNotes(dir: dir, lang: args.opts["lang"] ?? "ja-JP", title: args.opts["title"] ?? src.deletingPathExtension().lastPathComponent,
                        words: words, audio: audio)
    finishReport(dir)
}
