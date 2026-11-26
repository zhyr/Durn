import Foundation
import DurnProtocol

// MARK: - 权限与形态

/// 插件权限分级。对应设计文档 14.2 的 L0–L6，插件必须声明自己的权限，
/// 未获用户显式授权的能力不得在输入进程里自动启动。
public enum DurnPluginPermission: String, Codable, CaseIterable, Equatable {
    case none
    case clipboardRead
    case microphone
    case localNetwork
    case bluetooth
    case remoteModel
    case agentExecution

    public var displayName: String {
        switch self {
        case .none: return "无"
        case .clipboardRead: return "读取剪贴板（需授权）"
        case .microphone: return "麦克风（需授权）"
        case .localNetwork: return "本地网络"
        case .bluetooth: return "蓝牙 / 点对点"
        case .remoteModel: return "远程模型（需授权）"
        case .agentExecution: return "Agent 执行（需明确确认）"
        }
    }
}

/// 插件当前交付形态。未实现的能力一律标为 planned，不做「开关假装生效」。
public enum DurnPluginAvailability: String, Codable, CaseIterable, Equatable {
    case available
    case requiresSetup
    case planned

    public var displayName: String {
        switch self {
        case .available: return "已可用"
        case .requiresSetup: return "需授权 / 配置"
        case .planned: return "规划中"
        }
    }
}

public struct DurnPluginDescriptor: Codable, Equatable {
    public var id: String
    public var name: String
    public var summary: String
    public var phase: String
    public var permission: DurnPluginPermission
    public var availability: DurnPluginAvailability
    /// 该插件负责的召回 Provider；禁用插件时这些 Provider 不参与候选。
    public var providerIDs: [String]
    public var defaultEnabled: Bool
    /// 触发方式 / 入口说明，展示在偏好设置里，避免「有开关没入口」。
    public var entryHint: String

    public init(
        id: String,
        name: String,
        summary: String,
        phase: String,
        permission: DurnPluginPermission,
        availability: DurnPluginAvailability,
        providerIDs: [String] = [],
        defaultEnabled: Bool = false,
        entryHint: String = ""
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.phase = phase
        self.permission = permission
        self.availability = availability
        self.providerIDs = providerIDs
        self.defaultEnabled = defaultEnabled
        self.entryHint = entryHint
    }
}

// MARK: - 内置插件清单

