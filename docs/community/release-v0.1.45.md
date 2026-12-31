# 0.1.45

本地优先的中文输入法。默认候选由本地引擎和个人使用习惯决定；基础输入不联网，AI 只请求你自己配置的端点。

## 安装

- 系统要求：macOS 12 及以上，universal 二进制（Apple Silicon / Intel）。
- 推荐安装包（Developer ID 签名并经 Apple 公证）：[Durn-0.1.45-notarized.pkg](https://github.com/haxitag/durn/releases/download/v0.1.45/Durn-0.1.45-notarized.pkg)
- 通用压缩包：[Durn-0.1.45-macos-universal.zip](https://github.com/haxitag/durn/releases/download/v0.1.45/Durn-0.1.45-macos-universal.zip)
- 安装后到「系统设置 → 键盘 → 输入法」添加「简体中文 → 启椟 Durn」。
- 校验：`SHA256SUMS-0.1.45.txt` 提供 pkg 与 zip 的 SHA-256。

## 演示

- 产品演示视频：[durn-demo-20261225.mp4](https://github.com/haxitag/durn/releases/download/media/durn-demo-20261225.mp4)
- 演示素材发布页：[media](https://github.com/haxitag/durn/releases/tag/media)

## 本版更新

**语音听写**
- 听写结果写进当前正在使用的输入框；宿主应用更换输入上下文标识时不再误判为「换了应用」而丢弃内容。
- 说话过程中只显示在悬浮条上，结束后一次性上屏，`⌘Z` 一步撤销，不再出现重复上屏。
- 长句预览改为保留最新内容，说着说着不会再看到前半句。
- 上一轮听写的迟到结果不会再串到新一次听写里。
- 新增 Anthropic、Claude、GPT、Gemini、Cursor 等常用术语的标准写法。

**中英混输**
- 中文句子里夹英文术语时保留单词间空格：`Claude Code`、`foo bar` 不再被粘成一个词。

## 反馈

试用后欢迎留下一手反馈：

- 一句话试用反馈：https://github.com/haxitag/durn/issues/new?template=trial-feedback.yml
- 缺陷报告：https://github.com/haxitag/durn/issues/new?template=bug-report.yml
- Discussions：https://github.com/haxitag/durn/discussions
- 社区页：https://haxitag.com/community/durn
