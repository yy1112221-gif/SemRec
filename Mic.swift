// 내 마이크 녹음 (면접·면담용) → mic.m4a
// 상대 소리(audio.m4a)와 같은 시계(t0)를 쓰고, 소리가 없던 시간은 무음으로 채워 두 파일의 시각을 맞춘다.
import AVFoundation
import CoreMedia
import Foundation

final class MicRecorder {
    let url: URL
    var t0: CMTime               // 일시정지한 만큼 뒤로 밀린다 (q 위에서만 바꾼다)
    var hold = false             // 녹화 전체가 일시정지 중
    var from = CMTime.zero       // 이보다 먼저 들어온 소리는 버린다 (일시정지 중의 것)
    let q: DispatchQueue
    let onPeak: (Float) -> Void
    private let engine = AVAudioEngine()
    private var file: AVAudioFile?
    private var conv: AVAudioConverter?
    private(set) var frames: Int64 = 0
    private var closed = false

    init(url: URL, t0: CMTime, queue: DispatchQueue, onPeak: @escaping (Float) -> Void) {
        self.url = url
        self.t0 = t0
        self.q = queue
        self.onPeak = onPeak
    }

    /// 마이크 권한을 묻고(처음 한 번) 녹음을 시작한다
    static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    func start() throws {
        let f = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else { throw TapError(msg: L("마이크를 찾지 못했습니다")) }
        guard let c = AVAudioConverter(from: fmt, to: f.processingFormat) else { throw TapError(msg: L("마이크 소리 변환기를 만들지 못했습니다")) }
        file = f
        conv = c
        input.installTap(onBus: 0, bufferSize: 4096, format: fmt) { [weak self] buf, when in
            guard let self, let copy = MicRecorder.copy(buf) else { return }
            let host = when.isHostTimeValid ? when.hostTime : mach_absolute_time()
            self.q.async { self.handle(copy, host) }   // q.sync 는 정지할 때 교착될 수 있어 async
        }
        engine.prepare()
        try engine.start()
    }

    static func copy(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let n = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: b.frameLength) else { return nil }
        n.frameLength = b.frameLength
        let src = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: b.audioBufferList))
        let dst = UnsafeMutableAudioBufferListPointer(n.mutableAudioBufferList)
        for i in 0..<min(src.count, dst.count) {
            if let s = src[i].mData, let d = dst[i].mData { memcpy(d, s, Int(min(src[i].mDataByteSize, dst[i].mDataByteSize))) }
        }
        return n
    }

    /// q 위에서
    private func handle(_ buf: AVAudioPCMBuffer, _ host: UInt64) {
        guard !closed, !hold, let f = file, let c = conv else { return }
        let at = CMClockMakeHostTimeFromSystemUnits(host)
        if at < from { return }
        pad(to: (at - t0).seconds)
        if let ch = buf.floatChannelData {
            var peak: Float = 0
            for i in 0..<Int(buf.frameLength) { peak = max(peak, abs(ch[0][i])) }
            onPeak(peak)
        }
        let cap = AVAudioFrameCount(Double(buf.frameLength) * 16000 / buf.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: cap) else { return }
        var given = false
        var err: NSError?
        c.convert(to: out, error: &err) { _, st in
            if given { st.pointee = .noDataNow; return nil }
            given = true
            st.pointee = .haveData
            return buf
        }
        if out.frameLength > 0, (try? f.write(from: out)) != nil { frames += Int64(out.frameLength) }
    }

    func pad(to sec: Double) {
        guard let f = file, sec.isFinite else { return }
        var gap = Int64(sec * 16000) - frames
        guard gap > 1600 else { return }
        while gap > 0 {
            let n = AVAudioFrameCount(min(gap, 16000))
            guard let z = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n) else { return }
            z.frameLength = n
            guard (try? f.write(from: z)) != nil else { return }
            frames += Int64(n)
            gap -= Int64(n)
        }
    }

    /// 녹화 중 잠깐 끄기: 마이크 장치를 실제로 멈춘다 (메뉴 막대 마이크 표시도 꺼짐). 다시 켜면 그 사이는 무음으로 채워져 시각이 맞는다
    private(set) var paused = false
    func pause() { guard !paused else { return }; paused = true; engine.pause() }
    func resume() throws { guard paused else { return }; try engine.start(); paused = false }

    /// q 밖에서 호출
    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    /// q 위에서 호출: 끝 시각까지 무음 채우고 파일 닫기
    func finish(at sec: Double) {
        guard !closed else { return }
        pad(to: sec)
        closed = true
        file?.close()
        file = nil
    }
}
