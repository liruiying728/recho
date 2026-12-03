import AppKit

/// A clipboard version and, only when it can be captured safely, its complete contents.
struct ClipboardSnapshot {
    static let maximumItems = 16
    static let maximumBytes = 1_048_576
    let changeCount: Int
    let canRestore: Bool
    private let items: [[NSPasteboard.PasteboardType: Data]]

    /// Manual delivery needs only a version. Never materialize arbitrary image/file/rich-text data.
    static func capture(_ pasteboard: NSPasteboard, captureContents: Bool = true,
                        readData: (NSPasteboardItem, NSPasteboard.PasteboardType) -> Data? = { $0.data(forType: $1) }) -> ClipboardSnapshot {
        let version = pasteboard.changeCount
        func unavailable() -> ClipboardSnapshot {
            ClipboardSnapshot(changeCount: version, canRestore: false, items: [])
        }
        guard captureContents else { return unavailable() }
        let originals = pasteboard.pasteboardItems ?? []
        guard originals.count <= maximumItems,
              originals.allSatisfy({ !$0.types.isEmpty && $0.types.allSatisfy { $0 == .string } }) else {
            return unavailable()
        }
        var result: [[NSPasteboard.PasteboardType: Data]] = []
        var bytes = 0
        for item in originals {
            var representations: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                guard let data = readData(item, type), data.count <= maximumBytes - bytes else {
                    return unavailable()
                }
                bytes += data.count
                representations[type] = data
            }
            result.append(representations)
        }
        guard pasteboard.changeCount == version else { return unavailable() }
        return ClipboardSnapshot(changeCount: version, canRestore: true, items: result)
    }

    /// An incomplete snapshot must never clear the user's clipboard.
    @discardableResult
    func restore(to pasteboard: NSPasteboard) -> Int {
        guard canRestore else { return pasteboard.changeCount }
        pasteboard.clearContents()
        let restored = items.map { representations in
            let item = NSPasteboardItem()
            for (type, data) in representations { item.setData(data, forType: type) }
            return item
        }
        if !restored.isEmpty { pasteboard.writeObjects(restored) }
        return pasteboard.changeCount
    }
}
