import Foundation

enum OnboardingStep: Int, CaseIterable, Identifiable {
    case welcome
    case permissions
    case practice
    case ready

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .welcome: return "账号连接"
        case .permissions: return "麦克风权限"
        case .practice: return "试用录音"
        case .ready: return "准备就绪"
        }
    }

    var previous: OnboardingStep? { OnboardingStep(rawValue: rawValue - 1) }
    var next: OnboardingStep? { OnboardingStep(rawValue: rawValue + 1) }
}
