import AppKit
import ApplicationServices
import AVFoundation
import DictationCore
import ServiceManagement

/// Owns dictation, sign-in, permissions, shortcut, and preferences for every view.
@MainActor
final class AppModel: NSObject, ObservableObject {
    let preferences: AppPreferences
    let history: TranscriptionHistory
    let archive: RecordingArchive

    @Published private(set) var phase: DictationPhase = .idle
    @Published private(set) var captureStopReason: CaptureStopReason?
    @Published private(set) var connection: ConnectionStatus = .checking
    @Published private(set) var cliAvailable = CodexAuthentication.cliAvailable
    @Published private(set) var authError: String?
    @Published private(set) var microphone = PermissionStatus(AudioCapture.microphoneStatus)
    @Published private(set) var accessibilityTrusted = AccessibilityPermission.check()
    @Published private(set) var hotkeyError: String?
    /// True when the last shortcut failed because a macOS shortcut, such as Spotlight, owns it.
    @Published private(set) var hotkeyBlockedBySystem = false
    @Published private(set) var isCapturingShortcut = false
    @Published private(set) var shortcutTestStatus: ShortcutTestStatus = .idle
    @Published private(set) var launchAtLogin = LaunchAtLoginStatus.current()
    @Published private(set) var launchAtLoginError: String?
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var level: Float = 0
    /// The last successful transcript. Memory only.
    @Published private(set) var lastTranscript: String?
    @Published private(set) var practiceTranscript: String?
    @Published private(set) var isPracticeSession = false
    @Published private(set) var isDeletingRecording = false

    private let audio: any AudioCapturing
    private let paste: PasteCoordinator
    private let transcribeAudio: @Sendable (URL) async throws -> String
    private var shortcut: GlobalShortcut?
    private var generation = 0
    private var operation: Task<Void, Never>?
    private var signInTask: Task<Void, Never>?
    private var activeAudio: URL?
    private var failedAudio: URL?
    private var meterTimer: Timer?
    private var permissionRefresh: Task<Void, Never>?
    private var isPracticingInOnboarding = false
    private var deletionTask: Task<Void, Never>?
    private var shuttingDown = false
    private var lastTranscriptID: UUID?

    static let installCodexURL = URL(string: "https://developers.openai.com/codex/cli/")!

    init(preferences: AppPreferences? = nil, pasteboard: NSPasteboard? = nil,
         history: TranscriptionHistory? = nil, archive: RecordingArchive? = nil,
         audioCapture: (any AudioCapturing)? = nil,
         transcribeAudio: @escaping @Sendable (URL) async throws -> String = {
             try await TranscriptionClient().transcribe(file: $0)
         }) {
        self.preferences = preferences ?? AppPreferences()
        self.history = history ?? TranscriptionHistory()
        let recordingArchive = archive ?? RecordingArchive(rootURL: history.map {
            $0.storageURL.deletingLastPathComponent().appendingPathComponent("Recordings", isDirectory: true)
        } ?? RecordingArchive.defaultRootURL)
        self.archive = recordingArchive
        self.transcribeAudio = transcribeAudio
        audio = audioCapture ?? AudioCapture(destination: { try recordingArchive.createRecording() })
        paste = PasteCoordinator(pasteboard: pasteboard ?? .general)
        super.init()
        lastTranscript = recordingArchive.records.compactMap(\.text).first
        lastTranscriptID = recordingArchive.records.first(where: { $0.text != nil })?.id
        audio.onMaximumDuration = { [weak self] url in self?.captureEnded(url: url) }
        audio.onAudioInterruption = { [weak self] url in self?.captureInterrupted(url: url) }
        audio.onFailure = { [weak self] error, url in self?.captureFailed(error, url: url) }
        refreshStatus()
    }

    // MARK: Derived state

