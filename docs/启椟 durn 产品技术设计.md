# 启椟 Durn PRD V1.0 + Technical Architecture V1.0

**产品版本：** V1.0
**首发平台：** macOS
**产品形态：** Local-first Personalized Input & Human-Computer Interaction Agent
**文档状态：** 开发实施基线
**核心原则：** 个性化、意图理解、本地优先、低延迟、用户可控、可扩展

---

# Part I. Product Requirements Document

## 1. 产品愿景

### 1.1 产品定位

启椟 Durn 是一个以个人表达为中心的输入与人机交互 Agent。

它通过键盘输入、语音、快捷码、文本选择、剪贴板和上下文等交互入口，理解用户表达的意图，结合用户自己的词汇、知识、Prompt、表达习惯和任务上下文，将其转换为计算机可以识别、处理和执行的信息。

Durn 不仅提供文字输入，还提供从自然表达向数字信息转换的能力。

其核心价值包括：

- **理解表达：** 尽可能理解用户输入的内容、意图和表达习惯。
- **个性化表达：** 根据用户的词库、常用语、历史配置和上下文，提供符合个人习惯的表达结果。
- **信息转换：** 将自然语言转换成文字、结构化数据、Prompt、Agent 指令和工具调用参数。
- **快速交互：** 通过快捷码、候选召回、语音和上下文操作降低交互成本。
- **本地自主：** 用户的数据、词库、Prompt 和个人配置以本地为主，云服务仅作为可选扩展。

### 1.2 核心工作模型

Durn 的工作过程：

```text
Human Expression
      │
      ▼
Input Capture
键盘 / 语音 / 选择 / 剪贴板
      │
      ▼
Personal Context
个人词库 / Prompt / 偏好 / 授权上下文
      │
      ▼
Intent Understanding
规则 / 词法 / 模糊匹配 / 语义召回
      │
      ▼
Candidate Generation
文字 / 短语 / Prompt / 结构化数据 / Agent Action
      │
      ▼
User Interaction
选择 / 编辑 / 展开 / 确认 / 取消
      │
      ▼
Output Encoding
文本提交 / 结构化数据 / Agent 指令 / 工具调用
      │
      ▼
Application
当前应用 / AI 应用 / Agent / 用户工作流
```

其中，个人上下文不是默认全部读取，而是由用户配置和授权。系统必须区分用户明确输入、用户主动选择、用户授权提供的上下文，以及系统推断出来的信息。

### 1.3 产品设计原则

| 原则    | 具体要求                         |
| ----- | ---------------------------- |
| 个性化优先 | 用户自己的表达、词库、Prompt 和偏好优先于通用推荐 |
| 输入优先  | 普通输入必须稳定、快速，不依赖 AI 服务        |
| 本地优先  | 本地数据是主数据，云端同步是可选能力           |
| 意图驱动  | 同一输入可以产生文字、Prompt、结构化信息或操作候选 |
| 用户控制  | 不确定的语义结果不能未经确认自动提交或执行        |
| 统一交互  | 不同候选类型使用统一的展示、展开和操作协议        |
| 渐进智能  | 从确定性规则开始，逐步引入本地语义模型和远程 AI    |
| 可恢复   | 输入、数据导入、索引部署、同步和操作均有失败恢复机制   |

## 2. 用户与核心场景

### 2.1 目标用户

- 高频文字输入者：开发者、产品经理、研究人员、管理者、内容创作者。
- 高频 AI 使用者：经常使用 ChatGPT、Claude、Codex 等 AI 应用的用户。
- 个人知识管理者：有大量专业词汇、缩写、模板、Prompt 和固定表达。
- 多语言用户：需要中文、英文输入、翻译和双语表达。
- Agent 使用者：需要将自然语言快速转换为结构化指令和工具调用参数。

### 2.2 核心场景

| 场景        | 用户行为      | Durn 输出           |
| --------- | --------- | ----------------- |
| 普通中文输入    | 全拼输入      | 中文候选与文字           |
| 英文输入      | 输入英文单词或短语 | 英文补全和纠错           |
| 快捷表达      | 输入自定义缩写   | 完整短语或句子           |
| 专业词汇      | 输入行业缩写    | 个人词库中的专业表达        |
| Prompt 召回 | 输入某个任务意图  | 对应 Prompt Context |
| AI 交互     | 描述任务目标    | 可直接提交给 AI 的指令     |
| 结构化表达     | 输入自然语言    | JSON、表格字段或指定格式    |
| 双语表达      | 输入中文      | 英文翻译、释义和例句        |
| 语音输入      | 语音表达      | 转录文字或结构化内容        |
| 文本辅助      | 选择已有文本    | 翻译、改写、解释或总结候选     |
| Agent 调用  | 输入任务意图    | Agent、工具和操作候选     |
| 设备传送      | 选择内容并发送   | 其他设备接收文本或上下文      |

## 3. 产品功能边界

### 3.1 V1.0 必须实现

| 模块                  | 功能              | 优先级 |
| ------------------- | --------------- | --- |
| Input Core          | macOS 输入法接入     | P0  |
| Chinese Input       | 基于 Rime 的全拼输入   | P0  |
| English Input       | 英文输入、补全和基础纠错    | P0  |
| Personal Dictionary | 用户自定义词库         | P0  |
| Abbreviation        | 缩写和快捷码展开        | P0  |
| Phrase Library      | 常用词、短语和完整句子     | P0  |
| Candidate UI        | 竖向候选列表          | P0  |
| Candidate Detail    | 选中候选后横向展开       | P0  |
| Data Import         | 词库、缩写和配置导入      | P0  |
| Data Deploy         | 索引构建、测试、激活和回滚   | P0  |
| Prompt Library      | Prompt 创建、编辑和分类 | P1  |
| Intent Match        | 精确、前缀、关键词和模糊召回  | P1  |
| Prompt Context      | Prompt 内容预览和上屏  | P1  |
| Settings            | 基础配置、快捷键和个人偏好   | P0  |

### 3.2 后续版本实现

