import AVFoundation
import Foundation
import Darwin

struct AudioArchiveValidation: Sendable {
    let sourceBytes: Int64
    let outputBytes: Int64
    let sourceFrames: Int64
    let outputFrames: Int64
    let sampleRate: Double
}

enum AudioArchiveError: LocalizedError {
    case conversionFailed
    case invalidAudio
    case durationMismatch
    case sourceChanged

    var errorDescription: String? {
        switch self {
        case .conversionFailed: return "M4A 转换未完成，WAV 仍保留。"
        case .invalidAudio: return "M4A 未通过完整解码检查，WAV 仍保留。"
        case .durationMismatch: return "转换前后音频时长不一致，WAV 仍保留。"
        case .sourceChanged: return "转换期间录音有变化，WAV 仍保留。"
        }
    }
}

/// Runs off the main actor. Only the private archive file is sent to the local macOS encoder.
enum AudioArchiveEncoder {
    typealias Encoder = @Sendable (URL, URL) throws -> Void

    static func encode(_ source: URL, _ destination: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        process.arguments = ["-f", "m4af", "-d", "aac ", "-b", "64000", source.path, destination.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let watchdog = DispatchWorkItem {
            guard process.isRunning else { return }
            process.terminate()
            // A stuck encoder must not keep application termination waiting indefinitely.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 60, execute: watchdog)
        defer { watchdog.cancel() }
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw AudioArchiveError.conversionFailed
        }
    }

    static func makeCandidate(source: URL, destination: URL, encoder: Encoder) throws -> AudioArchiveValidation {
        let before = try signature(source)
        try encoder(source, destination)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        let handle = try FileHandle(forUpdating: destination)
        try handle.synchronize()
        try handle.close()
        let result = try validate(source: source, output: destination)
        guard before == (try signature(source)) else { throw AudioArchiveError.sourceChanged }
        return result
    }

    /// Decode the whole M4A, not only its header, before the archive can discard the WAV.
    static func validate(source: URL, output: URL) throws -> AudioArchiveValidation {
        let original = try decodedInfo(source)
        let compressed = try decodedInfo(output)
        guard compressed.formatID == kAudioFormatMPEG4AAC,
              original.channels == compressed.channels,
              abs(original.sampleRate - compressed.sampleRate) < 0.01 else {
            throw AudioArchiveError.invalidAudio
        }
        let tolerance = max(0.02, 1024 / original.sampleRate)
        guard abs(Double(original.frames) / original.sampleRate
                  - Double(compressed.frames) / compressed.sampleRate) <= tolerance else {
            throw AudioArchiveError.durationMismatch
        }
        let manager = FileManager.default
        let sourceBytes = (try manager.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.int64Value ?? 0
        let outputBytes = (try manager.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard sourceBytes > 0, outputBytes > 0 else { throw AudioArchiveError.invalidAudio }
        return AudioArchiveValidation(sourceBytes: sourceBytes, outputBytes: outputBytes,
                                      sourceFrames: original.frames, outputFrames: compressed.frames,
                                      sampleRate: original.sampleRate)
    }

    private struct Signature: Equatable {
        let size: Int64
        let modified: Date?
    }

    private static func signature(_ url: URL) throws -> Signature {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return Signature(size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                         modified: attributes[.modificationDate] as? Date)
    }

    private struct DecodedAudio {
        let frames: Int64
        let sampleRate: Double
        let channels: AVAudioChannelCount
        let formatID: AudioFormatID
    }

    private static func decodedInfo(_ url: URL) throws -> DecodedAudio {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard format.sampleRate > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else {
            throw AudioArchiveError.invalidAudio
        }
        var frames: Int64 = 0
        while frames < file.length {
            buffer.frameLength = 0
            let remaining = AVAudioFrameCount(min(Int64(buffer.frameCapacity), file.length - frames))
            try file.read(into: buffer, frameCount: remaining)
            guard buffer.frameLength > 0 else { throw AudioArchiveError.invalidAudio }
            frames += Int64(buffer.frameLength)
        }
        guard frames > 0, frames == file.length else { throw AudioArchiveError.invalidAudio }
        return DecodedAudio(frames: frames, sampleRate: format.sampleRate, channels: format.channelCount,
                            formatID: file.fileFormat.streamDescription.pointee.mFormatID)
    }
}