    private(set) var copyingInterruptedAudio = false
    var statusText: String {
        if phase == .transcribing, let reason = captureStopReason, reason.isAutomatic {
            return "\(reason.overlayMessage)，正在转写…"
        }
        return copyingInterruptedAudio && phase == .transcribing ? "已停止收音，正在转写…" : phase.statusText
    }
    var canStart: Bool { !shuttingDown && !isDeletingRecording && !phase.isBusy && !paste.isLeasePending }
    var canRetry: Bool { failedAudio != nil && canStart }
    var canChangeSettings: Bool { canStart }
    var hotkey: HotkeySpec { preferences.hotkey }
    var isAuthenticating: Bool { connection == .signingIn || connection == .renewing }
    var commandSpaceIsActive: Bool {
        hotkey == .commandSpace && shortcut?.current == .commandSpace && hotkeyError == nil
    }
    var isReadyToDictate: Bool {
        connection.isUsable && (microphone == .granted || microphone == .notRequested)
    }

    /// Items still missing for onboarding. Accessibility is optional.
    var missingRequirements: [String] {
        var missing: [String] = []
        if !connection.isUsable { missing.append("Sign in with ChatGPT") }
        if microphone != .granted { missing.append("Allow microphone access") }
        return missing
    }

    // MARK: Lifecycle

    /// Registers the saved shortcut. Call once after launch.
    func activate() {
        if shortcut == nil { shortcut = GlobalShortcut { [weak self] in self?.receiveGlobalShortcut() } }
        do {
            try shortcut?.replace(with: preferences.hotkey)
            hotkeyError = nil
        } catch {
            hotkeyError = error.localizedDescription
            if case GlobalShortcut.RegistrationError.systemShortcut = error { hotkeyBlockedBySystem = true }
        }
    }

    /// Rechecks sign-in, permissions, and login item status without prompting.
    func refreshStatus() {
        cliAvailable = CodexAuthentication.cliAvailable
        if signInTask == nil { connection = ConnectionStatus.current() }
        microphone = PermissionStatus(AudioCapture.microphoneStatus)
        if microphone == .granted, case .failed(let failure) = phase,
           failure.recovery == .microphoneSettings { phase = .idle }
        accessibilityTrusted = AccessibilityPermission.check()
        launchAtLogin = LaunchAtLoginStatus.current()
        recheckPermissionsAfterReturn()
        AppHealth.write(self)
    }

    /// macOS can publish a permission change after its Settings window loses focus.
    /// Recheck briefly so the UI reflects the grant without another click.
    private func recheckPermissionsAfterReturn() {
        permissionRefresh?.cancel()
        permissionRefresh = Task { [weak self] in
            for delay in [300_000_000, 700_000_000, 1_500_000_000] as [UInt64] {
                do { try await Task.sleep(nanoseconds: delay) } catch { return }
                guard let self, !Task.isCancelled else { return }
                let microphone = PermissionStatus(AudioCapture.microphoneStatus)
                let accessibility = AccessibilityPermission.check()
                if self.microphone != microphone { self.microphone = microphone }
                if self.accessibilityTrusted != accessibility { self.accessibilityTrusted = accessibility }
            }
        }
    }

    func completeOnboarding() {
        guard missingRequirements.isEmpty else { return }
        preferences.onboardingCompleted = true
    }

    /// Stops accepting new work before awaiting pending durable writes on quit.
    func resumeAfterStorageFailure() { shuttingDown = false }

    func beginShutdown() {
        shuttingDown = true
        if phase != .pasting { cancel() }
    }

    /// Stops work while retaining archived audio and text. Call on quit.
    func cleanup() {
        permissionRefresh?.cancel()
        permissionRefresh = nil
        endShortcutTest()
        isPracticingInOnboarding = false
        cancel()
        signInTask?.cancel()
        signInTask = nil
        audio.cleanup()
        failedAudio = nil
        practiceTranscript = nil
        shortcut?.unregister()
    }

    // MARK: Dictation

    /// Starts recording when idle. Stops and transcribes when recording.
    func toggleDictation() {
        if phase == .recording { stopDictation() } else { startDictation() }
    }

