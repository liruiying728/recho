import Foundation
import Darwin

enum RecordingState: String, Codable {
    case recording, transcribing, ready, failed, interrupted

    var title: String {
        switch self {
        case .recording: return "正在录音"
        case .transcribing: return "正在转写"
        case .ready: return "文字已保存"
        case .failed: return "转写未完成"
        case .interrupted: return "已保留，等待重试"
        }
    }
}

struct SavedRecording: Codable, Identifiable, Equatable {
    var version = 1
    let id: UUID
    let createdAt: Date
    var state: RecordingState
    var text: String?
    var message: String?
    /// Absent in 0.2.0/0.2.1 manifests; the original WAV stays the default.
    var audioFileName: String? = nil
}

struct AudioArchiveSummary: Codable, Sendable {
    var converted = 0
    var cleanedDuplicates = 0
    var skipped = 0
    var failed = 0
    var bytesSaved: Int64 = 0
}

/// Each recording owns a directory and a durable manifest. Audio never lives in a temporary folder.
/// No request is retried automatically on launch: the user decides whether to upload retained audio.
@MainActor
final class RecordingArchive: ObservableObject {
    @Published private(set) var records: [SavedRecording] = []
    @Published private(set) var errorMessage: String?
    @Published private(set) var isArchiving = false
    @Published private(set) var archiveNotice: String?
    let rootURL: URL
    private let encoder: AudioArchiveEncoder.Encoder
    private var archiveTask: Task<AudioArchiveSummary, Never>?
    private var dirtyRecords: Set<UUID> = []
    private var pendingTranscripts: Set<UUID> = []
    private var readErrorMessage: String?
    private var folders: [UUID: URL] = [:]

    static var defaultRootURL: URL {
        StorageLocation.base.appendingPathComponent("Recordings", isDirectory: true)
    }

    init(rootURL: URL? = nil, encoder: @escaping AudioArchiveEncoder.Encoder = {
        try AudioArchiveEncoder.encode($0, $1)
    }) {
        self.rootURL = rootURL ?? Self.defaultRootURL
        self.encoder = encoder
        load()
    }

    func createRecording() throws -> URL {
        var record = SavedRecording(id: UUID(), createdAt: Date(), state: .recording)
        record.audioFileName = StorageLocation.timestamp(record.createdAt) + ".wav"
        try persist(record)
        publish(record)
        return audioURL(for: record.id)
    }

    func audioURL(for id: UUID) -> URL {
        let filename = records.first(where: { $0.id == id })?.audioFileName ?? "audio.wav"
        return directory(for: id).appendingPathComponent(filename)
    }

    private func directory(for id: UUID) -> URL {
        if let folder = folders[id] { return folder }
        let stamp = StorageLocation.timestamp(records.first(where: { $0.id == id })?.createdAt ?? Date())
        var folder = rootURL.appendingPathComponent(stamp, isDirectory: true)
        var index = 2
        while FileManager.default.fileExists(atPath: folder.path) || folders.values.contains(folder) {
            folder = rootURL.appendingPathComponent("\(stamp)_\(index)", isDirectory: true); index += 1
        }
        folders[id] = folder
        return folder
    }

    func audioDescription(for id: UUID) -> String {
        let url = audioURL(for: id)
        guard (try? validateRecordDirectory(id)) != nil, (try? Self.requireRegularFile(url)) != nil else {
            return "录音暂不可用"
        }
        let bytes = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
        return "\(url.pathExtension.uppercased()) · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
    }

