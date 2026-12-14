import AppKit
import AVFoundation
import CoreMedia
import CoreGraphics
import ScreenCaptureKit
import CoreAudio

// MARK: - 录制模式与清晰度

enum RecordMode {
    case fullScreen
    case window(CGWindowID)
    case region(CGRect, CGDirectDisplayID) // 区域为显示器本地坐标(左上原点, 单位:点)
}

/// 一次录制的会话类型：画面录制 或 纯音频录制
enum RecordSessionKind {
    case screen(RecordMode)
    case audio
}

enum QualityPreset: Int, CaseIterable {
    case original = 0, uhd8k, uhd4k, hd1080, hd720, sd480

    var label: String {
        switch self {
        case .original: return "原始清晰度"
        case .uhd8k:    return "8K 超高清"
        case .uhd4k:    return "4K 超清"
        case .hd1080:   return "1080P 高清"
        case .hd720:    return "720P 标清"
        case .sd480:    return "480P 流畅"
        }
    }

    /// 输出画面的最长边上限(像素)，nil 表示不限制
    var maxDimension: CGFloat? {
        switch self {
        case .original: return nil
        case .uhd8k:    return 7680
        case .uhd4k:    return 3840
        case .hd1080:   return 1920
        case .hd720:    return 1280
        case .sd480:    return 854
        }
    }
}

// MARK: - 录屏核心

