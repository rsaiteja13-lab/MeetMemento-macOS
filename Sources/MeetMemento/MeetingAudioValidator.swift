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
}