    func audioExists(for id: UUID) -> Bool {
        let url = audioURL(for: id)
        guard (try? validateRecordDirectory(id)) != nil, (try? Self.requireRegularFile(url)) != nil else { return false }
        let path = url.path
        return FileManager.default.fileExists(atPath: path)
            && ((try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue ?? 0) > 44
    }

    func recordID(for url: URL) -> UUID? {
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().path
        return records.first { directory(for: $0.id).resolvingSymlinksInPath().path == parent
            && ["wav", "m4a"].contains(url.pathExtension.lowercased()) }?.id
    }

    /// Copies imported files before the first request; never deletes or changes the source.
    func prepare(_ url: URL) throws -> URL {
        if let id = recordID(for: url) {
            // An idle record may have been archived while the caller waited for the clipboard.
            let current = audioURL(for: id)
            try validateRecordDirectory(id)
            try Self.requireRegularFile(current)
            let handle = try FileHandle(forUpdating: current)
            try handle.synchronize()
            try handle.close()
            return current
        }
        guard FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileNoSuchFile) }
        guard ["wav", "m4a"].contains(url.pathExtension.lowercased()) else { throw CocoaError(.fileReadUnsupportedScheme) }
        // Copy the bytes of a selected alias/symlink rather than importing a link whose chmod
        // could alter the original and whose target may later disappear or change.
        let source = url.resolvingSymlinksInPath()
        guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        var record = SavedRecording(id: UUID(), createdAt: Date(), state: .interrupted)
        record.audioFileName = StorageLocation.timestamp(record.createdAt) + "." + url.pathExtension.lowercased()
        try persist(record)
        let destination = directory(for: record.id).appendingPathComponent(record.audioFileName ?? "audio.wav")
        do {
            try FileManager.default.copyItem(at: source, to: destination)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            let handle = try FileHandle(forWritingTo: destination)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? FileManager.default.removeItem(at: destination.deletingLastPathComponent())
            throw error
        }
        publish(record)
        return destination
    }

    func mark(_ url: URL, state: RecordingState, message: String? = nil) throws {
        guard let id = recordID(for: url), var record = records.first(where: { $0.id == id }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        record.state = state
        record.message = message
        publish(record)
        do {
            try persist(record)
            dirtyRecords.remove(id)
            pendingTranscripts.remove(id)
            refreshPersistenceError()
        } catch {
            dirtyRecords.insert(id)
            errorMessage = "记录尚未保存到磁盘。录音会保留，请检查剩余空间后重试。"
            throw error
        }
    }

    /// Must finish before copying, pasting, or deleting any audio.
    func saveTranscript(_ text: String, for url: URL) throws {
        guard let id = recordID(for: url), var record = records.first(where: { $0.id == id }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        record.text = text
        record.state = .ready
        record.message = nil
        // Keep the returned text in memory too if the disk becomes full at exactly this moment.
        publish(record)
        do {
            try persist(record)
            dirtyRecords.remove(id)
            pendingTranscripts.remove(id)
            refreshPersistenceError()
        } catch {
            dirtyRecords.insert(id)
            pendingTranscripts.insert(id)
            record.state = .failed
            record.message = "文字已返回，但本地保存失败。请先复制文字，再重试保存。"
            publish(record)
            errorMessage = "文字已返回，但写入磁盘失败。请复制文字；原录音仍保留。"
            throw error
        }
    }

    func retrySave() {
        do {
            for var record in records where dirtyRecords.contains(record.id) {
                if pendingTranscripts.contains(record.id) {
                    record.state = .ready
                    record.message = nil
                }
                try persist(record)
                dirtyRecords.remove(record.id)
                pendingTranscripts.remove(record.id)
                publish(record)
            }
            refreshPersistenceError()
        } catch { errorMessage = "保存失败，请检查本地磁盘的空间和权限。" }
    }

    func remove(_ id: UUID) throws {
        try validateRecordDirectory(id)
        try FileManager.default.removeItem(at: audioURL(for: id).deletingLastPathComponent())
        forgetRecords([id])
    }

    /// Keeps the process lock and unrelated files in the archive root.
    func removeAllRecordings() throws {
        let manager = FileManager.default
        try Self.requireRealDirectory(rootURL)
        let contents = manager.fileExists(atPath: rootURL.path)
            ? try manager.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil) : []
        let recordNames = Set(folders.values.map(\.lastPathComponent))
        let candidates = contents.filter { folder in
            let name = folder.lastPathComponent
            return recordNames.contains(name) || UUID(uuidString: name) != nil
                || name.range(of: #"^\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}(_\d+)?$"#, options: .regularExpression) != nil
                || manager.fileExists(atPath: folder.appendingPathComponent("record.json").path)
        }
        var firstFailure: Error?
        var remainingNames = Set<String>()
        for folder in candidates {
            do {
                try Self.requireRealDirectory(folder)
                try manager.removeItem(at: folder)
            } catch {
                remainingNames.insert(folder.lastPathComponent)
                if firstFailure == nil { firstFailure = error }
            }
        }
        forgetRecords(Set(folders.filter { !remainingNames.contains($0.value.lastPathComponent) }.keys))
        if let firstFailure { throw firstFailure }
        readErrorMessage = nil
        archiveNotice = nil
        refreshPersistenceError()
    }

    private func forgetRecords(_ ids: Set<UUID>) {
        records.removeAll { ids.contains($0.id) }
        dirtyRecords.subtract(ids)
        pendingTranscripts.subtract(ids)
        for id in ids { folders[id] = nil }
    }

    /// Each rename commits independently. IDs and transcript text remain unchanged.
    func organizeLegacyNames() {
        for var record in records where record.state != .recording && record.state != .transcribing {
            do {
                let oldFolder = directory(for: record.id)
                try validateRecordDirectory(record.id)
                let stamp = StorageLocation.timestamp(record.createdAt)
                if UUID(uuidString: oldFolder.lastPathComponent) != nil {
                    var target = rootURL.appendingPathComponent(stamp, isDirectory: true)
                    var n = 2
                    while FileManager.default.fileExists(atPath: target.path) {
                        target = rootURL.appendingPathComponent("\(stamp)_\(n)", isDirectory: true); n += 1
                    }
                    try FileManager.default.moveItem(at: oldFolder, to: target)
                    folders[record.id] = target
                }
                let folder = directory(for: record.id)
                let old = folder.appendingPathComponent(record.audioFileName ?? "audio.wav")
                guard ["audio.wav", "audio.m4a"].contains(old.lastPathComponent), FileManager.default.fileExists(atPath: old.path) else { continue }
                try Self.requireRegularFile(old)
                let renamed = folder.appendingPathComponent(stamp + "." + old.pathExtension)
                guard !FileManager.default.fileExists(atPath: renamed.path) else { continue }
                try FileManager.default.copyItem(at: old, to: renamed)
                let handle = try FileHandle(forWritingTo: renamed); try handle.synchronize(); try handle.close()
                guard try Data(contentsOf: old) == Data(contentsOf: renamed) else { throw CocoaError(.fileReadCorruptFile) }
                record.audioFileName = renamed.lastPathComponent
                try persist(record)
                publish(record)
                try FileManager.default.removeItem(at: old)
            } catch { archiveNotice = "部分旧录音尚未整理，原录音仍保留。" }
        }
    }

    func waitForArchiving() async {
        while let running = archiveTask {
            _ = await running.value
            await Task.yield()
        }
    }

    /// The single batch owner serializes local conversions. No network requests occur here.
    func archiveCompletedRecordings() async -> AudioArchiveSummary {
        if let running = archiveTask { return await running.value }
        isArchiving = true
        archiveNotice = nil
        let task = Task { await performArchiveBatch() }
        archiveTask = task
        let summary = await task.value
        archiveTask = nil
        isArchiving = false
        if summary.failed > 0 {
            archiveNotice = "\(summary.failed) 段录音未完成转存，WAV 仍保留，文字可照常使用。"
        } else if summary.converted + summary.cleanedDuplicates > 0 {
            archiveNotice = "已整理 \(summary.converted + summary.cleanedDuplicates) 段录音，节省 "
                + ByteCountFormatter.string(fromByteCount: summary.bytesSaved, countStyle: .file) + "。"
        }
        return summary
    }

    private func performArchiveBatch() async -> AudioArchiveSummary {
        var summary = AudioArchiveSummary()
        let candidates = records.filter { $0.state == .ready && $0.text?.isEmpty == false }
        for candidate in candidates {
            let folder = directory(for: candidate.id)
            let active = folder.appendingPathComponent(candidate.audioFileName ?? "audio.wav")
            let source = active.deletingPathExtension().appendingPathExtension("wav")
            guard FileManager.default.fileExists(atPath: source.path) else { continue }
            let final = source.deletingPathExtension().appendingPathExtension("m4a")
            let partial = folder.appendingPathComponent(".audio-\(UUID().uuidString).m4a")
            defer { try? FileManager.default.removeItem(at: partial) }
            do {
                // Check the committed text, not merely an in-memory successful result.
                try validateRecordDirectory(candidate.id)
                try Self.requireRegularFile(source)
                let committed = try persistedRecord(candidate.id)
                guard committed == candidate else { summary.skipped += 1; continue }
                if active.pathExtension == "m4a" {
                    // Recovery for a quit after the metadata commit but before WAV deletion.
                    try Self.requireRegularFile(final)
                    let validation = try await Task.detached(priority: .utility) {
                        try AudioArchiveEncoder.validate(source: source, output: final)
                    }.value
                    guard canCommitArchive(candidate), try persistedRecord(candidate.id) == candidate else {
                        summary.skipped += 1; continue
                    }
                    try FileManager.default.removeItem(at: source)
                    summary.cleanedDuplicates += 1
                    summary.bytesSaved += validation.sourceBytes
                    continue
                }
                // Only stale files owned by this encoder are removed; the authoritative WAV stays.
                for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                    if file.lastPathComponent.hasPrefix(".audio-") && file.pathExtension == "m4a" {
                        try? FileManager.default.removeItem(at: file)
                    }
                }
                let encode = encoder
                let validation = try await Task.detached(priority: .utility) {
                    try AudioArchiveEncoder.makeCandidate(source: source, destination: partial, encoder: encode)
                }.value
                guard validation.outputBytes < validation.sourceBytes else { summary.skipped += 1; continue }
                // A retry or explicit deletion while encoding must not resurrect or overwrite a record.
                guard canCommitArchive(candidate), try persistedRecord(candidate.id) == candidate else {
                    summary.skipped += 1; continue
                }
                guard rename(partial.path, final.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                var updated = candidate
                updated.audioFileName = final.lastPathComponent
                try persist(updated) // Durable pointer switches before removing the WAV.
                publish(updated)
                try FileManager.default.removeItem(at: source)
                summary.converted += 1
                summary.bytesSaved += validation.sourceBytes - validation.outputBytes
            } catch {
                // Deleted records stay deleted. Every other failure leaves the source untouched.
                if records.contains(where: { $0.id == candidate.id }) { summary.failed += 1 }
            }
        }
        return summary
    }

    private func canCommitArchive(_ candidate: SavedRecording) -> Bool {
        records.first(where: { $0.id == candidate.id }) == candidate && candidate.state == .ready
    }

    private func persistedRecord(_ id: UUID) throws -> SavedRecording {
        try validateRecordDirectory(id)
        let manifest = directory(for: id).appendingPathComponent("record.json")
        try Self.requireRegularFile(manifest)
        let data = try Data(contentsOf: manifest)
        return try JSONDecoder().decode(SavedRecording.self, from: data)
    }

    private func publish(_ record: SavedRecording) {
        records.removeAll { $0.id == record.id }
        records.append(record)
        records.sort { $0.createdAt > $1.createdAt }
    }

    private func load() {
        let manager = FileManager.default
        guard manager.fileExists(atPath: rootURL.path) else { return }
        do {
            try Self.requireRealDirectory(rootURL)
            let directories = try manager.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil,
                                                              options: .skipsHiddenFiles)
            for directory in directories {
                let manifest = directory.appendingPathComponent("record.json")
                do {
                    try Self.requireRealDirectory(directory)
                    try Self.requireRegularFile(manifest)
                    var record = try JSONDecoder().decode(SavedRecording.self, from: Data(contentsOf: manifest))
                    let id = record.id
                    guard folders[id] == nil, record.version == 1,
                          record.audioFileName == nil || (URL(fileURLWithPath: record.audioFileName!).lastPathComponent == record.audioFileName! && ["wav", "m4a"].contains(URL(fileURLWithPath: record.audioFileName!).pathExtension)) else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    folders[id] = directory
                    if record.state == .recording || record.state == .transcribing {
                        record.state = .interrupted
                        record.message = "上次任务中断。已保留录音，可以播放检查后重试。"
                        let audio = directory.appendingPathComponent(record.audioFileName ?? "audio.wav")
                        if audio.pathExtension == "wav" { Self.repairWAVIfNeeded(audio) }
                        do { try persist(record) }
                        catch {
                            // A readable recording remains usable even if recovery metadata cannot
                            // be written (for example, a full disk). Retry Save can finish later.
                            dirtyRecords.insert(record.id)
                            errorMessage = "中断录音已找回，但状态尚未保存。请检查磁盘空间或权限后重试保存。"
                        }
                    }
                    publish(record)
                } catch {
                    // Never overwrite an unreadable manifest: it may contain the only copy of a transcript.
                    readErrorMessage = "有一条记录无法读取，原文件已保留。可以打开存储位置检查。"
                    errorMessage = readErrorMessage
                }
            }
        } catch {
            readErrorMessage = "无法读取本地记录。请检查存储位置的权限。"
            errorMessage = readErrorMessage
        }
    }

    private func persist(_ record: SavedRecording) throws {
        let manager = FileManager.default
        let directory = directory(for: record.id)
        try validateRecordDirectory(record.id)
        try manager.createDirectory(at: rootURL, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rootURL.path)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        let target = directory.appendingPathComponent("record.json")
        let temporary = directory.appendingPathComponent(".record-\(UUID().uuidString).tmp")
        defer { try? manager.removeItem(at: temporary) }
        guard manager.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let handle = try FileHandle(forWritingTo: temporary)
        do { try handle.write(contentsOf: encoder.encode(record)); try handle.synchronize(); try handle.close() }
        catch { try? handle.close(); throw error }
        guard rename(temporary.path, target.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let descriptor = open(directory.path, O_RDONLY)
        if descriptor >= 0 { _ = fsync(descriptor); close(descriptor) }
    }

    private func refreshPersistenceError() {
        errorMessage = dirtyRecords.isEmpty ? readErrorMessage : "仍有记录尚未保存到磁盘。请检查磁盘空间或权限后重试保存。"
    }

    private func validateRecordDirectory(_ id: UUID) throws {
        try Self.requireRealDirectory(rootURL)
        try Self.requireRealDirectory(directory(for: id))
    }

    private static func requireRealDirectory(_ url: URL) throws {
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil {
            throw CocoaError(.fileReadNoPermission)
        }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
    }

    private static func requireRegularFile(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw CocoaError(.fileReadNoPermission)
        }
    }

    /// A forced quit can leave a PCM WAV with placeholder RIFF/data sizes. Only patch those sizes.
    static func repairWAVIfNeeded(_ url: URL) {
        guard (try? requireRegularFile(url)) != nil,
              let handle = try? FileHandle(forUpdating: url) else { return }
        defer { try? handle.close() }
        guard let length = try? handle.seekToEnd(), length >= 44, length < UInt32.max,
              (try? handle.seek(toOffset: 0)) != nil,
              let header = try? handle.read(upToCount: Int(min(length, 65_536))),
              header.count >= 12, String(data: header[0..<4], encoding: .ascii) == "RIFF",
              String(data: header[8..<12], encoding: .ascii) == "WAVE" else { return }
        var offset = 12
        while offset + 8 <= header.count {
            let size = (0..<4).reduce(UInt32(0)) { $0 | (UInt32(header[offset + 4 + $1]) << (8 * $1)) }
            if String(data: header[offset..<(offset + 4)], encoding: .ascii) == "data" {
                func writeSize(_ size: UInt32, at position: UInt64) throws {
                    var value = size.littleEndian
                    try handle.seek(toOffset: position)
                    try withUnsafeBytes(of: &value) { try handle.write(contentsOf: Data($0)) }
                }
                let riffSize = (0..<4).reduce(UInt32(0)) { $0 | (UInt32(header[4 + $1]) << (8 * $1)) }
                let validRIFF = riffSize >= 4 && UInt64(riffSize) + 8 <= length
                let validData = UInt64(offset + 8) + UInt64(size) <= length
                // A finished WAV may have legitimate chunks after its data. Never count those
                // bytes as samples or rewrite a complete file merely because it was interrupted
                // during a later network request.
                if validRIFF && validData && (size > 0 || UInt64(offset + 8) == length) { return }
                try? writeSize(UInt32(length - 8), at: 4)
                if !validData || size == 0 || size == UInt32.max {
                    try? writeSize(UInt32(length - UInt64(offset + 8)), at: UInt64(offset + 4))
                }
                try? handle.synchronize()
                return
            }
            let next = offset + 8 + Int(size) + Int(size % 2)
            guard next > offset, next <= header.count else { return }
            offset = next
        }
    }
}