| 模块                  | 功能                        | 阶段      |
| ------------------- | ------------------------- | ------- |
| Semantic Retrieval  | 本地向量语义召回                  | Phase 2 |
| AI Assistant        | AI 辅助表达和改写                | Phase 3 |
| Voice Input         | 语音转录                      | Phase 3 |
| AI Recorder         | Fn+A 录音笔                  | Phase 3 |
| Clipboard           | 剪贴板管理和召回                  | Phase 3 |
| Translation         | 边写边译                      | Phase 2 |
| Vocabulary Learning | 学单词模式                     | Phase 2 |
| Sync Provider       | 自定义同步服务                   | Phase 4 |
| Air Transfer        | 设备间即时传送                   | Phase 4 |
| Agent Connector     | Agent 和工具连接               | Phase 5 |
| Cross Platform      | Windows、Linux、iOS、Android | Phase 5 |

### 3.3 明确不属于 V1.0 的功能

1. 不开发完整的 AI 聊天客户端。
2. 不开发通用 Agent 编排平台。
3. 不开发完整的云端个人知识库 SaaS。
4. 不默认采集用户所有键盘输入和应用程序内容。
5. 不在后台自动发送用户输入内容到远程模型。
6. 不允许语义召回未经确认直接执行 Agent 操作。
7. 不以替代 macOS 系统级语音输入、剪贴板或应用功能为第一阶段目标。

V1.0 的目标是建立稳定、可扩展的输入和个性化表达底座。

## 4. 核心交互设计

### 4.1 竖向候选列表

候选列表是 Durn 的核心交互界面。

它不是传统输入法中单一的文字候选列表，而是不同表达形式和信息操作的统一入口。

候选类型：

| 类型          | 说明       | 示例                           |
| ----------- | -------- | ---------------------------- |
| Text        | 普通文字     | 企业人工智能                       |
| Word        | 单词       | Intelligence                 |
| Phrase      | 短语       | AI Transformation            |
| Sentence    | 完整句子     | 请提供技术架构方案                    |
| Translation | 翻译       | Enterprise AI Transformation |
| Prompt      | AI 提示词   | 企业 AI 转型研究 Prompt            |
| Context     | 上下文模板    | 当前项目背景                       |
| Structured  | 结构化信息    | JSON、Markdown                |
| Command     | 快捷命令     | 插入模板                         |
| Agent       | Agent 调用 | 代码审查 Agent                   |
| Knowledge   | 个人知识     | 项目技术约定                       |
| Voice       | 语音结果     | 转录文字                         |

竖向列表展示候选的主要内容、类型和必要的辅助信息。

交互要求：

- 默认不展示过多信息。
- 普通文字候选保持传统输入法的操作效率。
- 不同类型候选通过轻量类型标识区分。
- 支持键盘上下选择、数字键确认、鼠标点击。
- 支持候选分页。
- 不允许候选面板阻塞输入事件。
- AI 召回尚未完成时，普通候选仍然正常显示。

### 4.2 横向展开交互

选中某一候选后，向右展开详情区域。

```text
┌──────────────────────────┐
│ Candidate List           │
│                          │
│ 1. 企业 AI 转型          │
│ 2. AI Transformation     │
│ 3. 企业智能化转型        │
│ 4. Prompt: AI 转型研究   │
│                          │
└──────────────────────────┘
               │
               ▼
┌────────────────────────────────────┐
│ Candidate Detail                   │
│                                    │
│ 类型：Prompt                        │
│ 名称：企业 AI 转型研究              │
│                                    │
│ Context                            │
│ 研究企业 AI 转型的战略、流程、      │
│ 数据、Agent 和经营价值……           │
│                                    │
│ Actions                            │
│ [预览] [上屏] [编辑] [复制]         │
│ [调用 AI] [加入收藏]                │
└────────────────────────────────────┘
```

详情面板需要根据候选类型动态展示：

- Text：完整文本、替换、上屏。
- Word：释义、翻译、例句、加入词库。
- Phrase：内容、快捷码、编辑和收藏。
- Prompt：描述、Context、变量、上屏和调用 AI。
- Structured：格式预览、复制和上屏。
- Agent：任务说明、参数预览、权限提示和确认执行。
- Knowledge：知识内容、来源和引用操作。

### 4.3 交互原则

1. 普通文字候选的选择与提交应当保持传统输入法的速度和习惯。
2. 精确快捷码可以通过用户配置直接展开。
3. 模糊匹配和语义匹配默认只展示候选，不自动提交。
4. Prompt 上屏与 Agent 执行是两个不同动作。
5. Agent 执行必须展示任务和参数，并获得用户明确确认。
6. 用户关闭面板后，不能丢失当前输入组合状态。
7. 用户切换应用、窗口或输入焦点时，面板必须正确隐藏和恢复。

## 5. 核心交互状态机

### 5.1 状态定义

| 状态  | 名称         | 说明                 |
| --- | ---------- | ------------------ |
| S0  | Idle       | 空闲，无候选面板           |
| S1  | Composing  | 正在拼音或英文组合输入        |
| S2  | Matching   | 正在执行候选召回           |
| S3  | Presenting | 显示候选列表             |
| S4  | Expanded   | 候选详情横向展开           |
| S5  | Editing    | 编辑候选内容或变量          |
| S6  | Confirming | 等待用户确认操作           |
| S7  | Committing | 将文字或结构化内容提交给目标应用   |
| S8  | Executing  | 执行已确认的 Agent 或工具操作 |
| S9  | Completed  | 操作完成               |
| S10 | Cancelled  | 用户取消操作             |
| S11 | Error      | 当前操作失败，保留可恢复状态     |

### 5.2 状态转换

```text
Idle
  │ Key Input
  ▼
Composing
  │ Input Changed
  ▼
Matching
  │ Results Ready
  ▼
Presenting
  ├── Select Text ───────► Committing
  ├── Select Candidate ──► Expanded
  └── Escape ────────────► Cancelled

Expanded
  ├── Edit ──────────────► Editing
  ├── Insert Text ───────► Committing
  ├── Execute Action ────► Confirming
  └── Escape ────────────► Presenting

Editing
  ├── Save ──────────────► Confirming
  └── Cancel ───────────► Expanded

Confirming
  ├── Confirm ──────────► Executing
  └── Reject ───────────► Cancelled

Committing
  ├── Success ──────────► Completed
  └── Failure ──────────► Error

Executing
  ├── Success ──────────► Completed
  └── Failure ──────────► Error

Completed / Cancelled / Error
  │ Reset
  ▼
Idle
```

