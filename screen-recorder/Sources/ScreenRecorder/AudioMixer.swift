import Foundation
import AVFoundation
import CoreMedia

/// 实时混音器：把系统音频与麦克风（均为 48k 交错立体声 Float32）按帧相加
final class AudioMixer {
    private var sys: [Float] = []
    private var mic: [Float] = []
    private var sysOn = false
    private var micOn = false
    private var flushed = 0   // 已输出帧数（相对最近一次压缩，用于索引数组）
    private var emitted = 0   // 绝对已输出帧数（用于计算 PTS）

    func enable(system: Bool, microphone: Bool) {
        sysOn = system
        micOn = microphone
        sys.removeAll()
        mic.removeAll()
        flushed = 0
        emitted = 0
    }

    /// 录制中开关麦克风（不清空已有数据）
    func setMic(enabled: Bool) {
        micOn = enabled
    }

    /// 让麦克风源补齐静音到系统源当前长度（中途开启麦克风时对齐时间轴）
    func alignMicToSystem() {
        guard sysOn, micOn else { return }
        if mic.count < sys.count {
            mic.append(contentsOf: [Float](repeating: 0, count: sys.count - mic.count))
        }
    }

    func push(system samples: [Float]) {
        if sysOn { sys.append(contentsOf: samples) }
    }

    func push(microphone samples: [Float]) {
        if micOn { mic.append(contentsOf: samples) }
    }

    /// 暂停期间补静音，保证与视频时间轴对齐
    func pushSilence(frames: Int) {
        guard frames > 0 else { return }
        let zeros = [Float](repeating: 0, count: frames * 2)
        if sysOn { sys.append(contentsOf: zeros) }
        if micOn { mic.append(contentsOf: zeros) }
    }

    func drainableFrames() -> Int {
        if sysOn && micOn {
            return max(0, min(sys.count, mic.count) / 2 - flushed)
        }
        if sysOn { return max(0, sys.count / 2 - flushed) }
        if micOn { return max(0, mic.count / 2 - flushed) }
        return 0
    }

    /// 输出一批混音帧，返回（交错立体声样本，起始帧索引）
    func drain(maxFrames: Int) -> (samples: [Float], startFrame: Int) {
        let n = min(drainableFrames(), maxFrames)
        guard n > 0 else { return ([], flushed) }
        var out = [Float](repeating: 0, count: n * 2)
        if sysOn {
            let base = flushed * 2
            for i in 0..<(n * 2) { out[i] += sys[base + i] }
        }
        if micOn {
            let base = flushed * 2
            for i in 0..<(n * 2) { out[i] += mic[base + i] }
        }
        let startFrame = emitted
        emitted += n
        flushed += n
        compactIfNeeded()
        return (out, startFrame)
    }

    private func compactIfNeeded() {
        let keep = 48000 * 4  // 保留 4 秒缓冲后压缩
        if flushed >= keep {
            if sysOn { sys.removeFirst(flushed * 2) }
            if micOn { mic.removeFirst(flushed * 2) }
            flushed = 0
        }
    }
}

/// 把交错 Float32 立体声采样转成 CMSampleBuffer（用于写入 AVAssetWriter 音频输入）
func makeAudioSampleBuffer(_ data: [Float], ptsSeconds: Double, sampleRate: Double = 48000, channels: Int = 2) -> CMSampleBuffer? {
    guard !data.isEmpty else { return nil }
    var asbd = AudioStreamBasicDescription(
        mSampleRate: sampleRate,
        mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        mBytesPerPacket: UInt32(channels * 4),
        mFramesPerPacket: 1,
        mBytesPerFrame: UInt32(channels * 4),
        mChannelsPerFrame: UInt32(channels),
        mBitsPerChannel: 32,
        mReserved: 0
    )
    var fd: CMAudioFormatDescription?
    guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fd) == noErr,
          let formatDesc = fd else { return nil }

    let byteCount = data.count * 4
    var bb: CMBlockBuffer?
    guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount, blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: byteCount, flags: 0, blockBufferOut: &bb) == noErr,
          let block = bb else { return nil }
    data.withUnsafeBytes { raw in
        _ = CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount)
    }
    let frames = data.count / channels
    let pts = CMTime(seconds: ptsSeconds, preferredTimescale: CMTimeScale(sampleRate))
    var sb: CMSampleBuffer?
    let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: formatDesc, sampleCount: frames, presentationTimeStamp: pts, packetDescriptions: nil, sampleBufferOut: &sb)
    guard status == noErr, let sampleBuffer = sb else { return nil }
    return sampleBuffer
}

/// 交错 Float32 立体声 48k 的格式描述（用于 AVAssetWriter 音频输入的 sourceFormatHint）
func makeCanonicalFormatDescription() -> CMAudioFormatDescription? {
    var asbd = AudioStreamBasicDescription(
        mSampleRate: 48000,
        mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 8,
        mFramesPerPacket: 1,
        mBytesPerFrame: 8,
        mChannelsPerFrame: 2,
        mBitsPerChannel: 32,
        mReserved: 0
    )
    var fd: CMAudioFormatDescription?
    guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fd) == noErr else { return nil }
    return fd
}