    func startDictation() {
        endShortcutTest()
        startCapture(practice: isPracticingInOnboarding)
    }

    func beginPractice() {
        endShortcutTest()
        isPracticingInOnboarding = true
    }

    func startPracticeDictation() {
        startCapture(practice: true)
    }

    func endPractice() {
        isPracticingInOnboarding = false
        guard isPracticeSession else { return }
        cancel()
        practiceTranscript = nil
    }

    private func startCapture(practice: Bool) {
        guard canStart, !isCapturingShortcut else { return }
        captureStopReason = nil
        copyingInterruptedAudio = false
        isPracticeSession = practice
        if practice { practiceTranscript = nil }
        refreshStatus()
        // Recording and local recovery remain available even while offline or signed out.
        discardFailedAudio()
        generation += 1
        let current = generation
        phase = .preparing
        operation = Task {
            await paste.waitForLease()
            guard current == generation else { return }
            if !isPracticeSession { paste.beginSession(captureContents: preferences.automaticPaste) }
            do {
                try await audio.start()
            } catch let error as AudioCaptureError {
                guard current == generation else { return }
                if let url = audio.lastCreatedURL { try? archive.mark(url, state: .failed, message: error.localizedDescription) }
                microphone = PermissionStatus(AudioCapture.microphoneStatus)
                fail(DictationFailure(captureError: error, audioKept: false))
                AppHealth.write(self)
                return
            } catch {
                guard current == generation else { return }
                fail(DictationFailure(captureError: .startFailed, audioKept: false))
                return
            }
            guard current == generation else { audio.cancel(); return }
            guard audio.isRecording else { return }
            microphone = .granted
            phase = .recording
            AppHealth.write(self)
            startMeter()
            cue(.start)
        }
    }

    func stopDictation() {
        guard phase == .recording, let url = try? audio.stop() else { return }
        captureEnded(url: url)
    }

    /// The recording-stage X discards only the currently open capture. It never
    /// transcribes, touches the clipboard, or deletes an imported/previous record.
    func discardCurrentRecording() {
        guard phase == .recording else { return }
        let url = audio.recordingURL
        let record = url.flatMap { archive.recordID(for: $0) }.flatMap { id in
            archive.records.first { $0.id == id && $0.state == .recording && $0.text == nil }
        }
        captureStopReason = .discarded
        generation += 1
        operation?.cancel()
        operation = nil
        stopMeter()
        // Close the writer and suppress recorder callbacks before deleting its folder.
        audio.cancel()
        activeAudio = nil
        failedAudio = nil
        copyingInterruptedAudio = false
        paste.endSession()
        isPracticeSession = false
        guard let url, let record else {
            fail(DictationFailure(message: "录音已停止，但无法确认本次录音的位置。未删除任何旧录音。",
                                  recovery: .none, overlayMessage: "录音已停止 · 未能删除"))
            return
        }
        do {
            try archive.remove(record.id)
            audio.remove(url)
            phase = .idle
        } catch {
            let message = "录音已停止，但未能完整删除本次录音。请在记录中检查并清理剩余文件。"
            try? archive.mark(url, state: .failed, message: message)
            fail(DictationFailure(message: message, recovery: .none,
                                  overlayMessage: "录音已停止 · 未能删除"))
        }
    }

    /// Cancels recording or transcription, retaining audio. A stale result never pastes.
    /// Paste delivery is short and cannot be cancelled, so it keeps its clipboard lease.
    func cancel() {
        // Delivery owns a short, uncancellable clipboard lease and the history commit.
        guard phase != .pasting else { return }
        if phase.isBusy { captureStopReason = .cancelled }
        generation += 1
        operation?.cancel()
        operation = nil
        stopMeter()
        let retained = activeAudio ?? audio.recordingURL ?? failedAudio
        audio.cancel()
        if let retained {
            try? archive.mark(retained, state: .interrupted, message: "任务已停止，原录音已保留。可在记录中重新转写。")
        }
        if let activeAudio { audio.remove(activeAudio) }
        activeAudio = nil
        discardFailedAudio()
        paste.endSession()
        isPracticeSession = false
        phase = .idle
    }