### 5.3 状态机约束

- 任何状态下，基础输入事件都不能被 AI 请求阻塞。
- Matching 必须支持异步返回。
- 每次输入变更必须生成新的 request ID。
- 过期请求的返回结果不得覆盖最新输入结果。
- Committing 必须有幂等保护，避免重复提交。
- Executing 必须校验用户确认状态和操作权限。
- Error 必须提供取消、重试或恢复选项。
- 应用失焦时，优先隐藏 UI，保留或取消组合文本必须遵循输入法会话策略。

## 6. Candidate Object 数据协议

### 6.1 设计目标

Candidate 是 Durn 的统一交互对象。

它不只是一个字符串，而是包含表达内容、类型、上下文、匹配依据、展示方式、动作和权限约束的结构化对象。

所有输入引擎、词库、Prompt、语义召回和 Agent 模块都必须能够生成 Candidate。

### 6.2 Candidate Object Schema

```json
{
  "schema_version": "1.0",
  "candidate_id": "cand_01HXYZ",
  "session_id": "session_001",
  "type": "prompt",
  "subtype": "task_template",

  "content": {
    "primary": "企业 AI 转型研究",
    "secondary": "Enterprise AI Transformation Research",
    "raw": "研究企业 AI 转型的战略、流程、数据与经营价值",
    "format": "text"
  },

  "metadata": {
    "title": "企业 AI 转型研究",
    "description": "企业 AI 转型分析模板",
    "source": "personal_prompt_library",
    "tags": ["AI", "Enterprise", "Research"],
    "language": ["zh-CN", "en-US"],
    "updated_at": "2026-11-24T00:00:00Z"
  },

  "match": {
    "strategy": "semantic",
    "trigger": "研究企业AI转型",
    "score": 0.92,
    "confidence": "medium",
    "matched_terms": ["企业", "AI转型", "研究"]
  },

  "context": {
    "template": "研究{{topic}}的战略、流程、数据与经营价值",
    "variables": {
      "topic": {
        "type": "string",
        "required": true,
        "default": "企业 AI 转型"
      }
    }
  },

  "actions": [
    {
      "action_id": "insert",
      "label": "上屏",
      "kind": "commit_text",
      "requires_confirmation": false
    },
    {
      "action_id": "preview",
      "label": "预览",
      "kind": "preview",
      "requires_confirmation": false
    }
  ],

  "permissions": {
    "read_context": [],
    "network_required": false,
    "requires_user_confirmation": false
  },

  "ranking": {
    "priority": 80,
    "personal_weight": 0.8,
    "usage_weight": 0.5
  }
}
```

以上为协议示例。实际实现必须建立严格的 JSON Schema 或等价类型定义，不能仅依赖动态 JSON 字段。

### 6.3 Candidate 核心字段

| 字段             | 类型     | 必须 | 说明        |
| -------------- | ------ | -- | --------- |
| schema_version | String | 是  | 协议版本      |
| candidate_id   | String | 是  | 全局唯一候选 ID |
| session_id     | String | 是  | 当前输入会话    |
| type           | Enum   | 是  | 候选类型      |
| content        | Object | 是  | 内容对象      |
| metadata       | Object | 是  | 描述、来源、标签等 |
| match          | Object | 是  | 匹配方式与依据   |
| context        | Object | 否  | 上下文和变量    |
| actions        | Array  | 是  | 可执行操作     |
| permissions    | Object | 是  | 权限和确认约束   |
| ranking        | Object | 是  | 排序信息      |

### 6.4 Candidate Type 枚举

```text
text
word
phrase
sentence
translation
prompt
context
structured
command
agent
knowledge
voice
```

新增候选类型必须遵循统一协议，不能为每种候选创建互不兼容的 UI 和数据结构。

### 6.5 Candidate 生命周期

```text
Capture
  → Normalize
  → Match
  → Rank
  → Present
  → Expand
  → Edit
  → Confirm
  → Action
  → Commit
  → Feedback
```

注意：

- Match：匹配候选。
- Rank：按照相关性、个人偏好和上下文排序。
- Present：展示候选。
- Expand：展示详情。
- Edit：允许用户调整内容。
- Confirm：必要时确认。
- Action：执行相应操作。
- Commit：向目标应用提交文本或结构化内容。
- Feedback：记录用户主动反馈或经过授权的使用统计。

**Commit 和 Execute 必须严格区分。** 将 Prompt 文本上屏不代表执行 Prompt；选择 Agent 候选也不代表允许 Agent 立即调用工具。

## 7. 意图理解与个性化机制

### 7.1 意图匹配分级

| 等级 | 方法     | 示例       | 行为          |
| -- | ------ | -------- | ----------- |
| P0 | 精确触发码  | `;mail`  | 直接展开固定内容    |
| P1 | 前缀、缩写  | `aif`    | 展示个人词库候选    |
| P2 | 关键词、规则 | 企业 AI 转型 | 展示相关 Prompt |
| P3 | 模糊匹配   | 相近表达     | 展示相关候选      |
| P4 | 语义召回   | 自然语言意图   | 展示语义相关候选    |

### 7.2 匹配策略

匹配顺序：

1. 精确触发码。
2. 用户自定义缩写。
3. 个人词库和常用短语。
4. 规则与关键词。
5. 模糊匹配。
6. 本地语义召回。
7. 用户授权的远程模型辅助理解。

高确定性的精确匹配优先于语义模型。

语义分数不应被直接当成概率或正确率。系统需要通过真实使用数据校准阈值，并分别评估不同候选类型的召回质量。

### 7.3 个性化数据来源

