# **macOS 26（Tahoe）和 macOS 27（Golden Gate）的 AI 能力（主要基于 Apple Intelligence）**

当前时间点（2026年11月）下，这两代系统都已正式发布，AI 功能逐步完善，且几乎全部优先走**设备端（on-device）+ Private Cloud Compute**，强调隐私。

### macOS 26 Tahoe（2025年9月左右发布）主要 AI 能力
- **Live Translation（实时翻译）**：Messages 中自动翻译文字（边打边译）、FaceTime 实时字幕翻译、Phone 通话实时语音翻译，全部设备端运行。
- **Writing Tools**：文本重写、校对、总结、改变语气等，系统级可用。
- **Genmoji & Image Playground 增强**：更精细的自定义（发型、配饰、表情），支持 ChatGPT 风格（水彩、油画等），可从现有 emoji 或描述生成。
- **Shortcuts 智能化**：可直接调用 Apple Intelligence 模型（设备端或 Private Cloud），做总结、图像生成、对比笔记与转录等复杂自动化；支持定时或触发自动运行。
- **其他**：通知总结、邮件/消息总结、Reminders 智能分类与建议、Photos 自然语言搜索、Notification Summaries 等。
- **开发者**：Foundation Models 框架开放，第三方 App 可调用设备端基础模型。
- **硬件要求**：Apple Silicon（M1 及以上），Intel Mac 不支持 Apple Intelligence。

### macOS 27 Golden Gate（2026年9月发布）重大升级
这是 AI 真正“质变”的一代，核心是 **Siri AI** 和更强大的设备端模型（AFM 3 Core / AFM 3 Core Advanced）。

**Siri AI（全新 Siri）**：
- 更自然的多轮对话、个人上下文理解（可搜索邮件、消息、照片、日历、备忘录等私人数据）。
- 广阔世界知识 + 网页实时信息。
- **Visual Intelligence（视觉智能）**：选中屏幕窗口或区域（快捷键 Command+Shift+Space / Command+Shift+6），直接问“这是什么”“帮我加到日历”“对比这些文件”等。
- 独立 Siri App，对话历史通过 iCloud 跨设备同步。
- 深度集成 Spotlight，可直接在搜索里问问题并执行操作。
- 系统级 App Actions 更强（可跨 App 帮你完成任务）。
- 后续更新（如 27.2）增加了对话记忆（记得之前推荐过的内容）。

**其他重要 AI 功能**：
- **Photos**：Spatial Reframing（改变视角）、Extend（扩展画面）、更强 Clean Up。
- **Safari**：按主题自动分组标签页、Notify Me（网站变化/补货/降价提醒）、用自然语言描述就能生成自定义扩展。
- **Shortcuts**：用自然语言直接描述就能创建快捷指令；继续强化模型调用。
- **Mail / Messages**：更个性化的 Smart Reply、建议等。
- **开发者**：
  - Foundation Models 框架大幅升级（多模态、工具调用、支持 Claude/Gemini 等第三方模型）。
  - 全新 **Core AI** 框架：方便在设备上加载、优化、运行自己的模型（零服务器成本、隐私优先）。

**语音 / 听写 / 脚本相关（你提到的 Apple Voice Script）**：
- **系统 Dictation（听写）大幅提升**：使用更强的 on-device 模型（AFM 3 Core Advanced），在支持的机型上（M3 及以上 + 至少 12GB 内存，主要英文）显著提高准确率、标点、大小写。macOS 26 已有不错基础，27 进一步强化。
- **Siri 新表达性语音**：可调节语速和表现力，更自然。
- **Voice Control（语音控制）**：继续支持自定义命令（可绑定 AppleScript、Automator、快捷键等），属于无久存在的无障碍功能，可与 AI 结合使用。
- **Personal Voice**：创建自己的合成声音（用于 Live Speech 等），设备端处理。
- 没有一个官方叫“Apple Voice Script”的单一功能，但用户通常会用到：
  - 系统听写 + Voice Control 自定义命令
  - Shortcuts + Apple Intelligence 模型做语音相关自动化
  - 开发者用 Foundation Models / Speech 框架 + AppleScript
  - 第三方本地听写工具（很多已支持 macOS 26/27 的 Apple Speech 引擎）

### 硬件与其他注意点
- **基础 AI**：M1 及以上即可。
- **最强设备端模型（高级听写、AFM 3 Core Advanced 等）**：通常需要 M3 或更新芯片 + 至少 12GB 统一内存。
- macOS 27 完全放弃 Intel 支持（AI 相关）。
- 语言支持逐步扩展，Siri AI 初期以英文为主，后续增加其他语言。
- 部分地区（如中国、欧盟初期）可能有功能延迟或限制。

**总结对比**：
- macOS 26：把 Apple Intelligence 打造成实用的日常工具（翻译、写作、自动化、图像）。
- macOS 27：Siri 真正变成有用的个人 AI 助手 + 更强设备端模型 + 深度系统集成（视觉智能、自然语言创建各种东西）。

如果你有具体机型（比如 M2 / M3 / M4 + 内存大小）、主要想用语音听写还是自动化，或者想看某个功能的详细设置方法，可以告诉我，我再细化。