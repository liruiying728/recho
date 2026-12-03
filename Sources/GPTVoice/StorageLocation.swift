import AppKit
import CryptoKit

enum StorageLocation {
    static var base: URL {
        if let path = UserDefaults.standard.string(forKey: "recordingStorageBase") { return URL(fileURLWithPath: path, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Echo Dictation", isDirectory: true)
    }
    static func timestamp(_ date: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return f.string(from: date)
    }
    static func copyVerified(from source: URL, to target: URL) throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: target.path) else { throw CocoaError(.fileWriteFileExists) }
        try manager.copyItem(at: source, to: target)
        let enumerator = manager.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])!
        for case let file as URL in enumerator {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
            if values.isRegularFile == true, file.lastPathComponent != ".writer.lock" {
                let relative = String(file.path.dropFirst(source.path.count + 1))
                let other = target.appendingPathComponent(relative)
                guard SHA256.hash(data: try Data(contentsOf: file)) == SHA256.hash(data: try Data(contentsOf: other)) else { throw CocoaError(.fileReadCorruptFile) }
            }
        }
        try? manager.removeItem(at: target.appendingPathComponent("Recordings/.writer.lock"))
    }
}