| 数据来源           | 用途       | 默认策略    |
| -------------- | -------- | ------- |
| 用户词库           | 个人词汇和表达  | 本地保存    |
| 自定义缩写          | 快捷表达     | 本地保存    |
| Prompt Library | AI 提示词召回 | 本地保存    |
| 用户偏好           | 候选排序     | 本地保存    |
| 用户收藏           | 高频内容召回   | 本地保存    |
| 主动反馈           | 调整匹配权重   | 本地保存    |
| 当前输入           | 当前会话理解   | 仅用于当前任务 |
| 文本选择           | 改写、翻译等操作 | 用户主动触发  |
| 剪贴板            | 上下文补充    | 用户授权后读取 |
| 应用上下文          | 任务理解     | 明确授权后读取 |

V1.0 不需要训练用户专属大模型。首先通过规则、个人词库、使用偏好和可解释的排序策略实现个性化。

### 7.4 反馈学习

系统可以根据以下信号优化候选排序：

- 用户选择了哪个候选。
- 用户是否修改了候选内容。
- 用户是否撤销提交。
- 用户是否收藏候选。
- 用户是否将候选设置为快捷码。
- 用户是否主动标记候选不相关。

必须区分“用户使用了候选”和“用户认可候选”。仅仅被选中不代表内容正确。

反馈学习必须可查看、可关闭、可清除，并且不得把敏感输入内容默认上传。

---

# Part II. Technical Architecture V1.0

## 8. 总体架构

### 8.1 技术架构图

```text
┌──────────────────────────────────────────┐
│               macOS Applications         │
│  Editors / Browser / Terminal / AI Apps  │
└───────────────────┬──────────────────────┘
                    │
                    ▼
┌──────────────────────────────────────────┐
│             Durn Input Service           │
│                                          │
│  InputMethodKit Controller               │
│  Keyboard Event Handler                  │
│  Composition Manager                     │
│  Candidate UI                            │
│  Text Commit Adapter                      │
│  Session Manager                         │
└───────────────────┬──────────────────────┘
                    │ Local IPC
                    ▼
┌──────────────────────────────────────────┐
│             Durn Core Service            │
│                                          │
│  Input Engine Adapter                    │
│  Candidate Manager                        │
│  Intent Matcher                           │
│  Ranking Engine                           │
│  Context Manager                          │
│  Action Dispatcher                        │
└──────────┬──────────────────┬────────────┘
           │                  │
           ▼                  ▼
┌─────────────────────┐  ┌───────────────────┐
│ Local Data Layer    │  │ Durn Desktop App  │
│                     │  │                   │
│ SQLite              │  │ Dictionary        │
│ FTS5                │  │ Prompt Library    │
│ Personal Dictionary │  │ Settings          │
│ Prompt Library      │  │ Import / Deploy   │
│ User Preferences    │  │ Playground        │
│ Local Index         │  │ Sync Management   │
└─────────────────────┘  └─────────┬─────────┘
                                   │
                                   ▼
                         ┌────────────────────┐
                         │ Optional Providers │
                         │                    │
                         │ Local Model        │
                         │ Remote LLM         │
                         │ Sync Provider      │
                         │ Voice Provider     │
                         │ Agent Connector    │
                         └────────────────────┘
```

### 8.2 两个主要运行单元

**Durn Input Service**

负责输入法稳定性和实时交互。

职责：

- 接收 macOS 输入事件。
- 管理中文和英文组合输入。
- 调用本地输入引擎。
- 请求候选数据。
- 展示候选窗口。
- 处理键盘和鼠标交互。
- 将确认的文字提交到目标应用。
- 管理当前输入会话。

不得承担：

- 长时间运行的 AI 请求。
- 录音和语音转录。
- 大型词库导入部署。
- 云同步。
- 后台批量索引。
- 复杂的 Agent 执行。

**Durn Desktop App / Core Service**

负责个人配置、数据管理、意图召回和扩展能力。

职责：

- 个人词库和 Prompt 管理。
- 候选匹配与排序。
- 本地数据管理。
- 导入、验证、索引和部署。
- 用户偏好和反馈。
- 语音、AI 和同步功能。
- Agent 操作确认与执行。

### 8.3 进程隔离原则

输入法进程必须轻量、稳定。

AI 请求、网络请求、模型加载和索引构建都不能运行在输入事件的同步关键路径中。

Core Service 不可用时，Input Service 必须自动退化为基础中文和英文输入。

## 9. 技术选型

| 模块                 | 推荐技术                      | 选择原因        |
| ------------------ | ------------------------- | ----------- |
| macOS Input Method | Apple InputMethodKit      | 系统原生输入法接入   |
| Input Engine       | librime                   | 成熟的中文输入引擎   |
| Chinese Schema     | Rime YAML Schema          | 可配置的拼音和词库   |
| English Engine     | 自研离线词库与补全                 | 控制英文输入和个人词汇 |
| Input Service      | Swift / Objective-C++     | macOS 原生集成  |
| Engine Adapter     | C++ / Objective-C++       | 对接 librime  |
| Candidate UI       | AppKit                    | 原生窗口与键盘交互   |
| Desktop App UI     | SwiftUI                   | 管理界面和配置     |
| Local Database     | SQLite                    | 轻量、可靠、本地化   |
| Full Text Search   | SQLite FTS5               | 本地全文检索      |
| Vector Retrieval   | 可选本地向量索引                  | 后续语义召回      |
| IPC                | XPC / Unix Domain Socket  | 本机进程通信      |
| Configuration      | JSON / YAML               | 可读、可版本管理    |
| Secrets            | macOS Keychain            | 密钥保护        |
| Local Model        | Core ML / MLX             | 后续本地智能能力    |
| Voice              | Apple Speech / 本地 Whisper | 后续语音输入      |

技术选型原则：

1. 优先采用 macOS 原生能力。
2. 不因为追求统一技术栈而牺牲输入法稳定性。
3. 对输入引擎、存储和模型服务建立 Adapter。
4. 不把某个模型供应商或同步服务写死在核心代码中。
5. 依赖的许可证、分发方式和第三方组件必须在开发前完成审查。

### 9.1 Rime 集成

通过 librime 作为中文输入引擎。

Durn 不重新实现拼音转换算法，而是重点开发：

