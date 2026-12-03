import AppKit
import SwiftUI

/// A deliberately synthetic desktop fixture, rendered with the production shader and controls.
/// No screen pixels, microphone samples, user records, or network requests are used.
@MainActor
struct TopRipplePreview: View {
    private let background: NSImage
    private let wave: NSImage?
    private let state: DictationOverlayState
    private let detail: String?
    private let dark: Bool
    private let interrupted: Bool
    private static let size = CGSize(width: 1200, height: 640)

    init(dark: Bool) {
        self.dark = dark
        let mode = ProcessInfo.processInfo.environment["ECHO_SNAPSHOT_STATE"] ?? "recording"
        interrupted = mode == "interrupted"
        switch mode {
        case "interrupted":
            state = .working(label: "正在转写…", cancellable: true)
            detail = "其他应用播放了声音 · 正在转写已录部分"
        case "idle":
            state = .ready
            detail = nil
        case "permission":
            state = .message(label: "无法使用麦克风", kind: .warning)
            detail = "请在系统设置中允许 Recho 使用麦克风。"
        case "warning":
            state = .message(label: "连接失败 · 已保留录音", kind: .warning)
            detail = "无法连接 ChatGPT。录音已保留，检查网络后可在记录中重新转写。"
        default:
            state = .recording(elapsed: 12, level: 0.7)
            detail = nil
        }
        let base = Self.makeBackground(dark: dark)
        background = NSImage(cgImage: base, size: Self.size)
        let source = (mode == "recording") ? base.cropping(to: CGRect(x: 0, y: 0,
            width: base.width, height: Int(CGFloat(base.height) * 140 / Self.size.height))) : nil
        var renderedWave: NSImage?
        do {
            let rendered = try TopRippleRenderer.renderPreview(background: source,
                size: CGSize(width: Self.size.width, height: 140), time: 1.3, level: 0.7)
            renderedWave = NSImage(cgImage: rendered, size: CGSize(width: Self.size.width, height: 140))
            if let path = ProcessInfo.processInfo.environment["ECHO_RIPPLE_PREVIEW_OUTPUT"],
               let png = NSBitmapImageRep(cgImage: rendered).representation(using: .png, properties: [:]) {
                try png.write(to: URL(fileURLWithPath: path))
            }
        } catch {
            FileHandle.standardError.write(Data("Synthetic ripple render failed: \(error)\n".utf8))
        }
        wave = renderedWave
    }

    var body: some View {
        ZStack(alignment: .top) {
            Image(nsImage: background).resizable()
            if let wave { Image(nsImage: wave).resizable().frame(height: 140) }
            TopDictationContent(state: state, detail: detail,
                interrupted: interrupted,
                actions: .preview)
                .frame(width: SubtitleMetrics.preferredWidth(state: state, detail: detail))
                .padding(.top, 28)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .environment(\.colorScheme, dark ? .dark : .light)
    }

    private static func makeBackground(dark: Bool) -> CGImage {
        let image = NSImage(size: size, flipped: true) { rect in
            (dark ? NSColor(calibratedWhite: 0.10, alpha: 1) : NSColor(calibratedWhite: 0.97, alpha: 1)).setFill()
            rect.fill()
            let ink = dark ? NSColor(calibratedWhite: 0.87, alpha: 1) : NSColor(calibratedWhite: 0.25, alpha: 1)
            let secondary = dark ? NSColor(calibratedWhite: 0.58, alpha: 1) : NSColor(calibratedWhite: 0.50, alpha: 1)
            for i in 0..<4 {
                let y = CGFloat(18 + i * 30)
                ("灵感记录  ·  把刚刚想到的内容记下来，稍后再整理。" as NSString).draw(
                    at: CGPoint(x: 35, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: 17), .foregroundColor: ink])
                ("Wave refraction / 0123456789 / Live feedback" as NSString).draw(
                    at: CGPoint(x: 720, y: y), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular), .foregroundColor: secondary])
            }
            ("今日工作笔记" as NSString).draw(at: CGPoint(x: 100, y: 210),
                withAttributes: [.font: NSFont.systemFont(ofSize: 30, weight: .semibold), .foregroundColor: ink])
            let lines = ["说话时，让想法自然流动。", "录音开始、转写进度和意外停止，都有清楚的反馈。", "这是一张合成检查画面，用于验证顶部水波和界面布局。"]
            for (index, line) in lines.enumerated() {
                (line as NSString).draw(at: CGPoint(x: 100, y: CGFloat(275 + index * 42)),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: secondary])
            }
            ("RECHO · 合成预览 / 非真实录音" as NSString).draw(at: CGPoint(x: 100, y: 555),
                withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: secondary])
            return true
        }
        var rect = CGRect(origin: .zero, size: size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)!
    }
}
