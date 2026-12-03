[English](README.en.md)

# Recho

给 AI 交代一段需求、回一条长消息，或者记下刚冒出来的想法，直接说往往比打字快。可如果先录音，再手动转成文字、切回原来的输入框粘贴，几步下来容易打断思路。转录失败时，手头要是没有原录音，还得重新说一遍。

Recho 把听写放到了 Mac 菜单栏。录音时就把音频存到本机，转录完成后按 ⌘V 就能用。如果给 AI 讲完一大段需求才遇到断网，可以之后从听写记录里重试，省得把刚才的话再说一遍。

## 快速下载

**[下载 Recho（DMG）](https://github.com/liruiying728/recho/releases/download/v0.2.15/Recho_0.2.15_AppleSilicon.dmg)**

适用于 Apple Silicon Mac。打开 DMG 后，把 `Recho.app` 拖进「应用程序」。

## 快速开始

1. 打开 `Recho.app`，点击 macOS 菜单栏的 Recho 图标。
2. 打开「设置 → 通用」，在「ChatGPT」区域点击「使用 ChatGPT 登录」。如果这台 Mac 上已有可读取的 Codex CLI 登录会话，Recho 可以直接复用。需要安装 Codex CLI 时，可从同一区域打开安装说明。
3. 点击麦克风按钮，首次使用时允许 macOS 的麦克风权限。说完点击停止按钮，单段录音最多 5 分钟。录音中点击 × 会丢弃本段。
4. 默认在转录文字保存后复制到剪贴板。切换到目标应用，按 ⌘V 粘贴。如果等待时复制了其他内容，可以从历史记录复制转录文字。开启自动粘贴需要授予 macOS 的「辅助功能」权限，粘贴后由你决定何时发送。

## 和 GPT Voice 有什么区别？

两者都复用 Codex CLI 的 ChatGPT 登录，并使用同一个转录接口。区别在于录音文件怎么处理。

- [GPT Voice](https://github.com/entropyconquers/gpt-voice/blob/main/docs/PRIVACY.md) 转录成功后会清理临时录音，本机历史保留文字。部分失败可以当场重试，开始下一次录音或退出应用时会清理失败录音。
- Recho 从录音开始就把音频存到本机，听写记录同时保留录音和文字。转录失败后，即使退出再打开，也可以用已保存的录音重试。成功的录音同样可以从记录里在 Finder 中找到。

## 账号与隐私

Recho 使用 Codex CLI 保存在本机文件中的 ChatGPT 登录会话，无需填写 API Key。仅存储在钥匙串中的会话暂不支持。

转录时，音频直接发往 ChatGPT 的内部听写接口。Recho 是第三方项目，接口访问、额度和可用性可能随 OpenAI 的服务变化。Recho 没有自建中转服务器。

默认数据目录为 `~/Library/Application Support/Echo Dictation/`，可在「设置 → 存储与隐私」中打开或更改。录音与文字保留至手动删除，本地文件没有额外的应用级加密。提交问题时，请先移除音频、转录文字和登录凭证。

## 从源码构建

项目面向 macOS 13 及以上。当前构建和测试环境为 Apple Silicon，Intel Mac 兼容性待验证。

自行打包需要 Apple Command Line Tools 和本机代码签名身份。在项目根目录运行以下命令。

```sh
bash scripts/setup-local-signing.sh
bash scripts/build-echo.sh
```

DMG 输出到 `dist/`。这套脚本生成供本机开发和测试的签名包，面向其他用户的安装包需要另行配置分发签名和公证。

安装完整 Xcode 后，在项目根目录运行测试。

```sh
swift test
```

## 许可

Recho 基于 Vishesh Raheja 的 [GPT Voice](https://github.com/entropyconquers/gpt-voice) 修改，保留原项目的版权声明与 MIT 许可。[LICENSE](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md)