- Rime Adapter。
- 个人词库管理。
- 自定义缩写。
- 词库导入和部署。
- Candidate 统一转换。
- 候选排序扩展。
- 输入法 UI 和交互。

Rime 的候选结果必须转换为 Durn Candidate Object，避免业务逻辑直接依赖 Rime 内部数据结构。

### 9.2 UI 技术

候选列表和横向详情面板优先使用 AppKit。

原因：

- 需要精准控制窗口位置。
- 需要处理输入焦点。
- 需要快速响应键盘事件。
- 需要适配不同应用的输入光标位置。
- 需要控制候选窗口生命周期。

SwiftUI 主要用于 Desktop App 的词库、Prompt、配置和管理界面，不建议将其作为输入法实时候选窗口的唯一实现技术。

## 10. 模块划分与接口

### 10.1 Input Engine Adapter

职责：统一管理中文、英文和其他输入引擎。

```swift
protocol InputEngine {
    func activate() throws
    func deactivate()

    func handleKey(_ event: KeyEvent) -> InputResult

    func getCandidates(
        composition: String
    ) async -> [Candidate]

    func commit(_ candidate: Candidate)

    func reset()
}
```

实现：

- RimeInputEngine
- EnglishInputEngine
- FutureInputEngine

要求：

- 引擎之间可替换。
- 不直接暴露底层引擎数据结构。
- 统一 Candidate 输出。
- 输入状态可以恢复。
- 引擎异常不能导致整个输入法退出。

### 10.2 Candidate Manager

职责：

- 接收不同来源的候选。
- 合并候选。
- 去重。
- 过滤。
- 排序。
- 管理候选生命周期。

```swift
protocol CandidateProvider {
    func match(
        request: MatchRequest
    ) async -> [Candidate]
}

protocol CandidateManager {
    func query(
        request: MatchRequest
    ) async -> CandidateResult

    func expand(
        candidateID: String
    ) async -> CandidateDetail

    func commit(
        candidateID: String
    ) async throws -> CommitResult
}
```

Candidate Provider：

- RimeCandidateProvider
- DictionaryProvider
- PhraseProvider
- PromptProvider
- RuleProvider
- FuzzyProvider
- SemanticProvider
- AgentProvider

### 10.3 Intent Matcher

```swift
protocol IntentMatcher {
    func match(
        input: String,
        context: MatchContext
    ) async -> [Candidate]
}
```

匹配器需要支持：

- Exact Match
- Prefix Match
- Alias Match
- Keyword Match
- Fuzzy Match
- Semantic Match

V1.0 的语义匹配可以预留接口，不要求第一阶段完成。

### 10.4 Context Manager

Context 分为：

| Context 类型        | 内容           | 生命周期  |
| ----------------- | ------------ | ----- |
| Static Context    | 用户固定配置和偏好    | 长期    |
| Input Context     | 当前输入内容       | 当前会话  |
| Selection Context | 用户主动选择的文本    | 当前任务  |
| Clipboard Context | 用户授权使用的剪贴板内容 | 当前任务  |
| Session Context   | 当前输入会话中的内容   | 当前会话  |
| Task Context      | 用户明确指定的任务背景  | 按任务保存 |

```swift
protocol ContextProvider {
    func provide(
        request: ContextRequest
    ) async throws -> ContextPayload
}
```

每个 Context 必须包含来源、授权状态、用途和有效期。

禁止在没有授权的情况下自动读取整个应用程序内容。

### 10.5 Action Dispatcher

负责将候选转化为具体操作。

```swift
protocol ActionHandler {
    func validate(
        action: CandidateAction
    ) async throws -> ValidationResult

    func execute(
        action: CandidateAction,
        confirmation: UserConfirmation
    ) async throws -> ActionResult
}
```

操作类型：

- CommitText
- CopyText
- Preview
- Edit
- Translate
- InsertTemplate
- CallLLM
- InvokeAgent
- TransferContent

所有操作必须有明确的权限定义。

涉及外部网络、远程模型、Agent 工具和其他应用数据时，必须遵循对应授权策略。

## 11. Local-first 数据架构

### 11.1 数据原则

Local-first 不是简单地把数据库放在本地。

它意味着：

1. 用户的数据主权属于用户。
2. 核心功能不依赖云服务。
3. 本地数据可独立使用、备份和迁移。
4. 云端只是可替换的同步和能力扩展层。
5. 用户能够决定哪些数据同步。
6. 网络中断不能影响基础输入。

### 11.2 本地数据目录

建议目录：

```text
~/Library/Application Support/Durn/
│
├── database/
│   ├── durn.sqlite
│   └── indexes/
│
├── dictionaries/
│   ├── system/
│   ├── personal/
│   └── imported/
│
├── prompts/
│   ├── personal/
│   └── imported/
│
├── schemas/
│   ├── candidate.schema.json
│   └── prompt.schema.json
│
├── deployments/
│   ├── active/
│   ├── staging/
│   └── backups/
│
├── models/
│
├── cache/
│
├── logs/
│
└── exports/
```

实际部署时，应根据 macOS 应用沙箱和安装形态确定最终目录及访问权限。

### 11.3 SQLite 数据模型

主要数据表：

**user_dictionary**

| 字段           | 类型      | 说明    |
| ------------ | ------- | ----- |
| id           | TEXT    | 主键    |
| word         | TEXT    | 词汇    |
| reading      | TEXT    | 拼音或读音 |
| abbreviation | TEXT    | 缩写    |
| category     | TEXT    | 分类    |
| frequency    | INTEGER | 使用频次  |
| weight       | REAL    | 排序权重  |
| created_at   | TEXT    | 创建时间  |
| updated_at   | TEXT    | 更新时间  |

**phrases**

| 字段           | 类型      | 说明   |
| ------------ | ------- | ---- |
| id           | TEXT    | 主键   |
| title        | TEXT    | 标题   |
| content      | TEXT    | 完整表达 |
| trigger_code | TEXT    | 快捷码  |
| category     | TEXT    | 分类   |
| tags         | TEXT    | 标签   |
| usage_count  | INTEGER | 使用次数 |
| enabled      | INTEGER | 是否启用 |

