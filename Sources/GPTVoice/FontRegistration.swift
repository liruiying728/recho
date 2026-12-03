import Foundation

enum FontRegistration {
    static var fontAvailability: [String: Bool] { ["macOS system font": true] }
    static func registerBundledFonts() {}
}
