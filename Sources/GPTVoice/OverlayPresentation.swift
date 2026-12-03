import Combine

@MainActor
final class OverlayPresentation: ObservableObject {
    @Published var state: DictationOverlayState = .hidden
    @Published var exiting = false
    @Published var detail: String?
    @Published var interrupted = false
    @Published var interruptionFlash = false
    @Published var recoveryTitle: String? = "查看记录"
}
