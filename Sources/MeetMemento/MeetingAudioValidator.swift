import AVFoundation
import Foundation

struct MeetingAudioValidation: Sendable {
    let isPlayable: Bool
    let duration: TimeInterval
    let warning: String?
}

enum MeetingAudioValidator {
    static func validate(url: URL, expectedDuration: TimeInterval) async -> MeetingAudioValidation {
        // Opening a damaged legacy AAC track can block for several seconds.
        // Keep that work away from the main actor so library repair never
        // stalls meeting detection, health heartbeats, or the app UI.
        await Task.detached(priority: .utility) {
            await performValidation(url: url, expectedDuration: expectedDuration)
        }.value
    }

    private static func performValidation(
        url: URL,
        expectedDuration: TimeInterval
    ) async -> MeetingAudioValidation {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return failed("The meeting audio wasn’t saved.")
        }

        do {
            let asset = AVURLAsset(url: url)
            async let playable = asset.load(.isPlayable)
            async let durationValue = asset.load(.duration)
            async let audioTracks = asset.loadTracks(withMediaType: .audio)
            let (isPlayable, duration, tracks) = try await (playable, durationValue, audioTracks)
            let seconds = duration.isNumeric ? duration.seconds : 0

            guard isPlayable, !tracks.isEmpty, seconds.isFinite, seconds > 0.5 else {
                return failed("The meeting audio file can’t be played.", duration: seconds)
            }

            // AVURLAsset can describe a damaged or unsupported audio track as
            // playable. Open the completed file through the decoder and read a
            // short buffer before the recording is advertised to the library.
            let audioFile = try AVAudioFile(forReading: url)
            guard audioFile.length > 0,
                  let buffer = AVAudioPCMBuffer(
                    pcmFormat: audioFile.processingFormat,
                    frameCapacity: 4_096
                  ) else {
                return failed("The meeting audio file can’t be decoded.", duration: seconds)
            }
            try audioFile.read(into: buffer, frameCount: min(4_096, AVAudioFrameCount(audioFile.length)))
            guard buffer.frameLength > 0 else {
                return failed("The meeting audio file contains no readable samples.", duration: seconds)
            }

            // A valid PCM container can still contain only zero-valued samples.
            // This has occurred when ScreenCaptureKit continued delivering audio
            // callbacks after an output-device transition, leaving a full-length
            // but silent file. Sample windows across the entire meeting so the
            // silent track is never preferred over an audible microphone track.
            guard try containsAudibleSamples(in: audioFile) else {
                return failed("The meeting audio track contains only silence.", duration: seconds)
            }

            let allowedDifference = max(15, min(60, expectedDuration * 0.08))
            let substantiallyShort = expectedDuration >= 30 && seconds + allowedDifference < expectedDuration
            return MeetingAudioValidation(
                isPlayable: true,
                duration: seconds,
                warning: substantiallyShort
                    ? "The meeting audio ended early. Your microphone track may contain additional audio."
                    : nil
            )
        } catch {
            return failed("The meeting audio file can’t be decoded.")
        }
    }

    private static func failed(_ warning: String, duration: TimeInterval = 0) -> MeetingAudioValidation {
        MeetingAudioValidation(
            isPlayable: false,
            duration: max(0, duration.isFinite ? duration : 0),
            warning: warning
        )
    }

    private static func containsAudibleSamples(in audioFile: AVAudioFile) throws -> Bool {
        let format = audioFile.processingFormat
        let framesPerWindow = AVAudioFrameCount(min(
            Double(audioFile.length),
            max(4_096, format.sampleRate * 0.125)
        ))
        guard framesPerWindow > 0,
              let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: framesPerWindow
              ) else { return false }

        let maximumWindows = 24
        let lastStart = max(0, audioFile.length - AVAudioFramePosition(framesPerWindow))
        for index in 0..<maximumWindows {
            let fraction = maximumWindows == 1
                ? 0
                : Double(index) / Double(maximumWindows - 1)
            audioFile.framePosition = AVAudioFramePosition(Double(lastStart) * fraction)
            buffer.frameLength = 0
            try audioFile.read(into: buffer, frameCount: framesPerWindow)
            if containsAudibleSamples(in: buffer) { return true }
        }
        return false
    }

    private static func containsAudibleSamples(in buffer: AVAudioPCMBuffer) -> Bool {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0 else { return false }
        let samplesPerChannel = buffer.format.isInterleaved ? frames * channels : frames
        let threshold = 0.000_01

        switch buffer.format.commonFormat {
        case .pcmFormatFloat32:
            guard let data = buffer.floatChannelData else { return false }
            let channelCount = buffer.format.isInterleaved ? 1 : channels
            for channel in 0..<channelCount {
                for sample in 0..<samplesPerChannel where abs(Double(data[channel][sample])) > threshold {
                    return true
                }
            }
        case .pcmFormatInt16:
            guard let data = buffer.int16ChannelData else { return false }
            let channelCount = buffer.format.isInterleaved ? 1 : channels
            for channel in 0..<channelCount {
                for sample in 0..<samplesPerChannel where abs(Int(data[channel][sample])) > 1 {
                    return true
                }
            }
        case .pcmFormatInt32:
            guard let data = buffer.int32ChannelData else { return false }
            let channelCount = buffer.format.isInterleaved ? 1 : channels
            for channel in 0..<channelCount {
                for sample in 0..<samplesPerChannel where abs(Int64(data[channel][sample])) > 1_000 {
                    return true
                }
            }
        default:
            return false
        }
        return false
    }
}
