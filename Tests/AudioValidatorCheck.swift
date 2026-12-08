import AVFoundation
import Foundation

@main
struct AudioValidatorCheck {
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetMementoAudioValidator-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 1,
            interleaved: false
        )!
        let silentURL = directory.appendingPathComponent("silent.caf")
        let audibleURL = directory.appendingPathComponent("audible.caf")
        try writeFixture(to: silentURL, format: format, audible: false)
        try writeFixture(to: audibleURL, format: format, audible: true)

        let silent = await MeetingAudioValidator.validate(url: silentURL, expectedDuration: 2)
        precondition(!silent.isPlayable)
        precondition(silent.warning?.localizedCaseInsensitiveContains("silence") == true)

        let audible = await MeetingAudioValidator.validate(url: audibleURL, expectedDuration: 2)
        precondition(audible.isPlayable)
        precondition(audible.warning == nil)
        try await validateFloatPCMWriter(in: directory)
        print("MeetMemento audio validator checks passed")
    }

    private static func writeFixture(
        to url: URL,
        format: AVAudioFormat,
        audible: Bool
    ) throws {
        let frames = AVAudioFrameCount(format.sampleRate * 2)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        if audible, let channel = buffer.floatChannelData?[0] {
            for frame in 0..<Int(frames) {
                channel[frame] = 0.2 * sin(Float(frame) * 2 * .pi * 440 / Float(format.sampleRate))
            }
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    private static func validateFloatPCMWriter(in directory: URL) async throws {
        let url = directory.appendingPathComponent("writer-output.caf")
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 2,
            interleaved: false
        )!
        let flags = format.streamDescription.pointee.mFormatFlags
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: Int(format.channelCount),
            AVLinearPCMBitDepthKey: Int(format.streamDescription.pointee.mBitsPerChannel),
            AVLinearPCMIsFloatKey: flags & kAudioFormatFlagIsFloat != 0,
            AVLinearPCMIsBigEndianKey: flags & kAudioFormatFlagIsBigEndian != 0,
            AVLinearPCMIsNonInterleaved: false
        ]
        let writer = try AVAssetWriter(outputURL: url, fileType: .caf)
        let input = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: settings,
            sourceFormatHint: format.formatDescription
        )
        precondition(writer.canAdd(input))
        writer.add(input)
        precondition(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let frames: AVAudioFrameCount = 48_000
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        pcm.frameLength = frames
        for channel in 0..<Int(format.channelCount) {
            for frame in 0..<Int(frames) {
                pcm.floatChannelData![channel][frame] = 0.2
                    * sin(Float(frame) * 2 * .pi * 440 / Float(format.sampleRate))
            }
        }

        var sampleBuffer: CMSampleBuffer?
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 48_000),
            presentationTimeStamp: .zero,
            decodeTimeStamp: .invalid
        )
        let createStatus = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: nil,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: format.formatDescription,
            sampleCount: CMItemCount(frames),
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        )
        precondition(createStatus == noErr)
        let dataStatus = CMSampleBufferSetDataBufferFromAudioBufferList(
            sampleBuffer!,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: UInt32(kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment),
            bufferList: pcm.mutableAudioBufferList
        )
        precondition(dataStatus == noErr)
        precondition(input.append(sampleBuffer!))
        input.markAsFinished()
        await writer.finishWriting()
        precondition(writer.status == .completed)

        let output = try AVAudioFile(forReading: url)
        let result = AVAudioPCMBuffer(
            pcmFormat: output.processingFormat,
            frameCapacity: 48_000
        )!
        try output.read(into: result)
        var peak: Float = 0
        if let channels = result.floatChannelData {
            for channel in 0..<Int(result.format.channelCount) {
                for frame in 0..<Int(result.frameLength) {
                    peak = max(peak, abs(channels[channel][frame]))
                }
            }
        }
        precondition(peak > 0.1)
    }
}
