import AppKit

/// Routes command-line modes, or runs the menu bar app.
@main
struct GPTVoiceEntryPoint {
    private static var writerLease: ArchiveProcessLock?
    @MainActor
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        var launchOptions = LaunchOptions.normal

        switch arguments.first {
        case "--discard-recording-self-test":
            guard arguments.count == 2 else { exit(2) }
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            Task { @MainActor in exit(await DiscardRecordingSelfTest.run(root: URL(fileURLWithPath: arguments[1]))) }
            app.run()
            exit(1)
        case "--subtitle-overlay-self-test":
            guard arguments.count == 2 else { exit(2) }
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            Task { @MainActor in exit(await SubtitleOverlaySelfTest.run(root: URL(fileURLWithPath: arguments[1]))) }
            app.run()
            exit(1)
        case "--top-ripple-live-self-test":
            guard arguments.count == 2 else { exit(2) }
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            Task { @MainActor in exit(await TopRippleLiveSelfTest.run(root: URL(fileURLWithPath: arguments[1]))) }
            app.run()
            exit(1)
        case "--top-overlay-self-test":
            guard arguments.count == 2 else { exit(2) }
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            Task { @MainActor in exit(await TopOverlaySelfTest.run(root: URL(fileURLWithPath: arguments[1]))) }
            app.run()
            exit(1)
        case "--recent-transcription-self-test", "--playback-self-test":
            guard arguments.count == 2 else { exit(2) }
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            Task { @MainActor in exit(await RecentTranscriptionChecks.run(root: URL(fileURLWithPath: arguments[1]))) }
            app.run()
            exit(1)
        case "--native-ui-check":
            guard arguments.count == 2 else { exit(2) }
            exit(NativeWindowChecks.run(root: URL(fileURLWithPath: arguments[1])))
        case "--storage-self-test", "--delivery-self-test", "--lifecycle-self-test":
            guard arguments.count == 2 else { exit(2) }
            let root = URL(fileURLWithPath: arguments[1])
            let mode = arguments[0]
            runAsync {
                switch mode {
                case "--storage-self-test": return await StorageSafetySelfTest.run(root: root)
                case "--delivery-self-test": return await DeliverySafetySelfTest.run(root: root)
                default: return await LifecycleSafetySelfTest.run(root: root)
                }
            }
        case "--writer-lease-self-test":
            guard arguments.count == 2 else { exit(2) }
            let root = URL(fileURLWithPath: arguments[1])
            exit(acquireWriterLease(root: root) ? 0 : 1)
        case "--archive-self-test":
            guard arguments.count == 3 else { exit(2) }
            let source = URL(fileURLWithPath: arguments[1])
            let root = URL(fileURLWithPath: arguments[2])
            runAsync { await AudioArchivingSelfTest.run(source: source, root: root) }
        case "--gui-health":
            guard arguments.count == 2 else { exit(2) }
            AppHealth.reportDestination = URL(fileURLWithPath: arguments[1])
        case "--self-test":
            guard arguments.count == 2 else { exit(2) }
            let root = URL(fileURLWithPath: arguments[1])
            runAsync { await RecoverySelfTest.run(root: root) }
        case "--verify-flow":
            guard arguments.count == 3 else { exit(2) }
            let audio = URL(fileURLWithPath: arguments[1])
            let root = URL(fileURLWithPath: arguments[2])
            runAsync { await DeveloperChecks.flow(audio: audio, root: root) }
        case "--snapshot":
            guard arguments.count == 2 else { exit(2) }
            exit(DeveloperChecks.snapshot(to: URL(fileURLWithPath: arguments[1])))
        case "--diagnose":
            exit(CommandLineTool.diagnose())
        case "--transcribe":
            guard let path = value(after: "--transcribe", in: arguments) else {
                exit(CommandLineTool.usageError("Usage: Recho --transcribe FILE"))
            }
            runAsync { await CommandLineTool.transcribe(path: path) }
        case "--refresh-auth-check":
            runAsync { await CommandLineTool.refreshAuthCheck() }
        case "--show-onboarding":
            launchOptions = .showOnboarding
        case "--show-settings":
            launchOptions = .showSettings
        case "--transcribe-and-paste":
            guard let path = value(after: "--transcribe-and-paste", in: arguments) else {
                exit(CommandLineTool.usageError("Usage: Recho --transcribe-and-paste FILE"))
            }
            launchOptions = .transcribeAndPaste(URL(fileURLWithPath: path))
        case "--practice-audio":
            guard let path = value(after: "--practice-audio", in: arguments) else {
                exit(CommandLineTool.usageError("Usage: Recho --practice-audio FILE"))
            }
            launchOptions = .practiceAudio(URL(fileURLWithPath: path))
        case nil:
            break
        default:
            if arguments.first?.hasPrefix("-psn") != true {
                exit(CommandLineTool.usageError(
                    "Options: --diagnose, --transcribe FILE, --refresh-auth-check, --show-onboarding, "
                    + "--show-settings, --transcribe-and-paste FILE, --practice-audio FILE"))
            }
        }

        if AppHealth.reportDestination == nil {
            // Acquire first: two simultaneous launches must not both forward and exit.
            guard acquireWriterLease(root: RecordingArchive.defaultRootURL) else {
                if SingleInstance.forwardToRunningInstance(launchOptions) { exit(0) }
                exit(1)
            }
        }
        runApplication(launchOptions)
    }

    /// Runs the GUI app. Synchronous on the main actor.
    @MainActor
    private static func runApplication(_ options: LaunchOptions) {
        AppHealth.enabled = true
        FontRegistration.registerBundledFonts()
        let app = NSApplication.shared
        let delegate = AppDelegate(options: options)
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
        // NSApplication holds the delegate weakly. Keep it alive for the whole run.
        withExtendedLifetime(delegate) {}
    }

    /// Runs one async CLI operation, then exits with its status.
    private static func runAsync(_ work: @escaping () async -> Int32) -> Never {
        Task { exit(await work()) }
        dispatchMain()
    }

    private static func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    private static func acquireWriterLease(root: URL) -> Bool {
        do { writerLease = try ArchiveProcessLock(root: root); return true }
        catch {
            FileHandle.standardError.write(Data("无法独占录音目录：请先退出另一份 Recho，或检查目录权限。未修改原记录。\n".utf8))
            return false
        }
    }
}
