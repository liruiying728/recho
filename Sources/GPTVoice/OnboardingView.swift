import SwiftUI

/// Native setup pages reuse the existing setup state and recording actions.
struct OnboardingView: View {
    @ObservedObject var model: AppModel
    let onFinish: () -> Void
    @ViewState private var step: OnboardingStep = .welcome

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(step.label) {
                    switch step {
                    case .welcome:
                        Text("连接 ChatGPT 后，即可将录音转成文字。录音会先保存在这台 Mac 上。")
                        Label(model.connection.title, systemImage: "person.crop.circle")
                        Button("使用 ChatGPT 登录…", action: model.signIn).disabled(model.isAuthenticating)
                        if model.isAuthenticating { ProgressView().controlSize(.small); Button("取消登录", action: model.cancelSignIn) }
                        if let error = model.authError { Text(error).foregroundStyle(.red) }
                    case .permissions:
                        Text("录音需要麦克风权限。手动复制文字无需辅助功能权限。")
                        LabeledContent("麦克风", value: model.microphone.title)
                        Button("允许麦克风", action: model.requestMicrophone)
                        Button("打开麦克风设置…", action: model.openMicrophoneSettings)
                    case .practice:
                        Text("试说一句话，确认录音与转写正常。试用结果会保存在本机。")
                        Button(model.phase == .recording ? "结束并转录" : "开始试录") {
                            if model.phase == .recording { model.stopDictation() } else { model.startPracticeDictation() }
                        }.disabled(model.phase != .recording && !model.canStart)
                        Text(model.statusText).foregroundStyle(.secondary)
                        if let text = model.practiceTranscript { Text(text).textSelection(.enabled) }
                    case .ready:
                        Label(model.connection.title, systemImage: "person.crop.circle")
                        Label(model.microphone.title, systemImage: "mic")
                        Text("关闭窗口后仍可从菜单栏开始录音。")
                    }
                }
            }.formStyle(.grouped)
            Divider()
            HStack {
                Text("\(step.rawValue + 1) / \(OnboardingStep.allCases.count)").foregroundStyle(.secondary)
                Spacer()
                if let previous = step.previous { Button("上一步") { step = previous } }
                if let next = step.next {
                    Button("继续") { step = next }.keyboardShortcut(.defaultAction)
                } else {
                    Button("完成") { model.endPractice(); model.completeOnboarding(); onFinish() }
                        .keyboardShortcut(.defaultAction)
                }
            }.padding(16)
        }.frame(minWidth: 580, minHeight: 440)
        .onAppear {
            model.refreshStatus()
            if model.isPracticeSession { step = .practice; model.beginPractice() }
        }
        .onChange(of: step) { newStep in
            if newStep == .practice { model.beginPractice() } else { model.endPractice() }
        }
        .onDisappear { model.endPractice() }
    }
}
