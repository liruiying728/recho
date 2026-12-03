import AppKit
import SwiftUI

/// A single scrollable list of saved audio and its transcription.
struct EchoView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var archive: RecordingArchive
    @ObservedObject private var history: TranscriptionHistory
    @ViewState private var pendingDelete: SavedRecording?
    @ViewState private var confirmingClear = false
    @ViewState private var copyFailed = false
    private let importAudio: (() -> Void)?
    private let openSettings: () -> Void

    init(model: AppModel, importAudio: (() -> Void)? = nil, openSettings: @escaping () -> Void = {}) {
        self.model = model
        archive = model.archive
        history = model.history
        self.importAudio = importAudio
        self.openSettings = openSettings
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let error = archive.errorMessage {
                HStack {
                    Label(error, systemImage: "exclamationmark.triangle")
                    Spacer()
                    Button("重试保存", action: archive.retrySave).disabled(model.isDeletingRecording)
                }
                .padding(16)
            }

            if archive.records.isEmpty {
                VStack(spacing: 8) {
                    Text("暂无听写记录").font(.title3.weight(.semibold))
                    Text("从菜单栏开始录音。").foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(archive.records) { record in
                            RecordingRow(model: model, archive: archive, record: record,
                                onDelete: { pendingDelete = record }, onCopyFailure: { copyFailed = true })
                            if record.id != archive.records.last?.id {
                                Divider().padding(.horizontal, 24)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { WindowMaterial(material: .sidebar) }
        .ignoresSafeArea(.container, edges: .top)
        .contextMenu {
            if let importAudio {
                Button("导入录音…", action: importAudio).disabled(!model.canStart)
            }
        }
        .alert("清空所有听写记录？", isPresented: $confirmingClear) {
            Button("取消", role: .cancel) {}
            Button("清空全部", role: .destructive, action: model.clearAllRecordings)
        } message: {
            Text("所有本地录音和转录文字都会被永久删除。此操作无法撤销。")
        }
        .alert("删除这条听写记录？", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), presenting: pendingDelete) { record in
                Button("取消", role: .cancel) { pendingDelete = nil }
                Button("删除", role: .destructive) { model.deleteRecording(record); pendingDelete = nil }
            } message: { _ in
                Text("对应的本地录音和文字将被删除。此操作无法撤销。")
            }
        .alert("未能复制文字", isPresented: $copyFailed) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请稍后再试。")
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            WaveMark(size: 19)
            Text("Recho").font(.system(size: 17, weight: .semibold))
            Spacer()
            QuietIconButton(symbol: "trash", label: "清空所有记录", size: 32) {
                confirmingClear = true
            }
            .disabled(!model.canStart || (archive.records.isEmpty && history.entries.isEmpty
                && history.errorMessage == nil && archive.errorMessage == nil))
            QuietIconButton(symbol: "gearshape", label: "设置", size: 32, action: openSettings)
            QuietIconButton(symbol: "power", label: "退出 Recho", size: 32) { NSApp.terminate(nil) }
        }
        .padding(.leading, 24)
        .padding(.trailing, 20)
        .frame(height: 48)
        .padding(.top, 32)
    }
}

private struct RecordingRow: View {
    @ObservedObject var model: AppModel
    let archive: RecordingArchive
    let record: SavedRecording
    let onDelete: () -> Void
    let onCopyFailure: () -> Void
    @ViewState private var copiedUntil: Date?
    @ViewState private var expanded = false

    private var canReveal: Bool {
        record.state != .recording && archive.audioExists(for: record.id)
    }

    private var transcript: String? {
        guard record.state == .ready, let text = record.text, !text.isEmpty else { return nil }
        return text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(record.createdAt.formatted(.dateTime.year().month().day().hour().minute()))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                if expanded {
                    QuietIconButton(symbol: "chevron.up", label: "收起转录", action: { expanded = false })
                }
                Spacer(minLength: 12)
                recordActions
            }
            if let transcript {
                RecordingTranscript(text: transcript, expanded: $expanded)
            } else {
                Text(record.state.title)
                    .font(.system(size: 14, weight: .medium))
                if let message = record.message, !message.isEmpty {
                    Text(message).font(.system(size: 13)).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .task(id: copiedUntil) {
            guard let copiedUntil else { return }
            let remaining = max(0, copiedUntil.timeIntervalSinceNow)
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            if !Task.isCancelled { self.copiedUntil = nil }
        }
    }

    private var recordActions: some View {
        HStack(spacing: 7) {
            if let transcript {
                let copied = copiedUntil.map { $0 > Date() } ?? false
                QuietIconButton(symbol: copied ? "checkmark" : "doc.on.doc",
                                label: copied ? "已复制" : "复制文字", size: 30) {
                    if model.copyTranscript(transcript) {
                        copiedUntil = Date().addingTimeInterval(1)
                    } else {
                        onCopyFailure()
                    }
                }
                .disabled(model.isPasteLeasePending || model.isDeletingRecording)
            } else if record.state == .failed || record.state == .interrupted {
                QuietIconButton(symbol: "arrow.clockwise", label: "再次转录", size: 30) {
                    model.retryRecording(record)
                }
                .disabled(!model.canStart || !canReveal)
            }
            QuietIconButton(symbol: "folder", label: "在 Finder 中显示录音", size: 30) {
                model.revealRecordingInFinder(record)
            }
            .disabled(!canReveal || model.isDeletingRecording)
            QuietIconButton(symbol: "trash", label: "删除记录", size: 30, action: onDelete)
                .disabled(!model.canStart)
        }
    }
}

private struct RecordingTranscript: View {
    let text: String
    @Binding var expanded: Bool
    @ViewState private var heights = TranscriptHeights.Value()

    private var overflow: Bool { heights.full > heights.preview + 0.5 }

    var body: some View {
        Group {
            if expanded {
                transcript(lines: nil).textSelection(.enabled)
            } else if overflow {
                Button { expanded = true } label: {
                    transcript(lines: 3)
                        .mask(alignment: .top) {
                            VStack(spacing: 0) {
                                Rectangle()
                                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                    .frame(height: 11)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("显示完整转录")
                .help("展开转录")
            } else {
                transcript(lines: 3)
                    .textSelection(.enabled)
            }
        }
        .background {
            ZStack(alignment: .topLeading) {
                measured(lines: 3, key: \.preview)
                measured(lines: nil, key: \.full)
            }
            .hidden()
            .accessibilityHidden(true)
        }
        .onPreferenceChange(TranscriptHeights.self) { heights = $0 }
    }

    private func transcript(lines: Int?) -> some View {
        let font = NSFont.systemFont(ofSize: 14)
        let leading = NSLayoutManager().defaultLineHeight(for: font)
        return Text(verbatim: text)
            .font(.system(size: 14))
            .lineLimit(lines)
            .lineSpacing(leading * 0.2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func measured(lines: Int?, key: WritableKeyPath<TranscriptHeights.Value, CGFloat>) -> some View {
        transcript(lines: lines).background {
            GeometryReader { geometry in
                let value = TranscriptHeights.Value()
                Color.clear.preference(key: TranscriptHeights.self, value: value.setting(key, to: geometry.size.height))
            }
        }
    }
}

private enum TranscriptHeights: PreferenceKey {
    struct Value: Equatable {
        var preview: CGFloat = 0
        var full: CGFloat = 0

        func setting(_ key: WritableKeyPath<Self, CGFloat>, to height: CGFloat) -> Self {
            var result = self
            result[keyPath: key] = height
            return result
        }
    }

    static let defaultValue = Value()
    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        value.preview = max(value.preview, next.preview)
        value.full = max(value.full, next.full)
    }
}