**prompts**

| 字段             | 类型      | 说明        |
| -------------- | ------- | --------- |
| id             | TEXT    | 主键        |
| name           | TEXT    | Prompt 名称 |
| description    | TEXT    | 描述        |
| trigger_terms  | TEXT    | 触发词       |
| template       | TEXT    | Prompt 模板 |
| variables      | TEXT    | 变量定义      |
| output_format  | TEXT    | 输出约定      |
| model_provider | TEXT    | 模型供应商     |
| enabled        | INTEGER | 是否启用      |
| version        | INTEGER | 版本        |

**user_preferences**

保存用户偏好、输入模式、语言、候选排序和快捷键配置。

**candidate_feedback**

保存用户主动提供或明确允许采集的候选反馈。

**deployment_versions**

保存词库、Prompt 和索引的部署版本。

**sync_metadata**

保存同步状态、版本号、冲突和设备信息。

### 11.4 数据索引

V1.0：

- SQLite B-tree 索引。
- SQLite FTS5 全文索引。
- 触发码精确索引。
- 缩写索引。
- 常用表达索引。

Phase 2：

- 本地 Embedding。
- 向量索引。
- 语义召回。
- 混合检索和重排序。

向量索引是可重建的派生数据，不应成为用户唯一的数据存储形式。

### 11.5 数据导入与部署

采用事务式部署：

```text
Import
  ↓
Validate
  ↓
Normalize
  ↓
Deduplicate
  ↓
Build Index
  ↓
Test
  ↓
Stage
  ↓
Activate
  ↓
Backup Previous Version
```

要求：

- 支持 JSON、YAML、CSV 和 Rime 词库格式。
- 检查格式错误、重复记录和无效字段。
- 导入前展示数据摘要。
- 生成独立部署版本。
- 索引构建失败不能破坏当前版本。
- 激活时采用原子切换或等价的安全机制。
- 支持回滚到上一个可用版本。

## 12. IPC 与通信协议

### 12.1 通信目标

Input Service 与 Core Service 之间通过本机 IPC 通信。

推荐优先评估 XPC。若采用 Unix Domain Socket，必须补充本机身份验证、权限和消息完整性保护。

### 12.2 消息协议

统一使用带版本号的消息结构：

```json
{
  "protocol_version": "1.0",
  "request_id": "req_001",
  "session_id": "session_001",
  "type": "candidate.query",
  "timestamp": "2026-11-24T00:00:00Z",
  "payload": {
    "input": "企业AI转型",
    "language": "zh-CN"
  }
}
```

### 12.3 核心消息类型

| 消息               | 方向           | 用途      |
| ---------------- | ------------ | ------- |
| session.start    | Input → Core | 创建会话    |
| session.end      | Input → Core | 结束会话    |
| candidate.query  | Input → Core | 请求候选    |
| candidate.result | Core → Input | 返回候选    |
| candidate.expand | Input → Core | 请求详情    |
| candidate.commit | Input → Core | 提交候选    |
| action.validate  | Input → Core | 验证操作    |
| action.execute   | Input → Core | 执行已确认操作 |
| config.changed   | Core → Input | 配置变更    |
| service.health   | Input → Core | 健康检查    |

### 12.4 IPC 稳定性

- 每个请求必须有唯一 request_id。
- 输入变更时取消旧请求或忽略旧结果。
- 设置请求超时。
- Core Service 重启后 Input Service 自动重连。
- IPC 故障时退化为本地基础输入。
- 禁止在输入事件线程同步等待网络或模型响应。

---

# Part III. 关键非功能需求

## 13. 性能与可靠性

以下均为 V1.0 建议验收目标，不代表已经实现的性能数据。

| 指标               | 目标          |
| ---------------- | ----------- |
| 普通候选查询           | P95 ≤ 50ms  |
| 精确快捷码召回          | P95 ≤ 50ms  |
| 本地词库查询           | P95 ≤ 50ms  |
| 本地模糊召回           | P95 ≤ 100ms |
| 输入法事件响应          | 不被异步召回阻塞    |
| Core Service 不可用 | 基础输入仍可使用    |
| AI 请求失败          | 不影响普通输入     |
| 词库部署失败           | 不影响当前有效版本   |
| 重复提交             | 必须有防重复机制    |
| 输入会话恢复           | 异常后可安全重置或恢复 |

### 13.1 延迟预算

普通输入链路：

```text
Keyboard Event
    ↓
Input Engine
    ↓
Candidate Conversion
    ↓
Candidate UI
    ↓
User Selection
    ↓
Text Commit
```

普通输入链路不应等待语义模型或远程 AI。

语义召回属于旁路能力：

```text
Input Change
    ├── Fast Path: Dictionary / Rule / Fuzzy
    │       ↓
    │    Immediate Candidates
    │
    └── Async Path: Semantic Retrieval
            ↓
         Additional Candidates
```

## 14. 安全与隐私

### 14.1 数据保护

- 默认本地存储用户词库、Prompt 和偏好。
- API Key 存入 macOS Keychain。
- 用户输入内容不得默认上传。
- 云同步默认关闭。
- 录音默认不上传。
- 剪贴板读取必须由用户主动触发或授权。
- 远程模型请求必须清楚展示发送内容和用途。
- 支持清除历史、删除词库和导出个人数据。

### 14.2 权限分级

| 级别 | 操作         | 权限要求      |
| -- | ---------- | --------- |
| L0 | 本地普通输入     | 正常输入权限    |
| L1 | 个人词库查询     | 本地数据访问    |
| L2 | Prompt 召回  | 本地数据访问    |
| L3 | 使用选择文本     | 用户主动选择或授权 |
| L4 | 读取剪贴板      | 明确授权      |
| L5 | 远程模型请求     | 用户授权      |
| L6 | Agent 工具执行 | 明确确认      |

### 14.3 操作审计

V1.0 只记录必要的本地运行日志。

后续涉及 AI 请求、Agent 操作和跨设备传输时，应记录：

- 操作类型。
- 操作时间。
- 数据来源。
- 使用的权限。
- 用户确认状态。
- 执行结果。

