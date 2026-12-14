import Foundation

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, file: StaticString = #file, line: UInt = #line) {
    precondition(actual == expected, "Expected \(expected), got \(actual)", file: file, line: line)
}

func expectEqual(_ actual: Float, _ expected: Float, accuracy: Float, file: StaticString = #file, line: UInt = #line) {
    precondition(abs(actual - expected) <= accuracy, "Expected \(expected), got \(actual)", file: file, line: line)
}

final class AudioMixerTests {
    func testMixedAudioWaitsForBothSourcesAndAddsStereoSamples() {
        let mixer = AudioMixer()
        mixer.enable(system: true, microphone: true)
        mixer.push(system: [0.1, 0.2, 0.3, 0.4])
        expectEqual(mixer.drainableFrames(), 0)
        mixer.push(microphone: [0.2, 0.3])
        let result = mixer.drain(maxFrames: 8192)
        expectEqual(result.startFrame, 0)
        expectEqual(result.samples.count, 2)
        expectEqual(result.samples[0], 0.3, accuracy: 0.00001)
        expectEqual(result.samples[1], 0.5, accuracy: 0.00001)
        mixer.push(microphone: [0.1, 0.2])
        let next = mixer.drain(maxFrames: 8192)
        expectEqual(next.startFrame, 1)
        expectEqual(next.samples[0], 0.4, accuracy: 0.00001)
        expectEqual(next.samples[1], 0.6, accuracy: 0.00001)
    }

    func testUnavailableMicrophoneDoesNotBlockSystemAudioAfterFallback() {
        let mixer = AudioMixer()
        mixer.enable(system: true, microphone: true)
        mixer.push(system: [0.25, 0.5, -0.25, -0.5])
        mixer.setMic(enabled: false)
        expectEqual(mixer.drain(maxFrames: 8192).samples, [0.25, 0.5, -0.25, -0.5])
    }

    func testNextSessionClearsBufferedAudioAndResetsTimestamp() {
        let mixer = AudioMixer()
        mixer.enable(system: true, microphone: false)
        mixer.push(system: [1, 1, 2, 2])
        _ = mixer.drain(maxFrames: 1)
        mixer.enable(system: false, microphone: true)
        mixer.push(microphone: [0.5, 0.25])
        let result = mixer.drain(maxFrames: 8192)
        expectEqual(result.startFrame, 0)
        expectEqual(result.samples, [0.5, 0.25])
        expectEqual(mixer.drainableFrames(), 0)
    }

    func testBufferCompactionKeepsAbsoluteAudioTimestamp() {
        let mixer = AudioMixer()
        mixer.enable(system: true, microphone: false)
        let count = 48000 * 4
        mixer.push(system: [Float](repeating: 0.25, count: count * 2))
        expectEqual(mixer.drain(maxFrames: count).samples.count, count * 2)
        mixer.push(system: [0.1, 0.2])
        let result = mixer.drain(maxFrames: 8192)
        expectEqual(result.startFrame, count)
        expectEqual(result.samples, [0.1, 0.2])
    }

    func testMicrophoneJoinedDuringSessionAlignsToSystemPosition() {
        let mixer = AudioMixer()
        mixer.enable(system: true, microphone: false)
        mixer.push(system: [0.1, 0.2, 0.3, 0.4])
        _ = mixer.drain(maxFrames: 2)
        mixer.setMic(enabled: true)
        mixer.alignMicToSystem()
        mixer.push(system: [0.3, 0.4])
        mixer.push(microphone: [0.2, 0.1])
        let result = mixer.drain(maxFrames: 8192)
        expectEqual(result.startFrame, 2)
        expectEqual(result.samples, [0.5, 0.5])
    }
}

let tests = AudioMixerTests()
tests.testMixedAudioWaitsForBothSourcesAndAddsStereoSamples()
tests.testUnavailableMicrophoneDoesNotBlockSystemAudioAfterFallback()
tests.testNextSessionClearsBufferedAudioAndResetsTimestamp()
tests.testBufferCompactionKeepsAbsoluteAudioTimestamp()
tests.testMicrophoneJoinedDuringSessionAlignsToSystemPosition()
print("PASS: 5 audio mixer tests (no screen or microphone access)")