    /// Sends the kept audio again.
    func retry() {
        guard canRetry, let url = failedAudio else { return }
        captureStopReason = nil
        copyingInterruptedAudio = false
        failedAudio = nil
        generation += 1
        let current = generation
        phase = .preparing
        operation = Task {
            await paste.waitForLease()
            guard current == generation else { return }
            if !isPracticeSession { paste.beginSession(captureContents: preferences.automaticPaste) }
            transcribe(url)
        }
    }

    func retryRecording(_ record: SavedRecording) {
        guard canStart, archive.audioExists(for: record.id) else { return }
        transcribeFile(archive.audioURL(for: record.id))
    }

    func revealRecordingInFinder(_ record: SavedRecording) {
        guard record.state != .recording, archive.audioExists(for: record.id) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([archive.audioURL(for: record.id)])
    }

    func deleteRecording(_ record: SavedRecording) {
        guard canStart else { return }
        isDeletingRecording = true
        let clearsFailedAudio = failedAudio.flatMap { archive.recordID(for: $0) } == record.id
        deletionTask = Task {
            defer { isDeletingRecording = false; deletionTask = nil }
            // Commit removal of the secondary text copy first. If that fails, keep the archive.
            await history.remove(id: record.id)
            guard history.errorMessage == nil else {
                captureStopReason = nil
                fail(DictationFailure(message: "文字历史尚未成功删除，原记录仍保留。请检查磁盘空间或权限后重试。",
                                      recovery: .none, overlayMessage: "未能删除"))
                return
            }
            do {
                try archive.remove(record.id)
                if clearsFailedAudio { failedAudio = nil }
                if lastTranscriptID == record.id {
                    let latest = archive.records.first { $0.text != nil }
                    lastTranscript = latest?.text
                    lastTranscriptID = latest?.id
                }
                if practiceTranscript == record.text { practiceTranscript = nil }
            } catch {
                captureStopReason = nil
                fail(DictationFailure(message: "删除失败，请检查本地权限。未删除的文件仍保留。", recovery: .none,
                                      overlayMessage: "未能删除"))
            }
        }
    }

    func clearAllRecordings() {
        guard canStart else { return }
        isDeletingRecording = true
        deletionTask = Task {
            defer { isDeletingRecording = false; deletionTask = nil }
            await history.clear()
            guard history.errorMessage == nil else {
                captureStopReason = nil
                fail(DictationFailure(message: "未能清空文字历史。录音仍保留，请检查本地权限后重试。",
                                      recovery: .none, overlayMessage: "未能清空记录"))
                return
            }
            await archive.waitForArchiving()
            defer {
                let latest = archive.records.first { $0.text != nil }
                lastTranscriptID = latest?.id
                lastTranscript = latest?.text
                if let failedAudio, !FileManager.default.fileExists(atPath: failedAudio.path) {
                    self.failedAudio = nil
                }
                practiceTranscript = nil
            }
            do {
                try archive.removeAllRecordings()
                captureStopReason = nil
                phase = .idle
            } catch {
                captureStopReason = nil
                fail(DictationFailure(message: "部分录音未能删除。请检查本地权限后再次清空。",
                                      recovery: .none, overlayMessage: "未能清空全部记录"))
            }
        }
    }

    @discardableResult
    func copyTranscript(_ text: String) -> Bool {
        paste.copy(text)
    }

    func copyLastTranscript() {
        guard let lastTranscript, !paste.isLeasePending else { return }
        paste.copy(lastTranscript)
        if !phase.isBusy {
            captureStopReason = nil
            phase = .finished(.copied(.automaticPasteOff))
        }
    }