日志不得默认记录完整敏感输入内容。

## 15. 异常与恢复机制

| 异常              | 处理策略                            |
| --------------- | ------------------------------- |
| Rime 初始化失败      | 切换错误提示和基础输入降级                   |
| Core Service 退出 | 自动重连，输入继续                       |
| IPC 超时          | 放弃过期结果，不阻塞输入                    |
| 候选查询失败          | 保留原始输入                          |
| UI 失焦           | 隐藏面板并清理悬挂状态                     |
| 数据库损坏           | 从备份恢复                           |
| 索引构建失败          | 不切换 active 版本                   |
| Prompt 模板错误     | 阻止执行，提供校验信息                     |
| 模型服务不可用         | 退化到本地规则和词库                      |
| 重复提交            | 根据 session 和 candidate 状态进行幂等保护 |

---

# Part IV. 分阶段实施与验收

## 16. Phase 0：工程基础验证

**目标：** 验证 macOS 输入法架构、Rime 集成和候选 UI 的可行性。

交付：

- macOS InputMethodKit 最小工程。
- Rime 初始化和输入。
- 中文全拼。
- 基础候选窗口。
- 文字提交。
- AppKit 候选 UI 技术验证。
- Input Service 生命周期验证。

验收：

- 可以在 TextEdit、Safari、Terminal 和主流编辑器中输入。
- 能够正确显示、选择和提交中文候选。
- 能够切换输入法并处理组合输入。
- 输入法退出或重启后可恢复。
- 不能因为某个目标应用的输入行为导致整个进程崩溃。

## 17. Phase 1：Durn Core

\<badge>V1.0 核心交付\</badge>

**目标：** 完成可日常使用的个性化输入法。

交付：

1. Rime 全拼输入。
2. 中英文输入。
3. 个人词库。
4. 缩写与快捷码。
5. 常用短语和完整句子。
6. 竖向候选列表。
7. 横向候选详情。
8. Candidate Object 协议。
9. SQLite 数据库。
10. FTS5 搜索。
11. 词库导入和部署。
12. 配置管理。
13. IPC 通信。
14. 异常恢复。

验收：

- 中文输入、候选选择、上屏流程稳定。
- 用户可以添加、编辑和删除词汇。
- 用户可以创建快捷码并立即使用。
- 用户可以导入外部词库。
- 词库导入失败不会影响当前输入。
- 不同候选类型使用统一 Candidate Object。
- 普通输入不依赖 Core Service 的网络能力。
- 候选列表和详情面板能够通过键盘完成主要操作。
- 完成多应用、多输入场景的回归测试。

## 18. Phase 2：Durn Intent

**目标：** 从个性化文字输入升级为个性化意图表达。

交付：

- Prompt Library。
- Prompt 模板与变量。
- Prompt 触发码。
- 关键词匹配。
- 模糊匹配。
- 本地语义召回接口。
- 候选排序优化。
- 双语翻译。
- 学单词模式。
- Context 预览。
- 候选反馈机制。

验收：

- 可以创建、编辑、删除和导入 Prompt。
- 输入触发词可以召回对应 Prompt。
- Prompt 可以预览、编辑和上屏。
- 模糊匹配不会直接自动提交。
- 语义召回不会阻塞普通输入。
- 可以通过测试集评估召回准确性和错误召回情况。
- 用户可以关闭语义召回。

## 19. Phase 3：Durn AI Interaction

**目标：** 让 Durn 成为自然语言与 AI 应用之间的交互入口。

交付：

- AI 助手。
- 语音输入。
- Fn+A 录音笔。
- 剪贴板上下文。
- 文本翻译和改写。
- Prompt 执行。
- 远程模型 Provider。
- AI 请求预览。
- Agent 调用候选。
- 操作确认界面。

验收：

- 语音输入可以转换为文字。
- AI 请求能够展示实际发送内容。
- 远程模型不可用时普通输入正常。
- 剪贴板内容必须经过用户授权。
- Agent 操作必须经过明确确认。
- 失败的 AI 请求可以重试或取消。
- AI 功能异常不能影响输入法主体。

## 20. Phase 4：Durn Personal Cloud

**目标：** 建立用户自主控制的跨设备数据同步能力。

交付：

- Sync Provider Interface。
- iCloud Drive Provider。
- WebDAV Provider。
- HTTPS 自建服务 Provider。
- S3 兼容存储 Provider。
- 局域网同步。
- 数据加密。
- 多设备版本管理。
- 冲突处理。
- 数据备份和回滚。
- Air Transfer 设备即时传送。

验收：

- 用户可以独立选择同步 Provider。
- 同步失败不影响本地数据。
- 离线修改后可以恢复同步。
- 同步冲突不会静默覆盖用户数据。
- 用户可以查看同步状态和版本。
- 支持完整数据导出和恢复。
- 设备间即时传送必须经过接收端确认。

## 21. Phase 5：Durn Ecosystem

**目标：** 将 Durn 发展为可扩展的个人表达和 Agent 交互系统。

交付：

- 自定义 Candidate Provider。
- 自定义 Action Handler。
- Agent Connector。
- 第三方插件。
- 自定义模型 Provider。
- Windows 输入法。
- Linux 输入法。
- iOS 和 Android 适配。

验收：

- 第三方模块遵循统一协议。
- 插件具有独立权限定义。
- 不同平台共享核心数据协议。
- 不同平台的系统输入能力差异必须通过平台适配层处理。
- 不承诺所有平台具备完全相同的功能。

---

# Part V. 工程交付规范

## 22. 推荐项目目录

