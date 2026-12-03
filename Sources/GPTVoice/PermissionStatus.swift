import AVFoundation

enum PermissionStatus: Equatable {
    case granted
    case notRequested
    case denied
    case restricted

    init(_ status: AVAuthorizationStatus) {
        switch status {
        case .authorized: self = .granted
        case .notDetermined: self = .notRequested
        case .restricted: self = .restricted
        default: self = .denied
        }
    }

    var title: String {
        switch self {
        case .granted: return "麦克风已允许"
        case .notRequested: return "尚未请求麦克风权限"
        case .denied: return "系统未允许当前应用使用麦克风"
        case .restricted: return "麦克风受到系统策略限制"
        }
    }
}