    /// Pastes the last transcript into the current frontmost app.
    func pasteLastTranscript() {
        guard let text = lastTranscript, canStart else { return }
        captureStopReason = nil
        isPracticeSession = false
        generation += 1
        let current = generation
        phase = .pasting
        operation = Task {
            await paste.waitForLease()
            paste.beginSession()
            let outcome = await paste.deliver(text: text, automaticPaste: true)
            if current == generation { phase = .finished(outcome) }
        }
    }

    /// Test path: transcribes a supplied audio file and delivers it like a recording. No microphone use.
    /// The supplied file is not owned, so it is never deleted.
    func transcribeFile(_ url: URL, forPractice: Bool = false, copyOnly: Bool = false) {
        guard canStart else { return }
        captureStopReason = nil
        copyingInterruptedAudio = false
        isPracticeSession = forPractice
        if forPractice { practiceTranscript = nil }
        refreshStatus()
        discardFailedAudio()
        generation += 1
        let current = generation
        phase = .preparing
        operation = Task {
            await paste.waitForLease()
            guard current == generation else { return }
            if !isPracticeSession { paste.beginSession(captureContents: preferences.automaticPaste) }
            transcribe(url, copyOnly: copyOnly)
        }
    }

    /// Hides a finished or failed status. Failed audio stays available for Retry.
    func dismissStatus() {
        guard !phase.isBusy else { return }
        phase = .idle
    }

    var isPasteLeasePending: Bool { paste.isLeasePending }

    func waitForPasteLease() async { await paste.waitForLease() }

    func waitForDeliveryAndHistory() async {
        if phase == .pasting { await operation?.value }
        await deletionTask?.value
        await paste.waitForLease()
        await history.waitForPendingChanges()
        await archive.waitForArchiving()
    }

    func openMicrophoneSettings() { SystemSettingsLink.microphone.open() }
    func openAccessibilitySettings() { SystemSettingsLink.accessibility.open() }

    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    // MARK: Permissions

    /// Asks for microphone access the first time. Opens System Settings after a denial.
    func requestMicrophone() {
        switch AudioCapture.microphoneStatus {
        case .notDetermined:
            Task {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                refreshStatus()
            }
        case .authorized:
            microphone = .granted
            if case .failed(let failure) = phase, failure.recovery == .microphoneSettings { phase = .idle }
            AppHealth.write(self)
        default:
            openMicrophoneSettings()
        }
    }