```text
durn/
│
├── apps/
│   ├── macos-input-service/
│   └── macos-desktop/
│
├── core/
│   ├── candidate/
│   ├── intent/
│   ├── context/
│   ├── ranking/
│   ├── action/
│   └── protocol/
│
├── engines/
│   ├── rime-adapter/
│   └── english-engine/
│
├── storage/
│   ├── database/
│   ├── dictionary/
│   ├── prompt/
│   └── index/
│
├── providers/
│   ├── model/
│   ├── sync/
│   ├── voice/
│   └── agent/
│
├── ui/
│   ├── candidate-panel/
│   ├── candidate-detail/
│   ├── dictionary-manager/
│   ├── prompt-manager/
│   └── settings/
│
├── schemas/
│   ├── candidate.schema.json
│   ├── prompt.schema.json
│   └── ipc.schema.json
│
├── tests/
│   ├── unit/
│   ├── integration/
│   ├── replay/
│   ├── performance/
│   └── compatibility/
│
├── docs/
│   ├── PRD.md
│   ├── ARCHITECTURE.md
│   ├── PROTOCOL.md
│   └── SECURITY.md
│
└── README.md
```

实际仓库可以根据 Swift Package、Xcode 工程和 C++ 子模块组织方式调整，但模块边界必须保留。

## 23. 测试策略

### 23.1 单元测试

- Candidate Schema 校验。
- 匹配器。
- 排序器。
- 词库导入。
- Prompt 模板解析。
- 数据库读写。
- 状态机转换。
- IPC 消息解析。

### 23.2 集成测试

- InputMethodKit 与 Rime。
- Input Service 与 Core Service。
- Candidate UI 与提交接口。
- 词库部署与索引。
- Prompt 召回与上屏。
- 服务重启与会话恢复。

### 23.3 仿真日志重放

建立统一的 Input Replay 测试数据。

每条记录包括：

```json
{
  "event_id": "evt_001",
  "timestamp_ms": 1000,
  "event_type": "key_down",
  "key": "n",
  "input_state": "composing",
  "expected_candidates": [],
  "expected_commit": null
}
```

测试应覆盖：

- 正常拼音输入。
- 快速连续输入。
- 频繁删除和修改。
- 候选切换。
- 快捷码展开。
- 中英文切换。
- 输入焦点变化。
- 候选面板打开和关闭。
- Core Service 重启。
- IPC 延迟和超时。
- 过期异步结果返回。
- 重复提交。
- 多应用切换。

所有修改应优先通过相同仿真日志进行前后对比。只接受具有明确正向收益、且不引入回归的修改。

### 23.4 性能测试

记录：

- 输入事件处理耗时。
- 候选查询耗时。
- 候选渲染耗时。
- 提交耗时。
- IPC 延迟。
- 内存占用。
- CPU 占用。
- 服务异常次数。

性能测试必须在相同设备、相同输入数据和相同测试环境下进行对比。

## 24. 发布验收标准

V1.0 发布前必须满足：

- [ ] macOS 输入法正常安装、启用和切换。
- [ ] 中文全拼输入正常。
- [ ] 英文输入正常。
- [ ] 个人词库可管理。
- [ ] 自定义缩写可使用。
- [ ] 常用短语可召回。
- [ ] 竖向候选列表正常。
- [ ] 横向候选详情正常。
- [ ] 键盘操作完整。
- [ ] 鼠标操作完整。
- [ ] Candidate Object 协议通过 Schema 校验。
- [ ] 词库导入和部署正常。
- [ ] 部署失败可回滚。
- [ ] Core Service 异常不影响基础输入。
- [ ] 输入焦点切换和组合文本行为正常。
- [ ] 多应用回归测试通过。
- [ ] 无未解决的 P0/P1 输入稳定性缺陷。
- [ ] 隐私和权限策略通过审查。
- [ ] 完成安装、卸载、升级和恢复测试。

---

# Part VI. 项目实施决策

## 25. 开发优先级

开发团队必须按照以下顺序实施：

**第一优先级：输入稳定性。**

先把 macOS 输入法、Rime、候选 UI、文字提交和输入状态机做好。不能为了 AI 功能牺牲输入法基础能力。

**第二优先级：统一 Candidate Object。**

尽早建立 Candidate 数据协议。未来词库、Prompt、翻译、知识和 Agent 能力都通过这一协议接入，避免每增加一个功能就重写 UI 和交互逻辑。

**第三优先级：个人数据体系。**

建立本地词库、短语、Prompt、用户偏好、索引和版本部署机制。个性化的根本是用户数据可以积累、管理、迁移和持续使用。

**第四优先级：意图理解。**

先规则、再模糊匹配、再语义召回。不要在第一版引入复杂模型，以免增加延迟、成本和不确定性。

**第五优先级：AI 和 Agent 扩展。**

把 AI 和 Agent 作为候选类型和 Action Provider 接入，不让它们成为输入法运行的前置依赖。

## 26. 关键产品决策

| 决策事项      | V1.0 决策                              |
| --------- | ------------------------------------ |
| 首发平台      | macOS                                |
| 产品核心      | 个性化输入与人机交互 Agent                     |
| 中文输入      | librime                              |
| 英文输入      | 离线引擎                                 |
| UI        | AppKit 候选窗口                          |
| 候选协议      | Candidate Object                     |
| 数据库       | SQLite + FTS5                        |
| 运行架构      | Input Service + Desktop/Core Service |
| 意图理解      | 规则和本地检索优先                            |
| 云同步       | 后续阶段                                 |
| 远程模型      | 可选 Provider                          |
| Agent 执行  | 必须用户确认                               |
| 默认数据策略    | Local-first                          |
| 语义自动上屏    | 禁止                                   |
| 基础输入依赖 AI | 禁止                                   |

## 27. 最终产品定义

启椟 Durn 的长期目标，不是让用户学会更多快捷键，也不是把一个 AI 助手塞进传统输入法。

它希望建立一种新的个人计算交互方式：

用户可以按照自己的语言习惯表达，可以通过自己的词库和知识快速调用已有信息，可以把自然语言转化为 Prompt、结构化数据和 Agent 指令，也可以通过语音、选择和上下文完成更复杂的计算机交互。

系统在用户授权的范围内逐步理解个人表达方式，并将这种理解沉淀为可管理、可迁移、可持续优化的个人配置和知识资产。

**Durn 的核心不是输入文字，而是降低人的意图与计算机可处理信息之间的转换成本。**

产品愿景：

**Think Naturally. Express Personally. Interact Intelligently.**

**启椟 Durn — Your Personal Input & Interaction Agent.**