/// readme 点名的能力全部登记为插件形态。
/// 依据：设计文档 10.2 CandidateProvider 挂载点、10.5 ActionHandler、
/// 21 Phase 5「插件具有独立权限定义」。
public enum DurnBuiltInPlugins {
    public static let all: [DurnPluginDescriptor] = [
        DurnPluginDescriptor(
            id: "phraseLibrary", name: "常用语 / 短语与句子",
            summary: "快捷码召回词、短语和完整句子，数据存本地 SQLite",
            phase: "V1.0", permission: .none, availability: .available,
            providerIDs: ["phrase.personal"], defaultEnabled: true,
            entryHint: "输入快捷码 → 竖向候选；数据管理页可增删改"),
        DurnPluginDescriptor(
            id: "promptLibrary", name: "AI 提示词",
            summary: "触发词 / 关键词 / 模糊匹配召回个人 Prompt，上屏与执行严格区分",
            phase: "V1.0", permission: .none, availability: .available,
            providerIDs: ["prompt.library"], defaultEnabled: true,
            entryHint: "输入 fy / code 等触发词；详情区预览后显式上屏"),
        DurnPluginDescriptor(
            id: "vocabularyLearning", name: "学单词模式 / 边写边译",
            summary: "输入中文得到竖向候选，选中后右侧显示英文释义、例句与扩展词句",
            phase: "V1.0 本地词表", permission: .none, availability: .available,
            defaultEnabled: true,
            entryHint: "候选与扩展页开启「学单词模式」；词表为内置 + 自定义 JSON"),
        DurnPluginDescriptor(
            id: "dataImport", name: "词库导入与重新部署",
            summary: "JSON / CSV 导入、事务式部署、索引构建与回滚",
            phase: "V1.0", permission: .none, availability: .available,
            defaultEnabled: true,
            entryHint: "偏好设置 → 数据管理 → 导入并部署 / 回滚上一版本"),
        DurnPluginDescriptor(
            id: "sync", name: "本地跨设备同步",
            summary: "同一局域网 Bonjour + TCP、蓝牙点对点；设备串码识别，不经过云端",
            phase: "本轮交付", permission: .localNetwork, availability: .requiresSetup,
            defaultEnabled: false,
            entryHint: "偏好设置 → 设备与同步；需双方确认串码后才会传输"),
        DurnPluginDescriptor(
            id: "clipboard", name: "剪贴板同步与召回",
            summary: "仅在用户主动触发时读取剪贴板，通过本地通道发送到已配对设备",
            phase: "本轮交付", permission: .clipboardRead, availability: .requiresSetup,
            defaultEnabled: false,
            entryHint: "设备与同步页 → 发送剪贴板；接收端需确认后才写入"),
        DurnPluginDescriptor(
            id: "airTransfer", name: "隔空传送",
            summary: "选中文本经本地通道即时发送到另一台设备，接收端确认后接收",
            phase: "本轮交付", permission: .localNetwork, availability: .requiresSetup,
            defaultEnabled: false,
            entryHint: "设备与同步页 → 发送文本；接收端明确确认，绝不静默写入"),
        DurnPluginDescriptor(
            id: "voiceInput", name: "语音输入",
            summary: "预留 Apple Speech / 本地 Whisper 接口；当前版本未接入 ASR 模型",
            phase: "Phase 3", permission: .microphone, availability: .planned,
            defaultEnabled: false,
            entryHint: "需要本地 ASR 模型与麦克风授权后才可用"),
        DurnPluginDescriptor(
            id: "aiRecorder", name: "Fn+A AI 录音笔",
            summary: "录音笔快捷键与状态骨架；录音默认不上传，转录模型尚未接入",
            phase: "Phase 3", permission: .microphone, availability: .planned,
            defaultEnabled: false,
            entryHint: "Fn+A；录音与转录不得运行在输入进程"),
        DurnPluginDescriptor(
            id: "aiAssistant", name: "AI 助手与文本改写",
            summary: "远程模型请求需展示实际发送内容并获得用户授权",
            phase: "Phase 3", permission: .remoteModel, availability: .planned,
            defaultEnabled: false,
            entryHint: "不默认发送任何输入内容到远程模型"),
        DurnPluginDescriptor(
            id: "promptExecution", name: "Prompt 执行 / Agent 调用",
            summary: "Agent 执行必须展示任务与参数并获得明确确认",
            phase: "Phase 5", permission: .agentExecution, availability: .planned,
            defaultEnabled: false,
            entryHint: "上屏 Prompt 不等于执行 Prompt"),
        DurnPluginDescriptor(
            id: "semanticRecall", name: "本地向量语义召回",
            summary: "语义召回可关闭、不得阻塞基础输入，当前版本只保留接口",
            phase: "Phase 2", permission: .none, availability: .planned,
            defaultEnabled: false,
            entryHint: "数据源页的开关仅记录偏好，不会发起模型请求"),
        DurnPluginDescriptor(
            id: "pluginEcosystem", name: "第三方插件与 Agent Connector",
            summary: "自定义 Candidate Provider / Action Handler / 独立权限定义",
            phase: "Phase 5", permission: .agentExecution, availability: .planned,
            defaultEnabled: false,
            entryHint: "当前版本只提供统一插件注册表，未开放第三方加载"),
        DurnPluginDescriptor(
            id: "translation", name: "边写边译（在线翻译）",
            summary: "在线翻译服务尚未接入；本地中英对照由「学单词模式」承担",
            phase: "Phase 2", permission: .remoteModel, availability: .planned,
            defaultEnabled: false,
            entryHint: "远程翻译需 L5 授权并展示发送内容"),
        DurnPluginDescriptor(
            id: "screenshot", name: "截图",
            summary: "截图入口与权限骨架；屏幕录制权限尚未申请，当前版本不采集任何屏幕内容",
            phase: "Phase 3", permission: .none, availability: .planned,
            defaultEnabled: false,
            entryHint: "需要屏幕录制授权与独立进程，不能在输入进程里截图"),
        DurnPluginDescriptor(
            id: "screenRecording", name: "录屏",
            summary: "录屏入口与权限骨架；当前版本未申请权限、不产生录制文件",
            phase: "Phase 3", permission: .none, availability: .planned,
            defaultEnabled: false,
            entryHint: "需要屏幕录制授权与独立进程，不能在输入进程里录制"),
    ]