final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {

    static let shared = Recorder()

    // 用户设置
    var recordSystemAudio = true
    var recordMicrophone = true
    var showCursor = true
    var quality: QualityPreset = .original
    var frameRate = 30
    var excludedAppIDs: Set<String> = {
        let saved = UserDefaults.standard.stringArray(forKey: "excludedAppIDs") ?? []
        return Set(saved)
    }() {
        didSet {
            UserDefaults.standard.set(Array(excludedAppIDs), forKey: "excludedAppIDs")
            NotificationCenter.default.post(name: .recorderSettingsDidChange, object: nil)
        }
    }   // 排除的 App bundle id（持久化保存）

    // 状态
    private(set) var isRecording = false
    private(set) var isPaused = false

    var onStateChange: (() -> Void)?

    // 内部状态
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var microphoneSession: AVCaptureSession?
    private var microphoneOutput: AVCaptureAudioDataOutput?
    private(set) var isStarting = false
    private(set) var isFinishing = false
    var canStart: Bool { !isRecording && !isStarting && !isFinishing }
    private var tempVideoURL: URL?
    private var micEnabledForSession = false
    private let mixer = AudioMixer()

    private var startHost: UInt64 = 0
    private var pauseStartHost: UInt64 = 0
    private var totalPausedSeconds: TimeInterval = 0
    private var sessionStarted = false
    private var sysFramesWritten = 0
    private var micFramesWritten = 0
    private var screenFrameCount = 0
    /// 第一帧视频时间（音画对齐：把视频起始点归零）
    private var firstVideoTime: Double?
    private var audioFrameCount = 0
    private var micTapCount = 0
    private var stopCompletion: ((URL?) -> Void)?
    /// 零画面自动停止时置为 true，避免再弹“保存失败”提示
    var shouldSuppressSaveError = false
    /// 最近一次录制会话（用于“重新录制”）
    private(set) var lastSession: RecordSessionKind?
    /// 本次是否为纯音频录制
    private(set) var isAudioOnly = false

    /// 视频帧写入串行队列（保证与 finishWriting 顺序一致）
    private let videoQueue = DispatchQueue(label: "recorder.video")
    /// 音频文件写入串行队列
    private let audioQueue = DispatchQueue(label: "recorder.audio")

    static let canonicalFormat: AVAudioFormat = {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: true)!
    }()

    // MARK: - 当前录制时长

    func currentElapsed() -> TimeInterval {
        guard isRecording else { return 0 }
        var paused = totalPausedSeconds
        if isPaused {
            paused += max(0, hostTimeSeconds(mach_absolute_time()) - hostTimeSeconds(pauseStartHost))
        }
        return max(0, hostTimeSeconds(mach_absolute_time()) - hostTimeSeconds(startHost) - paused)
    }

    // MARK: - 开始录制

    func start(mode: RecordMode) {
        startInternal(mode: mode, audioOnly: false)
    }

    /// 纯音频录制：录系统声音 + 可选麦克风，不录画面
    func startAudioOnly() {
        startInternal(mode: nil, audioOnly: true)
    }

    private func startInternal(mode: RecordMode?, audioOnly: Bool) {
        guard canStart else { return }
        isStarting = true
        onStateChange?()
        micEnabledForSession = recordMicrophone
        recLog("start: 预检屏幕权限=\(CGPreflightScreenCaptureAccess()) audioOnly=\(audioOnly)")

        // 屏幕录制权限（智能等待 + 重试）
        ensureScreenPermission { [weak self] granted in
            guard let self = self else { return }
            guard granted else {
                self.isStarting = false
                self.onStateChange?()
                return
            }
            self.continueWithMicPermission(mode: mode, audioOnly: audioOnly)
        }
    }

    // MARK: - 权限

    private func ensureScreenPermission(completion: @escaping (Bool) -> Void) {
        if CGPreflightScreenCaptureAccess() {
            completion(true)
            return
        }
        CGRequestScreenCaptureAccess()
        pollScreenPermission(remainingAttempts: 60, completion: completion) // 最多等待 30 秒
    }

    private func pollScreenPermission(remainingAttempts: Int, completion: @escaping (Bool) -> Void) {
        if CGPreflightScreenCaptureAccess() {
            completion(true)
            return
        }
        guard remainingAttempts > 0 else {
            showPermissionHelp(completion: completion)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.pollScreenPermission(remainingAttempts: remainingAttempts - 1, completion: completion)
        }
    }

    private func showPermissionHelp(completion: @escaping (Bool) -> Void) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "需要屏幕录制权限"
        a.informativeText = "请打开「系统设置 → 隐私与安全性 → 屏幕录制」，把「录屏助手」的开关打开。\n\n提示：如果开关已经打开却仍然提示没有权限，请先退出录屏助手再重新打开（屏幕录制权限需要重启应用后才会生效）。"
        a.addButton(withTitle: "我已授权，重试")
        a.addButton(withTitle: "打开系统设置")
        a.addButton(withTitle: "取消")
        switch a.runModal() {
        case .alertFirstButtonReturn:
            if CGPreflightScreenCaptureAccess() {
                completion(true)
            } else {
                // 再等 10 秒，仍不行则提示重启应用
                pollScreenPermission(remainingAttempts: 20) { [weak self] ok in
                    if ok {
                        completion(true)
                    } else {
                        self?.showRestartHelp(completion: completion)
                    }
                }
            }
        case .alertSecondButtonReturn:
            openScreenRecordingSettings()
            showPermissionHelp(completion: completion)
        default:
            completion(false)
        }
    }

    private func showRestartHelp(completion: @escaping (Bool) -> Void) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "仍未检测到屏幕录制权限"
        a.informativeText = "在系统设置里打开「录屏助手」的开关后，通常需要重启应用才会生效。\n\n点击「重启应用」：应用会自动退出并重新打开，之后你再点一次「开始录制」即可。"
        a.addButton(withTitle: "重启应用")
        a.addButton(withTitle: "打开系统设置")
        a.addButton(withTitle: "取消")
        switch a.runModal() {
        case .alertFirstButtonReturn:
            relaunchApp()
            completion(false)
        case .alertSecondButtonReturn:
            openScreenRecordingSettings()
            showRestartHelp(completion: completion)
        default:
            completion(false)
        }
    }

    private func continueWithMicPermission(mode: RecordMode?, audioOnly: Bool) {
        // 麦克风权限
        if micEnabledForSession {
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            recLog("麦克风权限状态=\(status.rawValue)")
            switch status {
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    DispatchQueue.main.async {
                        if !granted {
                            self.micEnabledForSession = false
                            alert(title: "未获得麦克风权限",
                                  message: "本次录制将只包含\(audioOnly ? "系统声音" : "画面和系统声音")。如需录制麦克风，请在系统设置中允许后重试。")
                        }
                        self.continueStart(mode: mode, audioOnly: audioOnly)
                    }
                }
                return
            case .denied, .restricted:
                micEnabledForSession = false
                alert(title: "未获得麦克风权限",
                      message: "本次录制将只包含\(audioOnly ? "系统声音" : "画面和系统声音")。如需录制麦克风，请在 系统设置 → 隐私与安全性 → 麦克风 中允许后重试。")
            default:
                break
            }
        }
        continueStart(mode: mode, audioOnly: audioOnly)
    }

    private func continueStart(mode: RecordMode?, audioOnly: Bool) {
        Task { await doStart(mode: mode, audioOnly: audioOnly) }
    }

    private func doStart(mode: RecordMode?, audioOnly: Bool = false) async {
        // 音频模式不使用 mode；画面模式缺省全屏
        let screenMode: RecordMode
        if audioOnly {
            screenMode = .fullScreen // 占位，音频分支不使用
        } else {
            screenMode = mode ?? .fullScreen
        }
        lastSession = audioOnly ? .audio : .screen(screenMode)
        isAudioOnly = audioOnly
        do {
            // 1. 获取可录制的屏幕与窗口
            // 必须用 false：true 会漏掉部分 App 的窗口（如 Clash Verge），导致排除不生效
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)

            let filter: SCContentFilter
            var sourceRect: CGRect?
            var targetDisplay: SCDisplay

            if audioOnly {
                // 纯音频录制：以主显示器为采集载体，只注册音频输出，不录画面
                guard let d = content.displays.first else {
                    throw NSError(domain: "录屏助手", code: 7, userInfo: [NSLocalizedDescriptionKey: "没有找到可用的显示器"])
                }
                targetDisplay = d
                filter = SCContentFilter(display: d, excludingWindows: [])
                sourceRect = nil
            } else {
                switch screenMode {
                case .fullScreen:
                    guard let d = content.displays.first else {
                        throw NSError(domain: "录屏助手", code: 1, userInfo: [NSLocalizedDescriptionKey: "没有找到可录制的显示器"])
                    }
                    targetDisplay = d
                    filter = makeExclusionFilter(display: d, content: content)
                    sourceRect = nil

                case .window(let windowID):
                    guard let win = content.windows.first(where: { $0.windowID == windowID }) else {
                        throw NSError(domain: "录屏助手", code: 2, userInfo: [NSLocalizedDescriptionKey: "找不到要录制的窗口，可能窗口已经关闭"])
                    }
                    guard let display = display(containing: win.frame, in: content) else {
                        throw NSError(domain: "录屏助手", code: 4, userInfo: [NSLocalizedDescriptionKey: "没有找到可录制的显示器"])
                    }
                    targetDisplay = display
                    // 用「显示器级采集 + 窗口区域裁剪」录制窗口：
                    // 与区域录制同一条已验证路径，避免个别窗口（系统覆盖层等）
                    // 用 desktopIndependentWindow 独立采集时出现黑屏
                    let db = CGDisplayBounds(display.displayID)
                    sourceRect = CGRect(x: win.frame.minX - db.minX,
                                        y: win.frame.minY - db.minY,
                                        width: win.frame.width,
                                        height: win.frame.height)
                    filter = makeExclusionFilter(display: display, content: content)

                case .region(let rect, let displayID):
                    guard let d = content.displays.first(where: { $0.displayID == displayID }) else {
                        throw NSError(domain: "录屏助手", code: 3, userInfo: [NSLocalizedDescriptionKey: "找不到要录制的显示器"])
                    }
                    targetDisplay = d
                    // 区域录制同样应用排除的 App（排除窗口 + 区域裁剪）
                    filter = makeExclusionFilter(display: d, content: content)
                    sourceRect = rect

                }
            }

            let sysAudio = audioOnly || recordSystemAudio

            // 2. 计算输出尺寸（受清晰度限制；纯音频无画面，跳过）
            let (nativeW, nativeH): (Int, Int)
            if audioOnly {
                nativeW = 0
                nativeH = 0
            } else if let sr = sourceRect {
                let scale = scaleFactor(for: targetDisplay)
                nativeW = Int(sr.width * scale)
                nativeH = Int(sr.height * scale)
            } else if case .window(let wid) = screenMode,
                      let win = content.windows.first(where: { $0.windowID == wid }) {
                let scale = scaleFactor(for: targetDisplay)
                nativeW = Int(win.frame.width * scale)
                nativeH = Int(win.frame.height * scale)
            } else {
                nativeW = CGDisplayPixelsWide(targetDisplay.displayID)
                nativeH = CGDisplayPixelsHigh(targetDisplay.displayID)
            }
            let (outW, outH) = audioOnly ? (0, 0) : applyQuality(nativeW: nativeW, nativeH: nativeH)

            // 3. 流配置
            let config = SCStreamConfiguration()
            if !audioOnly {
                config.width = outW
                config.height = outH
                config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(frameRate))
                config.showsCursor = showCursor
                config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                if #available(macOS 14.0, *) {
                    config.captureResolution = .best
                }
                if let sr = sourceRect {
                    config.sourceRect = sr
                }
            }
            config.capturesAudio = sysAudio
            config.queueDepth = 8
            if sysAudio {
                config.sampleRate = 48000
                config.channelCount = 2
            }

            // 4. 临时输出文件（音频直接实时混音写入，不再用临时音频文件）
            let stamp = Self.timestampString()
            let tempDir = FileManager.default.temporaryDirectory
            tempVideoURL = tempDir.appendingPathComponent(audioOnly ? "aud_\(stamp)_\(UUID().uuidString).m4a" : "rec_\(stamp)_\(UUID().uuidString).mp4")

            // 5. 写入器：画面录制 = 视频 + 一条 AAC 音频输入；纯音频 = 仅一条 AAC 音频输入
            let needAudio = sysAudio || micEnabledForSession
            let writer = try AVAssetWriter(outputURL: tempVideoURL!, fileType: audioOnly ? .m4a : .mp4)
            if !audioOnly {
                let videoSettings: [String: Any] = [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: outW,
                    AVVideoHeightKey: outH,
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: Self.bitrate(width: outW, height: outH, fps: frameRate),
                        AVVideoExpectedSourceFrameRateKey: frameRate,
                        AVVideoMaxKeyFrameIntervalKey: frameRate * 2,
                        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                    ],
                ]
                let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
                vInput.expectsMediaDataInRealTime = true
                writer.add(vInput)
                self.videoInput = vInput
            } else {
                self.videoInput = nil
            }

            var aInput: AVAssetWriterInput?
            if needAudio {
                let audioSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 48000,
                    AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: 128000,
                ]
                aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings, sourceFormatHint: makeCanonicalFormatDescription())
                aInput?.expectsMediaDataInRealTime = true
                if let ai = aInput { writer.add(ai) }
                self.audioInput = aInput
            }
            self.audioInput = aInput
            self.writer = writer
            // 提前启动会话（否则音频若先于视频到达，append 会失败）
            let started = writer.startWriting()
            if started {
                writer.startSession(atSourceTime: .zero)
                sessionStarted = true
            } else {
                sessionStarted = false
                recLog("写入器启动失败: \(String(describing: writer.error))")
            }
            // 重置每次录制的计数与时间基准（否则第二次录制会沿用上一次的值）
            screenFrameCount = 0
            audioFrameCount = 0
            micTapCount = 0
            sysFramesWritten = 0
            micFramesWritten = 0
            firstVideoTime = nil
            mixer.enable(system: sysAudio, microphone: micEnabledForSession)

            // 6. 麦克风
            if micEnabledForSession {
                startMicrophone()
            }

            // 7. 注册输出并启动采集
            let scStream = SCStream(filter: filter, configuration: config, delegate: self)
            // 关键：必须通过 addStreamOutput 注册，才能收到画面/音频帧
            recLog("开始录制 mode=\(screenMode) audioOnly=\(audioOnly) 输出=\(outW)x\(outH) 系统声音=\(sysAudio) 麦克风=\(micEnabledForSession)")
            if !audioOnly {
                try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
                recLog("已注册画面输出 .screen")
            }
            try scStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
            recLog("已注册系统音频输出 .audio")
            startHost = mach_absolute_time()
            isRecording = true
            isPaused = false
            totalPausedSeconds = 0
            shouldSuppressSaveError = false
            self.stream = scStream
            try await scStream.startCapture()
            isStarting = false
            DispatchQueue.main.async { self.onStateChange?() }

            // 3 秒后仍没有捕获到画面 → 很可能是屏幕录制权限没生效（纯音频录制不检查画面）
            if !audioOnly {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    guard let self = self, self.stream === scStream, self.isRecording, self.screenFrameCount == 0 else { return }
                    self.shouldSuppressSaveError = true
                    alert(title: "没有捕获到画面",
                          message: "录屏助手没有录到任何画面，很可能是屏幕录制权限没打开。\n请到 系统设置 → 隐私与安全性 → 屏幕录制 中允许「录屏助手」，然后重新开始录制。")
                    self.stop { _ in }
                    openScreenRecordingSettings()
                }
            }

        } catch {
            recLog("doStart 失败: \(error)")
            cleanupSession()
            isStarting = false
            DispatchQueue.main.async {
                self.onStateChange?()
                let msg = (error as NSError).localizedDescription
                if msg.lowercased().contains("permission") || msg.lowercased().contains("denied") || msg.lowercased().contains("userdeclined") {
                    alert(title: "无法开始录制",
                          message: "没有获得屏幕录制权限，请在 系统设置 → 隐私与安全性 → 屏幕录制 中允许「录屏助手」后重试。")
                    openScreenRecordingSettings()
                } else {
                    alert(title: "无法开始录制", message: msg)
                }
            }
        }
    }

    // MARK: - 暂停 / 继续 / 停止

    func pause() {
        guard isRecording, !isPaused else { return }
        isPaused = true
        pauseStartHost = mach_absolute_time()
        onStateChange?()
    }

    func resume() {
        guard isRecording, isPaused else { return }
        let pauseSec = max(0, hostTimeSeconds(mach_absolute_time()) - hostTimeSeconds(pauseStartHost))
        totalPausedSeconds += pauseSec
        isPaused = false
        // 暂停期间音频没有写入，补一段静音保证与视频时间轴对齐
        let silenceFrames = Int(pauseSec * 48000)
        audioQueue.async { [weak self] in
            self?.mixer.pushSilence(frames: silenceFrames)
        }
        onStateChange?()
    }

    func stop(completion: @escaping (URL?) -> Void) {
        guard isRecording else { completion(nil); return }
        isRecording = false
        isFinishing = true
        stopCompletion = completion
        // 通知界面刷新（隐藏悬浮控制条、更新菜单状态）
        DispatchQueue.main.async { self.onStateChange?() }

        let stoppingStream = stream
        stream = nil

        stopMicrophone()
        Task {
            try? await stoppingStream?.stopCapture()
            finishStoppedRecording()
        }
    }

    private func finishStoppedRecording() {

        // 排空音频队列后，结束视频与音频输入，再落盘
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.videoQueue.async {
                self.videoInput?.markAsFinished()
                self.audioInput?.markAsFinished()
                guard let writer = self.writer else {
                    self.finalizeAndCleanup()
                    return
                }
                writer.finishWriting { [weak self] in
                    guard let self = self else { return }
                    self.finalizeAndCleanup()
                }
            }
        }
    }

    /// 停止录制但不保存（丢弃本次录制）
    func stopAndDiscard(completion: (() -> Void)? = nil) {
        guard isRecording else { return }
        isRecording = false
        isFinishing = true
        onStateChange?()
        let stoppingStream = stream
        stream = nil
        stopMicrophone()
        Task {
            try? await stoppingStream?.stopCapture()
            audioQueue.async {
                self.videoQueue.async {
                    self.writer?.cancelWriting()
                    self.cleanupAudioFiles()
                    DispatchQueue.main.async {
                        self.isFinishing = false
                        self.onStateChange?()
                        completion?()
                    }
                }
            }
        }
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
        guard stream === self.stream, isRecording, !isPaused else { return }
        switch outputType {
        case .screen:
            screenFrameCount += 1
            if screenFrameCount == 1 || screenFrameCount % 300 == 0 {
                recLog("收到画面帧 #\(screenFrameCount)")
            }
            appendVideo(sampleBuffer)       // 回调已在 videoQueue 上
        case .audio:
            audioFrameCount += 1
            if audioFrameCount == 1 || audioFrameCount % 300 == 0 {
                recLog("收到系统音频帧 #\(audioFrameCount)")
            }
            appendSystemAudio(sampleBuffer) // 回调已在 audioQueue 上
        default:
            recLog("未知输出类型 \(outputType.rawValue)")
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            guard stream === self.stream, self.isRecording else { return }
            self.stop { _ in
                alert(title: "录制已中断", message: (error as NSError).localizedDescription)
            }
        }
    }

    // MARK: - 视频写入

    private func appendVideo(_ sampleBuffer: CMSampleBuffer) {
        guard writer != nil, let input = videoInput else { return }
        guard CMSampleBufferDataIsReady(sampleBuffer),
              CMSampleBufferGetImageBuffer(sampleBuffer) != nil else { return }
        guard sessionStarted else { return }
        guard input.isReadyForMoreMediaData else { return }

        let startSec = hostTimeSeconds(startHost)
        var timing = CMSampleTimingInfo()
        CMSampleBufferGetSampleTimingInfo(sampleBuffer, at: 0, timingInfoOut: &timing)
        var sec = max(0, adjustedSeconds(timing.presentationTimeStamp) - startSec)
        // 音画对齐：以第一帧画面为视频 0 点，避免开头声音比画面早
        if firstVideoTime == nil { firstVideoTime = sec }
        if let fvt = firstVideoTime { sec = max(0, sec - fvt) }

        var newTiming = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(frameRate)),
            presentationTimeStamp: CMTime(seconds: sec, preferredTimescale: 600),
            decodeTimeStamp: .invalid
        )
        var copy: CMSampleBuffer?
        let copyStatus = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &newTiming,
            sampleBufferOut: &copy
        )
        guard copyStatus == noErr, let copy = copy else { return }
        input.append(copy)
    }

    // MARK: - 音频写入

    private func appendSystemAudio(_ sampleBuffer: CMSampleBuffer) {
        guard let converted = pcmBuffer(from: sampleBuffer),
              let samples = Self.interleavedSamples(from: converted) else { return }
        sysFramesWritten += Int(converted.frameLength)
        mixer.push(system: samples)
        drainAndWriteAudio()
    }

    private func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return nil }
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc),
              let srcFormat = AVAudioFormat(streamDescription: asbd) else { return nil }
        let count = CMSampleBufferGetNumSamples(sampleBuffer)
        guard count > 0, let pcm = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: AVAudioFrameCount(count)) else { return nil }
        pcm.frameLength = AVAudioFrameCount(count)
        let abl = UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(count), into: abl.unsafeMutablePointer)
        guard status == noErr else { return nil }
        return Self.convert(pcm, to: Self.canonicalFormat)
    }

    /// 从交织立体声 buffer 取出 Float32 样本数组
    static func interleavedSamples(from buffer: AVAudioPCMBuffer) -> [Float]? {
        guard buffer.format.isInterleaved, let ch = buffer.floatChannelData else { return nil }
        let n = Int(buffer.frameLength) * Int(buffer.format.channelCount)
        return Array(UnsafeBufferPointer(start: ch[0], count: n))
    }

    private func drainAndWriteAudio() {
        guard let input = audioInput else { return }
        while input.isReadyForMoreMediaData {
            let (samples, startFrame) = mixer.drain(maxFrames: 8192)
            guard !samples.isEmpty else { break }
            let pts = Double(startFrame) / 48000.0
            guard let sb = makeAudioSampleBuffer(samples, ptsSeconds: pts) else { break }
            input.append(sb)
        }
    }

    /// 录制中也可以随时开/关麦克风
    func setMicrophoneEnabled(_ enabled: Bool) {
        guard enabled != recordMicrophone else { return }
        recordMicrophone = enabled
        guard isRecording else { return }
        if enabled {
            micEnabledForSession = true
            mixer.setMic(enabled: true)
            mixer.alignMicToSystem()
            startMicrophone()
        } else {
            micEnabledForSession = false
            mixer.setMic(enabled: false)
            stopMicrophone()
        }
    }

    private func stopMicrophone() {
        microphoneOutput?.setSampleBufferDelegate(nil, queue: nil)
        microphoneSession?.stopRunning()
        microphoneOutput = nil
        microphoneSession = nil
    }

    private func startMicrophone() {
        guard microphoneSession == nil else { return }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            micEnabledForSession = false
            mixer.setMic(enabled: false)
            return
        }
        // 只启动输入采集，不建立音频播放引擎，也不改变系统输入/输出设备。
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone],
                            mediaType: .audio, position: .unspecified).devices
        let safeDevices = devices.filter {
            UInt32(bitPattern: $0.transportType) != kAudioDeviceTransportTypeBluetooth &&
            UInt32(bitPattern: $0.transportType) != kAudioDeviceTransportTypeBluetoothLE
        }
        let defaultDevice = AVCaptureDevice.default(for: .audio)
        let device = safeDevices.first { UInt32(bitPattern: $0.transportType) == kAudioDeviceTransportTypeBuiltIn }
            ?? safeDevices.first { $0.uniqueID == defaultDevice?.uniqueID }
            ?? safeDevices.first
        do {
            guard let device = device else {
                throw NSError(domain: "录屏助手", code: 8,
                    userInfo: [NSLocalizedDescriptionKey: "没有可用的内置或有线麦克风。为保持蓝牙耳机播放声音，本次不使用耳机麦克风。"])
            }
            let session = AVCaptureSession()
            let input = try AVCaptureDeviceInput(device: device)
            let output = AVCaptureAudioDataOutput()
            output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
                AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1]
            session.beginConfiguration()
            guard session.canAddInput(input), session.canAddOutput(output) else {
                session.commitConfiguration()
                throw NSError(domain: "录屏助手", code: 9,
                    userInfo: [NSLocalizedDescriptionKey: "无法连接麦克风。"])
            }
            session.addInput(input)
            session.addOutput(output)
            session.commitConfiguration()
            output.setSampleBufferDelegate(self, queue: audioQueue)
            microphoneOutput = output
            microphoneSession = session
            session.startRunning()
            guard session.isRunning else {
                throw NSError(domain: "录屏助手", code: 10,
                    userInfo: [NSLocalizedDescriptionKey: "麦克风采集未能启动。"] )
            }
            recLog("麦克风采集设备: \(device.localizedName) running=\(session.isRunning)")
        } catch {
            stopMicrophone()
            micEnabledForSession = false
            mixer.setMic(enabled: false)
            recLog("麦克风启动失败: \(error.localizedDescription)")
            // 不弹阻塞对话框，系统声音和画面仍正常采集。
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard output === microphoneOutput, isRecording, !isPaused, micEnabledForSession else { return }
        micTapCount += 1
        if micTapCount == 1 { recLog("收到麦克风采样格式: \(String(describing: CMSampleBufferGetFormatDescription(sampleBuffer)))") }
        guard let converted = pcmBuffer(from: sampleBuffer),
              let samples = Self.interleavedSamples(from: converted) else { return }
        micFramesWritten += Int(converted.frameLength)
        mixer.push(microphone: samples)
        drainAndWriteAudio()
    }

    private func completeStop(_ url: URL?) {
        DispatchQueue.main.async {
            let completion = self.stopCompletion
            self.stopCompletion = nil
            self.isFinishing = false
            self.onStateChange?()
            completion?(url)
        }
    }

    // MARK: - 停止后的保存（音频已实时混入 MP4，直接移动文件即可）

    private func finalizeAndCleanup() {
        guard writer?.status == .completed, let videoURL = tempVideoURL else {
            cleanupAudioFiles()
            completeStop(nil)
            return
        }
        // 一帧画面都没录到 → 不生成损坏的空文件，直接丢弃（纯音频按音频帧判断）
        if isAudioOnly {
            guard sysFramesWritten + micFramesWritten > 0 else {
                shouldSuppressSaveError = true
                cleanupAudioFiles()
                recLog("停止: 未捕获到任何音频，丢弃本次录音")
                completeStop(nil)
                return
            }
        } else {
            guard screenFrameCount >= 1 else {
                shouldSuppressSaveError = true
                cleanupAudioFiles()
                recLog("停止: 未捕获到任何画面帧，丢弃本次录制")
                completeStop(nil)
                return
            }
        }
        recLog("停止: 画面帧=\(screenFrameCount) 系统音频帧=\(audioFrameCount) 系统写入=\(sysFramesWritten) 麦克风写入=\(micFramesWritten)")
        let finalURL = isAudioOnly ? audioDestinationURL() : Self.destinationURL()
        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: finalURL.path) { try fm.removeItem(at: finalURL) }
            try fm.moveItem(at: videoURL, to: finalURL)
            recLog("保存成功 -> \(finalURL.lastPathComponent)")
            cleanupAudioFiles()
            completeStop(finalURL)
        } catch {
            recLog("保存失败 -> \(error)")
            completeStop(nil)
        }
    }

    private func cleanupAudioFiles() {
        let fm = FileManager.default
        if let u = tempVideoURL { try? fm.removeItem(at: u) }
        tempVideoURL = nil
        writer = nil
        videoInput = nil
        audioInput = nil
    }

    private func cleanupSession() {
        isRecording = false
        stream?.stopCapture()
        stream = nil
        stopMicrophone()
        cleanupAudioFiles()
    }

    /// 构建带「排除 App」的显示过滤器：优先按窗口排除（最可靠），
    /// 找不到窗口时退回到按 App 排除，保证两种方式都覆盖。
    private func makeExclusionFilter(display: SCDisplay, content: SCShareableContent) -> SCContentFilter {
        let excludedApps = content.applications.filter { excludedAppIDs.contains($0.bundleIdentifier) }
        let excludedWindows = content.windows.filter { win in
            guard let bid = win.owningApplication?.bundleIdentifier else { return false }
            return excludedAppIDs.contains(bid)
        }
        recLog("排除设置: 已保存App=\(excludedAppIDs.count) 匹配App=\(excludedApps.count) 匹配窗口=\(excludedWindows.count) 总窗口=\(content.windows.count)")
        if !excludedWindows.isEmpty {
            return SCContentFilter(display: display, excludingWindows: excludedWindows)
        }
        if !excludedApps.isEmpty {
            return SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
        }
        return SCContentFilter(display: display, excludingWindows: [])
    }

    // MARK: - 小工具

    private func display(containing rect: CGRect, in content: SCShareableContent) -> SCDisplay? {
        for d in content.displays {
            if CGDisplayBounds(d.displayID).intersects(rect) { return d }
        }
        return content.displays.first
    }

    private func scaleFactor(for display: SCDisplay) -> CGFloat {
        let b = CGDisplayBounds(display.displayID)
        guard b.width > 0 else { return 2 }
        return CGFloat(CGDisplayPixelsWide(display.displayID)) / b.width
    }

    private func applyQuality(nativeW: Int, nativeH: Int) -> (Int, Int) {
        guard let maxDim = quality.maxDimension else {
            return (even(nativeW), even(nativeH))
        }
        let longest = max(nativeW, nativeH)
        guard longest > Int(maxDim) else { return (even(nativeW), even(nativeH)) }
        let factor = maxDim / CGFloat(longest)
        return (even(Int(CGFloat(nativeW) * factor)), even(Int(CGFloat(nativeH) * factor)))
    }

    static func bitrate(width: Int, height: Int, fps: Int) -> Int {
        var br = Double(width * height) * Double(fps) * 0.08
        br = min(max(br, 2_000_000), 50_000_000)
        return Int(br)
    }

    static func convert(_ buffer: AVAudioPCMBuffer, to outFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        // 快速路径：格式一致直接返回
        if buffer.format.sampleRate == outFormat.sampleRate,
           buffer.format.channelCount == outFormat.channelCount,
           buffer.format.isInterleaved == outFormat.isInterleaved,
           buffer.format.commonFormat == outFormat.commonFormat {
            return buffer
        }
        // 手动转换：输入为 Float32（系统音频/麦克风都是），输出为 48k 交织立体声
        if buffer.format.commonFormat == .pcmFormatFloat32,
           buffer.format.sampleRate == outFormat.sampleRate,
           let inChannels = buffer.floatChannelData {
            let inCh = Int(buffer.format.channelCount)
            let outCh = Int(outFormat.channelCount)
            let frames = Int(buffer.frameLength)
            guard frames > 0,
                  let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
            out.frameLength = AVAudioFrameCount(frames)
            guard let outData = out.floatChannelData?[0] else { return nil }

            if buffer.format.isInterleaved {
                let src = inChannels[0]
                for i in 0..<frames {
                    for c in 0..<outCh {
                        outData[i * outCh + c] = inCh == 1 ? src[i] : ((c < inCh) ? src[i * inCh + c] : 0)
                    }
                }
            } else if inCh == 1 {
                // 单声道复制到所有输出声道
                let src = inChannels[0]
                for i in 0..<frames {
                    let v = src[i]
                    for c in 0..<outCh { outData[i * outCh + c] = v }
                }
            } else {
                for i in 0..<frames {
                    for c in 0..<outCh {
                        outData[i * outCh + c] = (c < inCh) ? inChannels[c][i] : 0
                    }
                }
            }
            return out
        }
        // 兜底：AVAudioConverter
        return convertViaConverter(buffer, to: outFormat)
    }

    static func convertViaConverter(_ buffer: AVAudioPCMBuffer, to outFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let converter = AVAudioConverter(from: buffer.format, to: outFormat) else { return nil }
        let capacity = AVAudioFrameCount(Double(buffer.frameCapacity) * outFormat.sampleRate / max(buffer.format.sampleRate, 1)) + 16
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return nil }
        var done = false
        let block: AVAudioConverterInputBlock = { _, outStatus in
            if done {
                outStatus.pointee = .noDataNow
                return nil
            }
            outStatus.pointee = .haveData
            done = true
            return buffer
        }
        var error: NSError?
        let status = converter.convert(to: out, error: &error, withInputFrom: block)
        return status == .haveData ? out : nil
    }

    static func timestampString() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f.string(from: Date())
    }

    static func destinationURL() -> URL {
        let dir = videoFolderURL()
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH-mm-ss"
        var url = dir.appendingPathComponent("录屏 \(f.string(from: Date())).mp4")
        var i = 1
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("录屏 \(f.string(from: Date())) (\(i)).mp4")
            i += 1
        }
        return url
    }
}