    /// Shows the macOS Accessibility prompt. The user grants access in System Settings.
    func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        accessibilityTrusted = AccessibilityPermission.check()
    }

    // MARK: Sign-in

    func signIn() {
        guard signInTask == nil else { return }
        cliAvailable = CodexAuthentication.cliAvailable
        guard cliAvailable else {
            authError = "请安装 Codex CLI，再使用 ChatGPT 登录。"
            return
        }
        authError = nil
        connection = .signingIn
        signInTask = Task {
            var succeeded = false
            do {
                try await CodexAuthentication.signIn { url in
                    await MainActor.run { _ = NSWorkspace.shared.open(url) }
                }
                succeeded = true
            } catch {
                if !Task.isCancelled {
                    authError = "登录未完成，请再次使用 ChatGPT 登录。"
                }
            }
            guard !Task.isCancelled else { return }
            signInTask = nil
            connection = ConnectionStatus.current()
            if succeeded { authError = nil }
            AppHealth.write(self)
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
        signInTask = nil
        connection = ConnectionStatus.current()
    }

    /// Renews the shared sign-in through Codex CLI.
    func reconnect() {
        guard signInTask == nil else { return }
        guard cliAvailable else { signIn(); return }
        authError = nil
        connection = .renewing
        signInTask = Task {
            do {
                _ = try await CodexAuthentication.refresh()
            } catch {
                if !Task.isCancelled {
                    authError = "未能刷新登录：\(error.localizedDescription) 本机原有会话仍保留。"
                }
            }
            guard !Task.isCancelled else { return }
            signInTask = nil
            connection = ConnectionStatus.current()
            AppHealth.write(self)
        }
    }

    func openInstallCodex() { NSWorkspace.shared.open(Self.installCodexURL) }

    // MARK: Shortcut

    /// Waits for the registered shortcut without starting the microphone.
    func beginShortcutTest() {
        guard canChangeSettings else { return }
        if isCapturingShortcut { endShortcutCapture() }
        guard shortcut?.current != nil, hotkeyError == nil else {
            shortcutTestStatus = .unavailable(hotkeyError ?? "请先设置一个可用的快捷键。")
            return
        }
        shortcutTestStatus = .listening
    }

    func endShortcutTest() { shortcutTestStatus = .idle }

    func receiveGlobalShortcut() {
        switch shortcutTestStatus {
        case .listening, .received:
            shortcutTestStatus = .received
        case .idle, .unavailable:
            toggleDictation()
        }
    }

    /// Suspends the global shortcut so the recorder receives the keys.
    func beginShortcutCapture() {
        endShortcutTest()
        guard canChangeSettings else {
            hotkeyError = "请先结束当前任务，再修改快捷键。"
            return
        }
        isCapturingShortcut = true
        shortcut?.unregister()
    }

    /// Restores the saved shortcut if the recorder did not save a new one.
    func endShortcutCapture() {
        isCapturingShortcut = false
        guard shortcut?.current != preferences.hotkey else { return }
        activate()
    }

    /// Registers a new shortcut and saves it only on success. The previous shortcut stays on failure.
    @discardableResult
    func setHotkey(_ spec: HotkeySpec) -> Bool {
        guard canChangeSettings else {
            hotkeyError = "请先结束当前任务，再修改快捷键。"
            return false
        }
        endShortcutTest()
        do {
            hotkeyBlockedBySystem = false
            try shortcut?.replace(with: spec)
            preferences.hotkey = spec
            hotkeyError = nil
            return true
        } catch {
            hotkeyError = error.localizedDescription
            if case GlobalShortcut.RegistrationError.systemShortcut = error {
                hotkeyBlockedBySystem = true
            }
            if shortcut?.current == nil, !isCapturingShortcut { try? shortcut?.replace(with: preferences.hotkey) }
            return false
        }
    }

    func resetHotkey() { setHotkey(.default) }

    /// Tries Command–Space. The recorder cannot capture it while macOS owns it, so this preset exists.
    func useCommandSpace() { setHotkey(.commandSpace) }

    func openKeyboardShortcutsSettings() { SystemSettingsLink.keyboardShortcuts.open() }

    /// Shows a recorder error, for example a reserved shortcut, without changing registration.
    func reportShortcutProblem(_ problem: HotkeySpec.Problem) {
        hotkeyError = problem.message
        hotkeyBlockedBySystem = false
    }

    // MARK: Behavior

    func setAutomaticPaste(_ value: Bool) {
        guard canChangeSettings else { return }
        preferences.automaticPaste = value
    }

    func setSoundCues(_ value: Bool) {
        guard canChangeSettings else { return }
        preferences.soundCues = value
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            launchAtLoginError = enabled
                ? "Launch at login could not be turned on. Open Login Items and allow Recho."
                : "Launch at login could not be turned off. Remove Recho in Login Items."
        }
        launchAtLogin = LaunchAtLoginStatus.current()
    }

    func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }

    // MARK: Private

    private func captureEnded(url: URL) {
        captureStopReason = audio.lastStopReason
        stopMeter()
        cue(.stop)
        generation += 1
        transcribe(url)
    }

    private func captureInterrupted(url: URL) {
        guard phase == .recording || phase == .preparing else { return }
        captureStopReason = audio.lastStopReason ?? .deviceFailure
        stopMeter(); generation += 1
        if let file = try? AVAudioFile(forReading: url), file.length > 0 {
            transcribe(url, copyOnly: true)
        } else {
            failedAudio = url
            try? archive.mark(url, state: .failed, message: "录音已中断，原文件已保留。请打开检查后重试。")
            fail(DictationFailure(captureError: .deviceFailed, audioKept: true))
        }
    }

    private func captureFailed(_ error: AudioCaptureError, url: URL?) {
        captureStopReason = audio.lastStopReason ?? .deviceFailure
        if let url { captureInterrupted(url: url); return }
        stopMeter()
        generation += 1
        operation = nil
        failedAudio = url
        if let url { try? archive.mark(url, state: .failed, message: error.localizedDescription) }
        fail(DictationFailure(captureError: error, audioKept: url != nil))
    }

    /// Transcribes and delivers one file. Uses the current generation to reject stale results.
    private func transcribe(_ url: URL, copyOnly: Bool = false) {
        copyingInterruptedAudio = copyOnly
        let current = generation
        let ownedURL: URL
        do {
            ownedURL = try archive.prepare(url)
            try archive.mark(ownedURL, state: .transcribing)
        } catch {
            fail(DictationFailure(message: "录音无法安全保存，尚未上传。请检查磁盘空间或权限。", recovery: .none,
                                  overlayMessage: "录音未上传"))
            return
        }
        activeAudio = ownedURL
        phase = .transcribing
        operation = Task {
            let text: String
            do {
                text = try await transcribeAudio(ownedURL)
            } catch {
                guard current == generation, !Task.isCancelled else { return }
                activeAudio = nil
                let failure = DictationFailure(transcriptionError: error)
                failedAudio = ownedURL
                try? archive.mark(ownedURL, state: .failed, message: failure.message)
                fail(failure)
                return
            }
            guard current == generation, !Task.isCancelled else { return }
            activeAudio = nil
            lastTranscript = text
            lastTranscriptID = archive.recordID(for: ownedURL)
            do {
                try archive.saveTranscript(text, for: ownedURL)
            } catch {
                failedAudio = ownedURL
                fail(DictationFailure(message: "文字已返回，但本地保存失败。原录音已保留，请复制文字并检查磁盘空间。",
                                      recovery: .retry, overlayMessage: "文字尚未保存"))
                return
            }
            if isPracticeSession {
                practiceTranscript = text
                operation = nil
                paste.endSession()
                phase = .finished(.previewed)
                return
            }
            let completedAt = Date()
            phase = .pasting
            let recordID = archive.recordID(for: ownedURL) ?? UUID()
            // The durable archive is already committed. Also save text history before delivery.
            await history.append(HistoryEntry(id: recordID, text: text, createdAt: completedAt, delivery: .copied))
            let outcome: PasteOutcome
            if copyOnly {
                await paste.waitForLease()
                paste.endSession()
                paste.copy(text)
                outcome = .copied(.automaticPasteOff)
            } else {
                outcome = await paste.deliver(text: text, automaticPaste: preferences.automaticPaste)
            }
            await history.append(HistoryEntry(id: recordID, text: text, createdAt: completedAt, delivery: HistoryDelivery(outcome)))
            operation = nil
            if current == generation { phase = .finished(outcome) }
            AppHealth.write(self)
        }
    }

    private func fail(_ failure: DictationFailure) {
        operation = nil
        if !failure.keepsAudio { paste.endSession() }
        phase = .failed(failure)
        cue(.failure)
    }

    private func discardFailedAudio() {
        if let failedAudio { audio.remove(failedAudio) }
        failedAudio = nil
    }

    private func cue(_ sound: SoundCue) {
        if preferences.soundCues { sound.play() }
    }

    private func startMeter() {
        meterTimer?.invalidate()
        let timer = Timer(timeInterval: 0.05, target: self, selector: #selector(meterTick), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
    }

    private func stopMeter() {
        meterTimer?.invalidate()
        meterTimer = nil
        elapsed = 0
        level = 0
    }

    @objc private func meterTick() {
        guard audio.isRecording else { stopMeter(); return }
        elapsed = audio.elapsed
        level = audio.currentLevel()
    }
}