    public static func descriptor(id: String) -> DurnPluginDescriptor? {
        all.first { $0.id == id }
    }
}

// MARK: - 注册表

/// 插件开关直接复用 DurnSettings.roadmapFeatures，与偏好设置共用同一份存储，
/// 保存时会广播 config.changed（DurnSettingsStore.didChangeNotification），
/// 输入法控制器据此重建会话，不需要另建一套同步机制。
public final class DurnPluginRegistry {
    private let store: DurnSettingsStore

    public init(store: DurnSettingsStore = DurnSettingsStore()) {
        self.store = store
    }

    public var descriptors: [DurnPluginDescriptor] { DurnBuiltInPlugins.all }

    public func isEnabled(_ id: String, settings: DurnSettings? = nil) -> Bool {
        guard let descriptor = DurnBuiltInPlugins.descriptor(id: id) else { return false }
        let value = settings ?? store.load()
        return value.roadmapFeatures[id] ?? descriptor.defaultEnabled
    }

    /// 规划中的能力不允许被打开：开关在 UI 上禁用，此处再兜一次底。
    public func setEnabled(_ id: String, _ enabled: Bool) {
        guard let descriptor = DurnBuiltInPlugins.descriptor(id: id),
              descriptor.availability != .planned else { return }
        var value = store.load()
        value.roadmapFeatures[id] = enabled
        store.save(value)
    }

    /// 计算最终允许参与召回的 Provider 集合。
    /// 用户在「数据源」页的显式开关优先；插件被禁用时再移除该插件负责的 Provider。
    /// 没有插件归属的引擎（rime / pinyin.fallback / english.offline）永远保留，
    /// 保证任何插件配置都不会让基础中文输入失效。
    public func enabledProviderIDs(from settings: DurnSettings) -> Set<String> {
        // 插件开关的权威来源是注册表自己的 store（setEnabled 写入处），而不是
        // 调用方手里的 settings 快照：设置窗口关闭插件后，控制器可能仍持有
        // 通知到达前的旧配置，用快照会让「关闭」看起来生效却仍在召回。
        // 引擎类开关仍以传入 settings 为准，保证会话配置不被意外覆盖。
        let pluginSettings = store.load()
        var allowed = settings.enabledProviderIDs
        for descriptor in DurnBuiltInPlugins.all where !descriptor.providerIDs.isEmpty {
            guard !isEnabled(descriptor.id, settings: pluginSettings) else { continue }
            allowed.subtract(descriptor.providerIDs)
        }
        return allowed
    }

    public struct StatusLine: Equatable {
        public var id: String
        public var name: String
        public var enabled: Bool
        public var availability: DurnPluginAvailability
        public var permission: DurnPluginPermission
    }

    public func statusLines(settings: DurnSettings? = nil) -> [StatusLine] {
        let value = settings ?? store.load()
        return DurnBuiltInPlugins.all.map {
            StatusLine(id: $0.id, name: $0.name,
                       enabled: isEnabled($0.id, settings: value),
                       availability: $0.availability, permission: $0.permission)
        }
    }
}
