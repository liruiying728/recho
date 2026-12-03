import AVFoundation
import Foundation

/// Allows lifecycle checks to use a synthetic recorder without microphone access.
@MainActor
protocol AudioCapturing: AnyObject {
    var onMaximumDuration: ((URL) -> Void)? { get set }
    var onAudioInterruption: ((URL) -> Void)? { get set }
    var onFailure: ((AudioCaptureError, URL?) -> Void)? { get set }
    var lastCreatedURL: URL? { get }
    var lastStopReason: CaptureStopReason? { get }
    var recordingURL: URL? { get }
    var isRecording: Bool { get }
    var elapsed: TimeInterval { get }
    func currentLevel() -> Float
    func start() async throws
    func stop() throws -> URL
    func cancel()
    func remove(_ url: URL)
    func cleanup()
}

/// Records mono 24 kHz 16-bit PCM WAV files directly into the private recovery archive.
/// Recording starts only from an explicit `start()` call.
@MainActor
final class AudioCapture: NSObject, AVAudioRecorderDelegate, AudioCapturing {
    static let maximumDuration: TimeInterval = 300

    /// Called when the 5-minute cap ends the recording. The file is complete and owned by the caller.
    var onMaximumDuration: ((URL) -> Void)?
    /// Called when the device or encoder fails. The partial file is kept for Retry when it exists.
    var onFailure: ((AudioCaptureError, URL?) -> Void)?

    var onAudioInterruption: ((URL) -> Void)?
    private var watchdog: Timer?
    private var lastProgress = Date()
    private var lastTime: TimeInterval = 0

    private var recorder: AVAudioRecorder?
    private let destination: () throws -> URL
    private var ownedFiles: Set<URL> = []
    private var generation = 0
    private var stoppingByRequest = false
    private(set) var lastCreatedURL: URL?
    private(set) var lastStopReason: CaptureStopReason?

    init(destination: @escaping () throws -> URL) {
        self.destination = destination
        super.init()
    }

    var recordingURL: URL? { recorder?.url }

    static var microphoneStatus: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    var isRecording: Bool { recorder != nil }

    /// Seconds recorded so far, or zero when idle.
    var elapsed: TimeInterval { recorder?.currentTime ?? 0 }

    /// Normalized input level from 0 to 1, or zero when idle. For UI only.
    func currentLevel() -> Float {
        guard let recorder else { return 0 }
        recorder.updateMeters()
        let decibels = recorder.averagePower(forChannel: 0)
        return max(0, min(1, (decibels + 50) / 50))
    }

    /// Asks for microphone access on first use, then starts recording.
    func start() async throws {
        guard recorder == nil else { throw AudioCaptureError.alreadyRecording }
        lastStopReason = nil
        lastCreatedURL = nil
        generation += 1
        let startGeneration = generation
        switch Self.microphoneStatus {
        case .authorized: break
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            guard granted else { throw AudioCaptureError.microphoneDenied }
        default: throw AudioCaptureError.microphoneDenied
        }
        guard startGeneration == generation, recorder == nil else { throw AudioCaptureError.cancelled }

        let url: URL
        do { url = try makeFileURL() }
        catch { throw AudioCaptureError.storageFailed(Self.fileError(error)) }
        let newRecorder = try Self.prepareRecorder(at: url)
        newRecorder.delegate = self
        newRecorder.isMeteringEnabled = true
        ownedFiles.insert(url)
        guard newRecorder.record(forDuration: Self.maximumDuration) else {
            remove(url)
            throw AudioCaptureError.startFailed
        }
        stoppingByRequest = false
        recorder = newRecorder
        lastProgress = Date(); lastTime = 0
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let recorder = self.recorder else { return }
                if recorder.currentTime > self.lastTime { self.lastTime = recorder.currentTime; self.lastProgress = Date() }
                if !recorder.isRecording || Date().timeIntervalSince(self.lastProgress) > 2 {
                    self.endForDeviceFailure()
                }
            }
        }
        watchdog = timer; RunLoop.main.add(timer, forMode: .common)
    }

    private func stopWatchdog() {
        watchdog?.invalidate()
        watchdog = nil
    }
    private func endForDeviceFailure() {
        guard recorder != nil, let url = try? stop() else { return }
        lastStopReason = .deviceFailure
        onAudioInterruption?(url)
    }

    /// Preparing allocates a WAV but does not capture microphone samples.
    /// The file has to exist before chmod; AVAudioRecorder's initializer does not create it.
    static func prepareRecorder(at url: URL) throws -> AVAudioRecorder {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: url.path),
              manager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw AudioCaptureError.storageFailed("无法创建新的私有文件")
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 24_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        let newRecorder: AVAudioRecorder
        do {
            newRecorder = try AVAudioRecorder(url: url, settings: settings)
        } catch {
            throw AudioCaptureError.storageFailed(Self.fileError(error))
        }
        guard newRecorder.prepareToRecord() else { throw AudioCaptureError.startFailed }
        do {
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            newRecorder.stop()
            throw AudioCaptureError.storageFailed(Self.fileError(error))
        }
        return newRecorder
    }

    private static func fileError(_ error: Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }

    /// Stops recording and returns the finished file. The caller removes it with `remove(_:)`.
    func stop() throws -> URL {
        guard let recorder else { throw AudioCaptureError.notRecording }
        lastStopReason = nil
        stopWatchdog()
        stoppingByRequest = true
        recorder.stop()
        self.recorder = nil
        generation += 1
        return recorder.url
    }

    /// Stops any recording, including a pending permission request, and deletes its file.
    func cancel() {
        generation += 1
        stopWatchdog()
        guard let recorder else { return }
        stoppingByRequest = true
        recorder.stop()
        self.recorder = nil
        // A cancelled or interrupted recording stays in the recovery archive.
    }

    /// Deletes one owned audio file, for example after a successful transcription.
    func remove(_ url: URL) {
        // Only an explicit Delete in the archive may remove audio.
        ownedFiles.remove(url)
    }

    /// Cancels recording and deletes every owned file and the private directory. Call on quit.
    func cleanup() {
        cancel()
        ownedFiles.removeAll()
    }

    private func makeFileURL() throws -> URL {
        let url = try destination()
        lastCreatedURL = url
        return url
    }

    private func recorderFinished(_ finished: AVAudioRecorder, successfully: Bool) {
        guard finished === recorder, !stoppingByRequest else { return }
        stopWatchdog()
        recorder = nil
        generation += 1
        let url = finished.url
        if successfully {
            lastStopReason = .maximumDuration
            onMaximumDuration?(url)
        } else {
            lastStopReason = .deviceFailure
            onFailure?(.deviceFailed, ownedFiles.contains(url) ? url : nil)
        }
    }

    private func recorderFailed(_ failed: AVAudioRecorder) {
        guard failed === recorder else { return }
        stopWatchdog()
        stoppingByRequest = true
        failed.stop()
        recorder = nil
        generation += 1
        lastStopReason = .deviceFailure
        onFailure?(.deviceFailed, ownedFiles.contains(failed.url) ? failed.url : nil)
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        DispatchQueue.main.async { self.recorderFinished(recorder, successfully: flag) }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        DispatchQueue.main.async { self.recorderFailed(recorder) }
    }
}
