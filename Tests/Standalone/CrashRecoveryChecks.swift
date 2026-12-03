import Foundation
import AVFoundation
import Darwin

/// Standalone process-crash test. Only operates on its own marked /private/tmp/echo-crash-check-* fixture.
@main
struct CrashRecoveryChecks {
    private static let marker = "echo-synthetic-crash-recovery-v1"
    private static let frames = 24_000

    @MainActor
    static func main() async {
        do {
            let arguments = Array(CommandLine.arguments.dropFirst())
            let mode = arguments.first ?? "run"
            if mode == "run" {
                let root = URL(fileURLWithPath: "/private/tmp/echo-crash-check-" + UUID().uuidString)
                try runParent(root: root)
                return
            }
            guard arguments.count == 2 else { throw failure("usage: crash|recover PRIVATE_FIXTURE_ROOT; or run") }
            let root = try checkedRoot(arguments[1])
            switch mode {
            case "crash": try crash(root: root)
            case "recover": try recover(root: root)
            default: throw failure("unknown test mode")
            }
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func checkedRoot(_ path: String) throws -> URL {
        let root = URL(fileURLWithPath: path).standardizedFileURL
        guard ["/private/tmp", "/tmp"].contains(root.deletingLastPathComponent().path),
              root.lastPathComponent.hasPrefix("echo-crash-check-"),
              (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else {
            throw failure("fixture root must be a non-symlink /private/tmp/echo-crash-check-* directory")
        }
        return root
    }

    @MainActor
    private static func crash(root: URL) throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: root.path) {
            guard try manager.contentsOfDirectory(atPath: root.path).isEmpty else { throw failure("crash fixture must be empty") }
        } else {
            try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        try Data(marker.utf8).write(to: root.appendingPathComponent(".synthetic-test-marker"))
        let lease = try ArchiveProcessLock(root: root)
        let archive = RecordingArchive(rootURL: root.appendingPathComponent("Recordings"))
        let audio = try archive.createRecording()
        guard manager.createFile(atPath: audio.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw failure("cannot create fixture WAV")
        }
        let handle = try FileHandle(forWritingTo: audio)
        try handle.write(contentsOf: wavWithUnfinishedHeader())
        try handle.synchronize()
        try handle.close()
        try archive.mark(audio, state: .transcribing)
        guard archive.records.count == 1, archive.records[0].state == .transcribing else {
            throw failure("fixture did not enter transcribing")
        }
        // SIGKILL is intentional: no deinit, cleanup, or normal quit callback can run.
        withExtendedLifetime(lease) {
            _ = Darwin.kill(getpid(), SIGKILL)
            _exit(99)
        }
    }

    @MainActor
    private static func recover(root: URL) throws {
        guard try String(contentsOf: root.appendingPathComponent(".synthetic-test-marker"), encoding: .utf8) == marker else {
            throw failure("not this harness's synthetic fixture")
        }
        let lease = try ArchiveProcessLock(root: root)
        try withExtendedLifetime(lease) {
            let archive = RecordingArchive(rootURL: root.appendingPathComponent("Recordings"))
            guard archive.errorMessage == nil, archive.records.count == 1,
                  let record = archive.records.first, record.state == .interrupted,
                  archive.audioExists(for: record.id) else {
                throw failure("crashed task did not recover as interrupted with retained audio")
            }
            let audio = archive.audioURL(for: record.id)
            let repaired = try Data(contentsOf: audio)
            let original = wavWithUnfinishedHeader()
            guard repaired.count == original.count, repaired.count >= 44,
                  repaired.subdata(in: 44..<repaired.count) == original.subdata(in: 44..<original.count),
                  littleEndian32(repaired, at: 4) == UInt32(repaired.count - 8),
                  littleEndian32(repaired, at: 40) == UInt32(repaired.count - 44) else {
                throw failure("WAV repair changed PCM payload or did not finalize RIFF sizes")
            }
            let decoded = try AVAudioFile(forReading: audio)
            guard decoded.length == Int64(frames), decoded.processingFormat.sampleRate == 24_000 else {
                throw failure("recovered WAV is not decodable to the complete fixture length")
            }
            let reload = RecordingArchive(rootURL: archive.rootURL)
            guard reload.records.first?.state == .interrupted,
                  try Data(contentsOf: audio) == repaired else { throw failure("repeated restart changed recovered audio") }
            print("PASS kernel_releases_writer_lock_after_sigkill")
            print("PASS crashed_transcription_recovers_as_interrupted")
            print("PASS wav_header_repaired_and_full_pcm_payload_unchanged")
            print("PASS recovered_wav_decodes_and_second_restart_is_idempotent")
        }
    }

    private static func runParent(root: URL) throws {
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        let child = Process()
        child.executableURL = executable
        child.arguments = ["crash", root.path]
        try child.run()
        child.waitUntilExit()
        guard child.terminationReason == .uncaughtSignal, child.terminationStatus == SIGKILL else {
            throw failure("child did not exit via real SIGKILL: \(child.terminationStatus)")
        }
        print("PASS child_exit_is_SIGKILL_9")
        let recovery = Process()
        recovery.executableURL = executable
        recovery.arguments = ["recover", root.path]
        try recovery.run()
        recovery.waitUntilExit()
        guard recovery.terminationReason == .exit, recovery.terminationStatus == 0 else { throw failure("recovery process failed") }
        print("ALL CRASH RECOVERY CHECKS PASSED")
        print("Synthetic fixture retained at \(root.path)")
    }

    private static func wavWithUnfinishedHeader() -> Data {
        var bytes = Data()
        func text(_ text: String) { bytes.append(Data(text.utf8)) }
        func u16(_ value: UInt16) { var v = value.littleEndian; withUnsafeBytes(of: &v) { bytes.append(contentsOf: $0) } }
        func u32(_ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { bytes.append(contentsOf: $0) } }
        text("RIFF"); u32(0); text("WAVEfmt "); u32(16); u16(1); u16(1)
        u32(24_000); u32(48_000); u16(2); u16(16); text("data"); u32(0)
        for i in 0..<frames {
            let sample = Int16(sin(Double(i) * 2 * Double.pi * 440 / 24_000) * 3_000)
            u16(UInt16(bitPattern: sample))
        }
        return bytes
    }

    private static func littleEndian32(_ data: Data, at index: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | UInt32(data[index + $1]) << UInt32($1 * 8) }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "CrashRecoveryChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
