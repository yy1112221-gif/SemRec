// macOS 14.2+ 「프로세스 탭」: Mac에서 나는 소리를 장치 출력 전에 가로채서 받는다.
// mute=true 이면 녹음하는 동안 스피커·이어폰으로는 아무 소리도 나가지 않는다(끝나면 자동 복구).
import AVFoundation
import CoreAudio
import Foundation

struct TapError: LocalizedError {
    let msg: String
    var errorDescription: String? { msg }
}

final class SystemTap {
    var tapID = AudioObjectID(kAudioObjectUnknown)
    var aggID = AudioObjectID(kAudioObjectUnknown)
    var procID: AudioDeviceIOProcID?
    var format: AVAudioFormat!
    var desc: CATapDescription?

    private func get<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ value: inout T) -> OSStatus {
        var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var sz = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(obj, &a, 0, nil, &sz, &value)
    }

    /// include 가 nil 이면 Mac 전체 소리, 아니면 그 오디오 프로세스들의 소리만 (무음도 그 프로세스들만)
    func create(mute: Bool, include: [AudioObjectID]? = nil) throws {
        let d = CATapDescription()
        d.name = "semrec"
        if let inc = include {
            d.__processes = inc.map { NSNumber(value: $0) }
            d.isExclusive = false
        } else {
            d.isExclusive = true  // 빈 목록을 「제외」 → 모든 앱의 소리
        }
        d.isMono = true
        d.isMixdown = true
        d.isPrivate = true
        d.muteBehavior = mute ? .mutedWhenTapped : .unmuted
        desc = d
        var st = AudioHardwareCreateProcessTap(d, &tapID)
        guard st == noErr else { throw TapError(msg: "소리 탭을 만들지 못했습니다 (코드 \(st))") }

        var asbd = AudioStreamBasicDescription()
        st = get(tapID, kAudioTapPropertyFormat, &asbd)
        guard st == noErr, let f = AVAudioFormat(streamDescription: &asbd) else { throw TapError(msg: "소리 형식을 읽지 못했습니다 (코드 \(st))") }
        format = f

        var outDev = AudioObjectID(kAudioObjectUnknown)
        _ = get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultSystemOutputDevice, &outDev)
        var uidRef: Unmanaged<CFString>?
        _ = get(outDev, kAudioDevicePropertyDeviceUID, &uidRef)
        let outUID = uidRef?.takeRetainedValue() as String?

        var desc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "semrec-tap",
            kAudioAggregateDeviceUIDKey: "semrec-" + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: d.uuid.uuidString]],
        ]
        // 출력 장치를 붙이지 않는다: 에어팟이 끊기거나 출력이 바뀌어도 녹음이 계속되게 (SEMREC_WITH_OUTPUT=1 이면 예전 방식)
        if let u = outUID, ProcessInfo.processInfo.environment["SEMREC_WITH_OUTPUT"] != nil {
            desc[kAudioAggregateDeviceMainSubDeviceKey] = u
            desc[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: u]]
        }
        st = AudioHardwareCreateAggregateDevice(desc as CFDictionary, &aggID)
        guard st == noErr else { stop(); throw TapError(msg: "녹음용 장치를 만들지 못했습니다 (코드 \(st))") }
        // 실제로 도는 샘플레이트는 녹음용 장치(=출력 장치) 기준. 탭이 알려주는 값과 다를 수 있다 (예: 블루투스 24kHz)
        var rate: Float64 = 0
        if get(aggID, kAudioDevicePropertyNominalSampleRate, &rate) == noErr, rate > 0, rate != format.sampleRate,
           let f2 = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: format.channelCount, interleaved: format.isInterleaved) {
            if ProcessInfo.processInfo.environment["SEMREC_DEBUG"] != nil { print("[dbg] tap \(format.sampleRate) → device \(rate)") }
            format = f2
        }
    }

    /// handler 는 queue 위에서 불린다. 버퍼는 handler 안에서만 유효.
    func start(queue: DispatchQueue, handler: @escaping (AVAudioPCMBuffer, UInt64) -> Void) throws {
        let fmt = format!
        var st = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, queue) { _, inData, inTime, _, _ in
            guard let b = AVAudioPCMBuffer(pcmFormat: fmt, bufferListNoCopy: inData, deallocator: nil), b.frameLength > 0 else { return }
            handler(b, inTime.pointee.mHostTime)
        }
        guard st == noErr else { stop(); throw TapError(msg: "소리 받기를 시작하지 못했습니다 (코드 \(st))") }
        st = AudioDeviceStart(aggID, procID)
        guard st == noErr else { stop(); throw TapError(msg: "소리 받기를 시작하지 못했습니다 (코드 \(st))") }
    }

    func setMute(_ m: Bool) -> OSStatus {
        guard let d = desc, tapID != kAudioObjectUnknown else { return -1 }
        d.muteBehavior = m ? .mutedWhenTapped : .unmuted
        var a = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyDescription, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var ref = Unmanaged.passUnretained(d).toOpaque()
        return AudioObjectSetPropertyData(tapID, &a, 0, nil, UInt32(MemoryLayout<UnsafeMutableRawPointer>.size), &ref)
    }

    /// 지금 소리 장치를 쓰는 프로세스 중 번들 ID가 prefixes 로 시작하는 것들 (예: com.microsoft.teams → 본체+보조 프로세스)
    static func audioProcesses(prefixes: [String]) -> [(id: AudioObjectID, bundle: String)] {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let sys = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &size, &ids) == noErr else { return [] }
        let pre = prefixes.map { $0.lowercased() }
        var out: [(AudioObjectID, String)] = []
        for id in ids {
            var b = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var ref: Unmanaged<CFString>?
            var sz = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(id, &b, 0, nil, &sz, &ref) == noErr, let bid = ref?.takeRetainedValue() as String? else { continue }
            if pre.contains(where: { bid.lowercased().hasPrefix($0) }) { out.append((id, bid)) }
        }
        return out
    }

    /// 이 앱이 지금 마이크나 스피커를 쓰고 있나 (회의 중이면 말이 없어도 켜져 있다)
    static func audioInUse(prefixes: [String]) -> Bool {
        // 시험용: 소리 장치를 건드리지 않고 파일의 1/0 으로 흉내 낸다
        if let f = ProcessInfo.processInfo.environment["SEMREC_FAKE_AUDIO"] { return (try? String(contentsOfFile: f, encoding: .utf8))?.hasPrefix("1") ?? false }
        return audioProcesses(prefixes: prefixes).contains { p in
            [kAudioProcessPropertyIsRunningInput, kAudioProcessPropertyIsRunningOutput].contains { sel in
                var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
                var v: UInt32 = 0, sz = UInt32(4)
                return AudioObjectGetPropertyData(p.id, &a, 0, nil, &sz, &v) == noErr && v != 0
            }
        }
    }

    func stop() {
        if let p = procID { AudioDeviceStop(aggID, p); AudioDeviceDestroyIOProcID(aggID, p); procID = nil }
        if aggID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggID); aggID = kAudioObjectUnknown }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID); tapID = kAudioObjectUnknown }
    }
}
