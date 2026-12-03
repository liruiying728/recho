import AppKit
import SwiftUI

/// Standard macOS preferences tabs and grouped forms, observing the same application model.
struct NativeSettingsView: View {
    enum Tab: String {
        case general, storage, about
    }

    @ObservedObject var model: AppModel
    @ObservedObject var archive: RecordingArchive
    @ObservedObject var preferences: AppPreferences
    @ViewState private var tab: Tab
    init(model: AppModel, initialTab: Tab = .general) {
        self.model = model; archive = model.archive; preferences = model.preferences
        _tab = ViewState(wrappedValue: initialTab)
    }
    @ViewState private var storageMessage: String?
    @ViewState private var movingStorage = false
    var body: some View {
        TabView(selection: $tab) {
            general.tabItem { Label("通用", systemImage: "gearshape") }.tag(Tab.general)
            storage.tabItem { Label("存储与隐私", systemImage: "externaldrive") }.tag(Tab.storage)
            about.tabItem { Label("关于", systemImage: "info.circle") }.tag(Tab.about)
        }
        .padding(10)
        .frame(minWidth: 430, minHeight: 285)
        .onAppear { model.refreshStatus() }
    }

    private var general: some View {
        Form {
            Section("录音") {
                HStack {
                    Label(model.microphone.title, systemImage: model.microphone == .granted ? "checkmark.circle" : "mic")
                    Spacer(minLength: 8)
                    Button("重新检测", action: model.refreshStatus)
                }
            }
            accountSection
            Section("文字交付") {
                Toggle("转写成功后自动粘贴", isOn: Binding(
                    get: { preferences.automaticPaste }, set: { model.setAutomaticPaste($0) }))
                    .disabled(!model.canChangeSettings)
                Text("关闭时自动复制文字，由你按 ⌘V 粘贴。不会自动发送消息。")
                    .font(.caption).foregroundStyle(.secondary)
                if preferences.automaticPaste && !model.accessibilityTrusted {
                    Button("允许辅助功能…", action: model.requestAccessibility)
                }
            }
        }.formStyle(.grouped)
    }
    private var accountSection: some View {
        Section("ChatGPT") {
            Label(model.connection.title, systemImage: model.connection.isUsable ? "checkmark.circle" : "person.crop.circle.badge.exclamationmark")
            Text("使用这台 Mac 上 Codex 的 ChatGPT 登录会话，无需填写 API Key。")
                .foregroundStyle(.secondary)
            if let error = model.authError { Text(error).foregroundStyle(.red).font(.caption) }
            HStack {
                Button(model.connection.isUsable ? "重新登录…" : "使用 ChatGPT 登录…", action: model.signIn)
                Button("检查并刷新登录", action: model.reconnect)
            }.disabled(!model.canChangeSettings || model.isAuthenticating)
            if model.isAuthenticating {
                HStack { ProgressView().controlSize(.small); Text("正在连接…"); Spacer(); Button("取消", action: model.cancelSignIn) }
            }
            if !model.cliAvailable { Button("安装 Codex CLI…", action: model.openInstallCodex) }
        }
    }

    private var storage: some View {
        Form {
            Section("本地存储目录") {
                HStack(spacing: 8) {
                    let location = archive.rootURL.deletingLastPathComponent().path
                    Text((location as NSString).abbreviatingWithTildeInPath)
                        .font(.caption).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                        .help(location).accessibilityLabel("当前存储目录：\(location)")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("打开存储目录", action: revealStorage).fixedSize()
                    Button(movingStorage ? "正在迁移…" : "更改位置…", action: changeStorage)
                        .fixedSize().disabled(!model.canStart || movingStorage)
                }
                if let storageMessage { Text(storageMessage).font(.caption).foregroundStyle(.secondary) }
            }
            Section("隐私") {
                Text("转录音频直接发送至 ChatGPT，Recho 不设中转服务器，本地文件仅当前 macOS 用户可访问。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }

    private var about: some View {
        VStack(spacing: 6) {
            Text("Recho").font(.title2.weight(.semibold))
            Text("版本 \(CommandLineTool.appVersion)").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func changeStorage() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.prompt = "选择位置"; panel.message = "将创建 Recho 文件夹，迁移完成后退出应用；重新打开后使用新位置。原位置保留为备份。"
        guard panel.runModal() == .OK, let selected = panel.url, model.canStart else { return }
        let source = archive.rootURL.deletingLastPathComponent()
        let target = selected.appendingPathComponent("Recho", isDirectory: true)
        let sourcePath = source.resolvingSymlinksInPath().path + "/"
        let targetPath = target.resolvingSymlinksInPath().path + "/"
        guard !targetPath.hasPrefix(sourcePath), !sourcePath.hasPrefix(targetPath) else {
            storageMessage = "请选择当前存储文件夹以外的位置。"; return
        }
        movingStorage = true
        model.beginShutdown()
        Task {
            await model.waitForDeliveryAndHistory()
            do {
                try await Task.detached { try StorageLocation.copyVerified(from: source, to: target) }.value
                UserDefaults.standard.set(target.path, forKey: "recordingStorageBase")
                NSApp.terminate(nil)
            } catch {
                storageMessage = "迁移未完成，原文件未删除。请重新打开应用后重试。"
                movingStorage = false
                model.resumeAfterStorageFailure()
            }
        }
    }
    private func revealStorage() {
        let location = archive.rootURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: location, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        NSWorkspace.shared.open(location)
    }
}
